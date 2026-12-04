#!/usr/bin/env python3
"""Validate local App Store drafts and optionally package selected screenshots. Never uploads."""
import argparse
import hashlib
import json
from pathlib import Path, PurePosixPath
import re
import shutil
from urllib.parse import urlsplit
import zipfile

from capture_screenshots import PROFILES, STORE_SCREENS, png_size
from release import ROOT, ReleaseError, version

METADATA = ROOT / "Publishing/app-store-metadata.json"
EXAMPLE = METADATA.with_name("app-store-metadata.example.json")
CHARACTER_LIMITS = {"name": 30, "subtitle": 30, "description": 4000}
BYTE_LIMITS = {"keywords": 100, "reviewNotes": 4000}
URL_FIELDS = ("supportURL", "privacyPolicyURL", "privacyChoicesURL", "marketingURL")
COPY_FIELDS = ("name", "subtitle", "keywords", "description", "copyright", *URL_FIELDS, "reviewNotes")


def validate_metadata(data):
    if data.get("format") != 1 or data.get("locale") != "en-US" or data.get("platform") != "iOS":
        raise ReleaseError("unexpected metadata format, locale, or platform")
    if data.get("bundleIdentifier") != "com.personalbots.client":
        raise ReleaseError("metadata must retain the existing iOS bundle identifier")
    try:
        version(data.get("version"))
    except argparse.ArgumentTypeError as error:
        raise ReleaseError(str(error)) from error
    counts = {}
    for field, limit in {**CHARACTER_LIMITS, **BYTE_LIMITS}.items():
        value = data.get(field)
        if not isinstance(value, str) or not value.strip():
            raise ReleaseError(f"missing {field}")
        unit = "UTF-8 bytes" if field in BYTE_LIMITS else "characters"
        count = len(value.encode("utf-8")) if field in BYTE_LIMITS else len(value)
        if count > limit:
            raise ReleaseError(f"{field}: {count} {unit} exceeds {limit}")
        counts[field] = {"count": count, "limit": limit, "unit": unit}
    if len(data["name"]) < 2 or any(len(word.strip()) < 3 for word in data["keywords"].split(",")):
        raise ReleaseError("app name needs two characters; each keyword needs more than two")
    if re.search(r"</?[a-z][^>]*>", data["description"], re.I):
        raise ReleaseError("description must be plain text, not HTML")
    if not re.fullmatch(r"[0-9]{4} .+", data.get("copyright", "")):
        raise ReleaseError("copyright must be year and owner without the automatic copyright symbol")
    for field in URL_FIELDS:
        value = data.get(field)
        if field == "marketingURL" and value is None:
            continue
        if not isinstance(value, str):
            raise ReleaseError(f"missing {field}")
        parsed = urlsplit(value)
        if (parsed.scheme != "https" or not parsed.hostname or parsed.username or parsed.password
                or parsed.query or (parsed.fragment and field != "privacyChoicesURL")):
            raise ReleaseError(f"{field} must be a public HTTPS URL without credentials or query data")
    if not data.get("pendingDecisions") or not all(isinstance(item, str) and item for item in data["pendingDecisions"]):
        raise ReleaseError("keep unresolved owner/review decisions explicit in the draft package")
    return counts


def validate_screenshots(directory):
    directory = directory.resolve()
    manifest = json.loads((directory / "manifest.json").read_text())
    if manifest.get("product") != "Troupe" or manifest.get("fictional_data") is not True:
        raise ReleaseError("screenshots must use the Troupe fictional-data manifest")
    rows = manifest.get("screenshots", [])
    if not isinstance(rows, list):
        raise ReleaseError("invalid screenshot manifest")
    seen_files, seen_sources, seen_screens, verified = set(), set(), set(), []
    for row in rows:
        profile, screen = row.get("profile"), row.get("screen")
        if profile not in PROFILES or screen not in STORE_SCREENS:
            raise ReleaseError("unexpected listing screenshot profile or screen")
        relative = row.get("file", "")
        path = PurePosixPath(relative)
        file = directory / relative
        if (not relative or path.is_absolute() or ".." in path.parts or "\\" in relative
                or not file.resolve().is_relative_to(directory) or not file.is_file() or file.suffix != ".png"):
            raise ReleaseError("screenshot path must be a PNG inside the capture directory")
        relative = path.as_posix()
        status = file.stat()
        source_id = (status.st_dev, status.st_ino)
        if relative in seen_files or source_id in seen_sources or (profile, screen) in seen_screens:
            raise ReleaseError("duplicate screenshot file or profile/screen pair")
        seen_files.add(relative); seen_sources.add(source_id); seen_screens.add((profile, screen))
        # Validate dimensions/format and record the hash from the same bytes.
        # A later source replacement must fail the package copy/hash check.
        payload = file.read_bytes()
        size = png_size(payload)
        if size != PROFILES[profile][2] or size != (row.get("width"), row.get("height")):
            raise ReleaseError(f"screenshot dimensions do not match the device/manifest: {relative}")
        verified.append({"file": relative, "profile": profile, "screen": screen,
                         "width": size[0], "height": size[1], "sha256": hashlib.sha256(payload).hexdigest()})
    expected = {(profile, screen) for profile in PROFILES for screen in STORE_SCREENS}
    if seen_screens != expected:
        raise ReleaseError("expected six listing candidates for each of the three device profiles")
    return verified


