import importlib.util
from pathlib import Path
import unittest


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
