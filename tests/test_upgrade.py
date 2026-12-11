# SPDX-License-Identifier: MIT
"""Host unit tests for tools/upgrade/aurora-upgrade."""
import importlib.machinery
import importlib.util
import io
import json
import os
import tempfile
import unittest
from contextlib import redirect_stdout
from pathlib import Path
from unittest import mock

REPO = Path(__file__).resolve().parents[1]
SCRIPT = REPO / "tools" / "upgrade" / "aurora-upgrade"


def load_upgrade_module():
    loader = importlib.machinery.SourceFileLoader("aurora_upgrade", str(SCRIPT))
    spec = importlib.util.spec_from_loader("aurora_upgrade", loader)
    mod = importlib.util.module_from_spec(spec)
    loader.exec_module(mod)
    return mod


UG = load_upgrade_module()

VGID = "49CCA624-02AB-43EA-97CA-88353FCAAE43"
CONTAINER = "6A1FCE95-1875-4466-9400-8186A8D0075E"


def sample_inspect(
    *,
    state="installed: normal Linux boot",
    boot_bin_aligned="yes",
    enrolled_line=(
        "  enrolled Stage 1: kernelcache.custom.CD98FDEC1E4C487D…, "
        '702738 bytes (153190400 bytes uncompressed, 16 KiB aligned: yes), '
        '"KernelManagement_executables-487.100.11", bound to its manifest: yes'
    ),
    journal="journal /var/lib/aurora-stub/test.journal: no update in progress",
):
    return "\n".join([
        f"container {CONTAINER}: 3814 MB, 2431 MB free, checkpoint 1832",
        f"volume group {VGID}",
        '  System   slot 1 "Aurora" 55A10B28-A674-49C4-8197-2F57012A9E04: unsealed, unencrypted, case-insensitive; writable',
        f"state: {state}",
        "System:",
        f"  boot.bin: 3473408 bytes, sha256 855e0af4ba8ba081, m1n1 a7a2cc8b, 16 KiB aligned: {boot_bin_aligned}",
        "Preboot:",
        enrolled_line,
        journal,
    ])


class FakeEnv:
    def __init__(
        self,
        tmp,
        *,
        os_fw="26.6.2",
        sys_fw="27.2",
        inspect_text=None,
        default_vol="Aurora",
        volumes="1) Macintosh HD\n2) *Aurora\n",
        stub_rcs=None,
    ):
        self.tmp = Path(tmp)
        self.chosen = self.tmp / "chosen"
        self.chosen.mkdir()
        (self.chosen / "apfs-preboot-uuid").write_bytes(VGID.encode() + b"\0")
        (self.chosen / "aurora,os-fw-version").write_bytes(os_fw.encode() + b"\0")
        (self.chosen / "aurora,system-fw-version").write_bytes(sys_fw.encode() + b"\0")
        self.stub_img = self.tmp / "p3.img"
        self.isc_img = self.tmp / "p1.img"
        self.stub_img.write_bytes(b"STUB" * 1024)
        self.isc_img.write_bytes(b"ISCP" * 512)
        self.backup_dir = self.tmp / "backups"
        self.inspect_text = inspect_text if inspect_text is not None else sample_inspect()
        self.default_vol = default_vol
        self.volumes = volumes
        self.stub_rcs = dict(stub_rcs or {})
        self.stub_calls = []
        self.bless_calls = []

    def fake_out(self, *cmd):
        if cmd[0] == "lsblk":
            return (
                f"{self.isc_img} {UG.ISC_TYPE}\n"
                f"{self.stub_img} {UG.APFS_TYPE}\n"
            )
        if cmd[0] == "blockdev":
            return str(Path(cmd[2]).stat().st_size) + "\n"
        if cmd[0] == "aurora-bless":
            self.bless_calls.append(list(cmd))
            if "--get-boot" in cmd:
                return self.default_vol + "\n"
            if "--list-volumes" in cmd:
                return self.volumes
        raise AssertionError(f"unexpected out(): {cmd}")

    def fake_run(self, cmd, **kw):
        if cmd[0] == "aurora-stub":
            sub = cmd[1]
            self.stub_calls.append(list(cmd))
            if sub == "inspect":
                return subprocess_result(0, self.inspect_text)
            rc = self.stub_rcs.get(sub, 0)
            return subprocess_result(rc, "")
        if cmd[0] == "aurora-bless":
            self.bless_calls.append(list(cmd))
            if "--set-boot" in cmd:
                idx = cmd.index("--set-boot") + 1
                self.default_vol = cmd[idx]
            return subprocess_result(0, "")
        if cmd[0] == "zstd":
            return real_subprocess_run(cmd, **kw)
        raise AssertionError(f"unexpected subprocess.run(): {cmd}")


