# SPDX-License-Identifier: MIT
"""Firmware package output names must be unique across collectors."""
import contextlib
import io
import pathlib
import sys
import tarfile
import tempfile
import unittest
from unittest import mock

ROOT = pathlib.Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
from asahi_firmware import update  # noqa: E402
from asahi_firmware.core import FWFile, FWPackage  # noqa: E402


class PackageNames(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = pathlib.Path(tmp.name)
        self.dest = self.root / "vendorfw"
        self.dest.mkdir()
        self.old = {"firmware.tar": b"old tar", "firmware.cpio": b"old cpio", "manifest.txt": b"old manifest"}
        for name, data in self.old.items():
            (self.dest / name).write_bytes(data)

    def state(self):
        return {path.name: path.read_bytes() for path in self.dest.iterdir() if path.is_file()}

    def test_identical_name_is_one_file_and_other_names_remain_hardlinks(self):
        name, alias = "apple/one.bin", "apple/two.bin"
        with FWPackage(self.dest) as pkg:
            pkg.add_file(name, FWFile("collector-a", b"bytes"))
            pkg.add_file(name, FWFile("collector-b", b"bytes"), mode=0o644)
            pkg.add_file(alias, FWFile("alias", b"bytes"))
        with tarfile.open(self.dest / "firmware.tar") as tar:
            self.assertEqual(tar.getnames(), [name, alias])
            self.assertTrue(tar.getmember(name).isreg())
            self.assertTrue(tar.getmember(alias).islnk())
            self.assertEqual(tar.getmember(alias).linkname, name)
            self.assertEqual(tar.extractfile(alias).read(), b"bytes")
        lines = (self.dest / "manifest.txt").read_text().splitlines()
        self.assertEqual([line.split()[1] for line in lines], [name, alias])
        cpio = (self.dest / "firmware.cpio").read_bytes()
        self.assertEqual(cpio.count(b"vendorfw/apple/one.bin\0"), 1)
        self.assertEqual(cpio.count(b"vendorfw/apple/two.bin\0"), 1)

    def test_conflicting_content_or_mode_aborts_before_publication(self):
        name = "apple/one.bin"
        for payload, mode in ((b"different", 0o644), (b"bytes", 0o600)):
            with self.subTest(payload=payload, mode=mode):
                with self.assertRaisesRegex(ValueError, "Conflicting firmware output"):
                    with FWPackage(self.dest) as pkg:
                        pkg.add_file(name, FWFile("first", b"bytes"))
                        pkg.add_file(name, FWFile("second", payload), mode=mode)
                self.assertEqual(self.state(), self.old)

    def test_cli_conflict_exits_cleanly_and_keeps_previous_package(self):
        source = self.root / "source"
        source.mkdir()
        (source / "all_firmware.tar.gz").write_bytes(b"fixture")

        def collect(src, archive, pkg):
            pkg.add_file("apple/one.bin", FWFile("first", b"one"))
            pkg.add_file("apple/one.bin", FWFile("second", b"two"))

        stderr = io.StringIO()
        with mock.patch.object(update, "collect_firmware", side_effect=collect), \
                mock.patch.object(sys, "argv", ["asahi-fwextract", str(source), str(self.dest)]), \
                contextlib.redirect_stderr(stderr):
            with self.assertRaises(SystemExit) as error:
                update.main()
        self.assertEqual(error.exception.code, 1)
        self.assertIn("Conflicting firmware output", stderr.getvalue())
        self.assertNotIn("Traceback", stderr.getvalue())
        self.assertEqual(self.state(), self.old)


if __name__ == "__main__":
    unittest.main()
