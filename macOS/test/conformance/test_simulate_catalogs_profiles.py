"""Conformance catalog simulation must cover the same selectable profiles."""
import contextlib
import importlib.util
import io
import json
from pathlib import Path
import sys
import tempfile
import unittest
from unittest import mock

SCRIPT = Path(__file__).resolve().parent / "simulate-catalogs.py"
spec = importlib.util.spec_from_file_location("simulate_catalogs_profiles", SCRIPT)
simulation = importlib.util.module_from_spec(spec)
spec.loader.exec_module(simulation)


class SimulatedCatalogProfileTests(unittest.TestCase):
    def simulate(self, extra):
        with tempfile.TemporaryDirectory() as directory:
            output = Path(directory) / "out"
            cache = Path(directory) / "cache"
            argv = [str(SCRIPT), "--cache", str(cache), "--output", str(output), *extra]
            def load_catalog(_source, profile, _cache):
                return ({"sequence": 1, "models": [{
                    "deviceIdentifier": "apple,j123", "status": "enabled",
                    "installationProfile": profile,
                    "metadataArtifact": {"sourceURL": "https://example.invalid/metadata"},
                }]}, True)

            metadata = json.dumps({"os_list": [{"aurora_stage1": {"qualified_machines": {}}}]}).encode()
            # Exercise real simulation selection/output; catalog fetch and
            # throwaway-key work are mocked, with no network or signing.
            with mock.patch.object(sys, "argv", argv), mock.patch.object(
                    simulation.conformance, "load_catalog", side_effect=load_catalog) as loader, mock.patch.object(
                    simulation.conformance, "fetch", return_value=metadata), mock.patch.object(
                    simulation.subprocess, "run", return_value=mock.Mock(stdout=bytes(44))), \
                    contextlib.redirect_stdout(io.StringIO()):
                simulation.main()
            profiles = [call.args[1] for call in loader.call_args_list]
            catalogs = {path.parent.name: json.loads(path.read_text())
                        for path in output.glob("*/catalog.json")}
            self.assertEqual(set(catalogs), set(profiles))
            for profile, doc in catalogs.items():
                self.assertEqual(doc["models"][0]["installationProfile"], profile)
                self.assertEqual(doc["sequence"], 2)
                self.assertTrue((output / profile / "metadata.json").exists())
            return profiles

    def test_default_profiles_remain_unchanged(self):
        self.assertEqual(self.simulate([]), [
            f"{distro}-{desktop}" for distro in ("fedora", "arch", "nixos")
            for desktop in ("gnome", "kde", "minimal")])

    def test_selected_nonlegacy_profiles_use_each_distro_desktop_set(self):
        self.assertEqual(self.simulate(["--distributions", "debian", "ubuntu", "omarchy", "ubuntu"]), [
            "debian-gnome", "debian-kde", "debian-minimal",
            "ubuntu-gnome", "ubuntu-minimal", "omarchy-hyprland"])


if __name__ == "__main__":
    unittest.main()
