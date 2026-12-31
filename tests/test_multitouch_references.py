# SPDX-License-Identifier: MIT
"""Nested firmware property references must preserve their decoded bytes."""
import pathlib
import struct
import sys
import unittest
from unittest import mock

ROOT = pathlib.Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
from asahi_firmware import multitouch  # noqa: E402
from asahi_firmware.img4 import IM4PError  # noqa: E402


class MultitouchReferences(unittest.TestCase):
    def test_nested_references_preserve_repeated_touchbar_payload(self):
        xml = b'''<dict>
            <key>shared</key><data ID="payload">AQID</data>
            <key>C1FB0001</key><array>
                <dict ID="config"><key>Type</key><string>Config</string>
                    <key>Config</key><dict><key>SPI Config</key><dict>
                        <key>Init Payload</key><data IDREF="payload"/>
                    </dict></dict>
                </dict>
                <dict IDREF="config"/>
            </array>
        </dict>'''
        records = multitouch.load_plist_xml(xml)["C1FB0001"]
        self.assertEqual(records[0], records[1])
        self.assertEqual(records[1]["Config"]["SPI Config"]["Init Payload"], b"\x01\x02\x03")
        command = struct.pack("<II", multitouch.LOAD_COMMAND_INIT_PAYLOAD, 3) + b"\x01\x02\x03\x00"
        self.assertEqual(multitouch.plist_to_bin_touchbar(records), b"Z2FW\x01\x00\x00\x00" + command * 2)
        # Decoded aliases must be independent containers: trackpad conversion
        # mutates its interface configuration in place.
        records[1]["Config"]["SPI Config"]["Init Payload"] = b"different"
        self.assertEqual(records[0]["Config"]["SPI Config"]["Init Payload"], b"\x01\x02\x03")

    def test_scalar_refs_and_original_values(self):
        xml = b'''<dict><key>x</key><data ID="p">AQID</data>
            <key>number</key><integer>23</integer>
            <key>y</key><data IDREF="p"/><key>bool</key><false/></dict>'''
        self.assertEqual(multitouch.load_plist_xml(xml),
                         {"x": b"\x01\x02\x03", "y": b"\x01\x02\x03", "number": 23, "bool": False})

    def test_invalid_references_raise_typed_firmware_error(self):
        for xml in (
            b'<dict><key>x</key><data IDREF="missing"/></dict>',
            b'<dict><key>x</key><integer ID="n">1</integer><key>y</key><string IDREF="n"/></dict>',
            b'<dict ID="loop"><key>x</key><dict IDREF="loop"/></dict>',
            b'<dict><key>x</key><integer ID="n">1</integer><key>y</key><integer ID="n">2</integer></dict>',
            b'<dict><key>x</key><array ID="a"/><key>y</key><array IDREF="a"><integer>1</integer></array></dict>',
        ):
            with self.subTest(xml=xml), self.assertRaises(IM4PError):
                multitouch.load_plist_xml(xml)

    def test_reference_expansion_budget(self):
        xml = b'''<dict><key>a</key><array ID="a"><integer>1</integer><integer>2</integer></array>
            <key>b</key><array IDREF="a"/><key>c</key><array IDREF="a"/></dict>'''
        self.assertEqual(multitouch.load_plist_xml(xml), {"a": [1, 2], "b": [1, 2], "c": [1, 2]})
        for limit, value in (("MAX_PLIST_NODES", 12), ("MAX_EXPANDED_PLIST_XML", 100)):
            with self.subTest(limit=limit), mock.patch.object(multitouch, limit, value, create=True):
                with self.assertRaises(IM4PError):
                    multitouch.load_plist_xml(xml)

    def test_nested_aliases_count_toward_expanded_depth(self):
        # The original XML is shallow, but each alias nests the earlier one.
        xml = b'''<dict><key>a</key><array ID="a"><integer>1</integer></array>
            <key>b</key><array ID="b"><array IDREF="a"/></array>
            <key>c</key><array ID="c"><array IDREF="b"/></array></dict>'''
        self.assertEqual(multitouch.load_plist_xml(xml)["c"], [[[1]]])
        with mock.patch.object(multitouch, "MAX_PLIST_DEPTH", 4, create=True):
            with self.assertRaises(IM4PError):
                multitouch.load_plist_xml(xml)


if __name__ == "__main__":
    unittest.main()
