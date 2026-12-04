#!/usr/bin/env python3
"""Prepare Troupe releases. Only mac-notarize uploads software to Apple; no publishing or account changes."""
import argparse
from contextlib import contextmanager
import fcntl
import hashlib
from datetime import datetime, timezone, timedelta
import json
import os
from pathlib import Path, PurePosixPath
import plistlib
import re
import stat
import subprocess
import sys
import tempfile
import uuid
import zipfile

ROOT = Path(__file__).resolve().parents[1]
RESOURCES = ROOT / "Sources/PersonalBots/Resources"
IDENTIFIERS = {"ios": "com.personalbots.client", "mac": "com.personalbots.client.mac"}
RUBY_SPEC = 'puts JSON.generate(YAML.load_file(ARGV[0]))'


class ReleaseError(Exception):
    pass


def version(value):
    if not isinstance(value, str) or not re.fullmatch(r"(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)", value):
        raise argparse.ArgumentTypeError("version must have three numeric components, e.g. 0.1.0")
    return value


def build_number(value):
    if not isinstance(value, str) or not re.fullmatch(r"[1-9][0-9]*", value):
        raise argparse.ArgumentTypeError("build number must be a positive integer")
    return value


def run(command, log=None, json_output=False):
    print("Running: " + " ".join(map(str, command)), flush=True)
    result = subprocess.run(list(map(str, command)), stdout=subprocess.PIPE,
                            stderr=subprocess.PIPE if json_output else subprocess.STDOUT)
    if log:
        log.write_bytes(result.stdout + (result.stderr or b""))
    if result.returncode:
        detail = f"; see {log}" if log else ""
        raise ReleaseError(f"{command[0]} failed ({result.returncode}){detail}")
    return result.stdout


def atomic_write_text(path, text):
    temporary = None
    try:
        # Exclusive temporary creation avoids following a preexisting .tmp
        # symlink and keeps metadata updates on the destination filesystem.
        with tempfile.NamedTemporaryFile(mode="w", encoding="utf-8", dir=path.parent,
                prefix=f".{path.name}.", suffix=".tmp", delete=False) as file:
            temporary = Path(file.name)
            file.write(text)
            file.flush()
            os.fsync(file.fileno())
        temporary.replace(path)
    finally:
        if temporary is not None:
            temporary.unlink(missing_ok=True)


def write_json(path, value):
    atomic_write_text(path, json.dumps(value, indent=2) + "\n")