real_subprocess_run = UG.subprocess.run


def subprocess_result(rc, stdout):
    return UG.subprocess.CompletedProcess(args=[], returncode=rc, stdout=stdout, stderr="")


class PureHelperTests(unittest.TestCase):
    def test_parse_bless_volumes_handles_numbered_and_plain(self):
        self.assertEqual(
            UG.parse_bless_volumes("1) Macintosh HD\n2) *Aurora\n"),
            [("Macintosh HD", False), ("Aurora", True)],
        )
        self.assertEqual(
            UG.parse_bless_volumes("*Aurora Linux\nMacintosh HD\n"),
            [("Aurora Linux", True), ("Macintosh HD", False)],
        )

    def test_select_fallback_single_stub_picks_macos(self):
        fb, switch = UG.select_fallback(
            "Aurora", "Aurora", [("Macintosh HD", False), ("Aurora", True)]
        )
        self.assertEqual((fb, switch), ("Macintosh HD", True))

    def test_select_fallback_multi_stub_keeps_other_default(self):
        fb, switch = UG.select_fallback(
            "Aurora",
            "Aurora Linux",
            [("Macintosh HD", False), ("Aurora", False), ("Aurora Linux", True)],
        )
        self.assertEqual((fb, switch), ("Aurora Linux", False))

    def test_select_fallback_refuses_sole_volume(self):
        with self.assertRaises(UG.Stop) as ctx:
            UG.select_fallback("Aurora", "Aurora", [("Aurora", True)])
        self.assertIn("only startup volume", str(ctx.exception))

    def test_check_stage1_alignment_refuses_unaligned_and_accepts_compressed(self):
        # J616s compressed Mach-O Stage 1 (uncompressed 153,190,400 B, aligned)
        UG.check_stage1_alignment(sample_inspect(), "27.2")

        # Unaligned raw Stage 1 (e.g. 1,163,400 B)
        bad_enrolled = sample_inspect(
            enrolled_line='  enrolled Stage 1: kernelcache.custom.AABB…, 1163400 bytes (16 KiB aligned: no), "m1n1", bound to its manifest: yes'
        )
        with self.assertRaises(UG.Stop) as ctx:
            UG.check_stage1_alignment(bad_enrolled, "27.2")
        self.assertIn("not 16 KiB aligned", str(ctx.exception))

        # Unaligned boot.bin
        bad_boot_bin = sample_inspect(boot_bin_aligned="no")
        with self.assertRaises(UG.Stop) as ctx:
            UG.check_stage1_alignment(bad_boot_bin, "27.2")
        self.assertIn("not 16 KiB aligned", str(ctx.exception))

        # Pre-26 target ignores alignment requirement
        UG.check_stage1_alignment(bad_enrolled, "14.8.3")


