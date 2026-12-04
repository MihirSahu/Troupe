from pathlib import Path
from functools import lru_cache
import struct
import tempfile
import unittest
from unittest.mock import patch
import zipfile
import zlib

import capture_screenshots as capture
from release import ReleaseError


@lru_cache(maxsize=8)
def png_fixture(width=1206, height=2622, color=2, transparent=False):
    def chunk(kind, data):
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))
    header = chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, color, 0, 0, 0))
    transparency = chunk(b"tRNS", struct.pack(">HHH", 0, 0, 0)) if transparent else b""
    channels = 4 if color == 6 else 3
    pixels = zlib.compress((b"\0" + b"\0" * (width * channels)) * height)
    return b"\x89PNG\r\n\x1a\n" + header + transparency + chunk(b"IDAT", pixels) + chunk(b"IEND", b"")


class ScreenshotTests(unittest.TestCase):
    def png(self, color=2):
        return png_fixture(color=color)

    def test_rgb_color_key_transparency_and_damaged_pngs_are_rejected(self):
        with tempfile.TemporaryDirectory() as temporary:
            image = Path(temporary) / "capture.png"
            damaged = bytearray(self.png()); damaged[-1] ^= 1
            for data in (png_fixture(transparent=True), self.png()[:-4], bytes(damaged), self.png()[:33]):
                image.write_bytes(data)
                with self.subTest(length=len(data)), self.assertRaises(ReleaseError):
                    capture.image_size(image)

    def test_capture_failure_still_shuts_down_and_deletes_only_its_owned_simulator(self):
        device = "11111111-1111-4111-8111-111111111111"
        commands = []

        def run(arguments, *args, **kwargs):
            commands.append(arguments)
            return device.encode() if arguments[2] == "create" else b""

        with tempfile.TemporaryDirectory() as temporary, patch.object(capture, "run", side_effect=run), patch.object(capture.subprocess, "run") as shutdown:
            with self.assertRaisesRegex(RuntimeError, "capture failed"):
                with capture.simulator("iphone", "fixture-runtime", Path(temporary)) as created:
                    self.assertEqual(created, device)
                    raise RuntimeError("capture failed")
            shutdown.assert_called_once_with(["xcrun", "simctl", "shutdown", device], capture_output=True)
        self.assertEqual(commands[-1], ["xcrun", "simctl", "delete", device])
        self.assertEqual([row for row in commands if row[2] == "delete"], [["xcrun", "simctl", "delete", device]])

    def test_png_validation_checks_dimensions_and_rejects_alpha_channels(self):
        with tempfile.TemporaryDirectory() as temporary:
            image = Path(temporary) / "capture.png"
            image.write_bytes(self.png())
            self.assertEqual(capture.image_size(image), (1206, 2622))
            image.write_bytes(self.png(color=6))
            with self.assertRaisesRegex(ReleaseError, "alpha"):
                capture.image_size(image)
            image.write_bytes(b"not an image")
            with self.assertRaisesRegex(ReleaseError, "not a PNG"):
                capture.image_size(image)

    def test_export_zip_contains_only_selected_screens_and_public_gallery_metadata(self):
        with tempfile.TemporaryDirectory() as temporary:
            output = Path(temporary)
            (output / "iphone").mkdir()
            image = output / "iphone/01-roster.png"
            image.write_bytes(self.png())
            (output / ".capture-logs").mkdir()
            (output / ".capture-logs/private.log").write_text("private build log")
            manifest = {"product": "Troupe", "fictional_data": True, "runtime": "fixture", "screenshots": [
                {"file": "iphone/01-roster.png", "device": "<fixture>", "title": "Your bots"}]}
            capture.gallery(output, manifest)
            with zipfile.ZipFile(output / "troupe-screenshots.zip") as archive:
                self.assertEqual(set(archive.namelist()), {"iphone/01-roster.png", "index.html", "manifest.json"})
                self.assertNotIn(b"private build log", archive.read("index.html"))
            self.assertIn("&lt;fixture&gt;", (output / "index.html").read_text())

    def test_existing_captures_are_never_overwritten(self):
        with tempfile.TemporaryDirectory() as temporary:
            original = Path(temporary) / "capture.png"
            original.write_bytes(self.png())
            with patch.object(capture, "build_app") as build:
                with self.assertRaisesRegex(ReleaseError, "never overwritten"):
                    capture.main([temporary, "--app-store"])
                build.assert_not_called()
            self.assertEqual(original.read_bytes(), self.png())


if __name__ == "__main__":
    unittest.main()
