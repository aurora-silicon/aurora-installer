"""A split payload's verified digest should be reused, not read a second time."""
import hashlib
import importlib.util
from pathlib import Path
import tempfile
import unittest
from unittest import mock

SCRIPT = Path(__file__).resolve().parents[1] / "make-unsigned-catalog.py"
spec = importlib.util.spec_from_file_location("catalog_payload_hash", SCRIPT)
catalog = importlib.util.module_from_spec(spec)
spec.loader.exec_module(catalog)


class PayloadHashOnceTests(unittest.TestCase):
    def setUp(self):
        work = tempfile.TemporaryDirectory()
        self.addCleanup(work.cleanup)
        self.assets = Path(work.name)
        self.payload = self.assets / "payload.zip"
        self.metadata = self.assets / "metadata.json"
        self.inputs = {
            "device_identifiers": ["apple,j123", "apple,j124"],
            "payload_name": self.payload.name, "metadata_name": self.metadata.name,
            "asahi_installer_tag": "v1.0.0", "asahi_installer_revision": "a" * 40,
            "asahi_installer_data_revision": "b" * 40, "downstream_revision": "c" * 40,
            "evidence_revision": "synthetic",
        }
        self.data = b"synthetic payload bytes"
        self.payload.write_bytes(self.data)
        self.metadata.write_bytes(b"synthetic metadata")

    def split(self, second=None):
        first = self.data[:10]
        second = self.data[10:] if second is None else second
        for index, content in enumerate((first, second)):
            self.payload.with_name(f"{self.payload.name}.part{index:02d}").write_bytes(content)
        return (first, second)

    def check_group(self):
        with mock.patch.object(catalog, "digest", wraps=catalog.digest) as digest:
            models, count = catalog.model_group(self.inputs, self.inputs,
                                                self.assets, "https://example.invalid")
        self.assertEqual(digest.call_args_list.count(mock.call(self.payload)), 1)
        self.assertEqual(digest.call_args_list.count(mock.call(self.metadata)), 1)
        self.assertEqual(len(models), 2)
        for model in models:
            self.assertEqual(model["payloadDigest"], "sha256:" + hashlib.sha256(self.data).hexdigest())
            self.assertEqual(model["payloadArtifact"]["sizeBytes"], len(self.data))
        return models, count

    def test_split_payload_is_hashed_once_after_independent_part_digest(self):
        parts = self.split()
        models, count = self.check_group()
        self.assertEqual(count, 2)
        for model in models:
            records = model["payloadArtifact"]["parts"]
            self.assertEqual([r["sha256"] for r in records],
                             ["sha256:" + hashlib.sha256(part).hexdigest() for part in parts])
            self.assertEqual([r["sizeBytes"] for r in records], [len(part) for part in parts])

    def test_unsplit_payload_is_still_hashed_once(self):
        models, count = self.check_group()
        self.assertEqual(count, 0)
        self.assertNotIn("parts", models[0]["payloadArtifact"])

    def test_mismatching_same_length_parts_are_still_rejected(self):
        self.split(second=b"x" * len(self.data[10:]))
        with mock.patch.object(catalog, "digest", wraps=catalog.digest) as digest:
            with self.assertRaisesRegex(SystemExit, "payload parts do not concatenate"):
                catalog.model_group(self.inputs, self.inputs, self.assets, "https://example.invalid")
        self.assertEqual(digest.call_args_list.count(mock.call(self.payload)), 1)


if __name__ == "__main__":
    unittest.main()
