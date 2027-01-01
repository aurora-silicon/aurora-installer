"""Synthetic alpha regression for the distribution startup icon recipe."""
import importlib.util
import io
from pathlib import Path
import struct
import unittest

try:
    from PIL import Image
except ImportError:
    Image = None


@unittest.skipUnless(Image is not None, "Pillow is required by the icon recipe")
class DistributionVolumeIconsTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        script = Path(__file__).resolve().parents[1] / "render-distribution-volume-icons.py"
        spec = importlib.util.spec_from_file_location("render_distribution_volume_icons", script)
        cls.icons = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(cls.icons)

    def test_square_preserves_straight_rgba_alpha(self):
        # At 16px the recipe's 80% fill is 13px, so no resampling is needed.
        rgba = (200, 100, 50, 128)
        logo = Image.new("RGBA", (13, 13), rgba)
        result = self.icons.square(logo, 16)
        self.assertEqual(result.getpixel((7, 7)), rgba)
        self.assertEqual(result.getpixel((0, 0)), (0, 0, 0, 0))

    def test_opaque_logo_stays_unchanged(self):
        rgba = (200, 100, 50, 255)
        logo = Image.new("RGBA", (13, 13), rgba)
        result = self.icons.square(logo, 16)
        self.assertEqual(result.getpixel((7, 7)), rgba)
        self.assertEqual(result.getpixel((0, 0)), (0, 0, 0, 0))

    def test_encoded_icns_preserves_semitransparent_pixel(self):
        rgba = (200, 100, 50, 128)
        data = self.icons.icns(Image.new("RGBA", (13, 13), rgba), 16)
        self.assertEqual(data[:4], b"icns")
        self.assertEqual(struct.unpack_from(">I", data, 4)[0], len(data))
        self.assertEqual(data[8:12], b"icp4")
        self.assertEqual(struct.unpack_from(">I", data, 12)[0], len(data) - 8)
        with Image.open(io.BytesIO(data[16:])) as image:
            self.assertEqual(image.size, (16, 16))
            self.assertEqual(image.getpixel((7, 7)), rgba)
            self.assertEqual(image.getpixel((0, 0)), (0, 0, 0, 0))


if __name__ == "__main__":
    unittest.main()
