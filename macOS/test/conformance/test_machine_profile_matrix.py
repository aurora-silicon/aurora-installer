"""Offline CLI preflight for conformance matrix machine selection."""
import contextlib
import hashlib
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

    def test_esp_cache_is_specific_to_requested_machine_members(self):
        # Exercise real main() and esp_archive() across machine selections of
        # one synthetic payload, stopping at the first Stage 2 read in each run.
        contents = {
            "esp/aurora/stage1.bin": b"stage1",
            "esp/m1n1/boot-jfixture1.bin": b"stage2-one",
            "esp/m1n1/boot-jfixture2.bin": b"stage2-two",
        }
        remote = mock.Mock()
        remote.members.return_value = {name: name for name in contents}
        remote.extract.side_effect = contents.__getitem__
        metadata = b"metadata"
        model = {
            "status": "enabled", "deviceIdentifier": "apple,jfixture1",
            "payloadDigest": "sha256:" + "a" * 64,
            "payloadArtifact": {"sourceURL": "https://example.invalid/payload.zip",
                                "fileName": "payload.zip", "sizeBytes": 32},
            "metadataArtifact": {"sourceURL": "https://example.invalid/metadata.json"},
            "metadataDigest": "sha256:" + hashlib.sha256(metadata).hexdigest(),
        }
        self.machines.mkdir()
        machine_path = self.machines / "one.json"

        class ReadStage2(Exception):
            pass

        def run(board, expected):
            machine_path.write_text(json.dumps({"name": "test", "device_identifier": "apple," + board}))
            argv = [str(SCRIPT), "--dry-run", "unused", "--machines", str(self.machines),
                    "--cache", str(self.cache), "--distributions", "fedora"]
            with mock.patch.object(sys, "argv", argv), mock.patch.object(
                    conformance, "installer_pins", return_value={"aura": "a", "aura_stage2": "a"}), mock.patch.object(
                    conformance, "aura_labels", return_value=["test"]), mock.patch.object(
                    conformance, "stage2_aura_labels", return_value=["test"]), mock.patch.object(
                    conformance, "load_catalog", return_value=({"models": [model]}, True)), mock.patch.object(
                    conformance, "fetch", return_value=metadata), mock.patch.object(
                    conformance, "RemoteZip", return_value=remote), mock.patch.object(
                    conformance, "stage2_contents", side_effect=ReadStage2) as stage2:
                with self.assertRaises(ReadStage2):
                    conformance.main()
                stage2.assert_called_once_with(expected)

        run("jfixture1", b"stage2-one")
        run("jfixture2", b"stage2-two")
        extracted = remote.extract.call_count
        run("jfixture1", b"stage2-one")
        self.assertEqual(remote.extract.call_count, extracted,
                         "the same member selection should reuse its fixture")

    def test_nonempty_explicit_subset_may_continue(self):
        self.write_machine("one.json", "one")
        with self.assertRaises(StopBeforeNetwork):
            self.run_main()
        self.assertTrue(self.cache.exists())


if __name__ == "__main__":
    unittest.main()
