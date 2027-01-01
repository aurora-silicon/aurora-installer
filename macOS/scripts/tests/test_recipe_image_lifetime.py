"""A local recipe image owns its read-only source descriptor."""
import errno
import gc
import os
from pathlib import Path
import plistlib
import sys
import tempfile
import types
import unittest
from unittest import mock
import zipfile

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import speaker_tuning_recipes as recipes


class RecipeImageLifetimeTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.path = Path(temp.name) / "synthetic.zip"
        self.raw = b"ABCD"
        with zipfile.ZipFile(self.path, "w", compression=zipfile.ZIP_STORED) as archive:
            archive.writestr("BuildManifest.plist", plistlib.dumps({
                "ProductBuildVersion": "26B123",
                "BuildIdentities": [{"Manifest": {"OS": {"Info": {"Path": "image.aea"}}}}],
            }))
            archive.writestr("image.aea", self.raw)
        self.aea = types.SimpleNamespace(Archive=lambda src: src)
        self.apfs = types.SimpleNamespace(
            ROLE_SYSTEM=1, Container=lambda src: types.SimpleNamespace(
                volumes=lambda: [types.SimpleNamespace(role=1)]))

    def assert_closed(self, descriptor):
        gc.collect()
        with self.assertRaises(OSError) as result:
            os.fstat(descriptor)
        self.assertEqual(result.exception.errno, errno.EBADF)

    def test_successful_image_does_not_leak_source_descriptor(self):
        image = recipes.Image(self.apfs, self.aea, self.path, "unused", "26B123")
        descriptor = image.fd
        self.assertEqual(image.src.get(0, len(self.raw)), self.raw)
        self.assertEqual(image.zip.read("image.aea"), self.raw)
        self.assertEqual(os.fstat(descriptor).st_size, self.path.stat().st_size)
        del image
        self.assert_closed(descriptor)

    def test_failed_construction_does_not_leak_source_descriptor(self):
        actual_fstat = os.fstat
        descriptors = []

        def track_fstat(descriptor):
            descriptors.append(descriptor)
            return actual_fstat(descriptor)

        with mock.patch.object(recipes.os, "fstat", side_effect=track_fstat):
            with self.assertRaisesRegex(recipes.RecipeError, "not wrong"):
                recipes.Image(self.apfs, self.aea, self.path, "unused", "wrong")
        self.assertTrue(descriptors)
        self.assert_closed(descriptors[0])

    def test_integer_descriptor_is_not_adopted(self):
        with self.path.open("rb") as file:
            descriptor = file.fileno()
            with self.assertRaises(TypeError):
                recipes.Image(self.apfs, self.aea, descriptor, "unused", "26B123")
            self.assertEqual(os.fstat(descriptor).st_size, self.path.stat().st_size)


if __name__ == "__main__":
    unittest.main()
