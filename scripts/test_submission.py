from copy import deepcopy
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import prepare_submission as submission
from release import ReleaseError
from test_screenshots import png_fixture


class SubmissionTests(unittest.TestCase):
    def setUp(self):
        self.metadata = json.loads(submission.EXAMPLE.read_text())

    def test_utf8_byte_limits_are_not_mistaken_for_character_limits(self):
        for field, limit in submission.BYTE_LIMITS.items():
            data = deepcopy(self.metadata)
            data[field] = "é" * (limit // 2 + 1)
            self.assertLess(len(data[field]), limit)
            with self.subTest(field=field), self.assertRaisesRegex(ReleaseError, "UTF-8 bytes"):
                submission.validate_metadata(data)
        data = deepcopy(self.metadata)
        data["name"] = "é" * 30
        self.assertEqual(submission.validate_metadata(data)["name"]["count"], 30)

    def test_private_or_query_bearing_urls_are_rejected(self):
        for value in ("http://example.com/support", "https://user:secret@example.com/support", "https://example.com/support?account=private"):
            data = deepcopy(self.metadata)
            data["supportURL"] = value
            with self.subTest(value=value), self.assertRaises(ReleaseError):
                submission.validate_metadata(data)

    def captures(self, directory):
        rows = []
        for profile, (_, _, size) in submission.PROFILES.items():
            for screen in submission.STORE_SCREENS:
                file = f"{profile}/{screen}.png"
                path = directory / file
                path.parent.mkdir(exist_ok=True)
                path.write_bytes(png_fixture(*size))
                rows.append({"profile": profile, "screen": screen, "file": file, "width": size[0], "height": size[1]})
        self.write_manifest(directory, rows)
        return rows

    def write_manifest(self, directory, rows):
        (directory / "manifest.json").write_text(json.dumps({"product": "Troupe", "fictional_data": True, "screenshots": rows}))

    def test_screenshot_manifest_cannot_export_files_outside_the_capture_directory(self):
        with tempfile.TemporaryDirectory() as temporary:
            directory = Path(temporary) / "captures"
            directory.mkdir()
            rows = self.captures(directory)
            original = directory / rows[0]["file"]
            outside = directory.parent / "private.png"
            outside.write_bytes(original.read_bytes())
            for relative in ("../private.png", str(outside)):
                rows[0]["file"] = relative
                self.write_manifest(directory, rows)
                with self.subTest(relative=relative), self.assertRaisesRegex(ReleaseError, "inside"):
                    submission.validate_screenshots(directory)
            original.unlink()
            original.symlink_to(outside)
            rows[0]["file"] = str(original.relative_to(directory))
            self.write_manifest(directory, rows)
            with self.assertRaisesRegex(ReleaseError, "inside"):
                submission.validate_screenshots(directory)

    def test_screenshots_reject_alpha_wrong_dimensions_duplicates_and_incomplete_sets(self):
        for problem in ("alpha", "dimensions", "duplicate", "missing"):
            with self.subTest(problem=problem), tempfile.TemporaryDirectory() as temporary:
                directory = Path(temporary)
                rows = self.captures(directory)
                file = directory / rows[0]["file"]
                if problem == "alpha":
                    image = bytearray(file.read_bytes()); image[25] = 6; file.write_bytes(image)
                elif problem == "dimensions":
                    rows[0]["width"] += 1
                elif problem == "duplicate":
                    rows.append(rows[0])
                else:
                    rows.pop()
                self.write_manifest(directory, rows)
                with self.assertRaises(ReleaseError):
                    submission.validate_screenshots(directory)

    def test_package_excludes_build_logs_and_refuses_to_overwrite_a_previous_package(self):
        import zipfile
        with tempfile.TemporaryDirectory() as temporary:
            directory = Path(temporary) / "captures"
            directory.mkdir()
            self.captures(directory)
            (directory / "private-build.log").write_text("private build data")
            rows = submission.validate_screenshots(directory)
            output = directory.parent / "package"
            original_copy = submission.shutil.copyfile

            def copy_with_unrelated_file(source, destination):
                result = original_copy(source, destination)
                (output / "private-build.log").write_text("private data arriving during packaging")
                return result

            with patch.object(submission.shutil, "copyfile", side_effect=copy_with_unrelated_file):
                submission.package(output, self.metadata, submission.validate_metadata(self.metadata), directory, rows)
            archive = output / "troupe-app-store-draft.zip"
            before = archive.read_bytes()
            with zipfile.ZipFile(archive) as bundle:
                self.assertEqual(len([name for name in bundle.namelist() if name.startswith("screenshots/")]), 18)
                self.assertFalse(any("log" in name for name in bundle.namelist()))
                self.assertIn("fields/reviewNotes.txt", bundle.namelist())
            with self.assertRaises(FileExistsError):
                submission.package(output, self.metadata, {}, directory, rows)
            self.assertEqual(archive.read_bytes(), before)

    def test_normalized_file_aliases_cannot_silently_collapse_screenshot_entries(self):
        with tempfile.TemporaryDirectory() as temporary:
            directory = Path(temporary)
            rows = self.captures(directory)
            for alias in ("iphone/./roster.png", "iphone//roster.png"):
                rows[1]["file"] = alias
                self.write_manifest(directory, rows)
                with self.subTest(alias=alias), self.assertRaisesRegex(ReleaseError, "duplicate"):
                    submission.validate_screenshots(directory)
            alias = directory / "iphone/another-name.png"
            alias.hardlink_to(directory / rows[0]["file"])
            rows[1]["file"] = "iphone/another-name.png"
            self.write_manifest(directory, rows)
            with self.assertRaisesRegex(ReleaseError, "duplicate"):
                submission.validate_screenshots(directory)

    def test_a_changed_staged_image_is_not_archived_under_its_previous_validation_hash(self):
        with tempfile.TemporaryDirectory() as temporary:
            directory = Path(temporary) / "captures"
            directory.mkdir()
            self.captures(directory)
            rows = submission.validate_screenshots(directory)
            output = directory.parent / "package"
            original_copy = submission.shutil.copyfile
            first = rows[0]["file"]

            def copy_then_change_an_earlier_image(source, destination):
                result = original_copy(source, destination)
                if str(source.relative_to(directory.resolve())) != first:
                    (output / "screenshots" / first).write_bytes(b"changed fixture data")
                return result

            with patch.object(submission.shutil, "copyfile", side_effect=copy_then_change_an_earlier_image):
                with self.assertRaisesRegex(ReleaseError, "member changed"):
                    submission.package(output, self.metadata, submission.validate_metadata(self.metadata), directory, rows)

    def test_a_source_changed_after_its_validation_read_cannot_supply_the_package_hash(self):
        with tempfile.TemporaryDirectory() as temporary:
            directory = Path(temporary) / "captures"
            directory.mkdir()
            rows = self.captures(directory)
            target = (directory / rows[0]["file"]).resolve()
            read_bytes = Path.read_bytes
            changed = False

            def replace_after_read(path):
                nonlocal changed
                payload = read_bytes(path)
                if path.resolve() == target and not changed:
                    # An image editor replaces the source just after its bytes
                    # were read for validation.
                    target.write_bytes(png_fixture(10, 10))
                    changed = True
                return payload

            with patch.object(Path, "read_bytes", new=replace_after_read):
                verified = submission.validate_screenshots(directory)
            self.assertTrue(changed)
            output = directory.parent / "package"
            with self.assertRaisesRegex(ReleaseError, "changed during packaging"):
                submission.package(output, self.metadata, {}, directory, verified)
            self.assertFalse((output / "troupe-app-store-draft.zip").exists())


if __name__ == "__main__":
    unittest.main()
