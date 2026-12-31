# SPDX-License-Identifier: MIT
"""Synthetic Apple catalog fallback, no network or device operations."""
import json
import pathlib
import plistlib
import tempfile
import unittest
from unittest import mock

from test_restore import ar, catalog, PRODUCTS


FIRST, SECOND, THIRD = ("https://example.invalid/first", "https://example.invalid/second",
                        "https://example.invalid/third")
TRUNCATED_XML = b'<?xml version="1.0"?><plist version="1.0"><dict><key>Products</key>'


class CatalogFallback(unittest.TestCase):
    def load(self, replies, cache):
        calls = []

        def get(url):
            calls.append(url)
            reply = replies[url]
            if isinstance(reply, Exception):
                raise reply
            return reply

        with mock.patch.object(ar, "CATALOGS", [FIRST, SECOND, THIRD]):
            record = ar.load_catalog(refresh=True, get=get, cache=cache)
        return record, calls

    def test_malformed_newest_catalog_falls_back(self):
        good, get = catalog(PRODUCTS[:1])
        dist = "https://swcdn.example/p1/p1.English.dist"
        with tempfile.TemporaryDirectory() as tmp:
            record, calls = self.load({FIRST: b"<html>not a catalog</html>",
                                       SECOND: good, dist: get(dist)}, tmp)
            self.assertEqual(record["catalog"], SECOND)
            self.assertEqual(record["installers"][0]["build"], "24H232")
            self.assertEqual(calls, [FIRST, SECOND, dist])
            self.assertEqual(json.loads((pathlib.Path(tmp) / "installers.json").read_text()), record)

    def test_truncated_xml_catalog_falls_back(self):
        good, get = catalog(PRODUCTS[:1])
        dist = "https://swcdn.example/p1/p1.English.dist"
        with tempfile.TemporaryDirectory() as tmp:
            record, calls = self.load({FIRST: TRUNCATED_XML,
                                       SECOND: good, dist: get(dist)}, tmp)
            self.assertEqual(record["catalog"], SECOND)
            self.assertEqual(record["installers"][0]["build"], "24H232")
            self.assertEqual(calls, [FIRST, SECOND, dist])
            self.assertEqual(json.loads((pathlib.Path(tmp) / "installers.json").read_text()), record)

    def test_all_failed_with_truncated_xml_keeps_previous_cache(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = pathlib.Path(tmp) / "installers.json"
            path.write_bytes(b"previous cache")
            with self.assertRaises(ar.Refusal) as error:
                self.load({FIRST: TRUNCATED_XML, SECOND: OSError("connection reset"),
                           THIRD: plistlib.dumps({"Products": {}})}, tmp)
            text = str(error.exception)
            for fragment in (FIRST, "isn't a property list", SECOND, "connection reset",
                             THIRD, "no full installers"):
                self.assertIn(fragment, text)
            self.assertEqual(path.read_bytes(), b"previous cache")

    def test_failed_distribution_never_caches_partial_catalog(self):
        first, get = catalog(PRODUCTS[:2])
        second, get2 = catalog(PRODUCTS[2:3])
        d1, d2, d3 = [f"https://swcdn.example/p{i}/p{i}.English.dist" for i in (1, 2, 3)]
        with tempfile.TemporaryDirectory() as tmp:
            record, calls = self.load({FIRST: first, d1: get(d1),
                                       d2: OSError("temporary reset"), SECOND: second,
                                       d3: get2(d3)}, tmp)
            self.assertEqual(record["catalog"], SECOND)
            self.assertEqual([i["build"] for i in record["installers"]], ["25G342"])
            self.assertCountEqual(calls, [FIRST, d1, d2, SECOND, d3])
            self.assertEqual(json.loads((pathlib.Path(tmp) / "installers.json").read_text()), record)

    def test_valid_plist_wrong_shape_is_a_refusal(self):
        good, get = catalog(PRODUCTS[:1])
        for value in ([], {"Products": []}, {"Products": {"p": 4}}):
            with self.subTest(value=value):
                with self.assertRaises(ar.Refusal):
                    ar.parse_catalog(plistlib.dumps(value), get)
        original = plistlib.loads(good)
        for size in (False, -1, "not a size"):
            with self.subTest(size=size):
                value = plistlib.loads(good)
                value["Products"]["p1"]["Packages"][1]["Size"] = size
                with self.assertRaises(ar.Refusal):
                    ar.parse_catalog(plistlib.dumps(value), get)
        for field, bad in (("Distributions", {"English": 123}), ("PostDate", "bad")):
            with self.subTest(field=field):
                value = plistlib.loads(good)
                value["Products"]["p1"][field] = bad
                with self.assertRaises(ar.Refusal):
                    ar.parse_catalog(plistlib.dumps(value), get)
        original["Products"]["p1"]["Packages"][1]["Size"] = "15000000000"
        self.assertEqual(ar.parse_catalog(plistlib.dumps(original), get)[0]["size"], 15 * 10**9)

    def test_invalid_distribution_version_is_a_refusal(self):
        good, get = catalog(PRODUCTS[:1])
        def bad_version(url):
            return get(url).replace(b"15.8.2", b"unknown")
        with self.assertRaisesRegex(ar.Refusal, "invalid version"):
            ar.parse_catalog(good, bad_version)

    def test_all_failed_catalogs_report_each_and_keep_existing_cache(self):
        first = plistlib.dumps({"Products": []})
        second, _ = catalog(PRODUCTS[:1])
        dist = "https://swcdn.example/p1/p1.English.dist"
        with tempfile.TemporaryDirectory() as tmp:
            path = pathlib.Path(tmp) / "installers.json"
            path.write_bytes(b"previous cache")
            with self.assertRaises(ar.Refusal) as error:
                self.load({FIRST: first, SECOND: second, dist: OSError("connection reset"),
                           THIRD: plistlib.dumps({"Products": {}})}, tmp)
            text = str(error.exception)
            for fragment in (FIRST, "invalid Products", SECOND, "connection reset", THIRD,
                             "no full installers"):
                self.assertIn(fragment, text)
            self.assertEqual(path.read_bytes(), b"previous cache")

    def test_healthy_first_catalog_never_uses_fallback(self):
        good, get = catalog(PRODUCTS[:1])
        dist = "https://swcdn.example/p1/p1.English.dist"
        with tempfile.TemporaryDirectory() as tmp:
            record, calls = self.load({FIRST: good, dist: get(dist)}, tmp)
            self.assertEqual(record["catalog"], FIRST)
            self.assertEqual(calls, [FIRST, dist])
