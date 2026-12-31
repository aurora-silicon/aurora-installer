# SPDX-License-Identifier: MIT
"""Synthetic AEA transport range responses, without network or firmware."""
import contextlib
import http.client
import pathlib
import sys
import unittest
from unittest import mock

ROOT = pathlib.Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
from asahi_firmware import aea_ro  # noqa: E402

URL = "https://updates.cdn-apple.com/synthetic.ipsw"


class Response:
    def __init__(self, headers, data=b"DATA", status=206):
        self.headers, self.data, self.status = headers, data, status
        self.reads = []
        self.will_close = False

    def __enter__(self):
        return self

    def __exit__(self, *exc):
        pass

    def isclosed(self):
        return True

    def read(self, limit):
        self.reads.append(limit)
        if isinstance(self.data, Exception):
            raise self.data
        return self.data[:limit]


@contextlib.contextmanager
def transport(responses, pooled):
    calls = mock.Mock(side_effect=responses)
    if pooled:
        connection = mock.Mock()
        pool = mock.Mock()
        pool.send.side_effect = lambda *a, **kw: (connection, calls())
        with mock.patch.object(aea_ro, "_has_proxy", return_value=False), \
                mock.patch.object(aea_ro, "_HTTPSPool", return_value=pool):
            ranges = aea_ro.Ranges(URL, size=16)
        try:
            yield ranges, calls, pool
        finally:
            ranges.close()
    else:
        ranges = aea_ro.Ranges(URL, size=16, opener=calls)
        try:
            yield ranges, calls, None
        finally:
            ranges.close()


class ExactRanges(unittest.TestCase):
    def test_equivalent_range_headers_are_accepted_on_first_attempt(self):
        for pooled in (False, True):
            for headers in (
                {"Content-Range": "bytes 4-7/16"},
                {"Content-Range": " BYTES 0004-0007/0016\t"},
                {"content-range": "bytes 004-007/016", "content-encoding": " IDENTITY "},
            ):
                with self.subTest(pooled=pooled, headers=headers):
                    response = Response(headers)
                    with transport([response] * 3, pooled) as (ranges, calls, pool):
                        self.assertEqual(ranges.get(4, 4), b"DATA")
                        self.assertEqual(ranges.fetched, 4)
                        self.assertEqual(calls.call_count, 1)
                        self.assertEqual(response.reads, [5])
                        if pool is not None:
                            pool.release.assert_called_once()

    def test_wrong_range_or_nonidentity_encoding_never_reads_body(self):
        for pooled in (False, True):
            for status, headers in (
                (200, {"Content-Range": "bytes 4-7/16"}),
                (206, {"Content-Range": "bytes 0000-0003/0016"}),
                (206, {"Content-Range": "bytes 0004-0007/0017"}),
                (206, {"Content-Range": "bytes 0004-0016/0016"}),
                (206, {"Content-Range": "bytes 7-4/16"}),
                (206, {"Content-Range": "bytes +4-7/16"}),
                (206, {"Content-Range": "bytes 4-7/*"}),
                (206, {"Content-Range": "bytes ٤-٧/١٦"}),
                (206, {"Content-Range": "bytes 4-7/16", "Content-Encoding": "gzip"}),
                (206, {"Content-Range": "bytes 4-7/16", "Content-Encoding": ""}),
                (206, {"Content-Range": "bytes 4-7/16", "Content-Encoding": "identity, gzip"}),
                (206, {}),
            ):
                with self.subTest(pooled=pooled, status=status, headers=headers):
                    response = Response(headers, status=status)
                    with transport([response] * 3, pooled) as (ranges, calls, pool):
                        with self.assertRaises(aea_ro.AeaUnavailable):
                            ranges.get(4, 4)
                        self.assertEqual(ranges.fetched, 0)
                        self.assertEqual(calls.call_count, 3)
                        self.assertEqual(response.reads, [])
                        if pool is not None:
                            pool.release.assert_not_called()

    def test_short_or_oversized_body_remains_unavailable(self):
        for pooled in (False, True):
            for data in (b"DAT", b"DATAX"):
                with self.subTest(pooled=pooled, data=data):
                    response = Response({"Content-Range": "bytes 4-7/16"}, data)
                    with transport([response] * 3, pooled) as (ranges, calls, pool):
                        with self.assertRaises(aea_ro.AeaUnavailable):
                            ranges.get(4, 4)
                        self.assertEqual(ranges.fetched, 0)
                        self.assertEqual(response.reads, [5, 5, 5])
                        if pool is not None:
                            pool.release.assert_not_called()

    def test_cut_transfer_is_retried_then_counts_only_success(self):
        for pooled in (False, True):
            with self.subTest(pooled=pooled):
                headers = {"Content-Range": "BYTES 0004-0007/0016"}
                cut = Response(headers, http.client.IncompleteRead(b"DA", 2))
                good = Response(headers)
                with transport([cut, good, good], pooled) as (ranges, calls, pool):
                    self.assertEqual(ranges.get(4, 4), b"DATA")
                    self.assertEqual(ranges.fetched, 4)
                    self.assertEqual(calls.call_count, 2)
                    self.assertEqual(cut.reads, [5])
                    self.assertEqual(good.reads, [5])

    def test_interrupt_is_not_retried(self):
        for pooled in (False, True):
            with self.subTest(pooled=pooled):
                with transport([KeyboardInterrupt()], pooled) as (ranges, calls, pool):
                    with self.assertRaises(KeyboardInterrupt):
                        ranges.get(4, 4)
                    self.assertEqual(calls.call_count, 1)
                    self.assertEqual(ranges.fetched, 0)


if __name__ == "__main__":
    unittest.main()