class FlowTests(unittest.TestCase):
    def _run(self, env, argv, *, user_input="UPGRADE"):
        buf = io.StringIO()
        orig_chosen = UG.chosen
        with (
            mock.patch.object(UG.os, "geteuid", return_value=0),
            mock.patch.object(UG, "chosen", side_effect=lambda *n: orig_chosen(*n, chosen_dir=str(env.chosen) + "/")),
            mock.patch.object(UG, "out", side_effect=env.fake_out),
            mock.patch.object(UG.subprocess, "run", side_effect=env.fake_run),
            mock.patch("builtins.input", return_value=user_input),
            redirect_stdout(buf),
        ):
            rc = UG.main(["--backup-dir", str(env.backup_dir), *argv])
        return rc, buf.getvalue()

    def test_check_installed_stub_runs_dry_run(self):
        with tempfile.TemporaryDirectory() as tmp:
            env = FakeEnv(tmp)
            rc, text = self._run(env, ["--check"])
            self.assertEqual(rc, 0)
            self.assertIn('Fallback volume  "Macintosh HD" (temporary default during Recovery)', text)
            self.assertTrue(any(c[1] == "update-firmware" and "--dry-run" in c for c in env.stub_calls))

    def test_check_armed_stub_passes_without_failing_dry_run(self):
        with tempfile.TemporaryDirectory() as tmp:
            env = FakeEnv(tmp, inspect_text=sample_inspect(state="armed: the next 1TR boot offers Finish Installation"))
            rc, text = self._run(env, ["--check"])
            self.assertEqual(rc, 0)
            self.assertIn("disarmed automatically", text)
            self.assertFalse(any(c[1] == "update-firmware" for c in env.stub_calls))

    def test_check_refuses_below_system_fw_floor(self):
        with tempfile.TemporaryDirectory() as tmp:
            env = FakeEnv(tmp, sys_fw="26.6.2")
            with self.assertRaises(UG.Stop) as ctx:
                self._run(env, ["--check"])
            self.assertIn("needs at least 27.2", str(ctx.exception))

    def test_check_refuses_already_upgraded(self):
        with tempfile.TemporaryDirectory() as tmp:
            env = FakeEnv(tmp, os_fw="27.2")
            with self.assertRaises(UG.Stop) as ctx:
                self._run(env, ["--check"])
            self.assertIn("nothing to upgrade", str(ctx.exception))

    def test_upgrade_single_stub_full_flow_and_cancel(self):
        with tempfile.TemporaryDirectory() as tmp:
            env = FakeEnv(tmp, inspect_text=sample_inspect(state="armed: awaiting 1TR"))
            rc, text = self._run(env, [])
            self.assertEqual(rc, 0)
            # Backups created for both stub and iSCPreboot
            self.assertTrue((env.backup_dir / f"{CONTAINER}-26.6.2.img.zst").exists())
            self.assertTrue((env.backup_dir / f"{CONTAINER}-isc-26.6.2.img.zst").exists())
            # Disarm, stage, default switch to Macintosh HD, policy-retire --from-this-stub
            subs = [c[1] for c in env.stub_calls if c[1] != "inspect"]
            self.assertEqual(subs, ["disarm", "update-firmware", "policy-retire"])
            retire_cmd = [c for c in env.stub_calls if c[1] == "policy-retire"][0]
            self.assertIn("--from-this-stub", retire_cmd)
            self.assertIn("--commit", retire_cmd)
            self.assertEqual(env.default_vol, "Macintosh HD")
            self.assertIn("Next steps:", text)
            state = json.loads((env.backup_dir / f"{CONTAINER}-state.json").read_text())
            self.assertTrue(state["switched_default"])
            self.assertTrue(state["retired_policy"])
            self.assertEqual(state["original_default"], "Aurora")

            # Now --cancel restores policy, restores original default, rolls back firmware, removes state
            env.stub_calls.clear()
            rc, _ = self._run(env, ["--cancel"])
            self.assertEqual(rc, 0)
            cancel_subs = [c[1] for c in env.stub_calls if c[1] != "inspect"]
            self.assertEqual(cancel_subs, ["policy-restore", "rollback"])
            self.assertEqual(env.default_vol, "Aurora")
            self.assertFalse((env.backup_dir / f"{CONTAINER}-state.json").exists())

    def test_upgrade_aborts_when_confirmation_not_exact(self):
        with tempfile.TemporaryDirectory() as tmp:
            env = FakeEnv(tmp)
            with self.assertRaises(UG.Stop) as ctx:
                self._run(env, [], user_input="yes")
            self.assertIn("Nothing was changed", str(ctx.exception))
            self.assertFalse(env.backup_dir.exists())

    def test_upgrade_retire_failure_restores_default_and_rolls_back(self):
        with tempfile.TemporaryDirectory() as tmp:
            env = FakeEnv(tmp, stub_rcs={"policy-retire": 1})
            with self.assertRaises(UG.Stop) as ctx:
                self._run(env, [])
            self.assertIn("old firmware and startup volume are back", str(ctx.exception))
            self.assertEqual(env.default_vol, "Aurora")
            subs = [c[1] for c in env.stub_calls if c[1] != "inspect"]
            self.assertEqual(subs, ["update-firmware", "policy-retire", "rollback"])
            self.assertFalse((env.backup_dir / f"{CONTAINER}-state.json").exists())

    def test_upgrade_staging_failure_rolls_back_without_touching_default(self):
        with tempfile.TemporaryDirectory() as tmp:
            env = FakeEnv(tmp, stub_rcs={"update-firmware": 1})
            with self.assertRaises(UG.Stop) as ctx:
                self._run(env, [])
            self.assertIn("old firmware is back", str(ctx.exception))
            self.assertEqual(env.default_vol, "Aurora")
            subs = [c[1] for c in env.stub_calls if c[1] != "inspect"]
            self.assertEqual(subs, ["update-firmware", "rollback"])

    def test_upgrade_multi_stub_does_not_switch_default(self):
        with tempfile.TemporaryDirectory() as tmp:
            env = FakeEnv(
                tmp,
                default_vol="Aurora Linux",
                volumes="1) Macintosh HD\n2) Aurora\n3) *Aurora Linux\n",
            )
            rc, _ = self._run(env, [])
            self.assertEqual(rc, 0)
            self.assertEqual(env.default_vol, "Aurora Linux")
            self.assertFalse(any("--set-boot" in c for c in env.bless_calls))


if __name__ == "__main__":
    unittest.main()
