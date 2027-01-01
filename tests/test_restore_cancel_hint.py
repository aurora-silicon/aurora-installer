# SPDX-License-Identifier: MIT
"""Plain cancellation succeeds independently of the optional regrow hint."""
import contextlib
import io
import pathlib
import sys
import unittest
from unittest import mock

ROOT = pathlib.Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "tools" / "restore"))
import aurora_restore as restore  # noqa: E402


class CancelHint(unittest.TestCase):
    def run_cancel(self, *, stage=None, error=None, regrow=False, dry_run=False):
        stdout, stderr = io.StringIO(), io.StringIO()
        esp, disk = "/synthetic-esp", "/dev/synthetic"
        gpt = {"disk": disk, "parts": [], "sector": 512}
        partition = {"node": disk + "2", "size": 8 * restore.GIB}

        def withdraw(path, dry):
            if stage == "withdraw":
                raise error
            print("Would remove: request.json." if dry else "Removed the request.")

        patches = [
            (restore.wd, "reservation_locked", mock.Mock(return_value=contextlib.nullcontext())),
            (restore.wd, "read_chosen", mock.Mock(return_value={"esp": "E"})),
            (restore, "whole_disk_reservation", mock.Mock(return_value=None)),
            (restore, "withdraw_request", mock.Mock(side_effect=withdraw)),
            (restore.wd, "disk_of", mock.Mock(return_value=disk, side_effect=error if stage == "disk" else None)),
            (restore.wd, "read_gpt", mock.Mock(return_value=gpt, side_effect=error if stage == "gpt" else None)),
            (restore, "root_crypt", mock.Mock(return_value=None)),
            (restore, "regrow_plan", mock.Mock(return_value=(partition, 2 * restore.GIB))),
            (restore.wd, "classify", mock.Mock(return_value={"own": []})),
            (restore, "unreserved_esp", mock.Mock(return_value=esp)),
            (restore, "run", mock.Mock(side_effect=AssertionError("no disk commands permitted"))),
            (restore, "grow_fs", mock.Mock(side_effect=AssertionError("no filesystem writes permitted"))),
        ]
        args = ["--esp", esp, "cancel"]
        if regrow:
            args.append("--regrow")
        if dry_run:
            args.append("--dry-run")
        with contextlib.ExitStack() as stack:
            ops = {name: stack.enter_context(mock.patch.object(obj, name, value))
                   for obj, name, value in patches}
            with contextlib.redirect_stdout(stdout), contextlib.redirect_stderr(stderr):
                result = restore.main(args)
            ops["run"].assert_not_called()
            ops["grow_fs"].assert_not_called()
        return result, stdout.getvalue(), stderr.getvalue(), ops

    def test_plain_cancel_succeeds_when_disk_or_gpt_hint_cannot_be_read(self):
        for dry in (False, True):
            for stage, error in (
                ("disk", restore.Refusal("Couldn't find the EFI disk")),
                ("gpt", restore.Refusal("sfdisk failed")),
                ("gpt", OSError("disk disappeared")),
                ("gpt", ValueError("malformed partition table")),
                ("gpt", KeyError("partitiontable")),
                ("gpt", TypeError("invalid partition table shape")),
                ("gpt", AttributeError("invalid partition table entry")),
            ):
                with self.subTest(dry=dry, stage=stage, error=error):
                    code, out, err, ops = self.run_cancel(stage=stage, error=error, dry_run=dry)
                    self.assertEqual(code, 0)
                    self.assertEqual(err, "")
                    self.assertIn("Would remove" if dry else "Removed the request", out)
                    self.assertIn("Could not check free space", out)
                    self.assertNotIn("--regrow", out)  # no hint without a verified layout
                    ops["withdraw_request"].assert_called_once_with("/synthetic-esp", dry)
                    ops["regrow_plan"].assert_not_called()

    def test_explicit_regrow_refuses_before_withdrawal_if_inspection_fails(self):
        for dry in (False, True):
            for stage, error in (
                ("disk", restore.Refusal("Couldn't find the EFI disk")),
                ("gpt", restore.Refusal("sfdisk failed")),
                ("gpt", OSError("disk disappeared")),
                ("gpt", ValueError("malformed partition table")),
                ("gpt", KeyError("partitiontable")),
                ("gpt", TypeError("invalid partition table shape")),
                ("gpt", AttributeError("invalid partition table entry")),
            ):
                with self.subTest(dry=dry, stage=stage, error=error):
                    code, out, err, ops = self.run_cancel(stage=stage, error=error, regrow=True, dry_run=dry)
                    self.assertEqual(code, 2)
                    self.assertIn("aurora-restore:", err)
                    self.assertIn(str(error), err)
                    self.assertNotIn("Removed the request", out)
                    ops["withdraw_request"].assert_not_called()
                    ops["regrow_plan"].assert_not_called()

    def test_verified_hint_and_regrow_dry_run_remain_available(self):
        code, out, err, ops = self.run_cancel()
        self.assertEqual(code, 0)
        self.assertEqual(err, "")
        self.assertIn("Removed the request", out)
        self.assertIn("--regrow", out)
        ops["withdraw_request"].assert_called_once_with("/synthetic-esp", False)
        code, out, err, ops = self.run_cancel(regrow=True, dry_run=True)
        self.assertEqual(code, 0)
        self.assertEqual(err, "")
        self.assertIn("Grow /dev/synthetic2", out)
        self.assertIn("Dry run: nothing was changed", out)
        ops["withdraw_request"].assert_called_once_with("/synthetic-esp", True)

    def test_failed_withdrawal_is_still_an_error(self):
        code, out, err, ops = self.run_cancel(stage="withdraw", error=restore.Refusal("withdrawal failed"))
        self.assertEqual(code, 2)
        self.assertIn("withdrawal failed", err)
        self.assertNotIn("Removed the request", out)
        ops["disk_of"].assert_not_called()
        ops["read_gpt"].assert_not_called()


if __name__ == "__main__":
    unittest.main()
