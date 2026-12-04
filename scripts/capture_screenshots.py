#!/usr/bin/env python3
"""Capture native Troupe screens using fictional fixtures and owned simulators."""
import argparse
from contextlib import contextmanager
import html
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import struct
import subprocess
import sys
import time
import uuid
import zipfile
import zlib

from release import ROOT, RUBY_SPEC, ReleaseError, run

PROFILES = {
    "iphone": ("iPhone 16 Pro", "com.apple.CoreSimulator.SimDeviceType.iPhone-16-Pro", (1206, 2622)),
    "iphone-large": ("iPhone 16 Pro Max", "com.apple.CoreSimulator.SimDeviceType.iPhone-16-Pro-Max", (1320, 2868)),
    "ipad": ("iPad Pro 13-inch (M4)", "com.apple.CoreSimulator.SimDeviceType.iPad-Pro-13-inch-M4-8GB", (2064, 2752)),
}
SCREENS = {
    "roster": "Your bots", "search": "Find a bot", "search-empty": "Search with no matches",
    "fleet-empty": "Empty bot list", "fleet-hidden": "Hidden bots", "offline": "Offline chats",
    "conversation": "An ongoing conversation", "markdown": "Formatted replies", "conversation-empty": "Start a conversation",
    "working": "Bot activity", "approval": "Review a bot action", "clarification": "Answer a bot question",
    "attachment-menu": "Choose an attachment", "attachments": "Selected attachment", "details": "Bot details and routines",
    "bot-list": "Your local bot list", "connection": "Bring your own Hermes", "connection-signed-in": "Connection settings",
    "routine-history": "Routine run history",
}
STORE_SCREENS = ["roster", "conversation", "approval", "working", "details", "connection"]


@contextmanager
def simulator(profile, runtime, logs):
    name, device_type, _ = PROFILES[profile]
    device = str(uuid.UUID(run(["xcrun", "simctl", "create", f"Troupe Capture {name}", device_type, runtime],
                               logs / f"{profile}-create.log", json_output=True).decode().strip()))
    try:
        run(["xcrun", "simctl", "boot", device], logs / f"{profile}-boot.log")
        run(["xcrun", "simctl", "bootstatus", device, "-b"], logs / f"{profile}-bootstatus.log")
        yield device
    finally:
        # IDs belong to this invocation; existing user devices are untouched.
        subprocess.run(["xcrun", "simctl", "shutdown", device], capture_output=True)
        run(["xcrun", "simctl", "delete", device], logs / f"{profile}-delete.log")


def png_size(data):
    if len(data) < 33 or data[:8] != b"\x89PNG\r\n\x1a\n" or data[8:16] != b"\0\0\0\rIHDR":
        raise ReleaseError("capture is not a PNG")
    if data[25] != 2:
        raise ReleaseError("PNG has an alpha channel or unexpected color mode; capture again with --format jpeg")
    size = struct.unpack(">II", data[16:24])
    offset, image_data = 8, False
    while offset + 12 <= len(data):
        length = struct.unpack(">I", data[offset:offset + 4])[0]
        end = offset + 12 + length
        if end > len(data):
            raise ReleaseError("truncated PNG chunk")
        kind = data[offset + 4:offset + 8]
        payload = data[offset + 8:end - 4]
        checksum = struct.unpack(">I", data[end - 4:end])[0]
        if zlib.crc32(kind + payload) != checksum:
            raise ReleaseError("corrupt PNG chunk")
        # RGB can still be transparent via a color key, without an alpha channel.
        if kind == b"tRNS":
            raise ReleaseError("PNG has transparency; capture again without transparency")
        if kind == b"IDAT" and payload:
            image_data = True
        if kind == b"IEND":
            if length or end != len(data) or not image_data or not all(size):
                raise ReleaseError("incomplete PNG image")
            return size
        offset = end
    raise ReleaseError("PNG is missing its end chunk")


def image_size(path):
    if path.suffix == ".png":
        return png_size(path.read_bytes())
    output = run(["sips", "-g", "pixelWidth", "-g", "pixelHeight", path]).decode()
    values = [re.search(rf"{key}: (\d+)", output) for key in ("pixelWidth", "pixelHeight")]
    if not all(values):
        raise ReleaseError("could not inspect JPEG dimensions")
    return tuple(int(value[1]) for value in values)


