# SPDX-License-Identifier: MIT
"""Synthetic standalone firmware kernel selection; no real firmware/devices."""
import contextlib
import hashlib
import io
import pathlib
import struct
import sys
import tempfile
import unittest
from unittest import mock

from asahi_firmware import kernel, update
from asahi_firmware.asmedia import MAGIC
from asahi_firmware.img4 import IM4PError
from test_bluetooth_cal import der
from test_firmware_package_publish import Workdir, PREVIOUS

NAME = "asmedia/asm2214a-apple.bin"
SIZE = 0x18000


def image(data, kind=b"krnl"):
    payload = MAGIC + bytes(0x2f - len(MAGIC)) + struct.pack("<I", SIZE) + data
    return der(0x30, der(0x16, b"IM4P") + der(0x16, kind)
               + der(0x16, b"synthetic") + der(0x04, payload))


class KernelSource(unittest.TestCase):
    def test_ambiguous_directory_refused_in_either_order_before_decode(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            names = ["kernelcache.first", "kernelcache.second"]
            for i, name in enumerate(names):
                (root / name).write_bytes(image(bytes([i + 1]) * SIZE))
            for order in (names, names[::-1]):
                with self.subTest(order=order), \
                        mock.patch.object(kernel.os, "listdir", return_value=order), \
                        mock.patch.object(kernel, "img4p_extract", wraps=kernel.img4p_extract) as decode:
                    with self.assertRaisesRegex(IM4PError, "Multiple kernelcache"):
                        kernel.KernelFWCollection(root, chip="fixture")
                    decode.assert_not_called()

    def test_other_im4p_type_is_not_a_kernel(self):
        with tempfile.TemporaryDirectory() as tmp:
            source = pathlib.Path(tmp) / "kernelcache"
            source.write_bytes(image(b"x" * SIZE, b"test"))
            with self.assertRaisesRegex(IM4PError, "Unexpected kernelcache IM4P type"):
                kernel.KernelFWCollection(source, chip="fixture")

    def test_missing_and_nonregular_kernel_are_typed_refusals(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            with self.assertRaisesRegex(IM4PError, "Could not find kernelcache"):
                kernel.KernelFWCollection(root, chip="fixture")
            (root / "kernelcache.directory").mkdir()
            with self.assertRaisesRegex(IM4PError, "not a regular file"):
                kernel.KernelFWCollection(root, chip="fixture")

    def test_single_candidate_and_explicit_file_preserve_bytes(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            data = bytes(range(256)) * (SIZE // 256)
            original = root / "payload"
            original.write_bytes(image(data))
            alias = root / "kernelcache.release"
            alias.symlink_to(original.name)
            (root / "other").write_bytes(b"ignored")
            for source in (root, original, alias):
                with self.subTest(source=source):
                    fw = dict(kernel.KernelFWCollection(source, chip="fixture").files())[NAME]
                    self.assertEqual(fw.data, data)
                    self.assertEqual(fw.sha, hashlib.sha256(data).hexdigest())


class KernelPackage(Workdir):
    def setUp(self):
        super().setUp()
        self.write_archive()
        patcher = mock.patch.object(kernel.prores, "chip", return_value="fixture")
        patcher.start()
        self.addCleanup(patcher.stop)

    def test_multiple_kernels_leave_previous_package(self):
        for i in (1, 2):
            (self.source / f"kernelcache.{i}").write_bytes(image(bytes([i]) * SIZE))
        with self.assertRaisesRegex(IM4PError, "Multiple kernelcache"):
            update.update_firmware(self.source, self.dest)
        self.assertEqual(self.state(), PREVIOUS)

    def test_wrong_type_leaves_previous_package(self):
        (self.source / "kernelcache").write_bytes(image(b"x" * SIZE, b"test"))
        with self.assertRaisesRegex(IM4PError, "Unexpected kernelcache IM4P type"):
            update.update_firmware(self.source, self.dest)
        self.assertEqual(self.state(), PREVIOUS)

    def test_cli_reports_ambiguous_source_without_replacing_package(self):
        for i in (1, 2):
            (self.source / f"kernelcache.{i}").write_bytes(image(bytes([i]) * SIZE))
        stderr = io.StringIO()
        with (mock.patch.object(sys, "argv", ["asahi-fwextract", str(self.source), str(self.dest)]),
              contextlib.redirect_stderr(stderr), self.assertRaises(SystemExit) as error):
            update.main()
        self.assertEqual(error.exception.code, 1)
        self.assertIn("asahi-fwextract: Multiple kernelcache", stderr.getvalue())
        self.assertNotIn("Traceback", stderr.getvalue())
        self.assertEqual(self.state(), PREVIOUS)
