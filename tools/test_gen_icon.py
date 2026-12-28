"""Apple 图标生成与两道检查门。运行: python3 tools/test_gen_icon.py"""

import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

from PIL import Image


SCRIPT = Path(__file__).with_name("gen-icon.py")


class AppleIconTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.ios = self.root / "ui/ios/Runner/Assets.xcassets/AppIcon.appiconset"
        self.mac = self.root / "ui/macos/Runner/Assets.xcassets/AppIcon.appiconset"

    def run_icons(self, platforms, mode, expected=0):
        result = subprocess.run(
            [sys.executable, SCRIPT, "--only", platforms, mode, "--out", self.root],
            capture_output=True, text=True,
        )
        self.assertEqual(result.returncode, expected, result.stdout + result.stderr)
        return result.stdout

    def test_catalog_sizes_and_modes(self):
        for platform, folder, slots, files in (("ios", self.ios, 19, 15), ("macos", self.mac, 10, 7)):
            self.run_icons(platform, "--write")
            self.run_icons(platform, "--check")
            self.run_icons(platform, "--check-pixels")
            images = json.loads((folder / "Contents.json").read_text())["images"]
            self.assertEqual(len(images), slots)
            names = {item["filename"] for item in images}
            self.assertEqual(len(names), files)
            self.assertEqual(names, {p.name for p in folder.glob("*.png")})
            for item in images:
                with self.subTest(platform=platform, slot=item), Image.open(folder / item["filename"]) as icon:
                    scale = int(item["scale"][:-1])
                    self.assertEqual(icon.size, tuple(float(pt) * scale for pt in item["size"].split("x")))
                    self.assertEqual(icon.format, "PNG")
                    if platform == "ios":
                        self.assertEqual(icon.mode, "RGB")
                        self.assertNotIn("transparency", icon.info)
                    else:
                        self.assertEqual(icon.getchannel("A").getextrema(), (0, 255))

    def test_missing_ipad_size_fails_both_checks(self):
        self.run_icons("ios", "--write")
        icon = self.ios / "Icon-App-83.5x83.5@2x.png"
        icon.unlink()
        for mode in ("--check", "--check-pixels"):
            self.assertIn(f"MISSING  {icon}", self.run_icons("ios", mode, expected=1))
        self.assertFalse(icon.exists())

    def test_missing_slot_even_when_png_is_shared(self):
        self.run_icons("macos", "--write")
        manifest = self.mac / "Contents.json"
        catalog = json.loads(manifest.read_text())
        catalog["images"].remove(next(i for i in catalog["images"] if i["filename"] == "app_icon_32.png"))
        manifest.write_text(json.dumps(catalog, indent=2, separators=(",", " : ")) + "\n")
        self.assertIn(f"DIFF     {manifest}", self.run_icons("macos", "--check-pixels", expected=1))

    def test_wrong_dimensions_and_one_changed_pixel(self):
        self.run_icons("macos", "--write")
        small = self.mac / "app_icon_16.png"
        large = self.mac / "app_icon_32.png"
        with Image.open(large) as image:
            image.resize((31, 31)).save(large)
        with Image.open(small) as image:
            image.putpixel((8, 8), (255, 0, 0, 255))
            image.save(small)
        output = self.run_icons("macos", "--check-pixels", expected=1)
        for icon in (small, large):
            self.assertIn(f"DIFF     {icon}", output)

    def test_recompression_allowed_but_ios_alpha_forbidden(self):
        self.run_icons("ios", "--write")
        icon = self.ios / "Icon-App-20x20@2x.png"
        with Image.open(icon) as image:
            rgb = image.copy()
        rgb.save(icon, compress_level=0)
        self.run_icons("ios", "--check", expected=1)
        self.run_icons("ios", "--check-pixels")
        # 两种改动都不改变可见像素, 但引入了透明通道或 tRNS。
        rgb.convert("RGBA").save(icon)
        self.assertIn(f"DIFF     {icon}", self.run_icons("ios", "--check-pixels", expected=1))
        rgb.save(icon, transparency=(0, 0, 0))
        self.assertIn(f"DIFF     {icon}", self.run_icons("ios", "--check-pixels", expected=1))


if __name__ == "__main__":
    unittest.main()
