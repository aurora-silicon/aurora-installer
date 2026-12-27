#!/usr/bin/env python3
"""Contract tests for the Windows installer payload scripts and stage-glass.py.

Failure modes verified:
- Multi-cert certificate.reg routing (ROOT, CA, TrustedPublisher) and single-cert
  backward compatibility, plus DER validation for all cert inputs.
- Optional --hal-driver packaging into windows/winpe/halext/ and rejection when
  .inf, .cat, or HalExtAppleInterruptController.dll is missing.
- --storage-driver build-time gates: exactly one .sys, at least one .inf, at
  least one .cat (unless --allow-unsigned-storage), and StartType = 0 on the
  [service] section referenced by AddService for --storage-service (including
  UTF-16LE INF and recursive layout matching tree()).
- EFI partition size headroom check (Stage 2 x2 + Mu.fd + 64 MiB <= efi_bytes)
  and aurora_macho_boot warning on j6*/j7*/j8* boards.
- winpe/install.cmd dynamic Select\\Default control set resolution and optional
  X:\\aurora\\halext offline DISM + System32 copy + quoted OSExtensionDatabase
  VEN_APPL&DEV_0008 HALExtension binding + :stop failure handling.
- setup/drivers.cmd target.cmd sourcing, AURORA_ESP_VOLUME mount/unmount with
  guarded E..Z free drive letter selection, -VendorFwDir + -AutoProvisionCentauriHash
  before pnputil, and fallback without AURORA_ESP_VOLUME.
- setup/SetupComplete.cmd empty FREE drive-letter guard before mountvol / rd.
- stage-glass.py --dry-run (j516c, j813, j313, j804, j714s, j704, j700, plus
  synthetic families.json installer metadata overrides) and full staging run.
"""

from __future__ import annotations

import hashlib
import json
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import unittest
import zipfile


HERE = Path(__file__).resolve().parent
ASSEMBLE = HERE / "assemble.py"
STAGE_GLASS = HERE / "stage-glass.py"
INSTALL_CMD = HERE / "winpe" / "install.cmd"
DRIVERS_CMD = HERE / "setup" / "drivers.cmd"
SETUP_COMPLETE_CMD = HERE / "setup" / "SetupComplete.cmd"
GLASS_ROOT = HERE.parents[2] / "AuroraSilicon"


