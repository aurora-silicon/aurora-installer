import importlib.util
import os
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch


source = Path(__file__).resolve().parents[1] / "check_installer_names.py"
spec = importlib.util.spec_from_file_location("installer_names", source)
guard = importlib.util.module_from_spec(spec)
spec.loader.exec_module(guard)


class InstallerNamesTests(unittest.TestCase):
    def test_new_name_even_in_an_existing_flavour_file(self):
        path = "Sources/Flavour.swift"
        old = b"case omarchy"
        for added in (b"OmarchyWidget", b"omarchy_widget", b"newOMARCHY", b"OmArChY", b"omarchy"):
            self.assertEqual(list(guard.violations(path, old, old + b" " + added, {})),
                             [added.decode()])

    def test_binary_path_and_removed_or_unchanged_names(self):
        self.assertEqual(list(guard.violations("OmarchyWidget.bin", None, b"\0", {})), ["<path>"])
        old = b"case omarchy"
        for new in (old, b"case aurora"):
            self.assertFalse(list(guard.violations("Menu.swift", old, new, {})))

    def test_review_is_scoped_by_path_spelling_and_count(self):
        for group in "BCD":
            allowed = guard.exceptions(["\t".join([group, "Test.swift", "Omarchy", "1"])])
            self.assertFalse(list(guard.violations("Test.swift", None, b"Omarchy", allowed)))
            self.assertTrue(list(guard.violations("Other.swift", None, b"Omarchy", allowed)))
            self.assertTrue(list(guard.violations("Test.swift", None, b"Omarchy Omarchy", allowed)))
            self.assertTrue(list(guard.violations("Test.swift", None, b"OmarchyApp", allowed)))
        with self.assertRaises(ValueError):
            guard.exceptions(["\t".join(["A", "Test.swift", "OmarchyApp", "1"])])

    def test_uninitialized_submodule_updates_still_check_paths_and_replacements(self):
        # Keep a local hook's Git directory and index out of this fixture.
        env = {k: v for k, v in os.environ.items() if not k.startswith("GIT_")}
        with tempfile.TemporaryDirectory() as directory, patch.dict(os.environ, env, clear=True), \
                patch.object(guard, "ROOT", Path(directory)):
            guard.git("init", "-q")
            policy = guard.ROOT / guard.POLICY
            policy.parent.mkdir(parents=True)
            policy.write_text("")

            def pin(path, version):
                # Compute an object ID without putting the object in this repository.
                oid = subprocess.check_output(["git", "hash-object", "--stdin"],
                                              cwd=directory, input=version).strip().decode()
                guard.git("update-index", "--add", "--cacheinfo", f"160000,{oid},{path}")
                return guard.git("write-tree").strip().decode()

            old = pin("aura", b"before")
            new = pin("aura", b"after")
            self.assertEqual(guard.check(old, new), 0)
            renamed = pin("vendor/OmarchyWidget", b"after")
            with patch("builtins.print") as report:
                self.assertEqual(guard.check(new, renamed), 1)
                self.assertIn("<path>", report.call_args.args[0])
            (guard.ROOT / "aura").write_text("OmarchyApp")
            guard.git("add", "--", "aura")
            replacement = guard.git("write-tree").strip().decode()
            with patch("builtins.print") as report:
                self.assertEqual(guard.check(renamed, replacement), 1)
                self.assertIn("OmarchyApp", report.call_args.args[0])
