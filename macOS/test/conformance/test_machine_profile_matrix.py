"""Offline CLI preflight for conformance matrix machine selection."""
import contextlib
import importlib.util
import io
import json
from pathlib import Path
import sys
import tempfile
import unittest
from unittest import mock

SCRIPT = Path(__file__).resolve().parent / "conformance.py"
spec = importlib.util.spec_from_file_location("conformance_matrix_preflight", SCRIPT)
conformance = importlib.util.module_from_spec(spec)
spec.loader.exec_module(conformance)


class StopBeforeNetwork(Exception):
    pass


class MachineProfileMatrixTests(unittest.TestCase):
    def setUp(self):
        root = tempfile.TemporaryDirectory()
        self.addCleanup(root.cleanup)
        self.root = Path(root.name)
        self.machines = self.root / "machines"
        self.cache = self.root / "cache"

    def run_main(self, extra=()):
        # Pin/network work is deliberately unreachable in this offline test.
        argv = [str(SCRIPT), "--dry-run", "unused", "--machines", str(self.machines),
                "--cache", str(self.cache), "--distributions", "fedora", *extra]
        with mock.patch.object(sys, "argv", argv), mock.patch.object(
                conformance, "installer_pins", side_effect=StopBeforeNetwork):
            return conformance.main()

    def write_machine(self, filename, name):
        self.machines.mkdir(exist_ok=True)
        (self.machines / filename).write_text(json.dumps(
            {"name": name, "device_identifier": "apple,jfixture"}))

    def test_missing_or_empty_machine_directory_is_not_a_pass(self):
        for exists in (False, True):
            with self.subTest(exists=exists):
                if exists:
                    self.machines.mkdir()
                with self.assertRaisesRegex(SystemExit, "no machine profiles"):
                    self.run_main()
                self.assertFalse(self.cache.exists())

    def test_duplicate_machine_names_are_not_collapsed(self):
        self.write_machine("a.json", "same")
        self.write_machine("b.json", "same")
        with self.assertRaisesRegex(SystemExit, "duplicate machine name: same"):
            self.run_main()
        self.assertFalse(self.cache.exists())

    def test_blank_machine_name_is_refused(self):
        self.write_machine("blank.json", " ")
        with self.assertRaisesRegex(SystemExit, "missing machine name"):
            self.run_main()
        self.assertFalse(self.cache.exists())

    def test_digest_verification_requires_output_directory(self):
        self.write_machine("one.json", "one")
        with contextlib.redirect_stderr(io.StringIO()) as err:
            with self.assertRaises(SystemExit) as result:
                self.run_main(("--verify-digests",))
        self.assertEqual(result.exception.code, 2)
        self.assertIn("--verify-digests requires --digests", err.getvalue())
        self.assertFalse(self.cache.exists())

    def test_digest_read_or_verify_with_directory_may_continue(self):
        self.write_machine("one.json", "one")
        for extra in (("--digests", str(self.root / "digests")),
                      ("--verify-digests", "--digests", str(self.root / "digests"))):
            with self.subTest(extra=extra):
                with self.assertRaises(StopBeforeNetwork):
                    self.run_main(extra)

    def test_nonempty_explicit_subset_may_continue(self):
        self.write_machine("one.json", "one")
        with self.assertRaises(StopBeforeNetwork):
            self.run_main()
        self.assertTrue(self.cache.exists())


if __name__ == "__main__":
    unittest.main()