def package(output, data, counts, directory, screenshots):
    output = output.resolve()
    directory = directory.resolve()
    if output.is_relative_to(directory) or directory.is_relative_to(output):
        raise ReleaseError("package output and screenshot source must not contain one another")
    # Reserve a fresh destination; never mix with or overwrite an older package.
    output.mkdir(parents=True, exist_ok=False)
    fields = output / "fields"
    fields.mkdir()
    members = {}

    def write_text(name, text):
        data = text.encode("utf-8")
        (output / name).write_bytes(data)
        members[name] = hashlib.sha256(data).hexdigest()

    for field in COPY_FIELDS:
        if data.get(field):
            write_text(f"fields/{field}.txt", data[field] + "\n")
    write_text("metadata.json", json.dumps(data, indent=2, ensure_ascii=False) + "\n")
    report = {"status": "Locally validated draft; owner decisions remain; not uploaded",
              "fieldCounts": counts, "screenshots": screenshots, "pendingDecisions": data["pendingDecisions"],
              "sources": data["sources"]}
    for row in screenshots:
        source = directory / row["file"]
        destination = output / "screenshots" / row["file"]
        destination.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(source, destination)
        if hashlib.sha256(destination.read_bytes()).hexdigest() != row["sha256"]:
            raise ReleaseError("screenshot changed during packaging; discard this incomplete package")
        members[str(destination.relative_to(output))] = row["sha256"]
    write_text("validation.json", json.dumps(report, indent=2) + "\n")
    write_text("README.txt",
        "Troupe App Store draft package\n\n"
        "fields/ contains copyable App Store text. metadata.json is the complete draft.\n"
        "validation.json records field lengths, screenshot dimensions, hashes, and open decisions.\n"
        "Six PNG candidates per device size are in screenshots/. Their format/dimensions are\n"
        "checked, but visual approval and a match to the submission build remain required.\n"
        "The proposed title is unapproved. Resolve every pending decision before submission.\n"
        "Replace pending review-access text and enter private credentials/contact phone only\n"
        "in App Store Connect. This package is not an upload or Apple approval.\n")
    with zipfile.ZipFile(output / "troupe-app-store-draft.zip", "x", compression=zipfile.ZIP_DEFLATED) as bundle:
        for name, expected in sorted(members.items()):
            payload = (output / name).read_bytes()
            if hashlib.sha256(payload).hexdigest() != expected:
                raise ReleaseError("package member changed before archiving; discard this incomplete package")
            bundle.writestr(name, payload)
    print(f"Prepared local draft: {output / 'troupe-app-store-draft.zip'}")


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--screenshots", type=Path, help="validate the existing App Store capture directory")
    parser.add_argument("--output", type=Path, help="create a fresh draft package; requires --screenshots")
    args = parser.parse_args(argv)
    if args.output and not args.screenshots:
        raise ReleaseError("--output requires --screenshots; incomplete packages are not generated")
    if not METADATA.is_file():
        raise ReleaseError(f"copy {EXAMPLE.relative_to(ROOT)} to {METADATA.name} and fill in your listing")
    data = json.loads(METADATA.read_text())
    counts = validate_metadata(data)
    project = re.search(r'MARKETING_VERSION: "([^"]+)"', (ROOT / "project.yml").read_text())
    if project and project[1] != data["version"]:
        print(f"WARNING: metadata is for {data['version']}, but project.yml is {project[1]}.")
    privacy = json.loads((ROOT / "Publishing/app-store-privacy.json").read_text())
    if any(data[field] != privacy[field] for field in ("privacyPolicyURL", "privacyChoicesURL")):
        raise ReleaseError("metadata privacy URLs differ from the prepared privacy answers")
    screenshots = validate_screenshots(args.screenshots) if args.screenshots else []
    if args.output:
        package(args.output, data, counts, args.screenshots, screenshots)
    print(f"Metadata limits/URLs valid; {len(screenshots)} screenshot candidates checked. Owner decisions remain; nothing uploaded.")


if __name__ == "__main__":
    try:
        main()
    except (ReleaseError, OSError, ValueError) as error:
        raise SystemExit(f"Submission preparation failed: {error}") from error
