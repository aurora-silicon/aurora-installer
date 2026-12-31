# SPDX-License-Identifier: MIT
"""Package commit durability via mocked fsync failures on disposable files."""
import errno
import os
import stat
import unittest
from unittest import mock

from asahi_firmware import core
from asahi_firmware.core import FWFile, FWPackage
from test_firmware_package_publish import Workdir, PREVIOUS


class CommitSync(Workdir):
    def package(self):
        pkg = FWPackage(str(self.dest))
        self.addCleanup(pkg.abort)
        pkg.add_file("a.bin", FWFile("a.bin", b"new data"))
        pkg.add_file("asmedia/asm2214a-apple.bin", FWFile("controller", b"new controller"))
        return pkg

    def no_link(self, *args, **kwargs):
        raise OSError(errno.EOPNOTSUPP, "no hard links")

    def check_rollback(self, fail_dir, fallback=False, empty=False):
        if empty:
            for name in PREVIOUS:
                (self.dest / name).unlink()
        pkg = self.package()
        real_sync = pkg._fsync
        dirs = []
        failure = OSError(errno.EIO, "synthetic commit directory sync failure")

        def sync(path, directory=False):
            if directory:
                dirs.append(path)
                if len(dirs) == fail_dir:
                    # The new visible names really were installed before
                    # the failure; backups must still be available.
                    self.assertEqual((self.dest / "u-boot/asmedia/asm2214a-apple.bin").read_bytes(),
                                     b"new controller")
                    if not empty:
                        self.assertNotEqual((self.dest / "manifest.txt").read_bytes(),
                                            PREVIOUS["manifest.txt"])
                        self.assertEqual(len(list(self.dest.rglob("*.old"))), len(PREVIOUS))
                    raise failure
            return real_sync(path, directory=directory)

        with (mock.patch.object(pkg, "_fsync", side_effect=sync),
              mock.patch.object(core.os, "link", side_effect=self.no_link)
              if fallback else mock.patch.object(core.os, "link", wraps=os.link)):
            with self.assertRaises(OSError) as error:
                pkg.close()
        self.assertIs(error.exception, failure)
        self.assertEqual(self.state(), {} if empty else PREVIOUS)
        self.assertEqual(list(self.dest.rglob("*.old")), [])
        self.assertEqual(list(self.dest.rglob("*.tmp")), [])
        self.assertEqual(set(dirs[fail_dir:]),
                         {str(self.dest), str(self.dest / "u-boot/asmedia")})
        # Failure releases the directory lock.
        FWPackage(str(self.dest)).abort()

    def test_failed_first_directory_sync_restores_hardlinked_backups(self):
        self.check_rollback(1)

    def test_failed_second_directory_sync_restores_hardlinked_backups(self):
        self.check_rollback(2)

    def test_failed_first_directory_sync_restores_rename_fallback(self):
        self.check_rollback(1, fallback=True)

    def test_failed_second_directory_sync_restores_rename_fallback(self):
        self.check_rollback(2, fallback=True)

    def test_failed_directory_sync_into_empty_destination_leaves_no_files(self):
        self.check_rollback(2, empty=True)

    def test_rollback_sync_failure_does_not_mask_primary_error(self):
        pkg = self.package()
        primary = OSError(errno.EIO, "primary commit error")
        second = OSError(errno.ENOSPC, "secondary rollback sync error")
        real_sync = pkg._fsync
        calls = []

        def sync(path, directory=False):
            if directory:
                calls.append(path)
                raise primary if len(calls) == 1 else second
            return real_sync(path, directory=directory)

        with mock.patch.object(pkg, "_fsync", side_effect=sync):
            with self.assertRaises(OSError) as error:
                pkg.close()
        self.assertIs(error.exception, primary)
        self.assertEqual(self.state(), PREVIOUS)
        self.assertEqual(len(calls), 3)
        self.assertFalse(list(self.dest.rglob("*.old")))

    def test_secondary_rollback_rename_error_preserves_primary_and_backup(self):
        pkg = self.package()
        primary = OSError(errno.EIO, "primary commit error")
        real_sync = pkg._fsync
        real_replace = os.replace
        failed = False

        def sync(path, directory=False):
            nonlocal failed
            if directory and not failed:
                failed = True
                raise primary
            return real_sync(path, directory=directory)

        def replace(src, dst, *args, **kwargs):
            if str(src).endswith(".old") and os.path.basename(dst) == "manifest.txt":
                raise OSError(errno.ENOSPC, "secondary restore error")
            return real_replace(src, dst, *args, **kwargs)

        with mock.patch.object(pkg, "_fsync", side_effect=sync), \
                mock.patch.object(core.os, "replace", side_effect=replace):
            with self.assertRaises(OSError) as error:
                pkg.close()
        self.assertIs(error.exception, primary)
        # A second IO error makes full rollback impossible; the failed
        # restoration must not discard the previous bytes or mask primary.
        old, = self.dest.glob(".manifest.txt.*.old")
        self.assertEqual(old.read_bytes(), PREVIOUS["manifest.txt"])
        self.assertEqual((self.dest / "firmware.tar").read_bytes(), PREVIOUS["firmware.tar"])

    def test_old_backup_cleanup_failure_after_durable_commit_does_not_rollback(self):
        pkg = self.package()
        real_sync = pkg._fsync
        real_unlink = os.unlink
        committed_dirs = []

        def sync(path, directory=False):
            result = real_sync(path, directory=directory)
            if directory:
                committed_dirs.append(path)
            return result

        def unlink(path, *args, **kwargs):
            if len(committed_dirs) == 2 and str(path).endswith(".old"):
                raise OSError(errno.EIO, "synthetic backup cleanup failure")
            return real_unlink(path, *args, **kwargs)

        with mock.patch.object(pkg, "_fsync", side_effect=sync), \
                mock.patch.object(core.os, "unlink", side_effect=unlink):
            pkg.close()
        self.assertEqual((self.dest / "u-boot/asmedia/asm2214a-apple.bin").read_bytes(),
                         b"new controller")
        self.assertNotEqual((self.dest / "manifest.txt").read_bytes(),
                            PREVIOUS["manifest.txt"])
        self.assertEqual(len(list(self.dest.rglob("*.old"))), 4)
        self.assertEqual(list(self.dest.rglob("*.tmp")), [])

    def test_unsupported_directory_sync_retains_existing_success_behavior(self):
        pkg = self.package()
        real_sync = os.fsync

        def sync(fd):
            if stat.S_ISDIR(os.fstat(fd).st_mode):
                raise OSError(errno.EINVAL, "directory sync unsupported")
            return real_sync(fd)

        with mock.patch.object(core.os, "fsync", side_effect=sync):
            pkg.close()
        self.assertEqual((self.dest / "u-boot/asmedia/asm2214a-apple.bin").read_bytes(),
                         b"new controller")
        self.assertFalse(list(self.dest.rglob("*.old")))
