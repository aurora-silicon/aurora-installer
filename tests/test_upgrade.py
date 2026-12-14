# SPDX-License-Identifier: MIT
"""Host unit tests for tools/upgrade/aurora-upgrade."""
import importlib.machinery
import importlib.util
import io
import json
import os
import plistlib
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
MAC_GROUP = "00000000-0000-4000-8000-000000000001"
OTHER_GROUP = "00000000-0000-4000-8000-000000000002"


def volume_info(name, group, *, role="system", sealed=False):
    return (f"volume slot 1: {name}\n  group uuid   {group.lower()}\n"
            f"  role         {role}(0x0001)\n  sealed       {str(sealed).lower()}\n")


def policy_files(group):
    return "".join(
        f"/{group}/LocalPolicy/{'A' * 96}{suffix}.img4\tf\t0644\t0\t0\t1\t2200\n"
        for suffix in ("", ".recovery")
    )


def sample_inspect(
    *,
    container_mb=3814,
    free_mb=2431,
    state="installed",
    boot_bin_aligned="yes",
    enrolled_line=(
        "  enrolled Stage 1: kernelcache.custom.CD98FDEC1E4C487D…, "
        '702738 bytes (153190400 bytes uncompressed, 16 KiB aligned: yes), '
        '"KernelManagement_executables-487.100.11", bound to its manifest: yes'
    ),
    journal="journal /var/lib/aurora-stub/test.journal: no update in progress",
):
    return "\n".join([
        f"container {CONTAINER}: {container_mb} MB, {free_mb} MB free, checkpoint 1832",
        f"volume group {VGID}",
        '  System   slot 1 "Aurora" 55A10B28-A674-49C4-8197-2F57012A9E04: unsealed, unencrypted, case-insensitive; writable',
        f"state: {state}",
        "System:",
        "  app:             Finish Installation.app (present)",
        "  recovery marker: .IAPhysicalMedia (armed)" if state.startswith("armed") else "  recovery marker: disabled",
        f"  boot.bin: 3473408 bytes, sha256 855e0af4ba8ba081, m1n1 a7a2cc8b, 16 KiB aligned: {boot_bin_aligned}",
        "Preboot:",
        enrolled_line,
        "update-firmware capability: preserve-recovery-image",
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
        self.events = []
        self.get_boot_queue = []
        self.set_boot_fail_on = set()
        self.parent_disk = None
        self.sfdisk_json = None
        self.sfdisk_dump = None
        self.sfdisk_writes = []
        self.apfuse_calls = []
        self.post_grow_inspect_text = None
        self._grew = False
        self.info = {
            str(self.stub_img): volume_info("Aurora", VGID),
            "macos": volume_info("Macintosh HD", MAC_GROUP, sealed=True),
        }
        self.app_info = plistlib.dumps({"CFBundleExecutable": "launcher"}, fmt=plistlib.FMT_BINARY)
        self.app_files = {
            "Info.plist": ("0644", len(self.app_info)),
            "MacOS/launcher": ("0755", 200),
            "Resources/step2.sh": ("0755", 100),
            "Resources/boot.bin": ("0644", 32768),
        }
        self.other_files = self.app_files.copy()
        self.policies = policy_files(MAC_GROUP)
        self.inspections = {"macos": subprocess_result(1, "")}

    def sibling(self, name, *, enrolled):
        self.info["other"] = volume_info(name, OTHER_GROUP)
        report = sample_inspect().replace(VGID, OTHER_GROUP).replace('"Aurora"', f'"{name}"')
        if enrolled:
            self.policies += policy_files(OTHER_GROUP)
            report += ("\n  boot policy ABC…\n    nsih is Preboot's boot/active: yes\n"
                       "    coih is SHA-384 of the fuOS manifest: yes\n"
                       "    coih names the enrolled object: yes\n"
                       "    the enrolled object carries that manifest: yes\n  recovery policy ABC…\n")
        else:
            report = report.replace("state: installed", "state: armed")
            report = report.replace("recovery marker: disabled", "recovery marker: .IAPhysicalMedia (armed)")
            report += "\n  none (no LocalPolicy yet)\n"
        self.inspections["other"] = subprocess_result(0, report)

    def fake_out(self, *cmd):
        if cmd[0] == "lsblk":
            if "PKNAME" in cmd:
                if self.parent_disk:
                    return f"{self.parent_disk}\n"
                return "\n"
            return (
                f"{self.isc_img} {UG.ISC_TYPE}\n"
                + "".join(f"{dev} {UG.APFS_TYPE}\n" for dev in self.info)
            )
        if cmd[0] == "apfuse":
            if cmd[1:5] == ("walk", "--no-content", "--no-xattrs", "--volume=1"):
                files = self.other_files if cmd[-1] == "other" else self.app_files
                return "".join(f"/Finish Installation.app/Contents/{name}\tf\t{mode}\t0\t0\t1\t{size}\n"
                               for name, (mode, size) in files.items())
            if cmd[1] == "info":
                if cmd[-1] == str(self.isc_img):
                    return "volume slot 2: iSCPreboot\n"
                return self.info[cmd[-1]]
            if cmd[1] == "walk" and "--volume=2" in cmd and cmd[-1] == str(self.isc_img):
                return self.policies
        if cmd[0] == "sfdisk":
            if "--json" in cmd:
                return json.dumps(self.sfdisk_json)
            if "-d" in cmd:
                return self.sfdisk_dump
        if cmd[0] == "blockdev":
            return str(Path(cmd[2]).stat().st_size) + "\n"
        if cmd[0] == "aurora-bless":
            self.bless_calls.append(list(cmd))
            if "--get-boot" in cmd:
                if self.get_boot_queue:
                    nxt = self.get_boot_queue.pop(0)
                    if isinstance(nxt, BaseException):
                        raise nxt
                    return nxt + "\n"
                return self.default_vol + "\n"
            if "--list-volumes" in cmd:
                return self.volumes
        raise AssertionError(f"unexpected out(): {cmd}")

    def fake_run(self, cmd, **kw):
        if cmd[0] == "aurora-stub":
            sub = cmd[1]
            self.stub_calls.append(list(cmd))
            if sub != "inspect":
                self.events.append(("stub", sub))
            if sub == "inspect":
                dev = cmd[cmd.index("--device") + 1]
                if dev in self.inspections:
                    return self.inspections[dev]
                text = self.post_grow_inspect_text if (self._grew and self.post_grow_inspect_text) else self.inspect_text
                return subprocess_result(0, text)
            rc = self.stub_rcs.get(sub, 0)
            return subprocess_result(rc, "")
        if cmd[0] == "aurora-bless":
            self.bless_calls.append(list(cmd))
            if "--set-boot" in cmd:
                idx = cmd.index("--set-boot") + 1
                target = cmd[idx]
                self.events.append(("bless-set", target))
                if target in self.set_boot_fail_on:
                    return subprocess_result(1, "")
                self.default_vol = target
            return subprocess_result(0, "")
        if cmd[0] == "sfdisk":
            self.sfdisk_writes.append(kw.get("input", ""))
            self.events.append(("sfdisk", cmd[-1]))
            return subprocess_result(0, "")
        if cmd[0] == "partx":
            self.events.append(("partx", cmd[-1]))
            return subprocess_result(0, "")
        if cmd[0] == "blockdev":
            return subprocess_result(0, "")
        if cmd[0] == "apfuse":
            if cmd[1:4] == ["cat", "--volume=1", "/Finish Installation.app/Contents/Info.plist"]:
                return subprocess_result(0, self.app_info)
            self.apfuse_calls.append(list(cmd))
            self.events.append(("apfuse", cmd[1]))
            if cmd[1] == "resize":
                self._grew = True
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
            "Aurora", "Aurora", [("Macintosh HD", False), ("Aurora", True)], eligible={"Macintosh HD"}
        )
        self.assertEqual((fb, switch), ("Macintosh HD", True))

    def test_select_fallback_multi_stub_keeps_other_default(self):
        fb, switch = UG.select_fallback(
            "Aurora",
            "Aurora Linux",
            [("Macintosh HD", False), ("Aurora", False), ("Aurora Linux", True)],
            eligible={"Aurora Linux"},
        )
        self.assertEqual((fb, switch), ("Aurora Linux", False))

    def test_select_fallback_refuses_sole_volume(self):
        with self.assertRaises(UG.Stop) as ctx:
            UG.select_fallback("Aurora", "Aurora", [("Aurora", True)], eligible=set())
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

        # Unaligned boot.bin (both lowercase and aurora-stub's uppercase NO)
        for marker in ("no", "NO"):
            bad_boot_bin = sample_inspect(boot_bin_aligned=marker)
            with self.assertRaises(UG.Stop) as ctx:
                UG.check_stage1_alignment(bad_boot_bin, "27.2")
            self.assertIn("not 16 KiB aligned", str(ctx.exception))

        # Pre-26 target ignores alignment requirement
        UG.check_stage1_alignment(bad_enrolled, "14.8.3")

    def test_parse_container_space(self):
        self.assertEqual(UG.parse_container_space(sample_inspect(container_mb=2384, free_mb=162)), (2384, 162))
        self.assertEqual(UG.parse_container_space("unrelated output"), (None, None))

    def test_plan_stub_growth_adjacent_relocate_and_none(self):
        # 4096-byte sectors (Apple NVMe); 8 GiB = 2,097,152 sectors
        # Case 1: adjacent free space immediately after p7
        adj = {
            "partitiontable": {
                "label": "gpt", "unit": "sectors",
                "device": "/dev/nvme0n1",
                "sectorsize": 4096,
                "firstlba": 6,
                "lastlba": 120_000_000,
                "partitions": [
                    {"node": "/dev/nvme0n1p7", "start": 89_577_478, "size": 610_304},
                    {"node": "/dev/nvme0n1p8", "start": 95_000_000, "size": 128_000},
                ],
            }
        }
        p1 = UG.plan_stub_growth(adj, "/dev/nvme0n1p7", 8192 << 20)
        self.assertEqual(p1["mode"], "grow-in-place")
        self.assertEqual(p1["new_start"], 89_577_478)
        self.assertEqual(p1["new_size"], 2_097_152)
        self.assertEqual(p1["part_index"], 7)

        # Case 2: p7 boxed between p6 and p8, 8 GiB free extent after p10 (Neo J700 layout)
        boxed = {
            "partitiontable": {
                "label": "gpt", "unit": "sectors",
                "device": "/dev/nvme0n1",
                "sectorsize": 4096,
                "firstlba": 6,
                "lastlba": 122_142_679,
                "partitions": [
                    {"node": "/dev/nvme0n1p1", "start": 6, "size": 140_794},
                    {"node": "/dev/nvme0n1p2", "start": 140_800, "size": 66_859_200},
                    {"node": "/dev/nvme0n1p6", "start": 67_000_000, "size": 22_577_478},
                    {"node": "/dev/nvme0n1p7", "start": 89_577_478, "size": 610_304},
                    {"node": "/dev/nvme0n1p8", "start": 90_187_782, "size": 128_000},
                    {"node": "/dev/nvme0n1p9", "start": 90_315_782, "size": 262_394},
                    {"node": "/dev/nvme0n1p10", "start": 90_578_176, "size": 28_152_064},
                    {"node": "/dev/nvme0n1p11", "start": 120_827_420, "size": 1_310_720},
                ],
            }
        }
        p2 = UG.plan_stub_growth(boxed, "/dev/nvme0n1p7", 8192 << 20)
        self.assertEqual(p2["mode"], "relocate-and-grow")
        self.assertEqual(p2["new_start"], 118_730_240)
        self.assertEqual(p2["new_size"], 2_097_152)
        self.assertEqual(p2["part_index"], 7)

        # Case 3: no 8 GiB free extent anywhere on disk
        tight = {
            "partitiontable": {
                "label": "gpt", "unit": "sectors",
                "device": "/dev/nvme0n1",
                "sectorsize": 4096,
                "firstlba": 6,
                "lastlba": 92_000_000,
                "partitions": [
                    {"node": "/dev/nvme0n1p1", "start": 6, "size": 89_577_472},
                    {"node": "/dev/nvme0n1p7", "start": 89_577_478, "size": 610_304},
                    {"node": "/dev/nvme0n1p8", "start": 90_187_782, "size": 1_800_000},
                ],
            }
        }
        p3 = UG.plan_stub_growth(tight, "/dev/nvme0n1p7", 8192 << 20)
        self.assertEqual(p3["mode"], "none")
        self.assertEqual(p3["reason"], "no-free-extent")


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

    def test_incomplete_armed_sibling_stops_even_with_a_separate_fallback(self):
        with tempfile.TemporaryDirectory() as tmp:
            env = FakeEnv(tmp, volumes="1) Macintosh HD\n*2) Aurora\n3) Aurora 27.2")
            env.sibling("Aurora 27.2", enrolled=False)
            env.other_files = {"Resources/boot.bin": ("0644", 32768)}
            for args in (["--check"], ["--grow-stub"], ["--stage-only"]):
                with self.assertRaisesRegex(UG.Stop, "other.*Info.plist"):
                    self._run(env, args)
            self.assertEqual(env.events, [])
            self.assertFalse(env.backup_dir.exists())

    def test_new_helper_incomplete_app_status_blocks_both_images_and_devices(self):
        with tempfile.TemporaryDirectory() as tmp:
            env = FakeEnv(tmp)
            env.sibling("Other", enrolled=False)
            report = env.inspections["other"]
            report.stdout = report.stdout.replace("state: armed", "state: incomplete: armed with an invalid recovery app")
            report.stdout = report.stdout.replace("(present)", "(incomplete)")
            for rc in (0, 1):
                report.returncode = rc
                with self.assertRaisesRegex(UG.Stop, "incomplete Recovery app on other"):
                    self._run(env, ["--check"])
            self.assertEqual(env.events, [])

    def test_bad_target_recovery_payload_is_rejected_before_upgrade(self):
        with tempfile.TemporaryDirectory() as tmp:
            env = FakeEnv(tmp)
            for name in env.app_files.copy():
                row = env.app_files.pop(name)
                with self.assertRaisesRegex(UG.Stop, name):
                    self._run(env, ["--stage-only"])
                env.app_files[name] = row
            env.app_files["MacOS/launcher"] = ("0644", 19)
            with self.assertRaisesRegex(UG.Stop, "MacOS/launcher"):
                self._run(env, [])
            self.assertEqual(env.events, [])
            self.assertFalse(env.backup_dir.exists())

    def test_invalid_executable_or_malformed_bundle_plist_stops(self):
        with tempfile.TemporaryDirectory() as tmp:
            env = FakeEnv(tmp)
            for data in (plistlib.dumps({"CFBundleExecutable": "../other"}), b"bad", b"<plist>", b""):
                env.app_info = data
                env.app_files["Info.plist"] = ("0644", len(data))
                with self.assertRaises(UG.Stop):
                    self._run(env, [])
            self.assertEqual(env.events, [])

    def test_inspection_failure_is_not_a_pending_upgrade(self):
        with tempfile.TemporaryDirectory() as tmp:
            env = FakeEnv(tmp)
            partial = env.inspect_text.split("state:")[0]
            result = subprocess_result(1, partial)
            result.stderr = "refusing: multiple enrolled objects"
            env.inspections[str(env.stub_img)] = result
            for flags in (["--check"], [], ["--cancel"]):
                with self.assertRaisesRegex(UG.Stop, "multiple enrolled objects") as ctx:
                    self._run(env, flags)
                self.assertNotIn("--cancel", str(ctx.exception))
            self.assertFalse(env.backup_dir.exists())
            self.assertEqual(env.events, [])

    def test_only_firmware_journal_suggests_cancel(self):
        with tempfile.TemporaryDirectory() as tmp:
            env = FakeEnv(tmp)
            for journal in ("", "journal file:", "journal file:\n  stage1 on System (PENDING, 1 operations)"):
                env.inspect_text = sample_inspect(journal=journal)
                with self.assertRaises(UG.Stop) as ctx:
                    self._run(env, [])
                self.assertNotIn("--cancel", str(ctx.exception))
            env.inspect_text = sample_inspect(journal="journal file:\n  disarm on System (checkpoint 2, 2 operations)"
                                                       "\n  firmware-swap on Preboot (PENDING, 1 operations)")
            with self.assertRaisesRegex(UG.Stop, "--cancel"):
                self._run(env, [])
            self.assertEqual(env.events, [])

    def test_starred_ordinal_and_unenrolled_sibling(self):
        with tempfile.TemporaryDirectory() as tmp:
            env = FakeEnv(tmp, volumes=" 1) Macintosh HD\n*2) Aurora\n 3) Aurora 27.2\n")
            env.sibling("Aurora 27.2", enrolled=False)
            rc, text = self._run(env, ["--check"])
            self.assertEqual(rc, 0)
            self.assertIn('Fallback volume  "Macintosh HD"', text)
            for name in ("Aurora", "aurora", "2) Aurora", "Aurora 27.2"):
                with self.assertRaises(UG.Stop):
                    self._run(env, ["--fallback", name])
            self.assertFalse(env.backup_dir.exists())
            self.assertEqual(env.sfdisk_writes, [])

    def test_recovery_only_retired_or_mixed_policies_are_ineligible(self):
        with tempfile.TemporaryDirectory() as tmp:
            env = FakeEnv(tmp)
            main, recovery = env.policies.splitlines(keepends=True)
            for listing in ("", recovery, main, main + recovery.replace("A" * 96, "B" * 96),
                            env.policies.replace("LocalPolicy", "LocalPolicy.before-upgrade"),
                            env.policies.replace("2200", "0"), policy_files(VGID)):
                env.policies = listing
                with self.assertRaisesRegex(UG.Stop, "no eligible fallback"):
                    self._run(env, [])
            self.assertEqual(env.events, [])
            self.assertFalse(env.backup_dir.exists())

    def test_duplicate_name_data_alias_or_wrong_default_refuses(self):
        with tempfile.TemporaryDirectory() as tmp:
            env = FakeEnv(tmp)
            for volumes in ("1) Macintosh HD\n*2) Aurora\n3) aurora", "*1) Macintosh HD\n2) Aurora", ""):
                env.volumes = volumes
                with self.assertRaisesRegex(UG.Stop, "ambiguous"):
                    self._run(env, [])
            env.volumes = "1) Macintosh HD\n*2) Aurora"
            env.info[str(env.stub_img)] += volume_info("macintosh hd", VGID, role="data")
            with self.assertRaisesRegex(UG.Stop, "no eligible fallback"):
                self._run(env, [])
            self.assertFalse(env.backup_dir.exists())

    def test_invalid_other_default_cannot_be_overridden_or_ignored(self):
        with tempfile.TemporaryDirectory() as tmp:
            env = FakeEnv(tmp, volumes="1) Macintosh HD\n2) Aurora\n*3) Other", default_vol="Other")
            env.sibling("Other", enrolled=True)
            report = env.inspections["other"]
            report.stdout = report.stdout.replace("enrolled object: yes", "enrolled object: NO")
            for flags in ([], ["--fallback", "Macintosh HD"], ["--fallback", "Other"]):
                with self.assertRaises(UG.Stop):
                    self._run(env, flags)
            self.assertEqual(env.events, [])

    def test_duplicate_group_or_failed_stub_inspection_cannot_back_an_upgrade(self):
        with tempfile.TemporaryDirectory() as tmp:
            env = FakeEnv(tmp, volumes="1) Other\n*2) Aurora")
            env.sibling("Other", enrolled=True)
            env.inspections["other"].returncode = 1
            with self.assertRaisesRegex(UG.Stop, "no eligible fallback"):
                self._run(env, [])
            env.info["other"] = volume_info("Other", VGID, sealed=True)
            with self.assertRaisesRegex(UG.Stop, "share a volume group"):
                self._run(env, [])
            self.assertEqual(env.events, [])

    def test_stale_installer_and_missing_space_are_distinct(self):
        with tempfile.TemporaryDirectory() as tmp:
            env = FakeEnv(tmp, inspect_text=sample_inspect(boot_bin_aligned="NO"))
            with self.assertRaisesRegex(UG.Stop, "Finish Installation's boot.bin"):
                self._run(env, [])
            env.inspect_text = sample_inspect().replace("2431 MB free", "unknown")
            with self.assertRaisesRegex(UG.Stop, "container size"):
                self._run(env, [])
            self.assertEqual(env.events, [])

    def test_old_helper_stops_before_growth_or_disarm(self):
        for args in (["--check"], ["--stage-only"], ["--grow-stub"], []):
            with self.subTest(args=args), tempfile.TemporaryDirectory() as tmp:
                state = sample_inspect(free_mb=100, state="armed: awaiting 1TR")
                old = state.replace("update-firmware capability: preserve-recovery-image", "")
                env = FakeEnv(tmp, inspect_text=old)
                with self.assertRaisesRegex(UG.Stop, "Update aurora-stub"):
                    self._run(env, args)
                self.assertEqual(env.events, [])
                self.assertEqual(env.default_vol, "Aurora")

    def test_stage_only_stays_in_linux_and_can_cancel(self):
        with tempfile.TemporaryDirectory() as tmp:
            env = FakeEnv(tmp)
            rc, text = self._run(env, ["--stage-only"])
            self.assertEqual(rc, 0)
            self.assertIn("Do not enter Recovery", text)
            self.assertNotIn("two Recovery visits", text)
            self.assertEqual(env.events, [("stub", "update-firmware")])
            env.events.clear()
            rc, _ = self._run(env, ["--cancel"])
            self.assertEqual(rc, 0)
            self.assertEqual(env.events, [("stub", "rollback")])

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
            self.assertIn("two Recovery visits", text)
            state = json.loads((env.backup_dir / f"{CONTAINER}-state.json").read_text())
            self.assertTrue(state["switched_default"])
            self.assertTrue(state["retired_policy"])
            self.assertEqual(state["original_default"], "Aurora")

            # Now --cancel restores policy, rolls back firmware, then restores original default
            env.stub_calls.clear()
            env.events.clear()
            rc, _ = self._run(env, ["--cancel"])
            self.assertEqual(rc, 0)
            self.assertEqual(
                env.events,
                [("stub", "policy-restore"), ("stub", "rollback"), ("bless-set", "Aurora")],
            )
            self.assertEqual(env.default_vol, "Aurora")
            self.assertFalse((env.backup_dir / f"{CONTAINER}-state.json").exists())

    def test_upgrade_aborts_when_confirmation_not_exact(self):
        with tempfile.TemporaryDirectory() as tmp:
            env = FakeEnv(tmp)
            with self.assertRaises(UG.Stop) as ctx:
                self._run(env, [], user_input="yes")
            self.assertIn("Nothing was changed", str(ctx.exception))
            self.assertFalse(env.backup_dir.exists())

    def test_upgrade_refuses_truncated_or_mismatched_reused_backup(self):
        with tempfile.TemporaryDirectory() as tmp:
            env = FakeEnv(tmp)
            env.backup_dir.mkdir()
            stub_bak = env.backup_dir / f"{CONTAINER}-26.6.2.img.zst"
            # Truncated / corrupt zstd archive
            stub_bak.write_bytes(b"\x28\xb5\x2f\xfdtruncated")
            with self.assertRaises(UG.Stop) as ctx:
                self._run(env, [])
            self.assertIn("failed verification", str(ctx.exception))
            self.assertFalse(any(c[1] == "update-firmware" for c in env.stub_calls))
            self.assertFalse(any("--set-boot" in c for c in env.bless_calls))

            # Valid zstd archive whose content does not match the device
            real_subprocess_run(
                ["zstd", "-f", "-q", "-o", str(stub_bak)],
                input=b"WRONG-DATA" * 128,
                check=True,
            )
            env.stub_calls.clear()
            with self.assertRaises(UG.Stop) as ctx:
                self._run(env, [])
            self.assertIn("failed verification", str(ctx.exception))
            self.assertFalse(any(c[1] == "update-firmware" for c in env.stub_calls))

    def test_upgrade_accepts_verified_reused_backup(self):
        with tempfile.TemporaryDirectory() as tmp:
            env = FakeEnv(tmp)
            env.backup_dir.mkdir()
            for dev, name in [
                (env.stub_img, f"{CONTAINER}-26.6.2.img.zst"),
                (env.isc_img, f"{CONTAINER}-isc-26.6.2.img.zst"),
            ]:
                with open(dev, "rb") as src, open(env.backup_dir / name, "wb") as dst:
                    real_subprocess_run(["zstd", "-q", "-c"], stdin=src, stdout=dst, check=True)
            rc, text = self._run(env, [])
            self.assertEqual(rc, 0)
            self.assertIn("verified, kept from before", text)

    def test_upgrade_default_readback_failure_restores_default_and_rolls_back(self):
        with tempfile.TemporaryDirectory() as tmp:
            env = FakeEnv(tmp)
            # 1st --get-boot (preflight check): "Aurora"
            # 2nd --get-boot (read-back after switching to Macintosh HD): fails
            # 3rd --get-boot (read-back after restoring Aurora): "Aurora"
            env.get_boot_queue = [
                "Aurora",
                UG.subprocess.CalledProcessError(1, ["aurora-bless", "--get-boot"]),
                "Aurora",
            ]
            with self.assertRaises(UG.Stop) as ctx:
                self._run(env, [])
            self.assertIn("old firmware and startup volume are back", str(ctx.exception))
            self.assertEqual(env.default_vol, "Aurora")
            self.assertEqual(
                env.events,
                [
                    ("stub", "update-firmware"),
                    ("bless-set", "Macintosh HD"),
                    ("stub", "rollback"),
                    ("bless-set", "Aurora"),
                ],
            )
            self.assertFalse((env.backup_dir / f"{CONTAINER}-state.json").exists())

    def test_upgrade_failed_default_restore_keeps_state_and_reports_failure(self):
        with tempfile.TemporaryDirectory() as tmp:
            env = FakeEnv(tmp, stub_rcs={"policy-retire": 1})
            env.set_boot_fail_on.add("Aurora")
            with self.assertRaises(UG.Stop) as ctx:
                self._run(env, [])
            msg = str(ctx.exception)
            self.assertIn("could not restore default startup volume", msg)
            self.assertIn("recovery state kept", msg)
            self.assertNotIn("startup volume are back", msg)
            self.assertEqual(env.default_vol, "Macintosh HD")
            state = json.loads((env.backup_dir / f"{CONTAINER}-state.json").read_text())
            self.assertTrue(state["switched_default"])
            self.assertFalse(state["retired_policy"])
            self.assertEqual(state["original_default"], "Aurora")

            # Retrying --cancel once aurora-bless works completes the restore
            env.set_boot_fail_on.clear()
            env.stub_rcs.clear()
            rc, _ = self._run(env, ["--cancel"])
            self.assertEqual(rc, 0)
            self.assertEqual(env.default_vol, "Aurora")
            self.assertFalse((env.backup_dir / f"{CONTAINER}-state.json").exists())

    def test_upgrade_prepare_rollback_failure_keeps_fallback_selected(self):
        with tempfile.TemporaryDirectory() as tmp:
            env = FakeEnv(tmp, stub_rcs={"policy-retire": 1, "rollback": 1})
            with self.assertRaises(UG.Stop) as ctx:
                self._run(env, [])
            self.assertIn("old firmware could not be put back", str(ctx.exception))
            self.assertEqual(env.default_vol, "Macintosh HD")
            self.assertTrue((env.backup_dir / f"{CONTAINER}-state.json").exists())

    def test_cancel_rollback_failure_keeps_fallback_selected_and_state(self):
        with tempfile.TemporaryDirectory() as tmp:
            env = FakeEnv(tmp)
            rc, _ = self._run(env, [])
            self.assertEqual(rc, 0)
            self.assertEqual(env.default_vol, "Macintosh HD")

            env.stub_rcs["rollback"] = 1
            env.events.clear()
            with self.assertRaises(UG.Stop) as ctx:
                self._run(env, ["--cancel"])
            self.assertIn("keeping the current default startup volume", str(ctx.exception))
            self.assertEqual(env.default_vol, "Macintosh HD")
            self.assertEqual(env.events, [("stub", "policy-restore"), ("stub", "rollback")])
            state = json.loads((env.backup_dir / f"{CONTAINER}-state.json").read_text())
            self.assertTrue(state["switched_default"])
            self.assertFalse(state["retired_policy"])

    def test_upgrade_retire_failure_restores_default_and_rolls_back(self):
        with tempfile.TemporaryDirectory() as tmp:
            env = FakeEnv(tmp, stub_rcs={"policy-retire": 1})
            with self.assertRaises(UG.Stop) as ctx:
                self._run(env, [])
            self.assertIn("old firmware and startup volume are back", str(ctx.exception))
            self.assertEqual(env.default_vol, "Aurora")
            self.assertEqual(
                env.events,
                [
                    ("stub", "update-firmware"),
                    ("bless-set", "Macintosh HD"),
                    ("stub", "policy-retire"),
                    ("stub", "rollback"),
                    ("bless-set", "Aurora"),
                ],
            )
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
            env.sibling("Aurora Linux", enrolled=True)
            rc, _ = self._run(env, [])
            self.assertEqual(rc, 0)
            self.assertEqual(env.default_vol, "Aurora Linux")
            self.assertFalse(any("--set-boot" in c for c in env.bless_calls))

    def cramped_stub(self, tmp):
        env = FakeEnv(
            tmp,
            inspect_text=sample_inspect(container_mb=2384, free_mb=162),
        )
        disk_img = Path(tmp) / "nvme0n1.img"
        disk_img.write_bytes(b"\0" * (16 << 20))
        env.parent_disk = str(disk_img)
        stub_node = str(env.stub_img)
        env.sfdisk_json = {
            "partitiontable": {
                "label": "gpt", "unit": "sectors",
                "device": str(disk_img),
                "sectorsize": 4096,
                "firstlba": 6,
                "lastlba": 2_000_000,
                "partitions": [
                    {"node": stub_node, "start": 10, "size": 1},
                    {"node": f"{disk_img}p8", "start": 11, "size": 245},
                ],
            }
        }
        env.sfdisk_dump = (
            f"label: gpt\n"
            f"device: {disk_img}\n"
            f"{stub_node} : start=          10, size=           1, type=7C3457EF-0000-11AA-AA11-00306543ECAC, uuid=AA65F64B-C3C4-4496-82A1-381CEBC71DF5\n"
            f"{disk_img}p8 : start=          11, size=         245, type=C12A7328-F81F-11D2-BA4B-00A0C93EC93B\n"
        )
        env.post_grow_inspect_text = sample_inspect(container_mb=4096, free_mb=3500)

        return env, disk_img, stub_node

    def test_rejects_unknown_or_overlapping_partition_geometry(self):
        with tempfile.TemporaryDirectory() as tmp:
            env, _, _ = self.cramped_stub(tmp)
            for field, value in (("sectorsize", None), ("unit", "bytes"), ("label", "dos"),
                                 ("device", "/dev/other"), ("firstlba", 11), ("lastlba", 254)):
                with self.subTest(field=field), mock.patch.dict(env.sfdisk_json["partitiontable"], {field: value}):
                    with self.assertRaises(UG.Stop):
                        self._run(env, ["--grow-stub"])
            part = env.sfdisk_json["partitiontable"]["partitions"][1]
            for field, value in (("start", 10), ("size", 0), ("node", str(env.stub_img))):
                with self.subTest(field=field), mock.patch.dict(part, {field: value}):
                    with self.assertRaises(UG.Stop):
                        self._run(env, ["--grow-stub"])
            self.assertFalse(env.backup_dir.exists())
            self.assertEqual(env.events, [])

    def test_growth_requires_unallocated_sectors_or_larger_target(self):
        with tempfile.TemporaryDirectory() as tmp:
            env, _, _ = self.cramped_stub(tmp)
            pt = env.sfdisk_json["partitiontable"]
            pt["lastlba"] = 255
            with self.assertRaisesRegex(UG.Stop, "immediately after.*aligned 8192 MiB.*filesystem"):
                self._run(env, ["--check", "--grow-stub"])
            pt["lastlba"] = 3_000_000
            pt["partitions"].pop()
            pt["partitions"][0]["size"] = 2_097_152
            with self.assertRaisesRegex(UG.Stop, "already spans.*larger --grow-target-mb"):
                self._run(env, ["--check", "--grow-stub"])
            self.assertEqual(env.events, [])

    def test_layout_drift_before_and_after_copy_stops_gpt_write(self):
        for change_at in (2, 3):
            with self.subTest(change_at=change_at), tempfile.TemporaryDirectory() as tmp:
                env, disk, _ = self.cramped_stub(tmp)
                original = env.fake_out
                reads = 0

                def changed(*args):
                    nonlocal reads
                    if args[:2] == ("sfdisk", "--json"):
                        reads += 1
                        if reads == change_at:
                            env.sfdisk_json["partitiontable"]["partitions"][1]["size"] += 1
                    return original(*args)

                env.fake_out = changed
                with self.assertRaisesRegex(UG.Stop, "GPT layout changed"):
                    self._run(env, ["--grow-stub", "--grow-target-mb", "4096"])
                with disk.open("rb") as f:
                    f.seek(256 * 4096)
                    self.assertEqual(f.read(4096), bytes(4096) if change_at == 2 else env.stub_img.read_bytes())
                self.assertEqual(env.sfdisk_writes, [])
                self.assertEqual(env.apfuse_calls, [])

    def test_mismatched_dump_or_partition_size_stops_before_copy(self):
        for bad_dump in (True, False):
            with self.subTest(bad_dump=bad_dump), tempfile.TemporaryDirectory() as tmp:
                env, disk, _ = self.cramped_stub(tmp)
                if bad_dump:
                    env.sfdisk_dump = env.sfdisk_dump.replace(" 10,", " 12,")
                else:
                    env.stub_img.write_bytes(b"S" * 8192)
                with self.assertRaisesRegex(UG.Stop, "planned geometry|size differs"):
                    self._run(env, ["--grow-stub", "--grow-target-mb", "4096"])
                self.assertEqual(disk.read_bytes(), bytes(16 << 20))
                self.assertEqual(env.sfdisk_writes, [])

    def test_cramped_stub_refuses_without_grow_flag_and_relocates_with_grow_flag(self):
        with tempfile.TemporaryDirectory() as tmp:
            env, disk_img, stub_node = self.cramped_stub(tmp)

            # Without --grow-stub: refuses cleanly and explains how to grow in place
            with self.assertRaises(UG.Stop) as ctx:
                self._run(env, ["--check", "--grow-target-mb", "4096"])
            self.assertIn("--grow-stub", str(ctx.exception))
            self.assertIn("only 162 MB free", str(ctx.exception))

            # With --grow-stub --check: prints plan, writes nothing
            rc, text = self._run(env, ["--check", "--grow-stub", "--grow-target-mb", "4096"])
            self.assertEqual(rc, 0)
            self.assertIn("Grow plan        relocate-and-grow", text)
            self.assertEqual(env.sfdisk_writes, [])

            # Full upgrade with --grow-stub: copies verbatim + verifies SHA, updates only stub's start/size,
            # resizes APFS container, verifies identity, then stages and retires policy
            rc, text = self._run(env, ["--grow-stub", "--grow-target-mb", "4096"])
            self.assertEqual(rc, 0)
            with open(disk_img, "rb") as f:
                f.seek(256 * 4096)
                copied = f.read(4096)
            self.assertEqual(copied, env.stub_img.read_bytes())
            self.assertTrue((env.backup_dir / f"{CONTAINER}-gpt-before-grow.sfdisk").exists())
            self.assertEqual(len(env.sfdisk_writes), 1)
            self.assertIn("start=256", env.sfdisk_writes[0])
            self.assertIn("size=1048576", env.sfdisk_writes[0])
            self.assertIn("uuid=AA65F64B-C3C4-4496-82A1-381CEBC71DF5", env.sfdisk_writes[0])
            self.assertEqual(
                env.apfuse_calls,
                [
                    ["apfuse", "resize", "1048576", stub_node],
                    ["apfuse", "space", "--check-allocation", stub_node],
                ],
            )
            self.assertIn("Create the new macOS 27.2 LocalPolicy", text)
            self.assertIn("System Fallback Recovery", text)


if __name__ == "__main__":
    unittest.main()
