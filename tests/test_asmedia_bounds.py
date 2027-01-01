# SPDX-License-Identifier: MIT
"""Synthetic controller images only; no actual firmware or device operations."""
import contextlib
import hashlib
import io
import struct
import sys
import tarfile
import unittest
from unittest import mock

from asahi_firmware import asmedia, kernel, update
from test_bluetooth_cal import der
from test_firmware_package_publish import Workdir, PREVIOUS


SIZE = 0x18000
PAYLOAD = bytes(range(256)) * (SIZE // 256)
NAME = "asmedia/asm2214a-apple.bin"


def header(size=SIZE):
    return asmedia.MAGIC + bytes(0x2f - len(asmedia.MAGIC)) + struct.pack("<I", size)


def im4p(payload):
    return der(0x30, der(0x16, b"IM4P") + der(0x16, b"krnl")
               + der(0x16, b"synthetic") + der(0x04, payload))


class ControllerBounds(unittest.TestCase):
    def test_marker_and_declared_length_errors_are_preserved(self):
        with self.assertRaisesRegex(ValueError, "Could not find ASMedia firmware"):
            list(asmedia.extract_asmedia(b"no controller"))
        with self.assertRaisesRegex(ValueError, "Unexpected ASMedia firmware size"):
            list(asmedia.extract_asmedia(header(0x17fff) + PAYLOAD))

    def test_truncated_header_is_refused(self):
        for partial in (asmedia.MAGIC, header()[:-1]):
            with self.subTest(length=len(partial)):
                with self.assertRaisesRegex(ValueError, "Truncated ASMedia firmware header"):
                    list(asmedia.extract_asmedia(b"prefix" + partial))

    def test_truncated_payload_is_refused(self):
        for actual in (0, 1, SIZE - 1):
            with self.subTest(actual=actual):
                with self.assertRaisesRegex(ValueError, "Truncated ASMedia firmware payload"):
                    list(asmedia.extract_asmedia(b"prefix" + header() + PAYLOAD[:actual]))

    def test_complete_payload_byte_identical(self):
        for prefix, suffix in ((b"", b""), (b"prefix", b"unrelated suffix")):
            with self.subTest(prefix=prefix, suffix=suffix):
                result, = asmedia.extract_asmedia(prefix + header() + PAYLOAD + suffix)
                self.assertEqual(result.name, NAME)
                self.assertEqual(result.data, PAYLOAD)
                self.assertEqual(result.sha, hashlib.sha256(PAYLOAD).hexdigest())


class PackageBounds(Workdir):
    def setUp(self):
        super().setUp()
        self.write_archive()
        # Unknown chip: no unrelated optional firmware is examined.
        patcher = mock.patch.object(kernel.prores, "chip", return_value="fixture")
        patcher.start()
        self.addCleanup(patcher.stop)

    def put_kernel(self, payload):
        (self.source / "kernelcache.synthetic").write_bytes(im4p(payload))

    def test_truncated_controller_does_not_replace_previous_package(self):
        self.put_kernel(header() + PAYLOAD[:-1])
        with self.assertRaisesRegex(ValueError, "Truncated ASMedia firmware payload"):
            update.update_firmware(self.source, self.dest)
        self.assertEqual(self.state(), PREVIOUS)

    def test_cli_reports_typed_refusal_and_keeps_package(self):
        self.put_kernel(asmedia.MAGIC)
        stderr = io.StringIO()
        with (mock.patch.object(sys, "argv", ["asahi-fwextract", str(self.source), str(self.dest)]),
              contextlib.redirect_stderr(stderr), self.assertRaises(SystemExit) as error):
            update.main()
        self.assertEqual(error.exception.code, 1)
        self.assertIn("asahi-fwextract: Truncated ASMedia firmware header", stderr.getvalue())
        self.assertEqual(self.state(), PREVIOUS)

    def test_complete_controller_published_only_to_temp_package(self):
        self.put_kernel(header() + PAYLOAD + b"suffix")
        update.update_firmware(self.source, self.dest)
        state = self.state()
        self.assertEqual(state["u-boot/" + NAME], PAYLOAD)
        self.assertIn(f"FILE {NAME} SHA256 {hashlib.sha256(PAYLOAD).hexdigest()}".encode(),
                      state["manifest.txt"])
        self.assertIn(PAYLOAD, state["firmware.cpio"])
        with tarfile.open(self.dest / "firmware.tar") as tar:
            self.assertEqual(tar.extractfile(NAME).read(), PAYLOAD)
