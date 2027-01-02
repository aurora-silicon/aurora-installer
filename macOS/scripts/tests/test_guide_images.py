"""The packaged power button guides must show exactly the original artwork."""
from pathlib import Path
import struct
import unittest
import zlib


ROOT = Path(__file__).resolve().parents[2]
ORIGINALS = ROOT / "Design/Assets"
PACKAGED = ROOT / "Packaging/GuideImages"
GUIDES = ("MacBookPowerButton", "MacBookProPowerButton", "MacDesktopPowerButton")
SIGNATURE = b"\x89PNG\r\n\x1a\n"


def chunks(data):
    if not data.startswith(SIGNATURE):
        raise ValueError("not a PNG file")
    found = []
    offset = len(SIGNATURE)
    while offset < len(data):
        size, kind = struct.unpack_from(">I4s", data, offset)
        body = data[offset + 8:offset + 8 + size]
        checksum, = struct.unpack_from(">I", data, offset + 8 + size)
        if len(body) != size or zlib.crc32(kind + body) != checksum:
            raise ValueError("damaged PNG chunk")
        found.append((kind, body))
        offset += 12 + size
    return found


def pixels(data):
    """Return the header and the unfiltered rows of an 8-bit RGBA image."""
    found = chunks(data)
    header = found[0][1]
    width, height, *layout = struct.unpack(">IIBBBBB", header)
    if layout != [8, 6, 0, 0, 0]:
        raise ValueError("expected 8-bit RGBA without interlacing")
    raw = zlib.decompress(b"".join(body for kind, body in found if kind == b"IDAT"))
    stride = width * 4
    if len(raw) != (stride + 1) * height:
        raise ValueError("wrong image data size")
    rows = []
    above = bytearray(stride)
    for start in range(0, len(raw), stride + 1):
        method = raw[start]
        row = bytearray(raw[start + 1:start + 1 + stride])
        if method == 1:
            for i in range(4, stride):
                row[i] = (row[i] + row[i - 4]) & 255
        elif method == 2:
            for i in range(stride):
                row[i] = (row[i] + above[i]) & 255
        elif method == 3:
            for i in range(stride):
                left = row[i - 4] if i >= 4 else 0
                row[i] = (row[i] + ((left + above[i]) >> 1)) & 255
        elif method == 4:
            for i in range(stride):
                left, corner = (row[i - 4], above[i - 4]) if i >= 4 else (0, 0)
                up = above[i]
                a, b, c = abs(up - corner), abs(left - corner), abs(left + up - 2 * corner)
                nearest = left if a <= b and a <= c else up if b <= c else corner
                row[i] = (row[i] + nearest) & 255
        elif method != 0:
            raise ValueError("unknown row filter")
        rows.append(bytes(row))
        above = row
    return header, rows


class GuideImageTests(unittest.TestCase):
    def test_packaged_guides_are_complete(self):
        self.assertEqual(
            sorted(path.name for path in PACKAGED.iterdir()),
            sorted(f"{name}.png" for name in GUIDES))

    def test_packaged_guides_match_the_originals(self):
        for name in GUIDES:
            with self.subTest(guide=name):
                original = (ORIGINALS / f"{name}.png").read_bytes()
                packaged = (PACKAGED / f"{name}.png").read_bytes()
                # Anything else, such as a color profile, would change the look.
                self.assertEqual(
                    {kind for kind, _ in chunks(original)},
                    {b"IHDR", b"caBX", b"IDAT", b"IEND"})
                self.assertEqual(
                    {kind for kind, _ in chunks(packaged)}, {b"IHDR", b"IDAT", b"IEND"})
                self.assertLess(len(packaged), len(original))
                # assertTrue: a failure must not print millions of bytes.
                self.assertTrue(
                    pixels(packaged) == pixels(original), "pixels differ from the original")


if __name__ == "__main__":
    unittest.main()
