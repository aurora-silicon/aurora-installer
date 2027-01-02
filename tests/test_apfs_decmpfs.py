# SPDX-License-Identifier: MIT
"""apfs_ro: decmpfs type 9 (uncompressed in the attribute) is a 0xcc marker
byte followed by exactly the file. Synthetic data only."""
import pathlib
import struct
import sys
import types
import unittest

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1]))
from asahi_firmware import aea_ro, apfs_ro  # noqa: E402


class Type9(unittest.TestCase):
    def decode(self, body, usize):
        hdr = struct.pack("<IIQ", apfs_ro.DECMPFS_MAGIC, 9, usize) + body
        fake = types.SimpleNamespace(_xattr_data=lambda flags, data: data)
        return apfs_ro.Volume._decmpfs(fake, 7, {"com.apple.decmpfs": (2, hdr)})

    def test_a_marker_then_the_file(self):
        self.assertEqual(self.decode(b"\xcc<plist/>", 8), b"<plist/>")

    def test_no_marker_or_another_size_is_an_error(self):
        for body, usize in ((b"<plist/>", 8), (b"\xcc<plist/>", 9), (b"\xcc<plist/>x", 8)):
            with self.assertRaises(apfs_ro.ApfsError):
                self.decode(body, usize)


class AeaRangeTransfer(unittest.TestCase):
    """A range body cut short (http.client.IncompleteRead, not an OSError)
    is retried and then reported as unavailability, never as an answer."""

    def test_incomplete_read_is_unavailable(self):
        import http.client
        import io as _io
        calls = []

        class Resp(_io.BytesIO):
            status = 206
            headers = {}

        def opener(req, timeout=None):
            calls.append(req.get_method())
            if req.get_method() == "HEAD":
                r = Resp(b"")
                r.headers = {"Content-Length": "4096"}
                return r
            raise http.client.IncompleteRead(b"x", 10)
        r = aea_ro.Ranges("https://updates.cdn-apple.com/x.ipsw", opener=opener)
        with self.assertRaises(aea_ro.AeaUnavailable):
            r.get(0, 11)
        self.assertEqual(calls, ["HEAD", "GET", "GET", "GET"])


class Fletcher64Tests(unittest.TestCase):
    @staticmethod
    def _reference_fletcher64(block):
        s1 = s2 = 0
        for (w,) in struct.iter_unpack("<I", block[8:]):
            s1 = (s1 + w) % 0xFFFFFFFF
            s2 = (s2 + s1) % 0xFFFFFFFF
        c1 = 0xFFFFFFFF - ((s1 + s2) % 0xFFFFFFFF)
        c2 = 0xFFFFFFFF - ((s1 + c1) % 0xFFFFFFFF)
        return (c2 << 32) | c1

    def test_matches_reference_across_sizes_boundaries_and_inputs(self):
        import random

        rng = random.Random(20260417)
        # Sizes spanning <8 bytes, small blocks, 4 KiB, chunk boundaries
        # (4095/4096/4097 words), and 64 KiB APFS blocks.
        sizes = [
            0, 4, 8, 12, 16, 64, 4096,
            8 + 4095 * 4, 8 + 4096 * 4, 8 + 4097 * 4,
            8 + 8192 * 4, 8 + 8193 * 4, 65536,
        ]
        for size in sizes:
            data = rng.randbytes(size)
            expected = self._reference_fletcher64(data)
            self.assertEqual(apfs_ro.fletcher64(data), expected, f"random size={size}")
            self.assertEqual(apfs_ro.fletcher64(bytearray(data)), expected, f"bytearray size={size}")
            # Unaligned memoryview slice
            padded = memoryview(b"\xaa" + data)[1:]
            self.assertEqual(apfs_ro.fletcher64(padded), expected, f"memoryview size={size}")

        # Extreme values stressing 0xFFFFFFFF modulo reduction across chunks.
        for size in (4096, 8 + 4096 * 4, 8 + 4097 * 4, 65536):
            for fill in (b"\x00", b"\xff"):
                data = fill * size
                self.assertEqual(
                    apfs_ro.fletcher64(data),
                    self._reference_fletcher64(data),
                    f"fill={fill!r} size={size}",
                )
            alt = (b"\xff\xff\xff\xff\x00\x00\x00\x00" * ((size // 8) + 1))[:size]
            self.assertEqual(
                apfs_ro.fletcher64(alt),
                self._reference_fletcher64(alt),
                f"alternating size={size}",
            )

    def test_non_multiple_of_four_raises_struct_error(self):
        for size in (9, 10, 11, 13, 4097):
            with self.assertRaises(struct.error):
                apfs_ro.fletcher64(b"\x00" * size)


class DarwinLibcompressionCacheTests(unittest.TestCase):
    @unittest.skipUnless(sys.platform == "darwin", "Darwin libcompression only")
    def test_caches_cdll_handle_across_decodes(self):
        import ctypes
        from unittest import mock

        lib = ctypes.CDLL("/usr/lib/libcompression.dylib")
        lib.compression_encode_buffer.restype = ctypes.c_size_t
        lib.compression_encode_buffer.argtypes = [
            ctypes.c_void_p,
            ctypes.c_size_t,
            ctypes.c_char_p,
            ctypes.c_size_t,
            ctypes.c_void_p,
            ctypes.c_int,
        ]
        raw = b"Aurora Silicon LZFSE test payload! " * 256
        dst = ctypes.create_string_buffer(len(raw) + 4096)
        clen = lib.compression_encode_buffer(dst, len(dst), raw, len(raw), None, 0x801)
        self.assertGreater(clen, 0)
        compressed = dst.raw[:clen]

        saved = apfs_ro._libcompression
        apfs_ro._libcompression = None
        try:
            with mock.patch("ctypes.CDLL", wraps=ctypes.CDLL) as cdll_spy:
                for _ in range(5):
                    self.assertEqual(apfs_ro.lzfse_decode(compressed, len(raw)), raw)
                self.assertEqual(cdll_spy.call_count, 1)
                with self.assertRaises(apfs_ro.ApfsError):
                    apfs_ro.lzfse_decode(compressed, len(raw) + 1)
                self.assertEqual(cdll_spy.call_count, 1)
        finally:
            apfs_ro._libcompression = saved


if __name__ == "__main__":
    unittest.main()