def build_app(output, logs):
    build = output / ".capture-build"
    app = build / "Troupe.app"
    modules = build / "modules"
    app.mkdir(parents=True)
    modules.mkdir()
    sdk = run(["xcrun", "--sdk", "iphonesimulator", "--show-sdk-path"]).decode().strip()
    architecture = run(["uname", "-m"]).decode().strip()
    target = f"{architecture}-apple-ios17.0-simulator"
    run(["xcrun", "swiftc", "-parse-as-library", "-emit-library", "-static", "-emit-module", "-module-name", "BotsCore",
         "-sdk", sdk, "-target", target, "-module-cache-path", modules, "-emit-module-path", build / "BotsCore.swiftmodule",
         *sorted((ROOT / "Sources/BotsCore").glob("*.swift")), "-o", build / "libBotsCore.a"], logs / "core-build.log")
    run(["xcrun", "swiftc", "-parse-as-library", "-DDEBUG", "-module-name", "PersonalBots", "-sdk", sdk, "-target", target,
         "-module-cache-path", modules, "-strict-concurrency=complete", "-I", build, "-L", build, "-lBotsCore",
         *sorted((ROOT / "Sources/PersonalBots").glob("*.swift")), "-o", app / "Troupe"], logs / "app-build.log")
    info = plistlib.loads((ROOT / "Config/iOS-Release-Info.plist").read_bytes())
    spec = json.loads(run(["ruby", "-ryaml", "-rjson", "-e", RUBY_SPEC, ROOT / "project.yml"]))
    base = spec["settings"]["base"]
    info.update(CFBundleIdentifier="com.personalbots.screenshots", CFBundleExecutable="Troupe", CFBundleName="Troupe",
                CFBundleDisplayName="Troupe", CFBundleDevelopmentRegion="en", CFBundleVersion=str(base["CURRENT_PROJECT_VERSION"]),
                CFBundleShortVersionString=str(base["MARKETING_VERSION"]), CFBundleSupportedPlatforms=["iPhoneSimulator"],
                MinimumOSVersion="17.0", LSRequiresIPhoneOS=True, UIDeviceFamily=[1, 2], UIUserInterfaceStyle="Dark", UILaunchScreen={})
    (app / "Info.plist").write_bytes(plistlib.dumps(info))
    for name in ("ThirdPartyNotices.txt", "PrivacyInfo.xcprivacy", "PrivacyPolicy.txt"):
        shutil.copyfile(ROOT / "Sources/PersonalBots/Resources" / name, app / name)
    run(["codesign", "--force", "--sign", "-", app], logs / "codesign.log")
    run(["xcrun", "swiftc", "-module-name", "ScreenshotExport", ROOT / "scripts/export-screenshot.swift",
         "-o", build / "export-screenshot"], logs / "export-build.log")
    return app


