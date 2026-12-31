# SPDX-License-Identifier: MIT
"""Synthetic malformed BuildManifest failures must be normal IPSW errors."""
import contextlib
import io
import pathlib
import plistlib
import sys
import types
import unittest
from unittest import mock

ROOT = pathlib.Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
from asahi_firmware import ipsw, remotezip  # noqa: E402


BUILD = "26B123"
VERSION = "27.2"
URL = "https://example.invalid/first.ipsw"
OTHER_URL = "https://example.invalid/second.ipsw"
BOARD = "j713"


def identity(path="root.dmg.aea", board=BOARD):
    return {"Info": {"DeviceClass": board + "ap"},
            "Manifest": {"OS": {"Info": {"Path": path}}}}


def manifest(identities):
    return {"ProductBuildVersion": BUILD, "ProductVersion": VERSION,
            "BuildIdentities": identities}


def zipper(data, reads):
    def open_zip(url):
        reads.append(url)
        if url != URL:
            raise AssertionError("malformed image must not fall back")
        return types.SimpleNamespace(members={"BuildManifest.plist": types.SimpleNamespace(
            usize=len(data), read=lambda limit: data)})
    return open_zip


class ManifestShape(unittest.TestCase):
    def test_malformed_images_are_typed_errors_and_do_not_fall_back(self):
        malformed = [
            ("top-level array", plistlib.dumps([])),
            ("identity collection", plistlib.dumps(manifest({"wrong": 1}))),
            ("identity element", plistlib.dumps(manifest([17]))),
            ("identity info", plistlib.dumps(manifest([{"Info": "wrong"}]))),
            ("board manifest", plistlib.dumps(manifest([
                {"Info": {"DeviceClass": BOARD + "ap"}, "Manifest": []}]))),
            ("missing OS path", plistlib.dumps(manifest([
                {"Info": {"DeviceClass": BOARD + "ap"}, "Manifest": {"OS": {"Info": {}}}}]))),
            ("non-string OS path", plistlib.dumps(manifest([identity(24)]))),
            ("empty OS path", plistlib.dumps(manifest([identity("")]))),
            ("malformed XML", b'<?xml version="1.0"?><plist><dict><key>x</key></plist>'),
        ]
        for label, data in malformed:
            with self.subTest(label=label):
                reads = []
                with self.assertRaises(ipsw.IpswError) as error:
                    ipsw.find(BOARD, [(BUILD, URL), ("26B999", OTHER_URL)], VERSION,
                              zipper(data, reads))
                self.assertNotIsInstance(error.exception, ipsw.IpswUnavailable)
                self.assertEqual(reads, [URL])

    def test_cli_reports_invalid_manifest_without_traceback(self):
        data = plistlib.dumps(manifest([identity(24)]))
        stdout, stderr = io.StringIO(), io.StringIO()
        original_find = ipsw.find
        with mock.patch.object(ipsw, "images_for_version", return_value=[(BUILD, URL)]), \
                mock.patch.object(ipsw, "find", side_effect=lambda board, images, version:
                                  original_find(board, images, version, zipper(data, []))), \
                contextlib.redirect_stdout(stdout), contextlib.redirect_stderr(stderr):
            self.assertEqual(ipsw.main(["find", BOARD, VERSION]), 1)
        self.assertEqual(stdout.getvalue(), "")
        self.assertIn("ipsw:", stderr.getvalue())
        self.assertNotIn("Traceback", stderr.getvalue())

    def test_valid_manifest_keeps_duplicate_matching_paths_and_other_boards(self):
        data = plistlib.dumps(manifest([identity(board="j413"),
                                       {"Info": {"DeviceClass": BOARD + "ap"}, "Manifest": {}},
                                       identity(), identity()]))
        self.assertEqual(ipsw.find(BOARD, [(BUILD, URL)], VERSION, zipper(data, [])),
                         (BUILD, URL, "root.dmg.aea"))
        no_board = plistlib.dumps(manifest([identity(board="j413")]))
        with self.assertRaisesRegex(ipsw.IpswError, "carries board"):
            ipsw.find(BOARD, [(BUILD, URL)], VERSION, zipper(no_board, []))

    def test_transport_error_remains_retryable(self):
        def unavailable(url):
            raise remotezip.RemoteZipUnavailable("short transfer")
        with self.assertRaises(ipsw.IpswUnavailable):
            ipsw.find(BOARD, [(BUILD, URL)], VERSION, unavailable)


if __name__ == "__main__":
    unittest.main()