def make_der(tag_byte: int, payload: bytes) -> bytes:
    """Create a synthetic DER SEQUENCE payload (starts with 0x30)."""
    body = bytes([tag_byte]) + payload
    if len(body) < 128:
        return b"\x30" + bytes([len(body)]) + body
    length_bytes = len(body).to_bytes((len(body).bit_length() + 7) // 8, "big")
    return b"\x30" + bytes([0x80 | len(length_bytes)]) + length_bytes + body


def sha1_upper(data: bytes) -> str:
    return hashlib.sha1(data).hexdigest().upper()


def make_nvme_inf(
    *,
    sart2_start: str = "3",
    sart3_start: str = "0",
    sart4_start: str = "0",
) -> str:
    return (
        "[Version]\n"
        'Signature = "$WINDOWS NT$"\n'
        "Class = SCSIAdapter\n"
        "CatalogFile = AppleNvme.cat\n\n"
        "[AppleNvme_Sart2.NT.Services]\n"
        "AddService = AppleNvmeSart2, %SPSVCINST_ASSOCSERVICE%, AppleNvme_Sart2_Service\n\n"
        "[AppleNvme_Sart3.NT.Services]\n"
        "AddService = AppleNvmeSart3, %SPSVCINST_ASSOCSERVICE%, AppleNvme_Sart3_Service\n\n"
        "[AppleNvme_Sart4.NT.Services]\n"
        "AddService = AppleNvmeSart4, %SPSVCINST_ASSOCSERVICE%, AppleNvme_Sart4_Service\n\n"
        "[AppleNvme_Sart2_Service]\n"
        "ServiceType = 1\n"
        f"StartType = {sart2_start}\n"
        "ErrorControl = 1\n\n"
        "[AppleNvme_Sart3_Service]\n"
        "ServiceType = 1\n"
        f"StartType = {sart3_start}\n"
        "ErrorControl = 1\n\n"
        "[AppleNvme_Sart4_Service]\n"
        "ServiceType = 1\n"
        f"StartType = {sart4_start}\n"
        "ErrorControl = 1\n\n"
        "[Strings]\n"
        "SPSVCINST_ASSOCSERVICE = 0x00000002\n"
    )


class SyntheticWorkspace:
    """Builds minimal synthetic inputs for assemble.py tests."""

    def __init__(self, root: Path, *, efi_size: str = "524288000B", macho_boot: bool = True):
        self.root = root
        self.root.mkdir(parents=True, exist_ok=True)
        self.base_payload = root / "base.zip"
        with zipfile.ZipFile(self.base_payload, "w") as zf:
            zf.writestr("esp/aurora/stage1.macho", b"STAGE1")
            zf.writestr("esp/aurora/stage1-secure.macho", b"STAGE1SEC")
            zf.writestr("icon.png", b"PNG")

        template: dict = {
            "omarchy_target": "apple-silicon-full-os",
            "name": "Aurora Linux",
            "icon": "icon.png",
            "partitions": [
                {"name": "EFI", "type": "EFI", "size": efi_size},
                {"name": "Root", "type": "Linux", "size": "20GB"},
            ],
        }
        if macho_boot:
            template["aurora_macho_boot"] = {
                "confined_members": ["esp/m1n1/old.bin"],
            }
        self.base_metadata = root / "base_installer_data.json"
        self.base_metadata.write_text(json.dumps({"os_list": [template]}, indent=2), encoding="utf-8")

        self.stage2 = root / "stage2.bin"
        self.stage2.write_bytes(b"\xaa" * 4096 + b"STACKBOT")

        self.firmware = root / "Mu.fd"
        self.firmware.write_bytes(b"\x55" * 8192)

        self.storage_dir = root / "storage"
        self.storage_dir.mkdir()
        (self.storage_dir / "AppleNvme.sys").write_bytes(b"MZ-NVME")
        (self.storage_dir / "AppleNvme.inf").write_text(make_nvme_inf(), encoding="utf-8")
        (self.storage_dir / "AppleNvme.cat").write_bytes(b"CAT-NVME")

        self.hal_dir = root / "halext"
        self.hal_dir.mkdir()
        (self.hal_dir / "HalExtAppleInterruptController.dll").write_bytes(b"MZ-HAL")
        (self.hal_dir / "HalExtAppleInterruptController.inf").write_text(
            '[Version]\nSignature="$WINDOWS NT$"\n', encoding="utf-8"
        )
        (self.hal_dir / "HalExtAppleInterruptController.cat").write_bytes(b"CAT-HAL")

        self.drivers_dir = root / "drivers"
        (self.drivers_dir / "AppleMtpHid").mkdir(parents=True)
        (self.drivers_dir / "AppleMtpHid" / "AppleMtpHid.inf").write_text("[Version]\n", encoding="utf-8")

        self.post_drivers_dir = root / "drivers-after-setup"
        (self.post_drivers_dir / "AppleAgxWddm").mkdir(parents=True)
        (self.post_drivers_dir / "AppleAgxWddm" / "AppleAgxWddm.inf").write_text("[Version]\n", encoding="utf-8")

        self.firmware_script = root / "stage-aurora-vendorfw.ps1"
        self.firmware_script.write_text("Write-Output 'ok'\n", encoding="utf-8")

        self.root_cert = root / "OEM_Root_CA_2017.cer"
        self.root_cert.write_bytes(make_der(1, b"aurora-root-ca-cert"))
        self.inter_cert = root / "OEM_Intermediate_Cert_2017.cer"
        self.inter_cert.write_bytes(make_der(2, b"aurora-intermediate-ca-cert"))
        self.pub_cert = root / "OEM_Test_Cert_2017.cer"
        self.pub_cert.write_bytes(make_der(3, b"aurora-driver-test-cert"))
        self.hal_cert = root / "OEM_HAL_Extension_Test_Cert_2017.cer"
        self.hal_cert.write_bytes(make_der(4, b"aurora-hal-test-cert"))

        self.bcd = root / "BCD"
        self.bcd.write_bytes(b"regf" + b"\x00" * 60)

        self.image = root / "windows.iso"
        self.image.write_bytes(b"ISO9660-SYNTHETIC" * 64)

        self.output = root / "out"

    def base_args(self, *, board: str = "j516c") -> list[str]:
        return [
            sys.executable,
            str(ASSEMBLE),
            "--base-payload", str(self.base_payload),
            "--base-metadata", str(self.base_metadata),
            "--board", board,
            "--stage2", str(self.stage2),
            "--firmware", str(self.firmware),
            "--storage-driver", str(self.storage_dir),
            "--storage-service", "AppleNvmeSart3",
            "--storage-id", "NTAS2003",
            "--drivers", str(self.drivers_dir),
            "--startup-choices", str(self.bcd),
            "--image", str(self.image),
            "--image-title", "Windows 11 ARM64",
            "--edition", "6=Windows 11 Pro",
            "--output", str(self.output),
        ]


def run_cmd(cmd: list[str]) -> subprocess.CompletedProcess[str]:
    return subprocess.run(cmd, text=True, capture_output=True)


class AssembleContractTests(unittest.TestCase):
    def test_single_certificate_backward_compatible_populates_root_and_trusted_publisher(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            ws = SyntheticWorkspace(Path(td))
            res = run_cmd(ws.base_args() + ["--certificate", str(ws.pub_cert)])
            self.assertEqual(res.returncode, 0, res.stderr)

            payload = ws.output / "aurora-windows-j516c.zip"
            with zipfile.ZipFile(payload) as zf:
                reg_bytes = zf.read("windows/winpe/certificate.reg")
            self.assertIn(b"\r\n", reg_bytes)
            reg_text = reg_bytes.decode("ascii")
            thumb = sha1_upper(ws.pub_cert.read_bytes())
            self.assertIn(rf"\ROOT\Certificates\{thumb}]", reg_text)
            self.assertIn(rf"\TrustedPublisher\Certificates\{thumb}]", reg_text)
            self.assertNotIn(r"\CA\Certificates\\", reg_text)

    def test_multi_certificate_populates_root_ca_and_trusted_publisher_distinctly(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            ws = SyntheticWorkspace(Path(td))
            res = run_cmd(
                ws.base_args()
                + [
                    "--root-certificate", str(ws.root_cert),
                    "--intermediate-certificate", str(ws.inter_cert),
                    "--certificate", str(ws.pub_cert),
                    "--certificate", str(ws.hal_cert),
                ]
            )
            self.assertEqual(res.returncode, 0, res.stderr)

            payload = ws.output / "aurora-windows-j516c.zip"
            with zipfile.ZipFile(payload) as zf:
                reg_text = zf.read("windows/winpe/certificate.reg").decode("ascii")

            root_t = sha1_upper(ws.root_cert.read_bytes())
            inter_t = sha1_upper(ws.inter_cert.read_bytes())
            pub_t = sha1_upper(ws.pub_cert.read_bytes())
            hal_t = sha1_upper(ws.hal_cert.read_bytes())

            self.assertIn(rf"\ROOT\Certificates\{root_t}]", reg_text)
            self.assertNotIn(rf"\ROOT\Certificates\{pub_t}]", reg_text)
            self.assertNotIn(rf"\ROOT\Certificates\{hal_t}]", reg_text)
            self.assertIn(rf"\CA\Certificates\{inter_t}]", reg_text)
            self.assertIn(rf"\TrustedPublisher\Certificates\{pub_t}]", reg_text)
            self.assertIn(rf"\TrustedPublisher\Certificates\{hal_t}]", reg_text)

    def test_non_der_certificates_rejected_for_all_cert_flags(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            ws = SyntheticWorkspace(Path(td))
            pem = Path(td) / "bad.pem"
            pem.write_text("-----BEGIN CERTIFICATE-----\nAAAA\n-----END CERTIFICATE-----\n", encoding="utf-8")

            for extra in (
                ["--certificate", str(pem)],
                ["--certificate", str(ws.pub_cert), "--root-certificate", str(pem)],
                ["--certificate", str(ws.pub_cert), "--intermediate-certificate", str(pem)],
            ):
                res = run_cmd(ws.base_args() + extra)
                self.assertNotEqual(res.returncode, 0, f"expected DER rejection for {extra}")
                self.assertIn("DER", res.stderr)

    def test_hal_driver_packaged_and_validated(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            ws = SyntheticWorkspace(Path(td))
            res = run_cmd(
                ws.base_args()
                + [
                    "--certificate", str(ws.pub_cert),
                    "--hal-driver", str(ws.hal_dir),
                ]
            )
            self.assertEqual(res.returncode, 0, res.stderr)

            payload = ws.output / "aurora-windows-j516c.zip"
            with zipfile.ZipFile(payload) as zf:
                names = set(zf.namelist())
            self.assertIn("windows/winpe/halext/HalExtAppleInterruptController.dll", names)
            self.assertIn("windows/winpe/halext/HalExtAppleInterruptController.inf", names)
            self.assertIn("windows/winpe/halext/HalExtAppleInterruptController.cat", names)

    def test_hal_driver_case_insensitive_dll_accepted_and_missing_files_rejected(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            ws = SyntheticWorkspace(Path(td))
            # Case-insensitive DLL filename passes.
            lower_hal = Path(td) / "hal-lower"
            lower_hal.mkdir()
            (lower_hal / "halextappleinterruptcontroller.dll").write_bytes(b"MZ-HAL")
            (lower_hal / "aic.inf").write_text("[Version]\n", encoding="utf-8")
            (lower_hal / "aic.cat").write_bytes(b"CAT")
            ok = run_cmd(ws.base_args() + ["--certificate", str(ws.pub_cert), "--hal-driver", str(lower_hal)])
            self.assertEqual(ok.returncode, 0, ok.stderr)

            # Missing each required artifact fails.
            for omit in ("HalExtAppleInterruptController.dll", "HalExtAppleInterruptController.inf", "HalExtAppleInterruptController.cat"):
                broken = Path(td) / f"hal-missing-{omit}"
                broken.mkdir()
                for name in ("HalExtAppleInterruptController.dll", "HalExtAppleInterruptController.inf", "HalExtAppleInterruptController.cat"):
                    if name != omit:
                        (broken / name).write_bytes(b"DATA")
                res = run_cmd(ws.base_args() + ["--certificate", str(ws.pub_cert), "--hal-driver", str(broken)])
                self.assertNotEqual(res.returncode, 0, f"expected rejection when HAL missing {omit}")

    def test_storage_driver_gates_cat_inf_and_starttype(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            ws = SyntheticWorkspace(Path(td))

            # Missing .cat rejected by default.
            (ws.storage_dir / "AppleNvme.cat").unlink()
            res = run_cmd(ws.base_args() + ["--certificate", str(ws.pub_cert)])
            self.assertNotEqual(res.returncode, 0)
            self.assertIn(".cat", res.stderr.lower())

            # Explicitly allowing unsigned storage passes when StartType = 0 & .inf/.sys exist.
            res_unsigned = run_cmd(
                ws.base_args() + ["--certificate", str(ws.pub_cert), "--allow-unsigned-storage"]
            )
            self.assertEqual(res_unsigned.returncode, 0, res_unsigned.stderr)

            # Restore .cat, break StartType to 3 -> rejected.
            (ws.storage_dir / "AppleNvme.cat").write_bytes(b"CAT-NVME")
            (ws.storage_dir / "AppleNvme.inf").write_text(make_nvme_inf(sart3_start="3"), encoding="utf-8")
            res_start3 = run_cmd(ws.base_args() + ["--certificate", str(ws.pub_cert)])
            self.assertNotEqual(res_start3.returncode, 0)
            self.assertIn("StartType", res_start3.stderr)

            # Unresolved template token -> rejected.
            (ws.storage_dir / "AppleNvme.inf").write_text(
                make_nvme_inf(sart3_start="$SART3_START_TYPE$"), encoding="utf-8"
            )
            res_token = run_cmd(ws.base_args() + ["--certificate", str(ws.pub_cert)])
            self.assertNotEqual(res_token.returncode, 0)

            # Missing .inf -> rejected.
            (ws.storage_dir / "AppleNvme.inf").unlink()
            res_no_inf = run_cmd(ws.base_args() + ["--certificate", str(ws.pub_cert)])
            self.assertNotEqual(res_no_inf.returncode, 0)
            self.assertIn(".inf", res_no_inf.stderr.lower())

            # UTF-16LE INF inside a nested subfolder (matching tree()) with StartType = 0x0 -> passes!
            nested = ws.storage_dir / "arm64"
            nested.mkdir()
            (ws.storage_dir / "AppleNvme.sys").rename(nested / "AppleNvme.sys")
            (ws.storage_dir / "AppleNvme.cat").rename(nested / "AppleNvme.cat")
            (nested / "AppleNvme.inf").write_bytes(
                make_nvme_inf(sart3_start="0x0").encode("utf-16")
            )
            res_utf16 = run_cmd(ws.base_args() + ["--certificate", str(ws.pub_cert)])
            self.assertEqual(res_utf16.returncode, 0, res_utf16.stderr)

    def test_efi_partition_size_headroom_and_macho_boot_warning(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            # Tiny 64MB EFI cannot fit Stage2 x2 + Mu.fd + 64 MiB headroom.
            ws_small = SyntheticWorkspace(Path(td) / "small", efi_size="64MB")
            (Path(td) / "small").mkdir(exist_ok=True)
            res_small = run_cmd(ws_small.base_args() + ["--certificate", str(ws_small.pub_cert)])
            self.assertNotEqual(res_small.returncode, 0)
            self.assertIn("EFI", res_small.stderr)

            # 500MB EFI passes.
            ws_ok = SyntheticWorkspace(Path(td) / "ok", efi_size="500MB")
            res_ok = run_cmd(ws_ok.base_args(board="j813") + ["--certificate", str(ws_ok.pub_cert)])
            self.assertEqual(res_ok.returncode, 0, res_ok.stderr)
            meta = json.loads((ws_ok.output / "installer_data.json").read_text(encoding="utf-8"))
            self.assertEqual(
                meta["os_list"][0]["aurora_macho_boot"]["confined_members"],
                ["esp/m1n1/boot-ctxr.bin"],
            )

            # Missing aurora_macho_boot on j813 emits clear warning on stderr.
            ws_warn = SyntheticWorkspace(Path(td) / "warn", efi_size="500MB", macho_boot=False)
            res_warn = run_cmd(ws_warn.base_args(board="j813") + ["--certificate", str(ws_warn.pub_cert)])
            self.assertEqual(res_warn.returncode, 0, res_warn.stderr)
            self.assertIn("aurora_macho_boot", res_warn.stderr)


class ScriptContractTests(unittest.TestCase):
    def test_install_cmd_dynamic_control_set_and_halext_staging(self) -> None:
        text = INSTALL_CMD.read_text(encoding="utf-8")

        # Must dynamically resolve Select\Default into CS and not hardcode ControlSet001.
        self.assertIn(r"HKLM\NEWSYS\Select", text)
        self.assertIn("/v Default", text)
        self.assertNotIn(r"HKLM\NEWSYS\ControlSet001", text)
        self.assertIn(r"HKLM\NEWSYS\%CS%\Services\%AURORA_STORAGE_SERVICE%", text)
        self.assertIn(r"HKLM\NEWSYS\%CS%\Enum\ACPI\%AURORA_STORAGE_ID%\0", text)
        self.assertIn(r"HKLM\NEWSYS\%CS%\Control\CriticalDeviceDatabase\acpi#%AURORA_STORAGE_ID%", text)
        self.assertIn(r"HKLM\NEWSYS\%CS%\Services\mountmgr", text)

        # Optional X:\aurora\halext offline DISM + System32 copy + quoted OSExtensionDatabase binding.
        self.assertIn(r"if exist X:\aurora\halext", text)
        self.assertIn(r"/Add-Driver /Driver:X:\aurora\halext /Recurse /ForceUnsigned", text)
        self.assertIn(r"HalExtAppleInterruptController.dll", text)
        self.assertIn(r"W:\Windows\System32", text)
        # Key containing '&' MUST be quoted so cmd.exe does not split the command.
        self.assertIn(r'"HKLM\NEWSYS\%CS%\Control\OSExtensionDatabase\VEN_APPL&DEV_0008"', text)
        self.assertRegex(text, r'HALExtension\s+REG_SZ\s+HalExtAppleInterruptController\.dll')
        # Failure in HAL staging must call :stop.
        self.assertIn('call :stop "The HAL extension', text)

    def test_drivers_cmd_mounts_esp_runs_vendorfw_and_unmounts_before_pnputil(self) -> None:
        text = DRIVERS_CMD.read_text(encoding="utf-8")
        self.assertIn(r"C:\AuroraSetup\target.cmd", text)
        self.assertIn("AURORA_ESP_VOLUME", text)
        self.assertIn("if not defined ESP_DRV", text)
        self.assertIn("mountvol %ESP_DRV% %AURORA_ESP_VOLUME%", text)
        self.assertIn(
            r"powershell -NoProfile -ExecutionPolicy Bypass -File firmware.ps1 -VendorFwDir %ESP_DRV%\vendorfw -AutoProvisionCentauriHash",
            text,
        )
        self.assertIn("mountvol %ESP_DRV% /D", text)
        self.assertIn(
            "powershell -NoProfile -ExecutionPolicy Bypass -File firmware.ps1 -AutoProvisionCentauriHash",
            text,
        )
        # Firmware staging must be triggered before pnputil.
        fw_pos = text.index("firmware.ps1")
        pnp_pos = text.index("pnputil")
        self.assertLess(fw_pos, pnp_pos)

    def test_setup_complete_cmd_guards_empty_free_drive_letter(self) -> None:
        text = SETUP_COMPLETE_CMD.read_text(encoding="utf-8")
        self.assertIn("set FREE=", text)
        self.assertIn("if not defined FREE", text)
        guard_pos = text.index("if not defined FREE")
        mount_pos = text.index("mountvol %FREE%")
        rd_pos = text.index("rd /s /q")
        self.assertLess(guard_pos, mount_pos)
        self.assertLess(guard_pos, rd_pos)


class StageGlassContractTests(unittest.TestCase):
    def _run_dry(self, sku: str, extra: list[str] | None = None) -> dict:
        cmd = [
            sys.executable,
            str(STAGE_GLASS),
            "--sku", sku,
            "--glass-root", str(GLASS_ROOT),
            "--dry-run",
        ]
        if extra:
            cmd.extend(extra)
        res = run_cmd(cmd)
        self.assertEqual(res.returncode, 0, f"stage-glass --sku {sku} failed:\n{res.stderr}")
        return json.loads(res.stdout)

    def test_dry_run_j516c_m3_max_routing(self) -> None:
        plan = self._run_dry("j516c")
        self.assertEqual(plan["sku"], "j516c")
        self.assertEqual(plan["family"], "t6031")
        self.assertEqual(plan["storage"]["driver"], "AppleNvme")
        self.assertEqual(plan["storage"]["service"], "AppleNvmeSart3")
        self.assertEqual(plan["storage"]["acpi_id"], "NTAS2003")
        self.assertEqual(plan["halext"]["driver"], "AicHal")
        self.assertTrue(plan["firmware_script"].endswith("tools/stage-aurora-vendorfw.ps1"))

        oobe = plan["oobe_drivers"]
        post = plan["post_setup_drivers"]
        for expected in ("AppleMtpHid", "AppleDart", "AppleBcmWifi", "AppleBcmBluetooth", "AppleSmcBattery", "AppleTypeC", "AppleUsb4"):
            self.assertIn(expected, oobe)
        self.assertNotIn("AppleCentauriBus", oobe)
        for expected in ("AppleAgxWddm", "AppleMcaAudio", "AppleAopAudio", "AppleIsp", "AppleSdHost", "AppleAne", "AppleAvd", "AppleAve"):
            self.assertIn(expected, post)
        self.assertNotIn("AppleDisplay", post)
        self.assertIn("--hal-driver", plan["assemble_command"])
        self.assertIn("--storage-service", plan["assemble_command"])
        self.assertIn("AppleNvmeSart3", plan["assemble_command"])
        self.assertIn("NTAS2003", plan["assemble_command"])
        self.assertIn("--firmware-script", plan["assemble_command"])

    def test_dry_run_j813_m5_centauri_routing(self) -> None:
        plan = self._run_dry("j813")
        self.assertEqual(plan["sku"], "j813")
        self.assertEqual(plan["family"], "t8142")
        self.assertEqual(plan["storage"]["service"], "AppleNvmeSart3")
        self.assertEqual(plan["storage"]["acpi_id"], "NTAS2003")
        self.assertEqual(plan["halext"]["driver"], "AicHal")

        oobe = plan["oobe_drivers"]
        post = plan["post_setup_drivers"]
        for expected in ("AppleCentauriBus", "AppleCentauriWifi", "AppleCentauriBluetooth", "AppleCentauriHfpAudio", "AppleMtpHid"):
            self.assertIn(expected, oobe)
        self.assertNotIn("AppleBcmWifi", oobe)
        self.assertIn("AppleAopAudio", post)
        self.assertNotIn("AppleMcaAudio", post)
        self.assertNotIn("AppleSdHost", post)

    def test_dry_run_j313_m1_sart2_and_legacy_display_omitted(self) -> None:
        plan = self._run_dry("j313")
        self.assertEqual(plan["sku"], "j313")
        self.assertEqual(plan["family"], "t8103")
        self.assertEqual(plan["storage"]["service"], "AppleNvmeSart2")
        self.assertEqual(plan["storage"]["acpi_id"], "NTAS2002")
        self.assertIn("AppleSpi3Diag", plan["oobe_drivers"])
        self.assertIn("AppleBcmWifi", plan["oobe_drivers"])
        self.assertNotIn("AppleMtpHid", plan["oobe_drivers"])
        self.assertIn("AppleAgxWddm", plan["post_setup_drivers"])
        self.assertNotIn("AppleDisplay", plan["post_setup_drivers"])
        omitted_names = [entry["driver"] for entry in plan["omitted_drivers"]]
        self.assertIn("AppleDisplay", omitted_names)

    def test_dry_run_sart4_and_sku_exclusions(self) -> None:
        j804 = self._run_dry("j804")
        self.assertEqual(j804["storage"]["service"], "AppleNvmeSart4")
        self.assertEqual(j804["storage"]["acpi_id"], "NTAS2004")

        j714s = self._run_dry("j714s")
        self.assertEqual(j714s["storage"]["service"], "AppleNvmeSart4")
        self.assertEqual(j714s["storage"]["acpi_id"], "NTAS2004")

        # j704 excludes wireless-centauri and adds wireless-bcm + sdxc.
        j704 = self._run_dry("j704")
        self.assertIn("AppleBcmWifi", j704["oobe_drivers"])
        self.assertNotIn("AppleCentauriBus", j704["oobe_drivers"])
        self.assertIn("AppleSdHost", j704["post_setup_drivers"])

        # j700 excludes kbd-backlight.
        j700 = self._run_dry("j700")
        self.assertNotIn("AppleKbdBacklight", j700["oobe_drivers"])

    def test_stage_glass_end_to_end_invokes_assemble(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            ws = SyntheticWorkspace(root / "ws")
            (root / "ws").mkdir(exist_ok=True)
            certs_dir = root / "certs"
            certs_dir.mkdir()
            for src in (ws.root_cert, ws.inter_cert, ws.pub_cert, ws.hal_cert):
                (certs_dir / src.name).write_bytes(src.read_bytes())

            # Create synthetic drivers root matching a minimal synthetic Glass profile.
            glass = root / "glass"
            (glass / "tools" / "profiles").mkdir(parents=True)
            (glass / "tools" / "stage-aurora-vendorfw.ps1").write_text("Write-Output 'staged'\n", encoding="utf-8")
            (glass / "tools" / "profiles" / "families.json").write_text(
                json.dumps(
                    {
                        "schema_version": 1,
                        "base": ["aic-hal", "nvme", "agx-wddm", "pmp"],
                        "form_factors": {"laptop": ["smc-battery"], "imac": [], "desktop": []},
                        "traits": {
                            "wireless-centauri": ["centauri-wireless", "centauri-hfp-audio"],
                            "input-mtp": ["mtp-hid"],
                            "display-split-legacy": ["display"],
                        },
                        "soc_families": {
                            "t8142": {
                                "soc": "T8142",
                                "marketing_chip": "M5",
                                "generation": "M5",
                                "storage_service": "AppleNvmeSart3",
                                "storage_id": "NTAS2003",
                                "traits": ["wireless-centauri", "display-split-legacy"],
                                "laptop_traits": ["input-mtp"],
                                "imac_traits": [],
                            }
                        },
                    }
                ),
                encoding="utf-8",
            )
            (glass / "tools" / "profiles" / "skus.json").write_text(
                json.dumps(
                    {
                        "schema_version": 1,
                        "skus": [
                            {
                                "sku": "j813",
                                "name": "MacBook Air (13-inch, M5, 2026)",
                                "family": "t8142",
                                "form_factor": "laptop",
                                "status": "verified",
                                "mu_target": "j813",
                            }
                        ],
                    }
                ),
                encoding="utf-8",
            )

            drivers_root = root / "built-drivers"
            for name in (
                "AppleNvme",
                "AicHal",
                "ApplePmp",
                "AppleSmcBattery",
                "AppleMtpHid",
                "AppleCentauriBus",
                "AppleCentauriWifi",
                "AppleCentauriBluetooth",
                "AppleCentauriHfpAudio",
                "AppleAgxWddm",
            ):
                d = drivers_root / name
                d.mkdir(parents=True)
                if name == "AppleNvme":
                    (d / "AppleNvme.sys").write_bytes(b"MZ-NVME")
                    (d / "AppleNvme.inf").write_text(make_nvme_inf(), encoding="utf-8")
                    (d / "AppleNvme.cat").write_bytes(b"CAT")
                elif name == "AicHal":
                    (d / "HalExtAppleInterruptController.dll").write_bytes(b"MZ-HAL")
                    (d / "HalExtAppleInterruptController.inf").write_text("[Version]\n", encoding="utf-8")
                    (d / "HalExtAppleInterruptController.cat").write_bytes(b"CAT")
                else:
                    (d / f"{name}.inf").write_text("[Version]\n", encoding="utf-8")
                    (d / f"{name}.sys").write_bytes(b"MZ-DRV")
                    (d / f"{name}.cat").write_bytes(b"CAT")

            out_dir = root / "staged-out"
            res = run_cmd(
                [
                    sys.executable,
                    str(STAGE_GLASS),
                    "--sku", "j813",
                    "--glass-root", str(glass),
                    "--drivers-root", str(drivers_root),
                    "--certs-dir", str(certs_dir),
                    "--base-payload", str(ws.base_payload),
                    "--base-metadata", str(ws.base_metadata),
                    "--stage2", str(ws.stage2),
                    "--firmware", str(ws.firmware),
                    "--image", str(ws.image),
                    "--startup-choices", str(ws.bcd),
                    "--edition", "6=Windows 11 Pro",
                    "--output", str(out_dir),
                ]
            )
            self.assertEqual(res.returncode, 0, f"stage-glass failed:\nstdout={res.stdout}\nstderr={res.stderr}")

            payload = out_dir / "aurora-windows-j813.zip"
            self.assertTrue(payload.is_file())
            with zipfile.ZipFile(payload) as zf:
                names = set(zf.namelist())
                reg_text = zf.read("windows/winpe/certificate.reg").decode("ascii")
            self.assertIn("windows/winpe/storage/AppleNvme.sys", names)
            self.assertIn("windows/winpe/halext/HalExtAppleInterruptController.dll", names)
            self.assertIn("windows/setup/drivers/AppleCentauriBus/AppleCentauriBus.inf", names)
            self.assertIn("windows/setup/drivers/AppleMtpHid/AppleMtpHid.inf", names)
            self.assertIn("windows/setup/drivers-after-setup/AppleAgxWddm/AppleAgxWddm.inf", names)
            self.assertIn("windows/setup/firmware.ps1", names)
            self.assertIn(rf"\ROOT\Certificates\{sha1_upper(ws.root_cert.read_bytes())}]", reg_text)
            self.assertIn(rf"\CA\Certificates\{sha1_upper(ws.inter_cert.read_bytes())}]", reg_text)
            self.assertIn(rf"\TrustedPublisher\Certificates\{sha1_upper(ws.hal_cert.read_bytes())}]", reg_text)


if __name__ == "__main__":
    unittest.main()
