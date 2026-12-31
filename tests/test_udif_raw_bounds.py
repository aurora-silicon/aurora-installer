# SPDX-License-Identifier: MIT
"""Synthetic UDIF raw extent bounds, without a disk or network."""
import pathlib
import plistlib
import struct
import sys
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
from asahi_firmware import udif_ro  # noqa: E402


class Source:
    def __init__(self, data):
        self.data = data
        self.reads = []

    def pread(self, n, off):
        self.reads.append((n, off))
        return self.data[off:off + n]


def image(first_length):
    # One logical sector, then a neighboring raw sector. Each descriptor
    # is within the data fork even when the first stored length is wrong.
    first = b"A" * first_length
    neighbor = b"B" * udif_ro.SECTOR
    fork = first + neighbor
    entries = [
        (udif_ro.RAW, 0, 0, 1, 0, len(first)),
        (udif_ro.RAW, 0, 1, 1, len(first), len(neighbor)),
        (udif_ro.END, 0, 2, 0, len(fork), 0),
    ]
    mish = b"mish" + struct.pack(">IQQQ", 1, 0, 2, 0) + bytes(200 - 32)
    mish += struct.pack(">I", len(entries))
    mish += b"".join(struct.pack(">IIQQQQ", *entry) for entry in entries)
    xml = plistlib.dumps({"resource-fork": {"blkx": [{"Name": "Apple_APFS", "Data": mish}]}})
    koly = bytearray(udif_ro.KOLY)
    koly[:4] = b"koly"
    struct.pack_into(">QQ", koly, 24, 0, len(fork))
    struct.pack_into(">QQ", koly, 216, len(fork), len(xml))
    return Source(fork + xml + koly), len(fork)


class RawChunkBounds(unittest.TestCase):
    def test_inconsistent_raw_extent_is_rejected_before_data_reads(self):
        for length in (0, 128, 513, 1024):
            with self.subTest(length=length):
                src, fork_length = image(length)
                with self.assertRaisesRegex(udif_ro.UdifError, "raw chunk length"):
                    udif_ro.Partition(src, len(src.data))
                self.assertEqual(len(src.reads), 2)
                self.assertTrue(all(off >= fork_length for _, off in src.reads))

    def test_exact_raw_extents_read_only_the_requested_bytes(self):
        src, _ = image(udif_ro.SECTOR)
        part = udif_ro.Partition(src, len(src.data))
        src.reads.clear()
        self.assertEqual(part.pread(8, 508), b"AAAABBBB")
        self.assertEqual(src.reads, [(4, 508), (4, 512)])
        self.assertEqual(part.pread(part.size, 0), b"A" * 512 + b"B" * 512)
        self.assertEqual(part.pread(0, part.size), b"")


if __name__ == "__main__":
    unittest.main()
