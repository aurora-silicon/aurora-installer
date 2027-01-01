"""Offline argument and source-selection checks for the restore inventory generator."""
import contextlib
import importlib.util
import io
import json
from pathlib import Path
import plistlib
import tempfile
import unittest
from unittest import mock

SCRIPT = Path(__file__).resolve().parents[1] / "restore_image_firmware.py"
spec = importlib.util.spec_from_file_location("restore_inventory_inputs", SCRIPT)
inventory = importlib.util.module_from_spec(spec)
spec.loader.exec_module(inventory)


class RestoreInventoryInputsTests(unittest.TestCase):
    def setUp(self):
        work = tempfile.TemporaryDirectory()
        self.addCleanup(work.cleanup)
        self.root = Path(work.name)
        self.zip_url = "https://example.invalid/com_apple_MobileAsset_MacSoftwareUpdate/hash.zip"
        self.ipsw_url = "https://example.invalid/UniversalMac_27.2_26B123_Restore.ipsw"

    def fixture(self, url, build):
        variant, behavior, _ = inventory.layout(url)
        return plistlib.dumps({
            "ProductBuildVersion": build,
            "BuildIdentities": [{
                "Info": {"DeviceClass": "j123ap", "Variant": variant,
                         "RestoreBehavior": behavior},
                "ApChipID": "0x1234", "Manifest": {},
            }],
        })

    def run_generator(self, url, build, arguments, expect_local=True):
        data = self.fixture(url, build)
        output = io.StringIO()
        with mock.patch.object(inventory, "sealed_policy", return_value={
                "firmware": [{"sourceURL": url, "models": ["j123"]}]}), mock.patch.object(
                inventory, "remote", return_value=(data, set())) as remote, contextlib.redirect_stdout(output):
            inventory.main(arguments)
            if expect_local:
                remote.assert_not_called()
            else:
                remote.assert_called_once_with(url, inventory.layout(url)[2])
        row, = json.loads(output.getvalue())["images"]
        self.assertEqual(row["build"], build)
        self.assertEqual(row["identities"], {"j123": {"chip_id": "0x1234", "n1_images": 0}})

    def local_args(self, url, build, key):
        data = self.fixture(url, build)
        manifest, members = self.root / "manifest=local.plist", self.root / "members=local.txt"
        manifest.write_bytes(data)
        members.write_text("")
        return ["--manifest", f"{key}={manifest}", "--members", f"{key}={members}"]

    def test_hashed_mobileasset_url_can_be_used_offline(self):
        self.run_generator(self.zip_url, "26B123", self.local_args(self.zip_url, "26B123", self.zip_url))

    def test_existing_build_override_remains_offline(self):
        self.run_generator(self.ipsw_url, "26B123", self.local_args(self.ipsw_url, "26B123", "26B123"))

    def test_default_remote_path_unchanged(self):
        self.run_generator(self.zip_url, "26B123", [], expect_local=False)

    def test_malformed_or_repeated_override_fails_before_fetch(self):
        args = self.local_args(self.ipsw_url, "26B123", "26B123")
        policy = {"firmware": [{"sourceURL": self.ipsw_url, "models": ["j123"]}]}
        for option, pair in (("--manifest", args[:2]), ("--members", args[2:])):
            for malformed in ("missing-separator", "=path", "26B123="):
                with self.subTest(option=option, malformed=malformed), mock.patch.object(
                        inventory, "sealed_policy", return_value=policy), mock.patch.object(
                        inventory, "remote", side_effect=AssertionError("network")) as remote, \
                        contextlib.redirect_stderr(io.StringIO()) as error:
                    with self.assertRaises(SystemExit) as result:
                        inventory.main([option, malformed])
                    self.assertEqual(result.exception.code, 2)
                    self.assertIn(option + " requires a nonempty", error.getvalue())
                    remote.assert_not_called()
            with self.subTest(option=option, duplicate=True), mock.patch.object(
                    inventory, "sealed_policy", return_value=policy), mock.patch.object(
                    inventory, "remote", side_effect=AssertionError("network")) as remote, \
                    contextlib.redirect_stderr(io.StringIO()) as error, contextlib.redirect_stdout(io.StringIO()):
                with self.assertRaises(SystemExit) as result:
                    inventory.main(args + pair)
                self.assertEqual(result.exception.code, 2)
                self.assertIn(option + " repeats override key: 26B123", error.getvalue())
                remote.assert_not_called()

    def test_incomplete_or_unused_override_fails_before_fetch(self):
        args = self.local_args(self.ipsw_url, "26B123", "26B123")
        unknown = self.local_args(self.ipsw_url, "26B123", "unknown")
        ambiguous = args + self.local_args(self.ipsw_url, "26B123", self.ipsw_url)
        for supplied in (args[:2], args[2:], unknown, ambiguous):
            with self.subTest(supplied=supplied), mock.patch.object(
                    inventory, "sealed_policy", return_value={"firmware": [
                        {"sourceURL": self.zip_url, "models": ["j123"]},
                        {"sourceURL": self.ipsw_url, "models": ["j123"]},
                    ]}), mock.patch.object(inventory, "remote", side_effect=AssertionError("network")) as remote, \
                    contextlib.redirect_stderr(io.StringIO()):
                with self.assertRaises(SystemExit) as result:
                    inventory.main(supplied)
                self.assertEqual(result.exception.code, 2)
                remote.assert_not_called()


if __name__ == "__main__":
    unittest.main()
