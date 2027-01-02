# SPDX-License-Identifier: MIT
"""Standalone ALS collector accepts only bounded synthetic calibration files."""
import os
import pathlib
import sys
import tempfile
import unittest

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1]))
from asahi_firmware import als
from asahi_firmware.core import FWPackage

CALIBRATION_ERROR = getattr(als, "AlsCalibrationError", ValueError)
LIMIT = 1 << 20


class ALSCalibrationBounds(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = pathlib.Path(tmp.name)
        self.path = self.root / als.FILENAME
        self.path.parent.mkdir()

    def test_missing_is_optional(self):
        self.assertEqual(als.AlsFWCollection(str(self.root)).files(), [])

    def test_regular_calibration_at_limit_and_alias(self):
        target = self.root / "synthetic"
        data = bytes(LIMIT)
        target.write_bytes(data)
        self.path.symlink_to(target)
        files = als.AlsFWCollection(str(self.root)).files()
        self.assertEqual(len(files), 1)
        self.assertEqual(files[0][0], als.FILENAME)
        self.assertEqual(files[0][1].data, data)

    def test_present_empty_or_oversized_is_refused(self):
        for size in (0, LIMIT + 1):
            with self.subTest(size=size):
                with self.path.open("wb") as data:
                    data.truncate(size)
                with self.assertRaises(CALIBRATION_ERROR):
                    als.AlsFWCollection(str(self.root))

    def test_present_directory_is_refused(self):
        self.path.mkdir()
        with self.assertRaises(CALIBRATION_ERROR):
            als.AlsFWCollection(str(self.root))

    def test_broken_alias_is_refused(self):
        self.path.symlink_to(self.root / "not-present")
        with self.assertRaises(CALIBRATION_ERROR):
            als.AlsFWCollection(str(self.root))

    def test_invalid_calibration_preserves_existing_package(self):
        destination = self.root / "synthetic-package"
        destination.mkdir()
        files = ("firmware.tar", "firmware.cpio", "manifest.txt")
        for name in files:
            (destination / name).write_bytes(name.encode())
        self.path.write_bytes(b"")
        with self.assertRaises(CALIBRATION_ERROR):
            with FWPackage(destination) as package:
                package.add_files(als.AlsFWCollection(str(self.root)).files())
        for name in files:
            self.assertEqual((destination / name).read_bytes(), name.encode())
        self.assertEqual(sorted(p.name for p in destination.iterdir()), sorted(files))


if __name__ == "__main__":
    unittest.main()
