"""Offline conformance distro parity diagnostics and comparison request bounds."""
import importlib.util
import json
from pathlib import Path
import unittest
from unittest import mock

SCRIPT = Path(__file__).resolve().parent / "conformance.py"
spec = importlib.util.spec_from_file_location("conformance_distro_parity", SCRIPT)
conformance = importlib.util.module_from_spec(spec)
spec.loader.exec_module(conformance)


class DistroParityTests(unittest.TestCase):
    first = "1" * 40
    second = "2" * 40

    def sources(self, first, second):
        return {"arch": {"kernel": first, "aura": "same", "u_boot": "same"},
                "fedora": {"kernel": second, "aura": "same", "u_boot": "same"}}

    def compare(self, forward, reverse):
        base = "https://api.github.com/repos/aurora-silicon/linux/compare/"
        replies = {base + self.first + "..." + self.second: forward,
                   base + self.second + "..." + self.first: reverse}

        def fetch(url, _cache, _headers):
            return json.dumps(replies[url.split("?")[0]]).encode()

        with mock.patch.object(conformance, "fetch", side_effect=fetch) as request, mock.patch.object(
                conformance, "github_headers", return_value={}):
            result = conformance.distro_parity(self.sources(self.first, self.second), "unused")
        return result, request.call_args_list

    def test_divergent_pins_are_not_mislabeled_as_older(self):
        result, _ = self.compare(
            {"status": "diverged", "behind_by": 3, "ahead_by": 5},
            {"status": "diverged", "behind_by": 5, "ahead_by": 3})
        self.assertEqual(result["lagging"], {
            "arch": "kernel 111111111111 diverges from fedora 222222222222 (3 commits here, 5 there)",
            "fedora": "kernel 222222222222 diverges from arch 111111111111 (5 commits here, 3 there)",
        })

    def test_ancestor_pin_is_still_reported_only_one_way(self):
        result, _ = self.compare(
            {"status": "ahead", "behind_by": 0, "ahead_by": 4},
            {"status": "behind", "behind_by": 4, "ahead_by": 0})
        self.assertEqual(result["lagging"], {
            "arch": "kernel 111111111111 is 4 commits behind fedora 222222222222",
        })

    def test_comparison_requests_only_need_one_commit(self):
        _, requests = self.compare(
            {"status": "ahead", "behind_by": 0, "ahead_by": 4},
            {"status": "behind", "behind_by": 4, "ahead_by": 0})
        self.assertEqual(len(requests), 2)
        self.assertTrue(all(call.args[0].endswith("?per_page=1") for call in requests))

    def test_equal_pins_need_no_comparison(self):
        with mock.patch.object(conformance, "fetch", side_effect=AssertionError("network")) as request:
            result = conformance.distro_parity(self.sources(self.first, self.first), "unused")
        self.assertEqual(result, {"lagging": {}})
        request.assert_not_called()


if __name__ == "__main__":
    unittest.main()
