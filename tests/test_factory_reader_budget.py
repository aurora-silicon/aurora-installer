# SPDX-License-Identifier: MIT
"""Factory input budgets: synthetic Bluetooth and touchscreen records only."""
import pathlib
import stat
import tempfile
import unittest
from types import SimpleNamespace
from unittest import mock

from asahi_firmware import bluetooth_cal as bt, kiwi
from test_bluetooth_cal import CAL, der, field, record
import test_kiwi as tk


def with_tag(tag):
    body = der(0x30, der(0x02, b"lCWB") + der(0x02, b"\x03\x00\x03\x00")
               + der(tag, der(0x31, field("BTBF", CAL))))
    im4p = der(0x30, der(0x16, b"IM4P") + der(0x16, b"BWCl")
               + der(0x16, b"1.0") + der(0x04, body))
    return der(0x30, der(0x16, b"IMG4") + im4p)


class FactoryBudget(unittest.TestCase):
    def test_shared_element_budget_matches_native_limit(self):
        packed = record(b"BWCl", [field("BTBF", CAL), der(0x04, b"") * 65536])
        with self.assertRaisesRegex(bt.FactoryError, "too many factory elements"):
            bt.bluetooth_calibration(packed)

    def test_exact_element_budget_and_valid_record(self):
        sample = record(b"BWCl", [field("BTBF", CAL)])
        with mock.patch.object(bt, "_element", wraps=bt._element) as element:
            self.assertEqual(bt.bluetooth_calibration(sample), CAL)
        # Native counts children, including repeated traversal, not top.
        used = element.call_count - 1
        with mock.patch.object(bt, "MAX_FACTORY_ELEMENTS", used, create=True):
            self.assertEqual(bt.bluetooth_calibration(sample), CAL)
        with mock.patch.object(bt, "MAX_FACTORY_ELEMENTS", used - 1, create=True):
            with self.assertRaisesRegex(bt.FactoryError, "too many factory elements"):
                bt.bluetooth_calibration(sample)

    def test_high_tag_continuation_boundary(self):
        self.assertEqual(bt.bluetooth_calibration(with_tag(b"\xff" + b"\x81" * 8 + b"\x01")), CAL)
        with self.assertRaisesRegex(bt.FactoryError, "factory tag exceeds"):
            bt.bluetooth_calibration(with_tag(b"\xff" + b"\x81" * 9 + b"\x01"))

    def test_input_byte_budget_before_parsing(self):
        sample = record(b"BWCl", [field("BTBF", CAL)])
        with mock.patch.object(bt, "MAX_FACTORY_BYTES", len(sample), create=True):
            self.assertEqual(bt.bluetooth_calibration(sample), CAL)
        with (mock.patch.object(bt, "MAX_FACTORY_BYTES", len(sample) - 1, create=True),
              mock.patch.object(bt, "_element", wraps=bt._element) as element):
            with self.assertRaisesRegex(bt.FactoryError, "input exceeds"):
                bt.bluetooth_calibration(sample)
            element.assert_not_called()

    def test_oversize_factory_file_is_not_opened(self):
        with tempfile.TemporaryDirectory() as tmp:
            (pathlib.Path(tmp) / "BWCl-fixture").write_bytes(b"x" * 100)
            with (mock.patch.object(bt, "MAX_FACTORY_BYTES", 99, create=True),
                  mock.patch("builtins.open", mock.mock_open(read_data=b"x" * 100)) as opened):
                self.assertEqual(bt.BluetoothCalFWCollection(tmp).files(), [])
                opened.assert_not_called()

    def test_read_is_bounded_even_if_file_grows(self):
        sample = record(b"BWCl", [field("BTBF", CAL)])
        with (mock.patch.object(bt, "MAX_FACTORY_BYTES", len(sample) - 1, create=True),
              mock.patch.object(bt.os, "listdir", return_value=["BWCl-fixture"]),
              mock.patch.object(bt.os, "stat", return_value=SimpleNamespace(
                  st_mode=stat.S_IFREG | 0o600, st_size=1)),
              mock.patch("builtins.open", mock.mock_open(read_data=sample)) as opened):
            self.assertEqual(bt.BluetoothCalFWCollection("synthetic").files(), [])
            opened().read.assert_called_once_with(len(sample))

    def test_optional_bluetooth_calibration_drops_overbudget_record(self):
        packed = record(b"BWCl", [field("BTBF", CAL), der(0x04, b"") * 65536])
        with tempfile.TemporaryDirectory() as tmp:
            (pathlib.Path(tmp) / "BWCl-fixture").write_bytes(packed)
            self.assertEqual(bt.BluetoothCalFWCollection(tmp).files(), [])


class TouchscreenBudget(tk.Workdir):
    rebuild = tk.Rebuild.rebuild

    def test_overbudget_touchscreen_keeps_previous_package(self):
        self.rebuild({tk.MEMBER: tk.image(tk.PROP), tk.FACTORY: tk.LOCAL})
        previous = self.state()
        packed = record(b"GpCD", [field("TEST", tk.UNIT), der(0x04, b"") * 65536])
        with self.assertRaises(kiwi.IM4PError):
            self.rebuild({tk.MEMBER: tk.image(tk.PROP), tk.FACTORY: packed})
        self.assertEqual(self.state(), previous)
