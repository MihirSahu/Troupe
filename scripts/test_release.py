import argparse
from contextlib import redirect_stdout
from datetime import datetime, timedelta, timezone
import io
import json
from pathlib import Path
import plistlib
import stat
import shutil
import subprocess
import sys
import tempfile
import time
import unittest
from unittest.mock import patch
import zipfile
from types import SimpleNamespace

import release


class ReleaseTests(unittest.TestCase):
    def setUp(self):
        silence = redirect_stdout(io.StringIO())
        silence.__enter__()
        self.addCleanup(silence.__exit__, None, None, None)

    def test_custom_project_generation_needs_no_preexisting_release_directory(self):
        with tempfile.TemporaryDirectory() as temporary:
            directory = Path(temporary).resolve()
            spec = {"settings": {"base": {"MARKETING_VERSION": "0.1.0", "CURRENT_PROJECT_VERSION": "1"}},
                    "packages": {"PersonalBotsCore": {"path": "."}}, "targets": {}}

            def command(arguments, log=None):
                if log:
                    log.write_bytes(b"fixture generation")
                return json.dumps(spec).encode()

            args = argparse.Namespace(version=None, build_number=None, output=directory / "isolated/project")
            with patch.object(release, "ROOT", directory), patch.object(release, "run", side_effect=command):
                _, project = release.prepare(args)
            self.assertTrue((project.parent / "xcodegen.log").is_file())
            self.assertFalse((directory / ".build/releases").exists())
            args.output = directory
            with patch.object(release, "ROOT", directory), patch.object(release, "run", side_effect=command):
                with self.assertRaisesRegex(release.ReleaseError, "root Xcode project"):
                    release.prepare(args)

    def candidate(self, directory, unsigned=False):
        directory.mkdir()
        app, _, _ = self.fixture_app(directory / "staging", mac=True)
        archive = directory / ("UNSIGNED-PREVIEW.zip" if unsigned else "submission.zip")
        archive.write_bytes(b"immutable fixture archive")
        state = {"format": 1, "unsigned": unsigned, "status": "Prepared", "version": "0.1.0-1",
                 "archive": archive.name, "archive_sha256": release.file_digest(archive), "app_sha256": release.bundle_digest(app)}
        release.write_json(directory / "state.json", state)
        return directory, state, app, archive

    def test_developer_identity_rejects_development_certificates_and_wrong_teams(self):
        fingerprint = "A" * 40
        name = "Developer ID Application: Fixture (FIXTURE123)"
        with patch.object(release, "run", return_value=f'1) {fingerprint} "{name}"\n'.encode()):
            self.assertEqual(release.developer_identity(fingerprint, "FIXTURE123"), fingerprint)
            with self.assertRaises(release.ReleaseError):
                release.developer_identity(fingerprint, "OTHERTEAM1")
        with patch.object(release, "run", return_value=f'1) {fingerprint} "Apple Development: Fixture (FIXTURE123)"\n'.encode()):
            with self.assertRaises(release.ReleaseError):
                release.developer_identity(fingerprint, "FIXTURE123")

    def test_unsigned_or_changed_candidates_never_reach_notarytool(self):
        with tempfile.TemporaryDirectory() as temporary:
            directory, _, _, _ = self.candidate(Path(temporary) / "unsigned", unsigned=True)
            with patch.object(release, "run") as command:
                with self.assertRaisesRegex(release.ReleaseError, "unsigned preview"):
                    release.main(["mac-notarize", str(directory), "--keychain-profile", "Fixture"])
                command.assert_not_called()
            directory, _, app, _ = self.candidate(Path(temporary) / "changed")
            (app / "Contents/MacOS/Troupe").write_bytes(b"changed")
            with patch.object(release, "run") as command:
                with self.assertRaisesRegex(release.ReleaseError, "changed"):
                    release.main(["mac-notarize", str(directory), "--keychain-profile", "Fixture"])
                command.assert_not_called()

    def test_mac_package_destination_cannot_be_inside_the_source_app(self):
        with tempfile.TemporaryDirectory() as temporary:
            app, _, _ = self.fixture_app(Path(temporary), mac=True)
            with patch.object(release, "run") as command:
                with self.assertRaisesRegex(release.ReleaseError, "outside the source"):
                    release.main(["mac-package", str(app), "--unsigned", "--output", str(app / "nested")])
                command.assert_not_called()
            self.assertFalse((app / "nested").exists())

    def test_submissions_are_recorded_once_and_only_matching_accepted_jobs_can_finalize(self):
        with tempfile.TemporaryDirectory() as temporary:
            directory, state, _, _ = self.candidate(Path(temporary) / "candidate")
            job = "11111111-1111-4111-8111-111111111111"
            with patch.object(release, "verify_mac"), patch.object(release, "run", return_value=json.dumps({"id": job}).encode()):
                release.main(["mac-notarize", str(directory), "--keychain-profile", "Fixture"])
            self.assertEqual(json.loads((directory / "state.json").read_text())["submission_id"], job)
            with patch.object(release, "run") as command:
                with self.assertRaisesRegex(release.ReleaseError, "already has"):
                    release.main(["mac-notarize", str(directory), "--keychain-profile", "Fixture"])
                with self.assertRaisesRegex(release.ReleaseError, "Accepted"):
                    release.main(["mac-finalize", str(directory)])
                command.assert_not_called()
            with patch.object(release, "run", return_value=json.dumps({"id": "22222222-2222-4222-8222-222222222222", "status": "Accepted"}).encode()):
                with self.assertRaisesRegex(release.ReleaseError, "does not match"):
                    release.main(["mac-notary-status", str(directory), "--keychain-profile", "Fixture"])
            with patch.object(release, "run", return_value=json.dumps({"id": job, "status": "Accepted"}).encode()):
                release.main(["mac-notary-status", str(directory), "--keychain-profile", "Fixture"])
            self.assertEqual(json.loads((directory / "state.json").read_text())["status"], "Accepted")

    def test_interrupted_notary_upload_requires_recovery_before_retry(self):
        with tempfile.TemporaryDirectory() as temporary:
            directory, _, _, _ = self.candidate(Path(temporary) / "candidate")
            with patch.object(release, "verify_mac"), patch.object(release, "run", side_effect=release.ReleaseError("fixture timeout")):
                with self.assertRaisesRegex(release.ReleaseError, "timeout"):
                    release.main(["mac-notarize", str(directory), "--keychain-profile", "Fixture"])
            self.assertEqual(json.loads((directory / "state.json").read_text())["status"], "Submitting")
            with patch.object(release, "run") as command:
                with self.assertRaisesRegex(release.ReleaseError, "interrupted upload"):
                    release.main(["mac-notarize", str(directory), "--keychain-profile", "Fixture"])
                command.assert_not_called()

    def test_overlapping_processes_cannot_submit_the_same_candidate_twice(self):
        with tempfile.TemporaryDirectory() as temporary:
            directory, _, _, _ = self.candidate(Path(temporary) / "candidate")
            started, resume, calls = [Path(temporary) / name for name in ("started", "resume", "submissions")]
            worker_code = '''
import json, sys, time
from pathlib import Path
sys.path.insert(0, sys.argv[1])
import release
directory, started, resume, calls = map(Path, sys.argv[2:])
def verify(app):
    started.touch()
    deadline = time.monotonic() + 10
    while not resume.exists():
        if time.monotonic() > deadline: raise RuntimeError("fixture gate timed out")
        time.sleep(0.01)
def command(*args, **kwargs):
    with calls.open("a") as file: file.write("first\\n")
    return json.dumps({"id": "11111111-1111-4111-8111-111111111111"}).encode()
release.verify_mac = verify
release.run = command
release.main(["mac-notarize", str(directory), "--keychain-profile", "Fixture"])
'''
            worker = subprocess.Popen([sys.executable, "-c", worker_code, str(Path(release.__file__).parent),
                str(directory), str(started), str(resume), str(calls)], stdout=subprocess.PIPE, stderr=subprocess.PIPE)
            rejected = False
            try:
                deadline = time.monotonic() + 5
                while not started.exists() and worker.poll() is None and time.monotonic() < deadline:
                    time.sleep(0.01)
                self.assertTrue(started.exists(), "first process did not reach verification")

                def command(*args, **kwargs):
                    with calls.open("a") as file:
                        file.write("second\n")
                    return json.dumps({"id": "22222222-2222-4222-8222-222222222222"}).encode()

                with patch.object(release, "verify_mac"), patch.object(release, "run", side_effect=command):
                    try:
                        release.main(["mac-notarize", str(directory), "--keychain-profile", "Fixture"])
                    except release.ReleaseError:
                        rejected = True
            finally:
                resume.touch()
                try:
                    _, errors = worker.communicate(timeout=10)
                except subprocess.TimeoutExpired:
                    worker.kill(); worker.communicate()
                    raise
            self.assertEqual(worker.returncode, 0, errors.decode())
            self.assertEqual((rejected, len(calls.read_text().splitlines())), (True, 1))

    def test_finalization_resumes_after_download_publication_without_repeating_apple_steps(self):
        with tempfile.TemporaryDirectory() as temporary:
            directory, state, _, _ = self.candidate(Path(temporary) / "candidate")
            state.update(status="Accepted", submission_id="11111111-1111-4111-8111-111111111111")
            release.write_json(directory / "state.json", state)
            original_write = release.write_json

            def fail_ready(path, value):
                if value.get("status") == "Ready":
                    raise OSError("fixture failure after publication")
                original_write(path, value)

            def command(arguments, *args, **kwargs):
                if arguments[0] == "ditto" and arguments[1] != "-c":
                    shutil.copytree(arguments[1], arguments[2])
                elif arguments[:3] == ["ditto", "-c", "-k"]:
                    arguments[-1].write_bytes(b"approved fixture ZIP")
                return b""

            with patch.object(release, "verify_mac"), patch.object(release, "run", side_effect=command), patch.object(release, "write_json", side_effect=fail_ready):
                with self.assertRaisesRegex(OSError, "after publication"):
                    release.main(["mac-finalize", str(directory)])
            download = directory / "Troupe-0.1.0-1-mac.zip"
            before = download.stat().st_ino
            with patch.object(release, "run", return_value=json.dumps({"id": state["submission_id"], "status": "Accepted"}).encode()):
                release.main(["mac-notary-status", str(directory), "--keychain-profile", "Fixture"])
            with patch.object(release, "verify_mac", side_effect=AssertionError("must not repeat Apple verification")), patch.object(release, "run", side_effect=AssertionError("must only repair metadata")):
                release.main(["mac-finalize", str(directory)])
                release.main(["mac-finalize", str(directory)])
            self.assertEqual(download.stat().st_ino, before)
            self.assertEqual(download.read_bytes(), b"approved fixture ZIP")
            self.assertEqual(json.loads((directory / "state.json").read_text())["status"], "Ready")

    def test_finalization_never_overwrites_a_download_created_during_packaging(self):
        with tempfile.TemporaryDirectory() as temporary:
            directory, state, _, _ = self.candidate(Path(temporary) / "candidate")
            state["status"] = "Accepted"
            release.write_json(directory / "state.json", state)
            download = directory / "Troupe-0.1.0-1-mac.zip"

            def command(arguments, *args, **kwargs):
                if arguments[0] == "ditto" and arguments[1] != "-c":
                    shutil.copytree(arguments[1], arguments[2])
                elif arguments[:3] == ["ditto", "-c", "-k"]:
                    arguments[-1].write_bytes(b"approved fixture ZIP")
                    download.write_bytes(b"existing unrelated download")
                return b""

            with patch.object(release, "verify_mac"), patch.object(release, "run", side_effect=command):
                with self.assertRaisesRegex(release.ReleaseError, "not be overwritten"):
                    release.main(["mac-finalize", str(directory)])
            self.assertEqual(download.read_bytes(), b"existing unrelated download")
            with patch.object(release, "run") as command:
                with self.assertRaisesRegex(release.ReleaseError, "does not match"):
                    release.main(["mac-finalize", str(directory)])
                command.assert_not_called()

    def test_state_write_does_not_follow_a_preexisting_temporary_symlink(self):
        with tempfile.TemporaryDirectory() as temporary:
            directory = Path(temporary)
            outside = directory / "unrelated-notes.txt"
            outside.write_text("keep these notes")
            state = directory / "candidate/state.json"
            state.parent.mkdir()
            state.with_suffix(".tmp").symlink_to(outside)
            release.write_json(state, {"status": "Prepared"})
            self.assertEqual(outside.read_text(), "keep these notes")
            self.assertEqual(json.loads(state.read_text()), {"status": "Prepared"})

    def test_stapling_failure_leaves_candidate_unchanged_and_success_zips_the_stapled_copy(self):
        with tempfile.TemporaryDirectory() as temporary:
            directory, state, app, archive = self.candidate(Path(temporary) / "candidate")
            state["status"] = "Accepted"
            release.write_json(directory / "state.json", state)
            fail_stapling = True

            def command(arguments, *args, **kwargs):
                if arguments[0] == "ditto" and arguments[1] != "-c":
                    shutil.copytree(arguments[1], arguments[2])
                elif arguments[:3] == ["xcrun", "stapler", "staple"]:
                    (arguments[3] / "ticket").write_bytes(b"stapled fixture")
                    if fail_stapling:
                        raise release.ReleaseError("fixture stapling failure")
                elif arguments[:3] == ["ditto", "-c", "-k"]:
                    arguments[-1].write_bytes((arguments[-2] / "ticket").read_bytes())
                return b""

            with patch.object(release, "verify_mac"), patch.object(release, "run", side_effect=command):
                with self.assertRaisesRegex(release.ReleaseError, "stapling failure"):
                    release.main(["mac-finalize", str(directory)])
                self.assertEqual(release.bundle_digest(app), state["app_sha256"])
                self.assertEqual(release.file_digest(archive), state["archive_sha256"])
                self.assertFalse(list(directory.glob("Troupe-*-mac.zip")))
                fail_stapling = False
                release.main(["mac-finalize", str(directory)])
            ready = json.loads((directory / "state.json").read_text())
            self.assertEqual(ready["status"], "Ready")
            self.assertEqual((directory / ready["download"]).read_bytes(), b"stapled fixture")
            self.assertEqual(ready["download_sha256"], release.file_digest(directory / ready["download"]))
            self.assertIn(ready["download_sha256"], (directory / "SHA256SUMS").read_text())
            self.assertEqual(release.bundle_digest(app), state["app_sha256"])

    def test_mac_verifier_requires_runtime_timestamp_sandbox_and_both_architectures(self):
        with tempfile.TemporaryDirectory() as temporary:
            app, _, _ = self.fixture_app(Path(temporary), mac=True)
            valid = b"Authority=Developer ID Application: Fixture\nCodeDirectory v=20500 flags=0x10000(runtime)\nTimestamp=fixture\n"
            permissions = {key: True for key in ("com.apple.security.app-sandbox", "com.apple.security.network.client", "com.apple.security.files.user-selected.read-write")}
            for details, archs, extras in ((valid, b"arm64 x86_64", {}), (valid.replace(b"runtime", b"none"), b"arm64 x86_64", {}),
                                         (valid.replace(b"Timestamp=", b"Signed Time="), b"arm64 x86_64", {}), (valid, b"arm64", {}),
                                         (valid, b"arm64 x86_64", {"com.apple.security.get-task-allow": True})):
                def command(arguments, *args, **kwargs):
                    return archs if arguments[0] == "lipo" else details
                response = SimpleNamespace(returncode=0, stdout=plistlib.dumps(dict(permissions, **extras)))
                with patch.object(release, "inspect_app"), patch.object(release, "run", side_effect=command), patch.object(release.subprocess, "run", return_value=response):
                    if details == valid and archs == b"arm64 x86_64" and not extras:
                        release.verify_mac(app)
                    else:
                        with self.assertRaises(release.ReleaseError):
                            release.verify_mac(app)

    def test_version_overrides_and_generated_plists_stay_in_isolated_project(self):
        with tempfile.TemporaryDirectory() as temporary:
            directory = Path(temporary).resolve()
            source = directory / "project.yml"
            source.write_text("tracked project must stay unchanged\n")
            spec = {"settings": {"base": {"MARKETING_VERSION": "0.1.0", "CURRENT_PROJECT_VERSION": "1"}},
                    "packages": {"PersonalBotsCore": {"path": "."}},
                    "targets": {"PersonalBots-iOS": {"settings": {"configs": {"Release": {"INFOPLIST_FILE": "Config/iOS-Info.plist"}}}}}}
            args = argparse.Namespace(version="0.2.0", build_number="9")
            with patch.object(release, "ROOT", directory), patch.object(release, "run", return_value=json.dumps(spec).encode()):
                output, project = release.prepare(args)
            generated = json.loads((project.parent / "project.json").read_text())
            self.assertEqual(output, directory / ".build/releases/0.2.0-9")
            self.assertEqual(generated["settings"]["base"]["CURRENT_PROJECT_VERSION"], "9")
            self.assertEqual(generated["targets"]["PersonalBots-iOS"]["settings"]["configs"]["Release"]["INFOPLIST_FILE"], str(directory / "Config/iOS-Info.plist"))
            self.assertEqual(source.read_text(), "tracked project must stay unchanged\n")
            self.assertFalse((directory / "Config").exists())

    def test_local_http_hosts_reach_private_builds_but_never_release(self):
        with tempfile.TemporaryDirectory() as temporary:
            directory = Path(temporary).resolve()
            config = directory / "Config"
            config.mkdir()
            source = plistlib.dumps({"TroupeDevelopmentHTTPHosts": ["localhost"]})
            (config / "iOS-Info.plist").write_bytes(source)
            local = config / "development.local.json"
            local.write_text('{"httpHosts": ["hermes.example.test"]}')
            configs = {"Debug": {"INFOPLIST_FILE": "Config/iOS-Info.plist"}, "Private": {"INFOPLIST_FILE": "Config/iOS-Info.plist"},
                       "Release": {"INFOPLIST_FILE": "Config/iOS-Release-Info.plist"}}
            spec = {"settings": {"base": {"MARKETING_VERSION": "0.1.0", "CURRENT_PROJECT_VERSION": "1"}},
                    "packages": {"PersonalBotsCore": {"path": "."}}, "targets": {"PersonalBots-iOS": {"settings": {"configs": configs}}}}
            args = argparse.Namespace(version=None, build_number=None)
            with patch.object(release, "ROOT", directory), patch.object(release, "run", return_value=json.dumps(spec).encode()):
                _, project = release.prepare(args)
                generated = json.loads((project.parent / "project.json").read_text())["targets"]["PersonalBots-iOS"]["settings"]["configs"]
                for name in ("Debug", "Private"):
                    info = plistlib.loads(Path(generated[name]["INFOPLIST_FILE"]).read_bytes())
                    self.assertEqual(info["TroupeDevelopmentHTTPHosts"], ["hermes.example.test", "localhost"])
                    self.assertEqual(list(info["NSAppTransportSecurity"]["NSExceptionDomains"]), ["hermes.example.test"])
                self.assertEqual(generated["Release"]["INFOPLIST_FILE"], str(config / "iOS-Release-Info.plist"))
                self.assertEqual((config / "iOS-Info.plist").read_bytes(), source)
                local.write_text('{"httpHosts": ["macmini"]}')
                self.assertEqual(release.development_http_hosts(), ["macmini"])
                local.write_text('{"httpHosts": ["localhost", "127.0.0.1", "macmini"]}')
                self.assertEqual(release.development_http_hosts(), ["macmini"])
                for invalid in ('{"httpHosts": ["http://hermes.example.test:9119"]}', '["hermes.example.test"]'):
                    local.write_text(invalid)
                    with self.subTest(invalid=invalid), self.assertRaisesRegex(release.ReleaseError, "httpHosts"):
                        release.prepare(args)

    def test_version_arguments_reject_paths_and_invalid_numbers(self):
        for value in (None, 1, "../1", "1.2", "1.2.3-beta", "01.2.3", "1.2.3\n"):
            with self.subTest(value=value), self.assertRaises(argparse.ArgumentTypeError):
                release.version(value)
        for value in (None, 1, "0", "-1", "1.2", "01", "../1"):
            with self.subTest(value=value), self.assertRaises(argparse.ArgumentTypeError):
                release.build_number(value)

    def test_profile_expiry_is_enforced_and_near_expiry_warns_without_device_ids(self):
        now = datetime(2026, 11, 4, tzinfo=timezone.utc)
        profile = {"ExpirationDate": (now + timedelta(hours=1)).replace(tzinfo=None),
                   "ProvisionedDevices": ["private-device-id"], "Entitlements": {"get-task-allow": True}}
        output = io.StringIO()
        with redirect_stdout(output):
            self.assertEqual(release.profile_summary(profile, now), "development")
        self.assertIn("WARNING", output.getvalue())
        self.assertNotIn("private-device-id", output.getvalue())
        with self.assertRaises(release.ReleaseError):
            release.profile_summary(profile, now + timedelta(hours=2))
        with self.assertRaises(release.ReleaseError):
            release.profile_summary({}, now)

    def test_distribution_profile_classification(self):
        profile = {"ExpirationDate": datetime.now(timezone.utc) + timedelta(days=90)}
        with redirect_stdout(io.StringIO()):
            self.assertEqual(release.profile_summary(profile), "App Store")
            self.assertEqual(release.profile_summary(dict(profile, ProvisionedDevices=["private"])), "ad hoc")
            self.assertEqual(release.profile_summary(dict(profile, ProvisionsAllDevices=True)), "enterprise")

    def fixture_app(self, directory, mac=False):
        app = directory / "Troupe.app"
        info_dir = app / "Contents" if mac else app
        resources = info_dir / "Resources" if mac else app
        resources.mkdir(parents=True)
        info = {"CFBundleIdentifier": release.IDENTIFIERS["mac" if mac else "ios"],
                "CFBundleDisplayName": "Troupe", "CFBundleExecutable": "Troupe",
                "CFBundleShortVersionString": "0.1.0", "CFBundleVersion": "1", "TroupeBuildFlavor": "public"}
        (info_dir / "Info.plist").write_bytes(plistlib.dumps(info))
        binary_dir = info_dir / "MacOS" if mac else app
        binary_dir.mkdir(exist_ok=True)
        (binary_dir / "Troupe").write_bytes(b"release fixture executable")
        for name in ("PrivacyInfo.xcprivacy", "ThirdPartyNotices.txt", "PrivacyPolicy.txt"):
            (resources / name).write_bytes((release.RESOURCES / name).read_bytes())
        return app, resources, binary_dir / "Troupe"

    def test_both_bundle_layouts_and_private_resource_rejection(self):
        for mac in (False, True):
            with self.subTest(mac=mac), tempfile.TemporaryDirectory() as temporary:
                app, resources, _ = self.fixture_app(Path(temporary), mac)
                with redirect_stdout(io.StringIO()):
                    self.assertIsNone(release.inspect_app(app))
                (resources / "oauth-client.json").write_text("private fixture")
                with self.assertRaisesRegex(release.ReleaseError, "unexpected development"):
                    release.inspect_app(app)

    def test_missing_or_stale_privacy_policy_is_rejected(self):
        for mac in (False, True):
            with self.subTest(mac=mac), tempfile.TemporaryDirectory() as temporary:
                app, resources, _ = self.fixture_app(Path(temporary), mac)
                policy = resources / "PrivacyPolicy.txt"
                policy.unlink()
                with self.assertRaisesRegex(release.ReleaseError, "PrivacyPolicy.txt"):
                    release.inspect_app(app)
                policy.write_text("Outdated privacy text\n")
                with self.assertRaisesRegex(release.ReleaseError, "PrivacyPolicy.txt"):
                    release.inspect_app(app)

    def test_missing_legal_resources_and_debug_routes_fail_verification(self):
        with tempfile.TemporaryDirectory() as temporary:
            app, resources, binary = self.fixture_app(Path(temporary))
            binary.write_bytes(b"fixture --screenshot-screen")
            with self.assertRaisesRegex(release.ReleaseError, "Debug launch route"):
                release.inspect_app(app)
            binary.write_bytes(b"release")
            (resources / "ThirdPartyNotices.txt").write_text("truncated license")
            with self.assertRaisesRegex(release.ReleaseError, "ThirdPartyNotices"):
                release.inspect_app(app)

    def test_xcode_debug_libraries_cannot_hide_fixture_routes_behind_a_launcher(self):
        for mac in (False, True):
            for flavor in ("public", "private"):
                with self.subTest(mac=mac, flavor=flavor), tempfile.TemporaryDirectory() as temporary:
                    app, _, binary = self.fixture_app(Path(temporary), mac)
                    info_path = app / ("Contents/Info.plist" if mac else "Info.plist")
                    info = plistlib.loads(info_path.read_bytes())
                    info["TroupeBuildFlavor"] = flavor
                    info_path.write_bytes(plistlib.dumps(info))
                    binary.write_bytes(b"Xcode debug launcher without fixture strings")
                    binary.with_name("Troupe.debug.dylib").write_bytes(b"app code --interaction-test --screenshot-screen")
                    with self.assertRaisesRegex(release.ReleaseError, "Debug.*library"):
                        release.inspect_app(app, flavor=flavor)

    def test_public_verifier_rejects_private_metadata_http_exceptions_and_personal_hostname(self):
        with tempfile.TemporaryDirectory() as temporary:
            app, _, binary = self.fixture_app(Path(temporary))
            info_path = app / "Info.plist"
            info = plistlib.loads(info_path.read_bytes())
            for change in ({"TroupeBuildFlavor": "private"}, {"NSAppTransportSecurity": {"NSAllowsArbitraryLoads": True}}, {"TroupeDevelopmentHTTPHosts": ["localhost"]}):
                info_path.write_bytes(plistlib.dumps(dict(info, **change)))
                with self.subTest(change=change), self.assertRaises(release.ReleaseError):
                    release.inspect_app(app)
            info_path.write_bytes(plistlib.dumps(info))
            binary.write_bytes(b"fixture hermes.example.test")
            with patch.object(release, "development_http_hosts", return_value=["hermes.example.test"]), self.assertRaisesRegex(release.ReleaseError, "hostname"):
                release.inspect_app(app)
            binary.write_bytes(b"fixture my-server.example.ts.net")
            with patch.object(release, "development_http_hosts", return_value=[]), self.assertRaisesRegex(release.ReleaseError, "hostname"):
                release.inspect_app(app)

    def test_ipa_extraction_rejects_traversal_absolute_paths_and_symlinks(self):
        for name, symlink in (("../outside", False), ("/absolute", False), ("Payload/link", True), ("Payload\\outside", False)):
            with self.subTest(name=name), tempfile.TemporaryDirectory() as temporary:
                directory = Path(temporary)
                ipa = directory / "test.ipa"
                entry = zipfile.ZipInfo(name)
                if symlink:
                    entry.external_attr = (stat.S_IFLNK | 0o777) << 16
                with zipfile.ZipFile(ipa, "w") as zipped:
                    zipped.writestr(entry, "fixture")
                destination = directory / "unpacked"
                with self.assertRaises(release.ReleaseError):
                    release.extract_ipa(ipa, destination)
                self.assertFalse(destination.exists())
        with tempfile.TemporaryDirectory() as temporary:
            ipa = Path(temporary) / "corrupt.ipa"
            ipa.write_bytes(b"not a ZIP archive")
            result = subprocess.run([sys.executable, release.__file__, "verify", str(ipa)], capture_output=True, text=True)
            self.assertEqual(result.returncode, 1)
            self.assertIn("Release preparation failed:", result.stderr)
            self.assertNotIn("Traceback", result.stderr)

    def test_ipa_extraction_preserves_executable_mode(self):
        with tempfile.TemporaryDirectory() as temporary:
            directory = Path(temporary)
            ipa = directory / "test.ipa"
            entry = zipfile.ZipInfo("Payload/Troupe.app/Troupe")
            entry.external_attr = (stat.S_IFREG | 0o755) << 16
            with zipfile.ZipFile(ipa, "w") as zipped:
                zipped.writestr(entry, "fixture")
            release.extract_ipa(ipa, directory / "unpacked")
            self.assertTrue((directory / "unpacked" / entry.filename).stat().st_mode & stat.S_IXUSR)


if __name__ == "__main__":
    unittest.main()