def gallery(output, manifest):
    cards = []
    for row in manifest["screenshots"]:
        file = html.escape(row["file"], quote=True)
        label = html.escape(f"{row['device']} · {row['title']}")
        cards.append(f'<article><h2>{label}</h2><a href="{file}"><img src="{file}" alt="{label}" loading="lazy"></a><a href="{file}" download>Download original</a></article>')
    document = '<!doctype html><html lang="en"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>Troupe screenshots</title><style>body{margin:32px;background:#111;color:#eee;font:16px system-ui}a{color:#a9d8ff}main{display:grid;grid-template-columns:repeat(auto-fit,minmax(280px,1fr));gap:32px}h2{font-size:16px}img{width:100%;height:auto;border-radius:16px}p{max-width:800px;line-height:1.5}</style><h1>Troupe · Your bots. Your server.</h1><p>Native simulator captures with fictional data. No Hermes account or server actions. Raw screenshots use the current branding; final listing and branding approval remain separate.</p><a href="troupe-screenshots.zip">Download screenshots and manifest</a><main>' + ''.join(cards) + '</main></html>\n'
    (output / "index.html").write_text(document)
    (output / "manifest.json").write_text(json.dumps(manifest, indent=2) + "\n")
    with zipfile.ZipFile(output / "troupe-screenshots.zip", "w", compression=zipfile.ZIP_DEFLATED) as archive:
        for name in [row["file"] for row in manifest["screenshots"]] + ["index.html", "manifest.json"]:
            archive.write(output / name, arcname=name)


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", nargs="?", type=Path, default=Path("/tmp/personal-bots-screenshots"))
    parser.add_argument("--app-store", action="store_true", help="six listing candidates on iPhone, large iPhone, and iPad")
    parser.add_argument("--device", choices=["all", *PROFILES], help="override default device selection")
    parser.add_argument("--runtime", help="installed simulator runtime identifier")
    parser.add_argument("--format", choices=["png", "jpeg"], default="png")
    args = parser.parse_args(argv)
    output = args.output.resolve()
    if output.exists() and any(output.iterdir()):
        raise ReleaseError("choose an empty capture directory; existing screenshots are never overwritten")
    output.mkdir(parents=True, exist_ok=True)
    logs = output / ".capture-logs"
    logs.mkdir()
    app = build_app(output, logs)
    selection = args.device or ("all" if args.app_store else "iphone")
    profiles = list(PROFILES) if selection == "all" else [selection]
    runtime = args.runtime or os.environ.get("BOTS_SIM_RUNTIME") or ("com.apple.CoreSimulator.SimRuntime.iOS-26-5" if args.app_store else "com.apple.CoreSimulator.SimRuntime.iOS-18-3")
    screens = STORE_SCREENS if args.app_store else list(SCREENS)
    manifest = {"product": "Troupe", "runtime": runtime, "fictional_data": True, "screenshots": []}
    for profile in profiles:
        directory = output / profile
        directory.mkdir()
        with simulator(profile, runtime, logs) as device:
            run(["xcrun", "simctl", "ui", device, "appearance", "dark"], logs / f"{profile}-appearance.log")
            run(["xcrun", "simctl", "status_bar", device, "override", "--time", "9:41", "--dataNetwork", "wifi", "--wifiMode", "active", "--wifiBars", "3", "--batteryState", "charged", "--batteryLevel", "100"], logs / f"{profile}-status.log")
            run(["xcrun", "simctl", "install", device, app], logs / f"{profile}-install.log")
            # Fresh runtimes can display a first-launch system notification.
            # Let it dismiss before capturing the first listing image.
            run(["xcrun", "simctl", "launch", device, "com.personalbots.screenshots", "--screenshot-screen", "roster"], logs / f"{profile}-warmup.log")
            time.sleep(15)
            for index, screen in enumerate(screens, 1):
                run(["xcrun", "simctl", "launch", "--terminate-running-process", device, "com.personalbots.screenshots", "--screenshot-screen", screen], logs / f"{profile}-{screen}-launch.log")
                time.sleep(2)
                image = directory / f"{index:02d}-{screen}.{'png' if args.format == 'png' else 'jpg'}"
                native = logs / f"{profile}-{screen}-native{image.suffix}"
                run(["xcrun", "simctl", "io", device, "screenshot", f"--type={args.format}", "--mask=ignored", native], logs / f"{profile}-{screen}-capture.log")
                if args.format == "png":
                    run([output / ".capture-build/export-screenshot", native, image], logs / f"{profile}-{screen}-export.log")
                else:
                    shutil.copyfile(native, image)
                size = image_size(image)
                if size != PROFILES[profile][2]:
                    raise ReleaseError(f"unexpected {profile} screenshot dimensions: {size}")
                manifest["screenshots"].append({"device": PROFILES[profile][0], "profile": profile, "screen": screen,
                    "title": SCREENS[screen], "file": str(image.relative_to(output)), "width": size[0], "height": size[1]})
    gallery(output, manifest)
    print(f"Captured {len(manifest['screenshots'])} screens. Gallery: {output / 'index.html'}")


if __name__ == "__main__":
    try:
        main()
    except (ReleaseError, OSError, ValueError) as error:
        print(f"Screenshot capture failed: {error}", file=sys.stderr)
        sys.exit(1)
