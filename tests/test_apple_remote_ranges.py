# SPDX-License-Identifier: MIT
"""Restore-media HTTP reader validation, with synthetic responses only."""
import contextlib
import email.message
import http.client
import io
import pathlib
import sys
import unittest
from unittest import mock

ROOT = pathlib.Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "tools" / "restore"))
import apple_remote as remote  # noqa: E402

URL = "https://example.invalid/InstallAssistant.pkg"


class Response:
    def __init__(self, status, headers, body=b""):
        self.status = status
        self.headers = email.message.Message()
        for name, value in headers.items():
            self.headers[name] = value
        self.body, self.reads = body, []

    def __enter__(self):
        return self

    def __exit__(self, *exc):
        pass

    def read(self, amount=-1):
        self.reads.append(amount)
        if isinstance(self.body, Exception):
            raise self.body
        return self.body if amount < 0 else self.body[:amount]


def source(*responses, retries=2):
    head = Response(200, {"Accept-Ranges": "bytes", "Content-Length": "16"})
    opener = mock.Mock()
    opener.open.side_effect = [head, *responses]
    return remote.HTTPFile(URL, block=4, opener=opener, retries=retries), opener


class RestoreRanges(unittest.TestCase):
    def test_wrong_span_total_encoding_and_status_refused_before_body(self):
        cases = [
            (206, {"Content-Range": "bytes 0-3/16"}),
            (206, {"Content-Range": "bytes 4-7/17"}),
            (206, {"Content-Range": "bytes 4-7/*"}),
            (206, {"Content-Range": "bytes +4-7/16"}),
            (206, {"Content-Range": "bytes 7-4/16"}),
            (206, {}),
            (206, {"Content-Range": "bytes 4-7/16", "Content-Encoding": "gzip"}),
            (206, {"Content-Range": "bytes 4-7/16", "Content-Encoding": ""}),
            (206, {"Content-Range": "bytes 4-7/16", "Content-Encoding": "identity, gzip"}),
            (206, {"Content-Range": "bytes 4-7/16", "Content-Length": "17"}),
            (206, {"Content-Range": "bytes 4-7/16", "Content-Length": "3"}),
            (206, {"Content-Range": "bytes 4-7/16", "Content-Length": "invalid"}),
            (200, {"Content-Range": "bytes 4-7/16"}),
        ]
        for status, headers in cases:
            with self.subTest(status=status, headers=headers):
                response = Response(status, headers, b"WRNG")
                f, opener = source(response)
                with self.assertRaises(remote.RemoteError):
                    f.pread(4, 4)
                self.assertEqual(response.reads, [])
                self.assertEqual(f.requests, 0)
                self.assertEqual(f.bytes_fetched, 0)
                self.assertFalse(f.cache)
                self.assertEqual(opener.open.call_count, 2)

    def test_valid_partial_ranges_are_capped_and_cached(self):
        first = Response(206, {"content-range": " BYTES 0004-0007/0016 ",
                               "content-encoding": " IDENTITY ", "Content-Length": "0004"}, b"DATA")
        second = Response(206, {"Content-Range": "bytes 8-11/16"}, b"MORE")
        f, opener = source(first, second)
        self.assertEqual(f.pread(5, 6), b"ATAMOR")
        self.assertEqual(first.reads, [5])
        self.assertEqual(second.reads, [5])
        self.assertEqual(f.pread(4, 4), b"DATA")
        self.assertEqual(f.requests, 2)
        self.assertEqual(f.bytes_fetched, 8)
        self.assertEqual(opener.open.call_count, 3)
        for call in opener.open.call_args_list[1:]:
            request = call.args[0]
            self.assertEqual(request.get_header("Accept-encoding"), "identity")
        self.assertEqual([call.args[0].get_header("Range") for call in opener.open.call_args_list[1:]],
                         ["bytes=4-7", "bytes=8-11"])
        self.assertEqual(f.pread(16, 0), b"")

    def test_large_bypass_uses_the_same_bound_and_never_caches(self):
        response = Response(206, {"Content-Range": "bytes 0-15/16"}, b"0123456789abcdef")
        f, _ = source(response)
        self.assertEqual(f.pread(0, 16), b"0123456789abcdef")
        self.assertEqual(response.reads, [17])
        self.assertFalse(f.cache)
        self.assertEqual(f.bytes_fetched, 16)

    def test_oversized_response_read_is_bounded_and_not_cached(self):
        response = Response(206, {"Content-Range": "bytes 4-7/16"}, b"X" * 128)
        f, _ = source(response)
        with self.assertRaises(remote.RemoteError):
            f.pread(4, 4)
        self.assertEqual(response.reads, [5])
        self.assertFalse(f.cache)
        self.assertEqual(f.bytes_fetched, 0)

    def test_clean_short_body_and_incomplete_read_retry_exact_range(self):
        for body in (b"DA", http.client.IncompleteRead(b"DA", 2)):
            with self.subTest(body=body):
                headers = {"Content-Range": "bytes 4-7/16", "Content-Length": "4"}
                cut, good = Response(206, headers, body), Response(206, headers, b"DATA")
                f, opener = source(cut, good)
                with mock.patch.object(remote.time, "sleep") as delay:
                    self.assertEqual(f.pread(4, 4), b"DATA")
                self.assertEqual(delay.call_count, 1)
                self.assertEqual(cut.reads, [5])
                self.assertEqual(good.reads, [5])
                self.assertEqual([c.args[0].get_header("Range") for c in opener.open.call_args_list[1:]],
                                 ["bytes=4-7", "bytes=4-7"])
                self.assertEqual(f.requests, 1)
                self.assertEqual(f.bytes_fetched, 4)

    def test_persistent_short_body_exhausts_existing_retry_budget(self):
        cut = Response(206, {"Content-Range": "bytes 4-7/16"}, b"DA")
        f, opener = source(cut, cut, cut, retries=2)
        with mock.patch.object(remote.time, "sleep") as delay:
            with self.assertRaises(remote.RemoteError):
                f.pread(4, 4)
        self.assertEqual(opener.open.call_count, 4)  # HEAD plus three attempts.
        self.assertEqual(delay.call_count, 2)
        self.assertEqual(cut.reads, [5, 5, 5])
        self.assertFalse(f.cache)
        self.assertEqual(f.bytes_fetched, 0)

    def test_interrupt_is_not_retried(self):
        f, opener = source(KeyboardInterrupt())
        with self.assertRaises(KeyboardInterrupt):
            f.pread(4, 4)
        self.assertEqual(opener.open.call_count, 2)
        self.assertEqual(f.bytes_fetched, 0)

    def test_restore_callers_report_refusal_before_disk_selection(self):
        import aurora_restore as restore
        import installer_media as media

        installer = {"url": URL, "size": 64, "version": "27.2", "build": "26B123",
                     "title": "Synthetic installer", "current": True}
        for command in ("manifest", "media"):
            with self.subTest(command=command):
                head = Response(200, {"Accept-Ranges": "bytes", "Content-Length": "64"})
                wrong = Response(206, {"Content-Range": "bytes 0-63/65"}, b"X" * 64)
                opener = mock.Mock()
                opener.open.side_effect = [head, wrong]
                with mock.patch.object(remote.urllib.request, "build_opener", return_value=opener), \
                        mock.patch.object(restore, "load_catalog", return_value={"installers": []}), \
                        mock.patch.object(restore, "pick", return_value=installer), \
                        mock.patch.object(media, "check_device") as check, \
                        mock.patch.object(media, "write_media") as write:
                    if command == "manifest":
                        with self.assertRaisesRegex(restore.Refusal, "requested range.*Nothing was changed"):
                            restore.check_manifest(installer, "J413AP")
                    else:
                        stderr = io.StringIO()
                        with contextlib.redirect_stderr(stderr):
                            result = restore.main(["media", "27.2", "--for", "J413AP",
                                                   "--device", "/dev/synthetic-not-a-device"])
                        self.assertEqual(result, 2)
                        self.assertIn("Couldn't read the installer package", stderr.getvalue())
                        self.assertIn("requested range", stderr.getvalue())
                    check.assert_not_called()
                    write.assert_not_called()
                self.assertEqual(wrong.reads, [])
                self.assertEqual(opener.open.call_count, 2)


if __name__ == "__main__":
    unittest.main()