def file_digest(path):
    digest = hashlib.sha256()
    with path.open("rb") as file:
        for chunk in iter(lambda: file.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def bundle_digest(app):
    digest = hashlib.sha256()
    for file in sorted(app.rglob("*")):
        digest.update(str(file.relative_to(app)).encode() + b"\0")
        if file.is_symlink():
            digest.update(b"link:" + str(file.readlink()).encode())
        elif file.is_file():
            digest.update(file_digest(file).encode())
    return digest.hexdigest()


def developer_identity(value, team):
    identities = run(["security", "find-identity", "-v", "-p", "codesigning"]).decode()
    for fingerprint, name in re.findall(r'([0-9A-Fa-f]{40}) "([^"]+)"', identities):
        if name.startswith("Developer ID Application:") and name.endswith(f"({team})") and (value.lower() == fingerprint.lower() or value == name):
            return fingerprint
    raise ReleaseError("no matching Developer ID Application identity is installed for that team; use its full certificate name or SHA-1 fingerprint")


def verify_mac(app, notarized=False):
    if not (app / "Contents/Info.plist").is_file():
        raise ReleaseError("Mac distribution requires a macOS app bundle")
    inspect_app(app, require_signature=True)
    details = run(["codesign", "--display", "--verbose=4", app]).decode()
    if (not re.search(r"^Authority=Developer ID Application:", details, re.MULTILINE)
            or not re.search(r"^CodeDirectory .*flags=[^\n]*\bruntime\b", details, re.MULTILINE)
            or not re.search(r"^Timestamp=.+", details, re.MULTILINE)):
        raise ReleaseError("Mac download requires Developer ID Application signing, hardened runtime, and a secure timestamp")
    entitlements = subprocess.run(["codesign", "--display", "--entitlements", ":-", str(app)], capture_output=True)
    if entitlements.returncode:
        raise ReleaseError("could not inspect Mac entitlements")
    values = plistlib.loads(entitlements.stdout)
    for key in ("com.apple.security.app-sandbox", "com.apple.security.network.client", "com.apple.security.files.user-selected.read-write"):
        if values.get(key) is not True:
            raise ReleaseError(f"missing Mac entitlement: {key}")
    for key in ("com.apple.security.get-task-allow", "com.apple.security.cs.disable-library-validation", "com.apple.security.cs.allow-jit", "com.apple.security.cs.allow-unsigned-executable-memory"):
        if values.get(key):
            raise ReleaseError(f"unexpected development/runtime exception: {key}")
    architectures = set(run(["lipo", "-archs", app / "Contents/MacOS/Troupe"]).decode().split())
    if architectures != {"arm64", "x86_64"}:
        raise ReleaseError("Mac download must include both arm64 and x86_64")
    if notarized:
        run(["xcrun", "stapler", "validate", app])
        run(["spctl", "--assess", "--type", "execute", "--verbose=2", app])


def load_candidate(directory, signed=True):
    directory = directory.resolve()
    state = json.loads((directory / "state.json").read_text())
    if not isinstance(state, dict) or state.get("format") != 1 or state.get("archive") not in {"submission.zip", "UNSIGNED-PREVIEW.zip"}:
        raise ReleaseError("invalid Mac package state")
    if not isinstance(state.get("unsigned"), bool) or not all(isinstance(state.get(key), str) for key in ("version", "app_sha256", "archive_sha256")):
        raise ReleaseError("incomplete Mac package state")
    parts = state["version"].rsplit("-", 1)
    if len(parts) != 2:
        raise ReleaseError("invalid package version")
    try:
        version(parts[0]); build_number(parts[1])
    except argparse.ArgumentTypeError as error:
        raise ReleaseError("invalid package version") from error
    if signed and state.get("unsigned"):
        raise ReleaseError("an unsigned preview cannot be submitted or finalized")
    app = directory / "staging/Troupe.app"
    archive = directory / state["archive"]
    if bundle_digest(app) != state["app_sha256"] or file_digest(archive) != state["archive_sha256"]:
        raise ReleaseError("prepared app or ZIP changed; create a new package before notarizing")
    return directory, state, app, archive


@contextmanager
def candidate_lock(directory):
    # Keep the lock file: removing it would let another process lock a new
    # inode while a waiting process still holds the old one.
    with (directory.resolve() / ".release.lock").open("a") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError as error:
            raise ReleaseError("another release command is using this candidate; retry when it finishes") from error
        try:
            yield
        finally:
            fcntl.flock(lock, fcntl.LOCK_UN)


def complete_mac_download(directory, state, download):
    checksum = state.get("download_sha256")
    if (state.get("download") != download.name or not isinstance(checksum, str)
            or not re.fullmatch(r"[0-9a-f]{64}", checksum)
            or download.is_symlink() or not download.is_file()
            or file_digest(download) != checksum):
        raise ReleaseError("existing download does not match its finalization record; it will not be overwritten")
    atomic_write_text(directory / "SHA256SUMS", f"{checksum}  {download.name}\n")
    state["status"] = "Ready"
    write_json(directory / "state.json", state)
    print(f"Ready for download hosting: {download}")


def mac_action(args):
    if args.command == "mac-archive":
        identity = developer_identity(args.identity, args.team)
        output, project = prepare(args)
        archive = output / "Troupe-mac-DeveloperID.xcarchive"
        exported = output / "Troupe-mac-DeveloperID-export"
        if archive.exists() or exported.exists():
            raise ReleaseError("Mac archive/export already exists; choose a new build number")
        run(["xcodebuild", "-quiet", "-project", project, "-scheme", "PersonalBots-macOS",
             "-configuration", "Release", "-destination", "generic/platform=macOS",
             "-derivedDataPath", output / "mac-distribution", "-archivePath", archive,
             "ARCHS=arm64 x86_64", "ONLY_ACTIVE_ARCH=NO", "CODE_SIGN_STYLE=Manual",
             f"DEVELOPMENT_TEAM={args.team}", f"CODE_SIGN_IDENTITY={identity}",
             "ENABLE_HARDENED_RUNTIME=YES", "CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO",
             "OTHER_CODE_SIGN_FLAGS=--timestamp", "archive"], output / "mac-archive.log")
        options = output / "MacExportOptions.plist"
        options.write_bytes(plistlib.dumps({"method": "developer-id", "destination": "export",
            "signingStyle": "manual", "signingCertificate": identity, "teamID": args.team,
            "manageAppVersionAndBuildNumber": False}))
        run(["xcodebuild", "-exportArchive", "-archivePath", archive, "-exportPath", exported,
             "-exportOptionsPlist", options], output / "mac-export.log")
        verify_mac(exported / "Troupe.app")
    elif args.command == "mac-verify":
        verify_mac(args.app.resolve(), args.notarized)
    elif args.command == "mac-package":
        app = args.app.resolve()
        if not (app / "Contents/Info.plist").is_file():
            raise ReleaseError("packaging requires a macOS app")
        inspect_app(app)
        if not args.unsigned:
            verify_mac(app)
        info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
        label = f"{info['CFBundleShortVersionString']}-{info['CFBundleVersion']}"
        directory = (args.output or ROOT / ".build/releases" / label / ("mac-preview" if args.unsigned else "mac-download")).resolve()
        if directory.is_relative_to(app):
            raise ReleaseError("package destination must be outside the source app bundle")
        if directory.exists():
            raise ReleaseError(f"package destination already exists: {directory}")
        directory.mkdir(parents=True)
        staged = directory / "staging/Troupe.app"
        run(["ditto", app, staged], directory / "copy.log")
        archive = directory / ("UNSIGNED-PREVIEW.zip" if args.unsigned else "submission.zip")
        run(["ditto", "-c", "-k", "--sequesterRsrc", "--keepParent", staged, archive], directory / "zip.log")
        write_json(directory / "state.json", {"format": 1, "unsigned": args.unsigned,
            "status": "Unsigned preview" if args.unsigned else "Prepared", "version": label,
            "archive": archive.name, "archive_sha256": file_digest(archive), "app_sha256": bundle_digest(staged)})
        print(f"Prepared {'UNSIGNED PREVIEW; not for distribution' if args.unsigned else 'signed candidate; notarization pending'}: {directory}")
    else:
        with candidate_lock(args.package):
            mac_candidate_action(args)


def mac_candidate_action(args):
    directory, state, app, archive = load_candidate(args.package)
    if args.command == "mac-notarize":
        if state.get("submission_id") or state.get("status") == "Submitting":
            raise ReleaseError("candidate already has a submission or an interrupted upload; check status/recover its submission ID instead of submitting again")
        verify_mac(app)
        state["status"] = "Submitting"
        write_json(directory / "state.json", state)
        result = json.loads(run(["xcrun", "notarytool", "submit", archive,
            "--keychain-profile", args.keychain_profile, "--output-format", "json"], directory / "notary-submit.log", json_output=True))
        state["submission_id"] = str(uuid.UUID(result["id"]))
        state["status"] = "Submitted"
        write_json(directory / "state.json", state)
        print(f"Submitted: {state['submission_id']}. Use mac-notary-status before finalizing.")
    elif args.command == "mac-notary-status":
        submission = state.get("submission_id") or args.submission_id
        if not submission:
            raise ReleaseError("no submission ID recorded; recover it from notarytool history and supply --submission-id")
        submission = str(uuid.UUID(submission))
        result = json.loads(run(["xcrun", "notarytool", "info", submission,
            "--keychain-profile", args.keychain_profile, "--output-format", "json"], directory / "notary-status.log", json_output=True))
        if str(uuid.UUID(result["id"])) != submission:
            raise ReleaseError("notary response does not match the submitted job")
        state["submission_id"] = submission
        state["notary_status"] = result["status"]
        if state["status"] not in {"Ready", "Finalizing"} or result["status"] in {"Invalid", "Rejected"}:
            state["status"] = result["status"]
        write_json(directory / "state.json", state)
        print(f"Notarization: {result['status']}")
        if result["status"] in {"Invalid", "Rejected"}:
            run(["xcrun", "notarytool", "log", submission, "--keychain-profile", args.keychain_profile,
                 directory / "notary-issues.json"], directory / "notary-log.log")
            raise ReleaseError(f"notarization rejected; see {directory / 'notary-issues.json'}")
    elif args.command == "mac-finalize":
        download = directory / f"Troupe-{state['version']}-mac.zip"
        if download.exists() or download.is_symlink():
            if state.get("status") in {"Finalizing", "Ready"}:
                complete_mac_download(directory, state, download)
                return
            raise ReleaseError("final download already exists; it will not be overwritten")
        if state.get("status") not in {"Accepted", "Finalizing", "Ready"}:
            raise ReleaseError("notarization must be Accepted before finalizing")
        verify_mac(app)
        # Work on a copy: a failed stapler/Gatekeeper check leaves the exact
        # submitted candidate untouched and safe to retry.
        with tempfile.TemporaryDirectory(prefix="finalizing-", dir=directory) as temporary:
            work = Path(temporary)
            stapled = work / "Troupe.app"
            run(["ditto", app, stapled], directory / "final-copy.log")
            run(["xcrun", "stapler", "staple", stapled], directory / "staple.log")
            verify_mac(stapled, notarized=True)
            zipped = work / "download.zip"
            run(["ditto", "-c", "-k", "--sequesterRsrc", "--keepParent", stapled, zipped], directory / "final-zip.log")
            # Record the verified ZIP before publishing it. A retry can repair
            # checksum/state metadata without redoing Apple operations or
            # replacing the published file.
            state.update(status="Finalizing", download=download.name, download_sha256=file_digest(zipped))
            write_json(directory / "state.json", state)
            try:
                os.link(zipped, download)
            except FileExistsError as error:
                raise ReleaseError("final download appeared during finalization; it will not be overwritten") from error
        complete_mac_download(directory, state, download)


def development_http_hosts():
    """Private HTTP hosts for Debug/Private builds, from an ignored local file."""
    path = ROOT / "Config/development.local.json"
    if not path.is_file():
        return []
    config = json.loads(path.read_text())
    hosts = config.get("httpHosts", []) if isinstance(config, dict) else None
    if not isinstance(hosts, list) or not all(isinstance(host, str) and re.fullmatch(r"[a-z0-9-]+(\.[a-z0-9-]+)*", host) for host in hosts):
        raise ReleaseError("Config/development.local.json: httpHosts must list lowercase hostnames without a scheme or port")
    # Loopback is already allowed, and its names are not private.
    return [host for host in hosts if host not in {"localhost", "127.0.0.1"}]


def prepare(args):
    # Generate under .build so local Xcode signing settings and checked-in plists
    # are never overwritten. Version overrides affect only this generated project.
    raw = run(["ruby", "-ryaml", "-rjson", "-e", RUBY_SPEC, ROOT / "project.yml"])
    spec = json.loads(raw)
    spec["packages"]["PersonalBotsCore"]["path"] = str(ROOT)
    base = spec["settings"]["base"]
    base["MARKETING_VERSION"] = version(args.version or str(base["MARKETING_VERSION"]))
    base["CURRENT_PROJECT_VERSION"] = build_number(args.build_number or str(base["CURRENT_PROJECT_VERSION"]))
    flavor = getattr(args, "flavor", "public")
    suffix = "-private" if flavor == "private" else ""
    output = ROOT / ".build/releases" / f'{base["MARKETING_VERSION"]}-{base["CURRENT_PROJECT_VERSION"]}{suffix}'
    project = getattr(args, "output", None) or output / "project"
    project = project.resolve()
    if project == ROOT:
        raise ReleaseError("choose an isolated project directory; the existing root Xcode project is preserved")
    project.mkdir(parents=True, exist_ok=True)
    hosts = development_http_hosts()
    for target in spec["targets"].values():
        for name, settings in target.get("settings", {}).get("configs", {}).items():
            if "INFOPLIST_FILE" in settings:
                source = ROOT / settings["INFOPLIST_FILE"]
                if hosts and name in {"Debug", "Private"}:
                    info = plistlib.loads(source.read_bytes())
                    info["TroupeDevelopmentHTTPHosts"] = hosts + info["TroupeDevelopmentHTTPHosts"]
                    info["NSAppTransportSecurity"] = {"NSExceptionDomains": {host: {
                        "NSExceptionAllowsInsecureHTTPLoads": True, "NSIncludesSubdomains": False} for host in hosts}}
                    source = project / source.name
                    source.write_bytes(plistlib.dumps(info))
                settings["INFOPLIST_FILE"] = str(source)
    spec_path = project / "project.json"
    spec_path.write_text(json.dumps(spec, indent=2) + "\n")
    run(["xcodegen", "generate", "--spec", spec_path, "--project-root", ROOT,
         "--project", project], project / "xcodegen.log")
    return output, project / "PersonalBots.xcodeproj"


def profile_summary(profile, now=None):
    expiry = profile.get("ExpirationDate")
    if not isinstance(expiry, datetime):
        raise ReleaseError("provisioning profile has no expiration date")
    expiry = expiry.replace(tzinfo=timezone.utc) if expiry.tzinfo is None else expiry
    remaining = expiry - (now or datetime.now(timezone.utc))
    if remaining <= timedelta():
        raise ReleaseError(f"provisioning profile expired at {expiry.isoformat()}")
    kind = ("development" if profile.get("Entitlements", {}).get("get-task-allow")
            else "enterprise" if profile.get("ProvisionsAllDevices")
            else "ad hoc" if profile.get("ProvisionedDevices") else "App Store")
    print(f"Profile: {kind}; expires {expiry.isoformat()}; registered devices: {len(profile.get('ProvisionedDevices', []))}")
    if remaining < timedelta(hours=48):
        print("WARNING: provisioning profile expires within 48 hours; renew before relying on this build.")
    return kind


def inspect_app(app, require_signature=False, flavor="public"):
    mac = (app / "Contents/Info.plist").is_file()
    info_path = app / ("Contents/Info.plist" if mac else "Info.plist")
    if not info_path.is_file():
        raise ReleaseError("app has no Info.plist")
    info = plistlib.loads(info_path.read_bytes())
    if info.get("TroupeBuildFlavor") != flavor:
        raise ReleaseError(f"expected a {flavor} build; private artifacts require explicit --flavor private")
    if flavor == "public" and (info.get("NSAppTransportSecurity") or info.get("TroupeDevelopmentHTTPHosts")):
        raise ReleaseError("public app contains a development HTTP exception")
    platform = "mac" if mac else "ios"
    if (info.get("CFBundleIdentifier") != IDENTIFIERS[platform]
            or info.get("CFBundleDisplayName") != "Troupe"
            or info.get("CFBundleExecutable") != "Troupe"):
        raise ReleaseError("unexpected product name, executable, or bundle identifier")
    try:
        version(info.get("CFBundleShortVersionString", ""))
        build_number(info.get("CFBundleVersion", ""))
    except argparse.ArgumentTypeError as error:
        raise ReleaseError(str(error)) from error
    resource_dir = app / "Contents/Resources" if mac else app
    for name in ("ThirdPartyNotices.txt", "PrivacyInfo.xcprivacy", "PrivacyPolicy.txt"):
        file = resource_dir / name
        if not file.is_file() or file.read_bytes() != (RESOURCES / name).read_bytes():
            raise ReleaseError(f"missing or unexpected bundled {name}")
    for file in app.rglob("*"):
        # Xcode Debug builds can put the app code in a separate library, leaving
        # the executable below as a tiny launcher with no fixture-route strings.
        if file.name.endswith(".debug.dylib"):
            raise ReleaseError(f"Debug app library present: {file.relative_to(app)}")
        if file.suffix.lower() in {".json", ".py", ".sh", ".swift", ".md"} or file.name in {".agents", "Tests", "UITests", "MacUITests"}:
            raise ReleaseError(f"unexpected development/configuration resource: {file.relative_to(app)}")
    executable = app / ("Contents/MacOS/Troupe" if mac else "Troupe")
    if not executable.is_file():
        raise ReleaseError("app executable is missing")
    binary = executable.read_bytes()
    if flavor == "public":
        # Tailscale names are private even when the ignored local host list is absent.
        if (re.search(rb"[a-z0-9-]+\.ts\.net", binary, re.I)
                or any(host.encode() in binary for host in development_http_hosts())):
            raise ReleaseError("personal server hostname found in public executable")
    for flag in (b"--render-preview", b"--interaction-test", b"--screenshot-screen"):
        if flag in binary:
            raise ReleaseError(f"Debug launch route present: {flag.decode()}")
    embedded = app / ("Contents/embedded.provisionprofile" if mac else "embedded.mobileprovision")
    kind = None
    if embedded.exists():
        decoded = subprocess.run(["security", "cms", "-D", "-i", str(embedded)], capture_output=True)
        if decoded.returncode:
            raise ReleaseError("could not decode embedded provisioning profile")
        kind = profile_summary(plistlib.loads(decoded.stdout))
    if require_signature or embedded.exists():
        run(["codesign", "--verify", "--deep", "--strict", app])
    print(f"Verified {platform}: Troupe {info['CFBundleShortVersionString']} ({info['CFBundleVersion']}) — {app}")
    return kind


def extract_ipa(archive, destination):
    with zipfile.ZipFile(archive) as zipped:
        for entry in zipped.infolist():
            path = PurePosixPath(entry.filename)
            if path.is_absolute() or ".." in path.parts or "\\" in entry.filename or stat.S_ISLNK(entry.external_attr >> 16):
                raise ReleaseError("unsafe path or symlink in IPA")
        zipped.extractall(destination)
        for entry in zipped.infolist():
            # Preserve executable modes for codesign verification after extraction.
            file = destination / entry.filename
            if file.is_file():
                file.chmod(0o755 if entry.external_attr >> 16 & 0o111 else 0o644)


def inspect_artifact(path, require_signature=False, flavor="public"):
    path = path.resolve()
    if path.suffix == ".app" and path.is_dir():
        return inspect_app(path, require_signature, flavor)
    if path.suffix == ".xcarchive" and path.is_dir():
        apps = list((path / "Products/Applications").glob("*.app"))
    elif path.suffix == ".ipa" and path.is_file():
        with tempfile.TemporaryDirectory(prefix="troupe-verify-") as temporary:
            destination = Path(temporary)
            extract_ipa(path, destination)
            apps = list((destination / "Payload").glob("*.app"))
            if len(apps) != 1:
                raise ReleaseError("IPA must contain exactly one app")
            return inspect_app(apps[0], require_signature=True, flavor=flavor)
    else:
        raise ReleaseError("expected an .app, .xcarchive, or .ipa")
    if len(apps) != 1:
        raise ReleaseError("archive must contain exactly one app")
    return inspect_app(apps[0], require_signature, flavor)


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    commands.add_parser("check", help="run the offline native checker")
    project = commands.add_parser("project", help="generate an isolated Xcode project")
    project.add_argument("--output", type=Path)
    build = commands.add_parser("build", help="build and verify unsigned Release apps")
    build.add_argument("--platform", choices=["ios", "mac", "all"], default="all")
    archive = commands.add_parser("archive", help="create a locally signed iOS Release archive")
    archive.add_argument("--team", required=True)
    archive.add_argument("--signing", choices=["development", "distribution"], default="development")
    mac_archive = commands.add_parser("mac-archive", help="archive/export a public universal Mac app with an installed Developer ID identity")
    mac_archive.add_argument("--team", required=True)
    mac_archive.add_argument("--identity", required=True, help="full Developer ID Application certificate name or SHA-1 fingerprint")
    mac_archive.set_defaults(flavor="public")
    for command in (build, archive, project, mac_archive):
        command.add_argument("--version", type=version)
        command.add_argument("--build-number", type=build_number)
    for command in (build, archive, project):
        command.add_argument("--flavor", choices=["public", "private"], default="public")
    mac_verify = commands.add_parser("mac-verify", help="verify Developer ID, timestamp, entitlements, and universal architectures")
    mac_verify.add_argument("app", type=Path)
    mac_verify.add_argument("--notarized", action="store_true")
    mac_package = commands.add_parser("mac-package", help="copy a signed Mac app into an immutable notarization candidate")
    mac_package.add_argument("app", type=Path)
    mac_package.add_argument("--output", type=Path)
    mac_package.add_argument("--unsigned", action="store_true", help="create an explicitly unsigned local preview; cannot submit/finalize")
    submit = commands.add_parser("mac-notarize", help="UPLOAD a signed candidate to Apple and save the submission ID; never publishes it")
    status = commands.add_parser("mac-notary-status", help="check an existing Apple notarization job without resubmitting")
    for command in (submit, status):
        command.add_argument("package", type=Path)
        command.add_argument("--keychain-profile", required=True)
    status.add_argument("--submission-id", help="recover an unrecorded submission from notarytool history")
    finalize = commands.add_parser("mac-finalize", help="staple an accepted candidate, verify Gatekeeper, and create the download ZIP")
    finalize.add_argument("package", type=Path)
    export = commands.add_parser("export", help="export a signed iOS archive locally; never upload")
    export.add_argument("archive", type=Path)
    export.add_argument("--team", required=True)
    export.add_argument("--method", choices=["debugging", "app-store-connect"], default="debugging")
    export.add_argument("--flavor", choices=["public", "private"], default="public")
    verify = commands.add_parser("verify", help="verify product metadata, resources, and profile expiry")
    verify.add_argument("artifact", type=Path)
    verify.add_argument("--require-signature", action="store_true")
    verify.add_argument("--flavor", choices=["public", "private"], default="public")
    args = parser.parse_args(argv)
    if args.command == "check":
        subprocess.run(["bash", str(ROOT / "scripts/check-native.sh")], check=True)
    elif args.command.startswith("mac-"):
        mac_action(args)
    elif args.command == "verify":
        inspect_artifact(args.artifact, args.require_signature, args.flavor)
    elif args.command == "export":
        archive_path = args.archive.resolve()
        if archive_path.suffix != ".xcarchive":
            raise ReleaseError("export requires an .xcarchive")
        if args.method == "app-store-connect" and args.flavor != "public":
            raise ReleaseError("private builds cannot be exported for the App Store")
        kind = inspect_artifact(archive_path, require_signature=True, flavor=args.flavor)
        if args.method == "app-store-connect" and kind != "App Store":
            raise ReleaseError("App Store export requires an App Store distribution archive; create one with --signing distribution")
        output = archive_path.parent / f"{archive_path.stem}-export-{args.method}"
        if output.exists():
            raise ReleaseError(f"export destination already exists: {output}")
        options_path = archive_path.parent / f"{archive_path.stem}-{args.method}-ExportOptions.plist"
        options_path.write_bytes(plistlib.dumps({"method": args.method, "destination": "export",
            "signingStyle": "automatic", "teamID": args.team, "manageAppVersionAndBuildNumber": False,
            "uploadSymbols": False}))
        run(["xcodebuild", "-exportArchive", "-archivePath", archive_path,
             "-exportPath", output, "-exportOptionsPlist", options_path], archive_path.parent / "export.log")
        ipa = list(output.glob("*.ipa"))
        if len(ipa) != 1:
            raise ReleaseError("export did not produce exactly one IPA")
        inspect_artifact(ipa[0], require_signature=True, flavor=args.flavor)
    else:
        output, project = prepare(args)
        configuration = "Private" if args.flavor == "private" else "Release"
        if args.command == "project":
            return
        if args.command == "build":
            for platform in (["ios", "mac"] if args.platform == "all" else [args.platform]):
                scheme = "PersonalBots-iOS" if platform == "ios" else "PersonalBots-macOS"
                destination = "generic/platform=iOS Simulator" if platform == "ios" else "generic/platform=macOS"
                derived = output / platform
                architectures = ["ARCHS=arm64 x86_64", "ONLY_ACTIVE_ARCH=NO"] if platform == "mac" else []
                run(["xcodebuild", "-quiet", "-project", project, "-scheme", scheme,
                     "-configuration", configuration, "-destination", destination, "-derivedDataPath", derived,
                     "CODE_SIGNING_ALLOWED=NO", *architectures, "build"], output / f"{platform}-build.log")
                product = configuration + ("-iphonesimulator" if platform == "ios" else "")
                inspect_app(derived / "Build/Products" / product / "Troupe.app", flavor=args.flavor)
        else:
            if args.signing == "distribution" and args.flavor != "public":
                raise ReleaseError("distribution archives must use the public flavor")
            archive_path = output / f"Troupe-{args.signing}.xcarchive"
            if archive_path.exists():
                raise ReleaseError(f"archive already exists; choose a new build number: {archive_path}")
            identity = "Apple Development" if args.signing == "development" else "Apple Distribution"
            run(["xcodebuild", "-quiet", "-project", project, "-scheme", "PersonalBots-iOS",
                 "-configuration", configuration, "-destination", "generic/platform=iOS",
                 "-derivedDataPath", output / "device", "-archivePath", archive_path,
                 f"DEVELOPMENT_TEAM={args.team}", "CODE_SIGN_STYLE=Automatic", f"CODE_SIGN_IDENTITY={identity}",
                 "archive"], output / "archive.log")
            inspect_artifact(archive_path, require_signature=True, flavor=args.flavor)


if __name__ == "__main__":
    try:
        main()
    except (ReleaseError, OSError, ValueError, zipfile.BadZipFile, subprocess.CalledProcessError) as error:
        print(f"Release preparation failed: {error}", file=sys.stderr)
        sys.exit(1)
