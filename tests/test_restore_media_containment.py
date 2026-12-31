# SPDX-License-Identifier: MIT
"""Installer media payload containment: synthetic app trees only, no disks."""
import os
import pathlib
import stat
import tempfile
from types import SimpleNamespace
import unittest
from unittest import mock

from test_installer_media import APP, im, odc, payload_entries, pbzx
from test_restore import ar


def app_tree(extra):
    base = f"./Applications/{APP}"
    return im.app_entries(im.cpio_odc(odc(
        payload_entries() + [(f"{base}/{name}", mode, body)
                             for name, mode, body in extra])))


class MediaContainment(unittest.TestCase):
    def test_invalid_app_trees_are_refused_during_preflight(self):
        f, l = stat.S_IFREG | 0o644, stat.S_IFLNK | 0o777
        cases = [
            [("Contents/Alias", l, b"/tmp/example")],
            [("Contents/Alias", l, b"../../example")],
            [("Contents/Alias", l, b"."), ("Contents/Alias/file", f, b"x")],
            [("Contents/Alias/file", f, b"x"), ("Contents/Alias", l, b".")],
            [("Contents/Alias", l, b"."), ("Contents/alias/file", f, b"x")],
            [("Contents/Alias", f, b"x"), ("Contents/Alias/file", f, b"y")],
            [("Contents/SharedSupport", l, b"Resources")],
            [("Contents/SharedSupport/SharedSupport.dmg", l, b"file")],
            [("Contents/SharedSupport", f, b"x")],
            [("Contents/Foo", f, b"x"), ("Contents/foo", f, b"y")],
            [("Contents/caf\u00e9", f, b"x"), ("Contents/cafe\u0301", f, b"y")],
            [("Contents/Alias", l, b"."), ("Contents/Other", l, b"Alias/../..")],
            [("Contents/Alias", l, b"Other"), ("Contents/Other", l, b"Alias")],
            [("Contents/Alias", l, b"")],
            [("Contents/Alias", l, b"bad\0target")],
            [("Contents/Alias", l, b"x" * 4097)],
        ]
        for extra in cases:
            with self.subTest(extra=extra):
                with self.assertRaisesRegex(im.Refusal, "unsafe app path"):
                    app_tree(extra)

    def test_legitimate_relative_framework_aliases(self):
        d, f, l = stat.S_IFDIR | 0o755, stat.S_IFREG | 0o644, stat.S_IFLNK | 0o777
        app, entries = app_tree([
            ("Contents/Frameworks/Example.framework/Versions/A/Resources/data", f, b"data"),
            ("Contents/Frameworks/Example.framework/Versions/Current", l, b"A"),
            ("Contents/Frameworks/Example.framework/Resources", l, b"Versions/Current/Resources"),
            ("Contents/SharedSupport", d, b""),
            ("Contents/Resources/other", l, b"../MacOS/InstallAssistant"),
        ])
        with tempfile.TemporaryDirectory() as tmp:
            entries = [(p, m, os.getuid(), os.getgid(), t, b)
                       for p, m, _u, _g, t, b in entries]
            im.extract(entries, tmp)
            root = pathlib.Path(tmp) / app / "Contents"
            self.assertEqual((root / "Frameworks/Example.framework/Resources/data").read_bytes(), b"data")
            self.assertEqual((root / "Resources/other").read_bytes(),
                             (root / "MacOS/InstallAssistant").read_bytes())

    def test_direct_write_media_refuses_before_disk_inspection(self):
        entries = [([APP, "Contents", "SharedSupport"], stat.S_IFLNK | 0o777,
                    0, 0, 0, b"Resources")]
        # No disk lookup is permitted even in the baseline run.
        with mock.patch.object(im, "disk_path", side_effect=AssertionError("disk lookup")) as lookup:
            with self.assertRaisesRegex(im.Refusal, "unsafe app path"):
                im.write_media({"size": 32 * 10**9}, None, {}, APP, entries, {}, {})
            lookup.assert_not_called()

    def test_cmd_media_rejects_before_any_device_or_write_check(self):
        payload = pbzx(odc(payload_entries() + [
            (f"./Applications/{APP}/Contents/SharedSupport", 0o120777, b"Resources")]))
        args = SimpleNamespace(target="J700AP", refresh=False, cache=None,
                               version="27.2.1", older=False, device="/dev/fixture")
        with (mock.patch.object(ar, "load_catalog", return_value={"installers": []}),
              mock.patch.object(ar, "pick", return_value={"current": True}),
              mock.patch.object(ar, "media_source", return_value=(None, {"Payload": {}})),
              mock.patch.object(im, "read_member", return_value=payload),
              mock.patch.object(im, "boot_files", side_effect=AssertionError("boot files")) as boot,
              mock.patch.object(im, "check_device", side_effect=AssertionError("disk check")) as check,
              mock.patch.object(im, "write_media", side_effect=AssertionError("disk write")) as write):
            with self.assertRaisesRegex(im.Refusal, "unsafe app path"):
                ar.cmd_media(args)
            boot.assert_not_called()
            check.assert_not_called()
            write.assert_not_called()

    def test_extractor_refuses_existing_link_before_writing(self):
        with tempfile.TemporaryDirectory() as tmp:
            base = pathlib.Path(tmp)
            dest = base / "media"
            outside = base / "outside"
            outside.mkdir()
            sentinel = outside / "fixture"
            sentinel.write_bytes(b"unchanged")
            (dest / APP).mkdir(parents=True)
            (dest / APP / "Alias").symlink_to(outside, target_is_directory=True)
            entry = ([APP, "Alias", "fixture"], stat.S_IFREG | 0o644,
                     os.getuid(), os.getgid(), 0, b"new")
            with self.assertRaisesRegex(im.Refusal, "a write would follow a link"):
                im.extract([entry], dest)
            self.assertEqual(sentinel.read_bytes(), b"unchanged")

    def test_generated_shared_support_write_refuses_existing_link(self):
        with tempfile.TemporaryDirectory() as tmp:
            base = pathlib.Path(tmp)
            dest = base / "media"
            outside = base / "outside"
            outside.mkdir()
            (dest / APP / "Contents").mkdir(parents=True)
            (dest / APP / "Contents/SharedSupport").symlink_to(
                outside, target_is_directory=True)
            with mock.patch.object(im, "stream", side_effect=AssertionError("stream write")) as stream:
                with self.assertRaisesRegex(im.Refusal, "a write would follow a link"):
                    im.populate(dest, APP, [], {}, {}, {}, None, progress=lambda _s: None)
                stream.assert_not_called()
            self.assertEqual(list(outside.iterdir()), [])
