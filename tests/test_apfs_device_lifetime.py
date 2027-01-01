# SPDX-License-Identifier: MIT
"""APFS reader descriptor lifetime on ordinary synthetic image files."""
import os
import pathlib
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

ROOT = pathlib.Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
from asahi_firmware import apfs_ro

# A low descriptor limit makes a leak reproduce quickly without changing the
# parent process's limits. The file is deliberately not an APFS container.
CHILD = r"""
import gc, resource, sys
sys.path.insert(0, sys.argv[1])
from asahi_firmware import apfs_ro
_, hard = resource.getrlimit(resource.RLIMIT_NOFILE)
limit = 64 if hard == resource.RLIM_INFINITY else min(64, hard)
resource.setrlimit(resource.RLIMIT_NOFILE, (limit, hard))
for _ in range(limit * 2):
    if sys.argv[3] == "read":
        device = apfs_ro.Device(sys.argv[2])
        assert device.read(0) == bytes(4096)
        del device
    else:
        try:
            apfs_ro.Container(sys.argv[2])
        except apfs_ro.ApfsError as error:
            assert "not an APFS container" in str(error), error
        else:
            raise AssertionError("invalid image accepted")
    gc.collect()
device = apfs_ro.Device(sys.argv[2])
assert device.read(0) == bytes(4096)
"""


class DeviceLifetime(unittest.TestCase):
    def check_repeated_open(self, mode):
        with tempfile.TemporaryDirectory() as tmp:
            image = pathlib.Path(tmp) / "invalid.img"
            image.write_bytes(bytes(4096))
            result = subprocess.run(
                [sys.executable, "-B", "-c", CHILD, str(ROOT), str(image), mode],
                capture_output=True, text=True, timeout=30,
            )
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_retired_path_readers_do_not_leak_descriptors(self):
        self.check_repeated_open("read")

    def test_failed_container_construction_does_not_leak_descriptors(self):
        self.check_repeated_open("failure")

    def test_raw_file_descriptor_is_rejected_and_stays_open(self):
        with tempfile.TemporaryFile() as image:
            image.write(bytes(4096))
            image.flush()
            # Duplicating the fd keeps the test's own file object independent.
            fd = os.dup(image.fileno())
            try:
                with self.assertRaises(TypeError):
                    apfs_ro.Device(fd)
                self.assertEqual(os.pread(fd, 4096, 0), bytes(4096))
            finally:
                try:
                    os.close(fd)
                except OSError:
                    # The old regression closes fd when Device is destroyed.
                    pass

    def test_path_types_are_read_only_and_noninheritable(self):
        with tempfile.TemporaryDirectory() as tmp:
            image = pathlib.Path(tmp) / "image"
            image.write_bytes(bytes(4096))
            for path in (image, str(image), os.fsencode(image)):
                with self.subTest(path=path):
                    device = apfs_ro.Device(path)
                    self.assertEqual(device.read(0), bytes(4096))
                    self.assertFalse(os.get_inheritable(device.src.file.fileno()))

    def test_borrowed_pread_source_is_not_closed_by_reader(self):
        source = mock.Mock()
        source.pread.return_value = bytes(4096)
        device = apfs_ro.Device(source)
        self.assertEqual(device.read(0), bytes(4096))
        source.pread.assert_called_once_with(4096, 0)
        del device
        source.close.assert_not_called()


if __name__ == "__main__":
    unittest.main()
