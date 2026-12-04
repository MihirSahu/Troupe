import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest

from capture_screenshots import PROFILES, STORE_SCREENS
from prepare_submission import validate_screenshots
from release import ROOT
from test_screenshots import png_fixture


@unittest.skipUnless(sys.platform == "darwin", "the production artwork renderer uses AppKit")
class ArtworkTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.build = tempfile.TemporaryDirectory(prefix="troupe-artwork-tests-")
        cls.addClassCleanup(cls.build.cleanup)
        cls.executable = Path(cls.build.name) / "export-artwork"
        subprocess.run(["xcrun", "swiftc", "-module-cache-path", str(Path(cls.build.name) / "modules"),
                        str(ROOT / "scripts/export-store-artwork.swift"), "-o", str(cls.executable)],
                       check=True, capture_output=True, text=True)

    def setUp(self):
        temporary = tempfile.TemporaryDirectory(prefix="troupe-artwork-case-")
        self.addCleanup(temporary.cleanup)
        self.directory = Path(temporary.name).resolve()
        self.root = self.directory / "app"
        branding = self.root / "Branding/AppStoreAssets/Midnight"
        branding.mkdir(parents=True)
        for name in ("artwork.json", "background.png"):
            shutil.copyfile(ROOT / "Branding/AppStoreAssets/Midnight" / name, branding / name)
        shutil.copyfile(ROOT / "Branding/AppIcon.png", self.root / "Branding/AppIcon.png")
        self.captures = self.directory / "captures"
        self.captures.mkdir()
        self.rows = []
        for profile, (device, _, size) in PROFILES.items():
            (self.captures / profile).mkdir()
            for index, screen in enumerate(STORE_SCREENS, 1):
                relative = f"{profile}/{index:02d}-{screen}.png"
                (self.captures / relative).write_bytes(png_fixture(*size))
                self.rows.append({"device": device, "profile": profile, "screen": screen, "title": screen,
                                  "file": relative, "width": size[0], "height": size[1]})
        self.output = self.directory / "output"
        self.write_manifest()

    def write_manifest(self):
        (self.captures / "manifest.json").write_text(json.dumps({
            "product": "Troupe", "runtime": "fixture", "fictional_data": True, "screenshots": self.rows
        }))

    def export(self):
        return subprocess.run([str(self.executable), str(self.root), str(self.captures), str(self.output)],
                              capture_output=True, text=True)

    def test_jpeg_capture_is_exported_as_png_with_a_matching_manifest(self):
        row = self.rows[0]
        original = self.captures / row["file"]
        jpeg = original.with_suffix(".jpg")
        subprocess.run(["sips", "-s", "format", "jpeg", str(original), "--out", str(jpeg)],
                       check=True, capture_output=True, text=True)
        original.unlink()
        before = jpeg.read_bytes()
        row["file"] = str(jpeg.relative_to(self.captures))
        self.write_manifest()
        result = self.export()
        self.assertEqual(result.returncode, 0, result.stderr)
        verified = validate_screenshots(self.output)
        self.assertEqual(len(verified), 18)
        self.assertEqual(verified[0]["file"], str(original.relative_to(self.captures)))
        self.assertEqual(jpeg.read_bytes(), before)
        self.assertFalse((self.output / row["file"]).exists())

    def test_external_screenshot_symlink_is_rejected_before_any_export(self):
        original = self.captures / self.rows[0]["file"]
        outside = self.directory / "outside.png"
        original.rename(outside)
        before = outside.read_bytes()
        original.symlink_to(outside)
        result = self.export()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("inside the capture directory", result.stderr)
        self.assertFalse(self.output.exists())
        self.assertEqual(outside.read_bytes(), before)

    def test_normalizing_extensions_cannot_collide_with_another_output(self):
        original = self.captures / self.rows[0]["file"]
        jpeg = original.with_suffix(".jpg")
        subprocess.run(["sips", "-s", "format", "jpeg", str(original), "--out", str(jpeg)],
                       check=True, capture_output=True, text=True)
        self.rows[1]["file"] = str(jpeg.parent.relative_to(self.captures)) + "/./" + jpeg.name
        self.write_manifest()
        result = self.export()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("duplicate screenshot source or PNG output path", result.stderr)
        self.assertFalse(self.output.exists())


if __name__ == "__main__":
    unittest.main()
