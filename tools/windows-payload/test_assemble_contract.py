#!/usr/bin/env python3
"""E2E and contract tests for Windows installer payload & live updater packaging.

Failure modes verified:
- Multi-cert certificate.reg routing (ROOT, CA, TrustedPublisher) and single-cert
  backward compatibility, plus DER validation for all cert inputs.
- Optional --hal-driver packaging into windows/winpe/halext/ and rejection when
  .inf, .cat, or HalExtAppleInterruptController.dll is missing.
- FM-NVME-1..5: --storage-driver boot-critical NOCLOBBER (0x00000012) gates:
  exactly one .sys, .inf, .cat (unless --allow-unsigned-storage), AddService
  flags == 0x00000012 (rejecting 0x00000002 and mistaken 0x00000006/0x04),
  StartType = 0 for fresh installer (and StartType in {0, 3} with 0x00000012
  for live updater), FLG_ADDREG_NOCLOBBER on DriverParameter, rejection of
  readonly=1 and unstamped $VAR$ tokens, ACPI\\<storage_id> binding check,
  and UTF-16LE / nested layout support.
- FM-PEP-1..5: Unified AppleCpuFreqPep Primitive INF validation ([DefaultInstall.NTARM64]
  + .Services, StartType = 0, LoadOrderGroup = Base, DefaultDestDir = 12,
  ServiceBinary = %12%\\AppleCpuFreqPep.sys; rejecting [Manufacturer],
  [DefaultUninstall], bare [DefaultInstall], unstamped $ARCH$, or StartType != 0),
  auto-staging Install-AppleCpuFreqPep.ps1 when absent in signed output dirs,
  --pep-driver offline WinPE staging in winpe/install.cmd, and OOBE/post-setup
  invocation in setup/drivers.cmd and setup/SetupComplete.cmd.
- FM-MU-1..6: Dynamic-RAM Mu .fd firmware verification: ARM64 'ARMd' magic at
  offset 0x38, auto-discovered/explicit aurora.mu-firmware.v1 manifest SHA-256
  and size parity, board/SoC device matching, rejection of retired split-display
  (j813-display-device), rejection of static 1 GiB GPU local-pool carveout
  (PcdAppleJ813GpuLocalPool=TRUE) unless --allow-static-gpu-pool is set, EFI
  partition headroom check, and strict WindowsSetupContract schema preservation
  in installer_data.json.
- FM-UPD-1..5: One-click live driver updater bundle (update-glass.py and
  stage-glass.py --emit-updater-bundle) across M1 (j313), M3 Max (j516c),
  M5 (j813), M5 Pro (j714s), and M6 (j804): resolved Glass plan routing with
  zero hardcoded Mac lists, explicit live-zero-reboot vs boot-critical
  reboot-required classification, --live-only and --only filtering, fail-closed
  --verify tamper/missing/extra-file detection on both directory and ZIP
  archives, and Update-AuroraDrivers.ps1/.cmd safety contracts.
"""

from __future__ import annotations

import hashlib
import json
import os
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
UPDATE_GLASS = HERE / "update-glass.py"
INSTALL_CMD = HERE / "winpe" / "install.cmd"
DRIVERS_CMD = HERE / "setup" / "drivers.cmd"
SETUP_COMPLETE_CMD = HERE / "setup" / "SetupComplete.cmd"
UPDATER_PS1 = HERE / "setup" / "Update-AuroraDrivers.ps1"
UPDATER_CMD = HERE / "setup" / "Update-AuroraDrivers.cmd"


def _resolve_glass_root() -> Path:
    env = os.environ.get("AURORA_GLASS_ROOT")
    if env:
        return Path(env).expanduser().resolve()
    return HERE.parents[2] / "AuroraSilicon"


GLASS_ROOT = _resolve_glass_root()


def make_der(tag_byte: int, payload: bytes) -> bytes:
    """Create a synthetic DER SEQUENCE payload (starts with 0x30)."""
    body = bytes([tag_byte]) + payload
    if len(body) < 128:
        return b"\x30" + bytes([len(body)]) + body
    length_bytes = len(body).to_bytes((len(body).bit_length() + 7) // 8, "big")
    return b"\x30" + bytes([0x80 | len(length_bytes)]) + length_bytes + body


def sha1_upper(data: bytes) -> str:
    return hashlib.sha1(data).hexdigest().upper()


def sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def make_mu_fd(size: int = 8192) -> bytes:
    """Create a minimal synthetic Mu .fd with a valid ARM64 boot image header ('ARMd' at 0x38)."""
    if size < 64:
        raise ValueError("Mu .fd fixture must be >= 64 bytes")
    buf = bytearray(b"\x55" * size)
    # Match Platform/*/*.fdf ARM64 boot header prefix + 'ARMd' magic at 0x38.
    buf[0:8] = bytes([0x01, 0x00, 0x00, 0x10, 0xFF, 0x1F, 0x00, 0x14])
    buf[0x38:0x3C] = b"ARMd"
    return bytes(buf)


def make_mu_manifest(
    fd_path: Path,
    *,
    device: str = "j813",
    fd_name: str = "J813MACBOOKAIR2026_EFI.fd",
    gpu_local_pool: bool = False,
    split_display: bool = False,
    sha256_override: str | None = None,
    size_override: int | None = None,
) -> dict:
    data = fd_path.read_bytes()
    features_on = ["ans", "ans-acpi", "ans-block-io", "ans-dxe", "ans-preserve", "aura-windows", "battery"]
    if device in ("j813", "j815"):
        features_on.extend(["g17-gpu", "j813-audio", "j813-unified-display", "n1-bus"])
    if gpu_local_pool:
        features_on.append("j813-gpu-local-pool")
    if split_display:
        features_on.append("j813-display-device")
    features_on = sorted(set(features_on))
    defines = {
        "BLD_*_NTASI_AURA_WINDOWS": "TRUE",
        "BLD_*_NTASI_J813_DISPLAY_DEVICE": "TRUE" if split_display else "FALSE",
        "BLD_*_NTASI_J813_GPU_LOCAL_POOL": "TRUE" if gpu_local_pool else "FALSE",
        "BLD_*_NTASI_J813_UNIFIED_DISPLAY": "TRUE" if device in ("j813", "j815") else "FALSE",
    }
    return {
        "schema": "aurora.mu-firmware.v1",
        "device": device,
        "configuration": device,
        "features_on": features_on,
        "features_off": [] if gpu_local_pool else ["j813-gpu-local-pool"],
        "defines": defines,
        "source": {
            "commit": "63c114a126ffb70a4dd19c58a75d2da78100a77c",
            "tree": "0123456789abcdef0123456789abcdef01234567",
            "clean": True,
        },
        "build": {
            "toolchain": "sha256:test-toolchain",
            "images_verified": 42,
            "log": "build.log",
        },
        "firmware": {
            "name": fd_name,
            "size": size_override if size_override is not None else len(data),
            "sha256": sha256_override if sha256_override is not None else sha256_bytes(data),
        },
    }


def make_nvme_inf(
    *,
    sart2_start: str = "3",
    sart3_start: str = "0",
    sart4_start: str = "0",
    sart2_flags: str = "%SPSVCINST_ASSOCSERVICE_NOCLOBBER_STARTTYPE%",
    sart3_flags: str = "%SPSVCINST_ASSOCSERVICE_NOCLOBBER_STARTTYPE%",
    sart4_flags: str = "%SPSVCINST_ASSOCSERVICE_NOCLOBBER_STARTTYPE%",
    noclobber_value: str = "0x00000012",
    driver_param_flags: str = "0x00000002",
    readonly_suffix: str = "",
    include_sart4_model: bool = True,
) -> str:
    sart4_model_line = "%AppleNvme.Sart4.DeviceDesc% = AppleNvme_Sart4, ACPI\\NTAS2004\n" if include_sart4_model else ""
    return (
        "[Version]\n"
        'Signature = "$WINDOWS NT$"\n'
        "Class = SCSIAdapter\n"
        "DriverVer = 01/01/2027,0.27.14.3\n"
        "CatalogFile = AppleNvme.cat\n"
        "PnpLockdown = 1\n\n"
        "[Manufacturer]\n"
        "%ManufacturerName% = Models,NTARM64.10.0...26100\n\n"
        "[Models.NTARM64.10.0...26100]\n"
        "%AppleNvme.Sart2.DeviceDesc% = AppleNvme_Sart2, ACPI\\NTAS2002\n"
        "%AppleNvme.Sart3.DeviceDesc% = AppleNvme_Sart3, ACPI\\NTAS2003\n"
        f"{sart4_model_line}\n"
        "[AppleNvme_Sart2.NT.Services]\n"
        f"AddService = AppleNvmeSart2, {sart2_flags}, AppleNvme_Sart2_Service\n\n"
        "[AppleNvme_Sart3.NT.Services]\n"
        f"AddService = AppleNvmeSart3, {sart3_flags}, AppleNvme_Sart3_Service\n\n"
        "[AppleNvme_Sart4.NT.Services]\n"
        f"AddService = AppleNvmeSart4, {sart4_flags}, AppleNvme_Sart4_Service\n\n"
        "[AppleNvme_Sart2_Service]\n"
        "ServiceType = 1\n"
        f"StartType = {sart2_start}\n"
        "ErrorControl = 1\n"
        "AddReg = AppleNvme_Sart2_Parameters\n\n"
        "[AppleNvme_Sart3_Service]\n"
        "ServiceType = 1\n"
        f"StartType = {sart3_start}\n"
        "ErrorControl = 1\n"
        "AddReg = AppleNvme_Sart3_Parameters\n\n"
        "[AppleNvme_Sart4_Service]\n"
        "ServiceType = 1\n"
        f"StartType = {sart4_start}\n"
        "ErrorControl = 1\n"
        "AddReg = AppleNvme_Sart4_Parameters\n\n"
        "[AppleNvme_Sart2_Parameters]\n"
        f'HKR,"Parameters\\Device","DriverParameter",{driver_param_flags},"profile=modern;sart=2{readonly_suffix}"\n\n'
        "[AppleNvme_Sart3_Parameters]\n"
        f'HKR,"Parameters\\Device","DriverParameter",{driver_param_flags},"profile=modern;sart=3{readonly_suffix}"\n\n'
        "[AppleNvme_Sart4_Parameters]\n"
        f'HKR,"Parameters\\Device","DriverParameter",{driver_param_flags},"profile=modern;sart=4{readonly_suffix}"\n\n'
        "[Strings]\n"
        'ManufacturerName = "Aurora Silicon"\n'
        'AppleNvme.Sart2.DeviceDesc = "Apple ANS NVMe controller (SARTv2)"\n'
        'AppleNvme.Sart3.DeviceDesc = "Apple ANS NVMe controller (SARTv3)"\n'
        'AppleNvme.Sart4.DeviceDesc = "Apple ANS NVMe controller (SARTv4)"\n'
        "SPSVCINST_ASSOCSERVICE = 0x00000002\n"
        f"SPSVCINST_ASSOCSERVICE_NOCLOBBER_STARTTYPE = {noclobber_value}\n"
    )


def make_pep_inf(
    *,
    section_name: str = "DefaultInstall.NTARM64",
    start_type: str = "0",
    load_order_group: str = "Base",
    default_dest_dir: str = "12",
    service_binary: str = r"%12%\AppleCpuFreqPep.sys",
    add_manufacturer: bool = False,
    add_uninstall: bool = False,
) -> str:
    extra = ""
    if add_manufacturer:
        extra += "\n[Manufacturer]\n%ProviderName% = Models,NTARM64\n[Models.NTARM64]\n%Desc% = Legacy, ACPI\\AURA8142\n"
    if add_uninstall:
        extra += "\n[DefaultUninstall.NTARM64]\nDelFiles = DriverCopyFiles\n"
    return (
        "[Version]\n"
        'Signature = "$WINDOWS NT$"\n'
        "Class = System\n"
        "ClassGuid = {4D36E97D-E325-11CE-BFC1-08002BE10318}\n"
        "Provider = %ProviderName%\n"
        "DriverVer = 01/01/2027,1.0.0.1\n"
        "CatalogFile = AppleCpuFreqPep.cat\n"
        "PnpLockdown = 1\n\n"
        "[DestinationDirs]\n"
        f"DefaultDestDir = {default_dest_dir}\n\n"
        "[SourceDisksNames]\n"
        '1 = %DiskName%,,,""\n\n'
        "[SourceDisksFiles]\n"
        "AppleCpuFreqPep.sys = 1,,\n\n"
        f"[{section_name}]\n"
        "CopyFiles = DriverCopyFiles\n\n"
        "[DriverCopyFiles]\n"
        "AppleCpuFreqPep.sys\n\n"
        f"[{section_name}.Services]\n"
        "AddService = AppleCpuFreqPep, 0x00000000, AppleCpuFreqPep_Service\n\n"
        "[AppleCpuFreqPep_Service]\n"
        "DisplayName = %AppleCpuFreqPep.ServiceDesc%\n"
        "ServiceType = 1\n"
        f"StartType = {start_type}\n"
        "ErrorControl = 1\n"
        f"LoadOrderGroup = {load_order_group}\n"
        f"ServiceBinary = {service_binary}\n"
        f"{extra}\n"
        "[Strings]\n"
        'ProviderName = "Aurora Silicon"\n'
        'DiskName = "Aurora Silicon Apple Silicon CPU Frequency & Power PEP"\n'
        'AppleCpuFreqPep.ServiceDesc = "Apple Silicon CPU Frequency and Power Management PEP"\n'
    )


def make_pnp_driver_inf(name: str, *, driver_ver: str = "01/01/2027,0.1.998.0") -> str:
    return (
        "[Version]\n"
        'Signature = "$WINDOWS NT$"\n'
        "Class = System\n"
        f"DriverVer = {driver_ver}\n"
        f"CatalogFile = {name}.cat\n\n"
        "[Manufacturer]\n"
        "%Mfr% = Models,NTARM64\n\n"
        "[Models.NTARM64]\n"
        f"%Desc% = {name}_Inst, ACPI\\AURA9999\n\n"
        f"[{name}_Inst.NT.Services]\n"
        f"AddService = {name}, 0x00000002, {name}_Service\n\n"
        f"[{name}_Service]\n"
        "ServiceType = 1\n"
        "StartType = 3\n"
        "ErrorControl = 1\n\n"
        "[Strings]\n"
        'Mfr = "Aurora Silicon"\n'
        f'Desc = "{name}"\n'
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
        self.firmware.write_bytes(make_mu_fd())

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

        self.pep_dir = root / "pep"
        self.pep_dir.mkdir()
        (self.pep_dir / "AppleCpuFreqPep.sys").write_bytes(b"MZ-PEP")
        (self.pep_dir / "AppleCpuFreqPep.inf").write_text(make_pep_inf(), encoding="utf-8")
        (self.pep_dir / "AppleCpuFreqPep.cat").write_bytes(b"CAT-PEP")
        (self.pep_dir / "Install-AppleCpuFreqPep.ps1").write_text("Write-Output 'pep'\n", encoding="utf-8")

        self.drivers_dir = root / "drivers"
        (self.drivers_dir / "AppleMtpHid").mkdir(parents=True)
        (self.drivers_dir / "AppleMtpHid" / "AppleMtpHid.inf").write_text(
            make_pnp_driver_inf("AppleMtpHid"), encoding="utf-8"
        )

        self.post_drivers_dir = root / "drivers-after-setup"
        (self.post_drivers_dir / "AppleAgxWddm").mkdir(parents=True)
        (self.post_drivers_dir / "AppleAgxWddm" / "AppleAgxWddm.inf").write_text(
            make_pnp_driver_inf("AppleAgxWddm"), encoding="utf-8"
        )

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


def populate_signed_drivers_for_plan(
    drivers_root: Path,
    plan: dict,
    *,
    nvme_start_mode: str = "internal-boot",
    include_pep_ps1_in_signed_dir: bool = False,
) -> None:
    """Populate realistic signed driver fixtures matching a resolved Glass plan.

    By default omits Install-AppleCpuFreqPep.ps1 inside drivers_root/AppleCpuFreqPep
    to mirror batch-sign-and-catalog.py's clean signed output and prove that
    stage-glass.py / update-glass.py auto-stage it from Glass.
    """
    svc = plan["storage"]["service"]
    if nvme_start_mode == "internal-boot":
        s2 = "0" if svc == "AppleNvmeSart2" else "3"
        s3 = "0" if svc == "AppleNvmeSart3" else "3"
        s4 = "0" if svc == "AppleNvmeSart4" else "3"
    else:
        s2 = s3 = s4 = "3"

    all_names = ["AppleNvme", "AicHal", *plan["oobe_drivers"], *plan["post_setup_drivers"]]
    for name in all_names:
        d = drivers_root / name
        d.mkdir(parents=True, exist_ok=True)
        if name == "AppleNvme":
            (d / "AppleNvme.sys").write_bytes(b"MZ-NVME")
            (d / "AppleNvme.inf").write_text(
                make_nvme_inf(sart2_start=s2, sart3_start=s3, sart4_start=s4),
                encoding="utf-8",
            )
            (d / "AppleNvme.cat").write_bytes(b"CAT-NVME")
        elif name == "AicHal":
            (d / "HalExtAppleInterruptController.dll").write_bytes(b"MZ-HAL")
            (d / "HalExtAppleInterruptController.inf").write_text(
                '[Version]\nSignature="$WINDOWS NT$"\nDriverVer=01/01/2027,1.0.0.1\n',
                encoding="utf-8",
            )
            (d / "HalExtAppleInterruptController.cat").write_bytes(b"CAT-HAL")
        elif name == "AppleCpuFreqPep":
            (d / "AppleCpuFreqPep.sys").write_bytes(b"MZ-PEP")
            (d / "AppleCpuFreqPep.inf").write_text(make_pep_inf(), encoding="utf-8")
            (d / "AppleCpuFreqPep.cat").write_bytes(b"CAT-PEP")
            if include_pep_ps1_in_signed_dir:
                (d / "Install-AppleCpuFreqPep.ps1").write_text("Write-Output 'pep'\n", encoding="utf-8")
        elif name == "AppleTso":
            # Real Glass AppleTso is PE-only (no .inf / .cat).
            (d / "AppleTso.sys").write_bytes(b"MZ-TSO")
        else:
            (d / f"{name}.inf").write_text(make_pnp_driver_inf(name), encoding="utf-8")
            (d / f"{name}.sys").write_bytes(f"MZ-{name}".encode("ascii"))
            (d / f"{name}.cat").write_bytes(f"CAT-{name}".encode("ascii"))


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
            lower_hal = Path(td) / "hal-lower"
            lower_hal.mkdir()
            (lower_hal / "halextappleinterruptcontroller.dll").write_bytes(b"MZ-HAL")
            (lower_hal / "aic.inf").write_text("[Version]\n", encoding="utf-8")
            (lower_hal / "aic.cat").write_bytes(b"CAT")
            ok = run_cmd(ws.base_args() + ["--certificate", str(ws.pub_cert), "--hal-driver", str(lower_hal)])
            self.assertEqual(ok.returncode, 0, ok.stderr)

            for omit in ("HalExtAppleInterruptController.dll", "HalExtAppleInterruptController.inf", "HalExtAppleInterruptController.cat"):
                broken = Path(td) / f"hal-missing-{omit}"
                broken.mkdir()
                for name in ("HalExtAppleInterruptController.dll", "HalExtAppleInterruptController.inf", "HalExtAppleInterruptController.cat"):
                    if name != omit:
                        (broken / name).write_bytes(b"DATA")
                res = run_cmd(ws.base_args() + ["--certificate", str(ws.pub_cert), "--hal-driver", str(broken)])
                self.assertNotEqual(res.returncode, 0, f"expected rejection when HAL missing {omit}")

    def test_storage_driver_gates_cat_inf_starttype_and_noclobber_0x00000012(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            ws = SyntheticWorkspace(Path(td))

            # Missing .cat rejected by default.
            (ws.storage_dir / "AppleNvme.cat").unlink()
            res = run_cmd(ws.base_args() + ["--certificate", str(ws.pub_cert)])
            self.assertNotEqual(res.returncode, 0)
            self.assertIn(".cat", res.stderr.lower())

            # Explicitly allowing unsigned storage passes when StartType=0 & NOCLOBBER 0x00000012 hold.
            res_unsigned = run_cmd(
                ws.base_args() + ["--certificate", str(ws.pub_cert), "--allow-unsigned-storage"]
            )
            self.assertEqual(res_unsigned.returncode, 0, res_unsigned.stderr)

            # Restore .cat, break NOCLOBBER to plain 0x00000002 -> rejected (FM-NVME-1).
            (ws.storage_dir / "AppleNvme.cat").write_bytes(b"CAT-NVME")
            (ws.storage_dir / "AppleNvme.inf").write_text(
                make_nvme_inf(noclobber_value="0x00000002"), encoding="utf-8"
            )
            res_no_noclobber = run_cmd(ws.base_args() + ["--certificate", str(ws.pub_cert)])
            self.assertNotEqual(res_no_noclobber.returncode, 0)
            self.assertIn("0x00000012", res_no_noclobber.stderr)

            # Wrong flag bit 0x00000006 (SPSVCINST_DELETEEVENTLOGENTRY) -> rejected (FM-NVME-2).
            (ws.storage_dir / "AppleNvme.inf").write_text(
                make_nvme_inf(noclobber_value="0x00000006"), encoding="utf-8"
            )
            res_wrong_bit = run_cmd(ws.base_args() + ["--certificate", str(ws.pub_cert)])
            self.assertNotEqual(res_wrong_bit.returncode, 0)
            self.assertIn("SPSVCINST_DELETEEVENTLOGENTRY", res_wrong_bit.stderr)

            # Break StartType to 3 -> rejected (FM-NVME-3).
            (ws.storage_dir / "AppleNvme.inf").write_text(make_nvme_inf(sart3_start="3"), encoding="utf-8")
            res_start3 = run_cmd(ws.base_args() + ["--certificate", str(ws.pub_cert)])
            self.assertNotEqual(res_start3.returncode, 0)
            self.assertIn("StartType", res_start3.stderr)

            # Unresolved template token -> rejected (FM-NVME-3).
            (ws.storage_dir / "AppleNvme.inf").write_text(
                make_nvme_inf(sart3_start="$SART3_START_TYPE$"), encoding="utf-8"
            )
            res_token = run_cmd(ws.base_args() + ["--certificate", str(ws.pub_cert)])
            self.assertNotEqual(res_token.returncode, 0)
            self.assertIn("unstamped", res_token.stderr.lower())

            # Diagnostic readonly=1 package -> rejected (FM-NVME-3).
            (ws.storage_dir / "AppleNvme.inf").write_text(
                make_nvme_inf(readonly_suffix=";readonly=1"), encoding="utf-8"
            )
            res_ro = run_cmd(ws.base_args() + ["--certificate", str(ws.pub_cert)])
            self.assertNotEqual(res_ro.returncode, 0)
            self.assertIn("readonly=1", res_ro.stderr)

            # DriverParameter without FLG_ADDREG_NOCLOBBER (0x00000002) -> rejected.
            (ws.storage_dir / "AppleNvme.inf").write_text(
                make_nvme_inf(driver_param_flags="0x00000000"), encoding="utf-8"
            )
            res_param_clobber = run_cmd(ws.base_args() + ["--certificate", str(ws.pub_cert)])
            self.assertNotEqual(res_param_clobber.returncode, 0)
            self.assertIn("FLG_ADDREG_NOCLOBBER", res_param_clobber.stderr)

            # Missing expected ACPI\NTAS2004 binding when targeting SART4 -> rejected (FM-NVME-4).
            (ws.storage_dir / "AppleNvme.inf").write_text(
                make_nvme_inf(include_sart4_model=False), encoding="utf-8"
            )
            sart4_args = [
                a if a != "AppleNvmeSart3" else "AppleNvmeSart4"
                for a in ws.base_args()
            ]
            sart4_args = [a if a != "NTAS2003" else "NTAS2004" for a in sart4_args]
            res_hwid = run_cmd(sart4_args + ["--certificate", str(ws.pub_cert)])
            self.assertNotEqual(res_hwid.returncode, 0)
            self.assertIn("NTAS2004", res_hwid.stderr)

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

    def test_pep_primitive_inf_packaged_and_fail_closed_gates(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            ws = SyntheticWorkspace(Path(td))
            res = run_cmd(
                ws.base_args()
                + [
                    "--certificate", str(ws.pub_cert),
                    "--pep-driver", str(ws.pep_dir),
                ]
            )
            self.assertEqual(res.returncode, 0, res.stderr)
            payload = ws.output / "aurora-windows-j516c.zip"
            with zipfile.ZipFile(payload) as zf:
                names = set(zf.namelist())
            self.assertIn("windows/winpe/pep/AppleCpuFreqPep.sys", names)
            self.assertIn("windows/winpe/pep/AppleCpuFreqPep.inf", names)
            self.assertIn("windows/winpe/pep/AppleCpuFreqPep.cat", names)
            self.assertIn("windows/winpe/pep/Install-AppleCpuFreqPep.ps1", names)

            # Reject legacy [Manufacturer] (FM-PEP-1), [DefaultUninstall] (FM-PEP-2),
            # undecorated [DefaultInstall], unstamped $ARCH$, StartType != 0, wrong Group (FM-PEP-3).
            bad_cases = [
                ("manufacturer", make_pep_inf(add_manufacturer=True), "Primitive INF"),
                ("uninstall", make_pep_inf(add_uninstall=True), "defaultuninstall"),
                ("undecorated", make_pep_inf(section_name="DefaultInstall"), "DefaultInstall.NTARM64"),
                ("unstamped", make_pep_inf(section_name="DefaultInstall.NT$ARCH$"), "$ARCH$"),
                ("start3", make_pep_inf(start_type="3"), "StartType"),
                ("badgroup", make_pep_inf(load_order_group="Extended Base"), "LoadOrderGroup"),
                ("baddest", make_pep_inf(default_dest_dir="13"), "DefaultDestDir"),
            ]
            for label, inf_text, expected_err in bad_cases:
                with self.subTest(case=label):
                    bad_pep = Path(td) / f"pep-{label}"
                    bad_pep.mkdir()
                    (bad_pep / "AppleCpuFreqPep.sys").write_bytes(b"MZ-PEP")
                    (bad_pep / "AppleCpuFreqPep.cat").write_bytes(b"CAT-PEP")
                    (bad_pep / "AppleCpuFreqPep.inf").write_text(inf_text, encoding="utf-8")
                    bad_res = run_cmd(
                        ws.base_args() + ["--certificate", str(ws.pub_cert), "--pep-driver", str(bad_pep)]
                    )
                    self.assertNotEqual(bad_res.returncode, 0, f"expected PEP rejection for {label}")
                    self.assertIn(expected_err.lower(), bad_res.stderr.lower())

    def test_mu_firmware_dynamic_ram_header_and_manifest_gates(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            ws = SyntheticWorkspace(root / "ws", efi_size="500MB")

            # FM-MU-1: Corrupt Mu.fd missing 'ARMd' magic rejected.
            bad_fd = root / "bad.fd"
            bad_fd.write_bytes(b"\x00" * 4096)
            bad_args = [str(bad_fd) if a == str(ws.firmware) else a for a in ws.base_args(board="j813")]
            res_bad_fd = run_cmd(bad_args + ["--certificate", str(ws.pub_cert)])
            self.assertNotEqual(res_bad_fd.returncode, 0)
            self.assertIn("ARMd", res_bad_fd.stderr)

            # Valid dynamic-RAM manifest co-located beside Mu.fd (auto-discovered) passes.
            mf_path = ws.firmware.parent / "manifest.json"
            mf_path.write_text(
                json.dumps(make_mu_manifest(ws.firmware, device="j813", gpu_local_pool=False), indent=2),
                encoding="utf-8",
            )
            res_ok = run_cmd(ws.base_args(board="j813") + ["--certificate", str(ws.pub_cert)])
            self.assertEqual(res_ok.returncode, 0, res_ok.stderr)

            # FM-MU-6: installer_data.json keeps strict WindowsSetupContract windows_setup keys.
            meta = json.loads((ws.output / "installer_data.json").read_text(encoding="utf-8"))
            self.assertEqual(
                set(meta["os_list"][0]["windows_setup"].keys()),
                {"kind", "image_sha256", "image_bytes", "image_title", "setup_image_index", "editions"},
            )

            # FM-MU-2: Tampered SHA-256 in manifest rejected.
            mf_path.write_text(
                json.dumps(make_mu_manifest(ws.firmware, device="j813", sha256_override="0" * 64), indent=2),
                encoding="utf-8",
            )
            res_sha = run_cmd(ws.base_args(board="j813") + ["--certificate", str(ws.pub_cert)])
            self.assertNotEqual(res_sha.returncode, 0)
            self.assertIn("SHA-256 mismatch", res_sha.stderr)

            # FM-MU-3: Wrong board manifest (j313 staged for j813) rejected.
            mf_path.write_text(
                json.dumps(make_mu_manifest(ws.firmware, device="j313", fd_name="J313_EFI.fd"), indent=2),
                encoding="utf-8",
            )
            res_board = run_cmd(ws.base_args(board="j813") + ["--certificate", str(ws.pub_cert)])
            self.assertNotEqual(res_board.returncode, 0)
            self.assertIn("does not match target board", res_board.stderr)

            # FM-MU-4: Stale static 1 GiB GPU pool carveout rejected by default, accepted with opt-in flag.
            mf_path.write_text(
                json.dumps(make_mu_manifest(ws.firmware, device="j813", gpu_local_pool=True), indent=2),
                encoding="utf-8",
            )
            res_pool = run_cmd(ws.base_args(board="j813") + ["--certificate", str(ws.pub_cert)])
            self.assertNotEqual(res_pool.returncode, 0)
            self.assertIn("PcdAppleJ813GpuLocalPool", res_pool.stderr)

            res_pool_optin = run_cmd(
                ws.base_args(board="j813") + ["--certificate", str(ws.pub_cert), "--allow-static-gpu-pool"]
            )
            self.assertEqual(res_pool_optin.returncode, 0, res_pool_optin.stderr)

            # FM-MU-5: Retired split display rejected unconditionally (even with --allow-static-gpu-pool).
            mf_path.write_text(
                json.dumps(make_mu_manifest(ws.firmware, device="j813", split_display=True), indent=2),
                encoding="utf-8",
            )
            res_split = run_cmd(
                ws.base_args(board="j813") + ["--certificate", str(ws.pub_cert), "--allow-static-gpu-pool"]
            )
            self.assertNotEqual(res_split.returncode, 0)
            self.assertIn("split display", res_split.stderr.lower())

    def test_efi_partition_size_headroom_and_macho_boot_warning(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            ws_small = SyntheticWorkspace(Path(td) / "small", efi_size="64MB")
            res_small = run_cmd(ws_small.base_args() + ["--certificate", str(ws_small.pub_cert)])
            self.assertNotEqual(res_small.returncode, 0)
            self.assertIn("EFI", res_small.stderr)

            ws_ok = SyntheticWorkspace(Path(td) / "ok", efi_size="500MB")
            res_ok = run_cmd(ws_ok.base_args(board="j813") + ["--certificate", str(ws_ok.pub_cert)])
            self.assertEqual(res_ok.returncode, 0, res_ok.stderr)
            meta = json.loads((ws_ok.output / "installer_data.json").read_text(encoding="utf-8"))
            self.assertEqual(
                meta["os_list"][0]["aurora_macho_boot"]["confined_members"],
                ["esp/m1n1/boot-ctxr.bin"],
            )

            ws_warn = SyntheticWorkspace(Path(td) / "warn", efi_size="500MB", macho_boot=False)
            res_warn = run_cmd(ws_warn.base_args(board="j813") + ["--certificate", str(ws_warn.pub_cert)])
            self.assertEqual(res_warn.returncode, 0, res_warn.stderr)
            self.assertIn("aurora_macho_boot", res_warn.stderr)


class ScriptContractTests(unittest.TestCase):
    def test_install_cmd_dynamic_control_set_halext_and_pep_staging(self) -> None:
        text = INSTALL_CMD.read_text(encoding="utf-8")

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
        self.assertIn(r'"HKLM\NEWSYS\%CS%\Control\OSExtensionDatabase\VEN_APPL&DEV_0008"', text)
        self.assertRegex(text, r"HALExtension\s+REG_SZ\s+HalExtAppleInterruptController\.dll")
        self.assertIn('call :stop "The HAL extension', text)

        # Optional X:\aurora\pep offline DISM + guarded System32\drivers copy + boot-start Services\AppleCpuFreqPep.
        self.assertIn(r"if exist X:\aurora\pep", text)
        self.assertIn(r"/Add-Driver /Driver:X:\aurora\pep /Recurse /ForceUnsigned", text)
        self.assertIn(r"AppleCpuFreqPep.sys", text)
        # Guard copy behind `if not exist` so PnpLockdown=1 from DISM never hits Access Denied.
        pep_block = text[text.index(r"if exist X:\aurora\pep"):text.index("reg load HKLM\\NEWSYS")]
        guard_pos = pep_block.index(r"if not exist W:\Windows\System32\drivers\AppleCpuFreqPep.sys (")
        copy_pos = pep_block.index(r"copy /y X:\aurora\pep\AppleCpuFreqPep.sys")
        self.assertLess(guard_pos, copy_pos)
        self.assertIn(r"HKLM\NEWSYS\%CS%\Services\AppleCpuFreqPep", text)
        self.assertIn("Group REG_SZ Base", text)
        self.assertIn("Start REG_DWORD 0", text)
        self.assertIn('call :stop "The CPU frequency PEP driver', text)

    def test_drivers_cmd_mounts_esp_runs_vendorfw_pnputil_and_pep_script(self) -> None:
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
        self.assertIn(r"C:\AuroraSetup\drivers\AppleCpuFreqPep\Install-AppleCpuFreqPep.ps1", text)
        fw_pos = text.index("firmware.ps1")
        pnp_pos = text.index("pnputil")
        pep_pos = text.index("Install-AppleCpuFreqPep.ps1")
        self.assertLess(fw_pos, pnp_pos)
        self.assertLess(pnp_pos, pep_pos)

    def test_setup_complete_cmd_guards_empty_free_drive_letter_and_pep_fallback(self) -> None:
        text = SETUP_COMPLETE_CMD.read_text(encoding="utf-8")
        self.assertIn("set FREE=", text)
        self.assertIn("if not defined FREE", text)
        self.assertIn(r"C:\AuroraSetup\drivers-after-setup\AppleCpuFreqPep\Install-AppleCpuFreqPep.ps1", text)
        guard_pos = text.index("if not defined FREE")
        mount_pos = text.index("mountvol %FREE%")
        rd_pos = text.index("rd /s /q")
        self.assertLess(guard_pos, mount_pos)
        self.assertLess(guard_pos, rd_pos)

    def test_one_click_updater_scripts_enforce_integrity_and_boot_critical_guards(self) -> None:
        ps1 = UPDATER_PS1.read_text(encoding="utf-8")
        cmd = UPDATER_CMD.read_text(encoding="utf-8")

        self.assertIn("Update-AuroraDrivers.ps1", cmd)
        self.assertIn("aurora.windows-updater.v1", ps1)
        self.assertIn("Assert-BundleIntegrity", ps1)
        self.assertIn("Win32_BaseBoard", ps1)
        self.assertIn("[string]$Mode = 'LiveOnly'", ps1)
        self.assertIn("[switch]$IncludeBootCritical", ps1)
        self.assertIn("Assert-NvmeNoClobberInf", ps1)
        self.assertIn("CriticalDeviceDatabase", ps1)
        self.assertIn("primitive-pep-script", ps1)
        self.assertIn("exit 3010", ps1)
        # Verify integrity check runs before any pnputil / driver install.
        self.assertLess(ps1.index("Assert-BundleIntegrity -ManifestObj"), ps1.index("pnputil.exe"))

        # Review fix #2: AicHal verifies System32 DLL SHA-256 + OSExtensionDatabase and never silently PASSes stale HALs.
        hal_block = ps1[ps1.index("elseif ($method -eq 'halext-stage-reboot')"):ps1.index("elseif ($method -eq 'pnputil-stage-reboot')")]
        self.assertIn(r"OSExtensionDatabase\VEN_APPL&DEV_0008", hal_block)
        self.assertIn("HalExtAppleInterruptController.dll", hal_block)
        self.assertIn("already-current", hal_block)
        self.assertIn("offline-winpe-required", hal_block)
        self.assertIn("native-aic-hal-deployment.md", hal_block)
        self.assertNotIn("pnputil.exe", hal_block)
        self.assertIn("exit 2", ps1)

        # Review fix #3: PE-only AppleTso.sys uses MoveFileExW delayed replacement on sharing violation and skips reboot when already-current.
        pe_block = ps1[ps1.index("elseif ($method -eq 'pe-only-stage-reboot')"):ps1.index("Unsupported install_method")]
        self.assertIn("Register-PendingFileReplacement", pe_block)
        self.assertIn("already-current", pe_block)
        self.assertIn("pending-reboot-replacement", pe_block)
        self.assertIn("[System.IO.File]::Copy", pe_block)
        self.assertIn("MoveFileExW", ps1)
        self.assertIn("0x00000005", ps1)

        # Review fix #4: AppleNvme wraps pnputil in try/finally restoring both Start=0 (safely) and CriticalDeviceDatabase before rethrowing.
        nvme_block = ps1[ps1.index("elseif ($method -eq 'pnputil-stage-boot-storage')"):ps1.index("elseif ($method -eq 'halext-stage-reboot')")]
        self.assertIn("try {", nvme_block)
        self.assertIn("finally {", nvme_block)
        self.assertNotIn("-ErrorAction Stop", nvme_block)
        self.assertIn("Guard restored CriticalDeviceDatabase", nvme_block)
        self.assertIn("if ($null -ne $nvmeErr)", nvme_block)

        # Review fix #6: -Drivers filter fails closed on unknown driver names.
        self.assertIn("$unknownDrivers", ps1)
        self.assertIn("Unknown driver(s) passed via -Drivers", ps1)


class StageGlassAndUpdaterE2ETests(unittest.TestCase):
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
        self.assertEqual(plan["storage"]["noclobber_flags"], "0x00000012")
        self.assertEqual(plan["halext"]["driver"], "AicHal")
        self.assertEqual(plan["pep"]["driver"], "AppleCpuFreqPep")
        self.assertTrue(plan["pep"]["primitive_inf"])
        self.assertTrue(plan["firmware_script"].endswith("tools/stage-aurora-vendorfw.ps1"))

        oobe = plan["oobe_drivers"]
        post = plan["post_setup_drivers"]
        for expected in ("AppleCpuFreqPep", "AppleMtpHid", "AppleDart", "AppleBcmWifi", "AppleBcmBluetooth", "AppleSmcBattery", "AppleTypeC", "AppleUsb4"):
            self.assertIn(expected, oobe)
        self.assertNotIn("AppleCentauriBus", oobe)
        for expected in ("AppleAgxWddm", "AppleMcaAudio", "AppleAopAudio", "AppleIsp", "AppleSdHost", "AppleAne", "AppleAvd", "AppleAve"):
            self.assertIn(expected, post)
        self.assertNotIn("AppleDisplay", post)
        self.assertIn("--hal-driver", plan["assemble_command"])
        self.assertIn("--pep-driver", plan["assemble_command"])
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
        self.assertEqual(plan["pep"]["driver"], "AppleCpuFreqPep")

        oobe = plan["oobe_drivers"]
        post = plan["post_setup_drivers"]
        for expected in ("AppleCpuFreqPep", "AppleCentauriBus", "AppleCentauriWifi", "AppleCentauriBluetooth", "AppleCentauriHfpAudio", "AppleMtpHid"):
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
        self.assertNotIn("AppleDisplay", plan["oobe_drivers"])
        self.assertNotIn("AppleDisplay", plan["post_setup_drivers"])

    def test_dry_run_sart4_and_sku_exclusions(self) -> None:
        j804 = self._run_dry("j804")
        self.assertEqual(j804["storage"]["service"], "AppleNvmeSart4")
        self.assertEqual(j804["storage"]["acpi_id"], "NTAS2004")

        j714s = self._run_dry("j714s")
        self.assertEqual(j714s["storage"]["service"], "AppleNvmeSart4")
        self.assertEqual(j714s["storage"]["acpi_id"], "NTAS2004")

        j704 = self._run_dry("j704")
        self.assertIn("AppleBcmWifi", j704["oobe_drivers"])
        self.assertNotIn("AppleCentauriBus", j704["oobe_drivers"])
        self.assertIn("AppleSdHost", j704["post_setup_drivers"])

        j700 = self._run_dry("j700")
        self.assertNotIn("AppleKbdBacklight", j700["oobe_drivers"])

    def test_stage_glass_and_updater_e2e_multi_mac_matrix(self) -> None:
        """Full E2E: Glass plan -> stage-glass (--emit-updater-bundle) -> verify artifacts across M1, M5, M5 Pro."""
        matrix = [
            ("j313", "T8103", "AppleNvmeSart2", "NTAS2002", "J313MacBookAirMid2020_EFI.fd"),
            ("j813", "T8142", "AppleNvmeSart3", "NTAS2003", "J813MACBOOKAIR2026_EFI.fd"),
            ("j714s", "T6050", "AppleNvmeSart4", "NTAS2004", "J714sMacBookPro14M5Pro_EFI.fd"),
        ]
        for sku, expected_soc, expected_svc, expected_acpi, fd_name in matrix:
            with self.subTest(sku=sku), tempfile.TemporaryDirectory() as td:
                root = Path(td)
                ws = SyntheticWorkspace(root / "ws")
                certs_dir = root / "certs"
                certs_dir.mkdir()
                for src in (ws.root_cert, ws.inter_cert, ws.pub_cert, ws.hal_cert):
                    (certs_dir / src.name).write_bytes(src.read_bytes())

                # Co-locate dynamic-RAM aurora.mu-firmware.v1 manifest beside Mu.fd.
                (ws.firmware.parent / "manifest.json").write_text(
                    json.dumps(
                        make_mu_manifest(ws.firmware, device=sku, fd_name=fd_name, gpu_local_pool=False),
                        indent=2,
                    ),
                    encoding="utf-8",
                )

                plan = self._run_dry(sku)
                drivers_root = root / "signed-drivers"
                populate_signed_drivers_for_plan(drivers_root, plan, include_pep_ps1_in_signed_dir=False)

                out_dir = root / "release-out"
                res = run_cmd(
                    [
                        sys.executable,
                        str(STAGE_GLASS),
                        "--sku", sku,
                        "--glass-root", str(GLASS_ROOT),
                        "--drivers-root", str(drivers_root),
                        "--certs-dir", str(certs_dir),
                        "--base-payload", str(ws.base_payload),
                        "--base-metadata", str(ws.base_metadata),
                        "--stage2", str(ws.stage2),
                        "--firmware", str(ws.firmware),
                        "--image", str(ws.image),
                        "--startup-choices", str(ws.bcd),
                        "--edition", "6=Windows 11 Pro",
                        "--emit-updater-bundle",
                        "--output", str(out_dir),
                    ]
                )
                self.assertEqual(res.returncode, 0, f"stage-glass {sku} failed:\nstdout={res.stdout}\nstderr={res.stderr}")

                # 1. Verify unified installer payload ZIP & installer_data.json.
                payload = out_dir / f"aurora-windows-{sku}.zip"
                self.assertTrue(payload.is_file())
                with zipfile.ZipFile(payload) as zf:
                    names = set(zf.namelist())
                    reg_text = zf.read("windows/winpe/certificate.reg").decode("ascii")
                    driver_cmd = zf.read("windows/winpe/driver.cmd").decode("ascii")
                self.assertIn("esp/aurora-windows/Mu.fd", names)
                self.assertIn("windows/winpe/storage/AppleNvme.sys", names)
                self.assertIn("windows/winpe/halext/HalExtAppleInterruptController.dll", names)
                self.assertIn("windows/winpe/pep/AppleCpuFreqPep.sys", names)
                self.assertIn("windows/winpe/pep/AppleCpuFreqPep.inf", names)
                self.assertIn("windows/winpe/pep/Install-AppleCpuFreqPep.ps1", names)
                self.assertIn("windows/setup/drivers/AppleCpuFreqPep/Install-AppleCpuFreqPep.ps1", names)
                self.assertIn("windows/setup/firmware.ps1", names)
                self.assertIn(f"AURORA_STORAGE_SERVICE={expected_svc}", driver_cmd)
                self.assertIn(f"AURORA_STORAGE_ID={expected_acpi}", driver_cmd)

                for phase, folder in (("oobe", "drivers"), ("post_setup", "drivers-after-setup")):
                    prefix = f"windows/setup/{folder}/"
                    installed = {name.split("/")[3] for name in names if name.startswith(prefix)}
                    self.assertEqual(installed, set(plan[f"{phase}_drivers"]))

                self.assertIn(rf"\ROOT\Certificates\{sha1_upper(ws.root_cert.read_bytes())}]", reg_text)
                self.assertIn(rf"\CA\Certificates\{sha1_upper(ws.inter_cert.read_bytes())}]", reg_text)
                self.assertIn(rf"\TrustedPublisher\Certificates\{sha1_upper(ws.hal_cert.read_bytes())}]", reg_text)

                meta = json.loads((out_dir / "installer_data.json").read_text(encoding="utf-8"))
                self.assertEqual(
                    set(meta["os_list"][0]["windows_setup"].keys()),
                    {"kind", "image_sha256", "image_bytes", "image_title", "setup_image_index", "editions"},
                )

                # 2. Verify paired release-manifest.json and one-click updater bundle (both dir and .zip).
                rel_mf = json.loads((out_dir / "release-manifest.json").read_text(encoding="utf-8"))
                self.assertEqual(rel_mf["schema"], "aurora.windows-release.v1")
                self.assertEqual(rel_mf["sku"], sku)
                self.assertEqual(rel_mf["soc"], expected_soc)
                self.assertTrue(rel_mf["firmware"]["dynamic_ram_default"])
                self.assertFalse(rel_mf["firmware"]["gpu_local_pool"])

                updater_dir = out_dir / f"aurora-updater-{sku}"
                updater_zip = out_dir / f"aurora-updater-{sku}.zip"
                self.assertTrue(updater_dir.is_dir())
                self.assertTrue(updater_zip.is_file())

                for target in (updater_dir, updater_zip):
                    vres = run_cmd([sys.executable, str(UPDATE_GLASS), "--verify", str(target), "--json"])
                    self.assertEqual(vres.returncode, 0, f"verify failed for {target}:\n{vres.stderr}")
                    vreport = json.loads(vres.stdout)
                    self.assertTrue(vreport["ok"])
                    self.assertEqual(vreport["sku"], sku)
                    self.assertEqual(vreport["soc"], expected_soc)

                # 3. Verify reboot-classification invariants inside manifest.json.
                upd_manifest = json.loads((updater_dir / "manifest.json").read_text(encoding="utf-8"))
                by_pkg = {d["package"]: d for d in upd_manifest["drivers"]}
                for boot_pkg in ("AppleNvme", "AicHal", "AppleCpuFreqPep", "AppleTso"):
                    self.assertTrue(by_pkg[boot_pkg]["boot_critical"], f"{sku}: {boot_pkg} must be boot_critical")
                    self.assertEqual(by_pkg[boot_pkg]["update_policy"], "reboot-required")
                    self.assertFalse(by_pkg[boot_pkg]["live_restart_allowed"])
                self.assertEqual(by_pkg["AppleCpuFreqPep"]["install_method"], "primitive-pep-script")
                self.assertTrue(by_pkg["AppleCpuFreqPep"]["install_script"].endswith("Install-AppleCpuFreqPep.ps1"))
                self.assertTrue(by_pkg["AppleNvme"]["noclobber_starttype"])

                for live_pkg in ("AppleAgxWddm", "AppleDisplayExt", "AppleDisplayExtIdd", "AppleSmcGpio"):
                    self.assertFalse(by_pkg[live_pkg]["boot_critical"], f"{sku}: {live_pkg} must support live update")
                    self.assertEqual(by_pkg[live_pkg]["update_policy"], "live-zero-reboot")
                    self.assertTrue(by_pkg[live_pkg]["live_restart_allowed"])
                    self.assertEqual(by_pkg[live_pkg]["install_method"], "pnputil-live-install")

    def test_updater_live_only_subset_standard_nvme_and_tamper_detection(self) -> None:
        """Verify --live-only, --only, StartType=3+0x00000012 updater acceptance, and fail-closed --verify."""
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            ws = SyntheticWorkspace(root / "ws")
            certs_dir = root / "certs"
            certs_dir.mkdir()
            for src in (ws.root_cert, ws.inter_cert, ws.pub_cert, ws.hal_cert):
                (certs_dir / src.name).write_bytes(src.read_bytes())

            plan = self._run_dry("j813")
            drivers_root = root / "signed-drivers"
            # Use standard StartType=3 AppleNvme (safe for live updater because of 0x00000012 NOCLOBBER!).
            populate_signed_drivers_for_plan(drivers_root, plan, nvme_start_mode="standard")

            # 1. Full bundle accepts StartType=3 + 0x00000012 AppleNvme cleanly.
            full_out = root / "full-out"
            res_full = run_cmd(
                [
                    sys.executable,
                    str(UPDATE_GLASS),
                    "--sku", "j813",
                    "--glass-root", str(GLASS_ROOT),
                    "--drivers-root", str(drivers_root),
                    "--certs-dir", str(certs_dir),
                    "--output", str(full_out),
                    "--json",
                ]
            )
            self.assertEqual(res_full.returncode, 0, res_full.stderr)
            full_info = json.loads(res_full.stdout)
            self.assertEqual(full_info["manifest"]["storage"]["start_type"], 3)
            self.assertTrue(full_info["manifest"]["reboot_required_by_bundle"])

            # 2. Pure --live-only bundle omits all boot-critical packages (zero reboot).
            live_out = root / "live-out"
            res_live = run_cmd(
                [
                    sys.executable,
                    str(UPDATE_GLASS),
                    "--sku", "j813",
                    "--glass-root", str(GLASS_ROOT),
                    "--drivers-root", str(drivers_root),
                    "--certs-dir", str(certs_dir),
                    "--live-only",
                    "--output", str(live_out),
                    "--json",
                ]
            )
            self.assertEqual(res_live.returncode, 0, res_live.stderr)
            live_manifest = json.loads(res_live.stdout)["manifest"]
            self.assertTrue(live_manifest["live_only"])
            self.assertFalse(live_manifest["reboot_required_by_bundle"])
            self.assertEqual(live_manifest["summary"]["boot_critical_drivers"], 0)
            live_names = {d["package"] for d in live_manifest["drivers"]}
            for excluded in ("AppleNvme", "AicHal", "AppleCpuFreqPep", "AppleTso"):
                self.assertNotIn(excluded, live_names)
            self.assertIn("AppleAgxWddm", live_names)
            self.assertIn("AppleDisplayExt", live_names)
            self.assertIn("AppleDisplayExtIdd", live_names)

            # 3. Targeted --only agx-wddm,display-ext,display-ext-idd emits clean zero-reboot GPU/display update.
            only_out = root / "only-out"
            res_only = run_cmd(
                [
                    sys.executable,
                    str(UPDATE_GLASS),
                    "--sku", "j813",
                    "--glass-root", str(GLASS_ROOT),
                    "--drivers-root", str(drivers_root),
                    "--only", "agx-wddm,display-ext,display-ext-idd",
                    "--output", str(only_out),
                    "--json",
                ]
            )
            self.assertEqual(res_only.returncode, 0, res_only.stderr)
            only_manifest = json.loads(res_only.stdout)["manifest"]
            self.assertEqual(
                [d["package"] for d in only_manifest["drivers"]],
                ["AppleAgxWddm", "AppleDisplayExt", "AppleDisplayExtIdd"],
            )
            self.assertFalse(only_manifest["reboot_required_by_bundle"])
            verify_only = run_cmd(
                [sys.executable, str(UPDATE_GLASS), "--verify", str(only_out / "aurora-updater-j813.zip")]
            )
            self.assertEqual(verify_only.returncode, 0, verify_only.stderr)

            # 4. Unknown --only driver fails closed.
            res_bad_only = run_cmd(
                [
                    sys.executable,
                    str(UPDATE_GLASS),
                    "--sku", "j813",
                    "--glass-root", str(GLASS_ROOT),
                    "--drivers-root", str(drivers_root),
                    "--only", "nonexistent-driver",
                    "--output", str(root / "bad-only"),
                ]
            )
            self.assertNotEqual(res_bad_only.returncode, 0)

            # 5. Unsafe 0x00000002 AppleNvme rejected by update-glass.py even when StartType=3.
            (drivers_root / "AppleNvme" / "AppleNvme.inf").write_text(
                make_nvme_inf(sart3_start="3", noclobber_value="0x00000002"), encoding="utf-8"
            )
            res_unsafe_nvme = run_cmd(
                [
                    sys.executable,
                    str(UPDATE_GLASS),
                    "--sku", "j813",
                    "--glass-root", str(GLASS_ROOT),
                    "--drivers-root", str(drivers_root),
                    "--output", str(root / "unsafe-nvme"),
                ]
            )
            self.assertNotEqual(res_unsafe_nvme.returncode, 0)
            self.assertIn("0x00000012", res_unsafe_nvme.stderr)

            # 6. Fail-closed --verify tamper detection (FM-UPD-4): modified byte, extra file, missing file.
            bundle_dir = full_out / "aurora-updater-j813"
            target_sys = bundle_dir / "drivers" / "AppleAgxWddm" / "AppleAgxWddm.sys"
            orig_bytes = target_sys.read_bytes()
            target_sys.write_bytes(orig_bytes + b"TAMPER")
            res_tamper = run_cmd([sys.executable, str(UPDATE_GLASS), "--verify", str(bundle_dir)])
            self.assertNotEqual(res_tamper.returncode, 0)
            self.assertIn("mismatch", res_tamper.stderr.lower())
            target_sys.write_bytes(orig_bytes)

            rogue = bundle_dir / "drivers" / "rogue.sys"
            rogue.write_bytes(b"ROGUE")
            res_extra = run_cmd([sys.executable, str(UPDATE_GLASS), "--verify", str(bundle_dir)])
            self.assertNotEqual(res_extra.returncode, 0)
            self.assertIn("unexpected", res_extra.stderr.lower())
            rogue.unlink()

            target_sys.unlink()
            res_missing = run_cmd([sys.executable, str(UPDATE_GLASS), "--verify", str(bundle_dir)])
            self.assertNotEqual(res_missing.returncode, 0)
            self.assertIn("missing", res_missing.stderr.lower())

    def test_real_glass_inx_files_e2e_staging_and_updater_verification(self) -> None:
        """E2E against Glass's actual AppleNvme.inx, AppleCpuFreqPep.inx, and live-update INX files."""
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            ws = SyntheticWorkspace(root / "ws")
            certs_dir = root / "certs"
            certs_dir.mkdir()
            for src in (ws.root_cert, ws.inter_cert, ws.pub_cert, ws.hal_cert):
                (certs_dir / src.name).write_bytes(src.read_bytes())

            (ws.firmware.parent / "manifest.json").write_text(
                json.dumps(make_mu_manifest(ws.firmware, device="j813", gpu_local_pool=False), indent=2),
                encoding="utf-8",
            )

            plan = self._run_dry("j813")
            drivers_root = root / "real-inx-drivers"
            populate_signed_drivers_for_plan(drivers_root, plan, include_pep_ps1_in_signed_dir=False)

            # Overwrite synthetic INFs with stamped versions of Glass's real Wave 5-7 .inx files.
            def stamp_inx(rel: str, *, s2: str = "3", s3: str = "0", s4: str = "3") -> str:
                raw = (GLASS_ROOT / rel).read_text(encoding="utf-8")
                return (
                    raw.replace("$ARCH$", "arm64")
                    .replace("$KMDFVERSION$", "1.33")
                    .replace("$UMDFVERSION$", "2.33")
                    .replace("$DRIVERVER$", "01/01/2027,1.0.0.1")
                    .replace("$READONLY_PARAMETER$", "")
                    .replace("$DRIVER_PARAMETER_FLAGS$", "0x00000002")
                    .replace("$SART2_START_TYPE$", s2)
                    .replace("$SART3_START_TYPE$", s3)
                    .replace("$SART4_START_TYPE$", s4)
                )

            real_inx_map = {
                "AppleNvme": "drivers/AppleNvme/AppleNvme.inx",
                "AppleCpuFreqPep": "drivers/AppleCpuFreqPep/AppleCpuFreqPep.inx",
                "AppleAgxWddm": "drivers/AppleAgxWddm/AppleAgxWddm.inx",
                "AppleDisplayExt": "drivers/AppleDisplayExt/AppleDisplayExt.inx",
                "AppleDisplayExtIdd": "drivers/AppleDisplayExtIdd/AppleDisplayExtIdd.inx",
                "AppleUsb4": "drivers/AppleUsb4/AppleUsb4.inx",
                "AppleUsb4Net": "drivers/AppleUsb4Net/AppleUsb4Net.inx",
                "AppleSmcGpio": "drivers/AppleSmcGpio/AppleSmcGpio.inx",
            }
            for pkg, rel_inx in real_inx_map.items():
                (drivers_root / pkg / f"{pkg}.inf").write_text(stamp_inx(rel_inx), encoding="utf-8")

            out_dir = root / "out"
            res = run_cmd(
                [
                    sys.executable,
                    str(STAGE_GLASS),
                    "--sku", "j813",
                    "--glass-root", str(GLASS_ROOT),
                    "--drivers-root", str(drivers_root),
                    "--certs-dir", str(certs_dir),
                    "--base-payload", str(ws.base_payload),
                    "--base-metadata", str(ws.base_metadata),
                    "--stage2", str(ws.stage2),
                    "--firmware", str(ws.firmware),
                    "--image", str(ws.image),
                    "--startup-choices", str(ws.bcd),
                    "--edition", "6=Windows 11 Pro",
                    "--emit-updater-bundle",
                    "--output", str(out_dir),
                ]
            )
            self.assertEqual(res.returncode, 0, f"real-INX stage-glass failed:\n{res.stderr}")

            # Confirm the staged Install-AppleCpuFreqPep.ps1 matches Glass byte-for-byte.
            real_ps1 = (GLASS_ROOT / "drivers/AppleCpuFreqPep/Install-AppleCpuFreqPep.ps1").read_bytes()
            with zipfile.ZipFile(out_dir / "aurora-windows-j813.zip") as zf:
                self.assertEqual(zf.read("windows/winpe/pep/Install-AppleCpuFreqPep.ps1"), real_ps1)
                self.assertEqual(zf.read("windows/setup/drivers/AppleCpuFreqPep/Install-AppleCpuFreqPep.ps1"), real_ps1)

            verify_res = run_cmd(
                [sys.executable, str(UPDATE_GLASS), "--verify", str(out_dir / "aurora-updater-j813.zip"), "--json"]
            )
            self.assertEqual(verify_res.returncode, 0, verify_res.stderr)
            manifest = json.loads((out_dir / "aurora-updater-j813" / "manifest.json").read_text(encoding="utf-8"))
            by_pkg = {d["package"]: d for d in manifest["drivers"]}
            self.assertTrue(by_pkg["AppleNvme"]["noclobber_starttype"])
            self.assertTrue(by_pkg["AppleCpuFreqPep"]["is_primitive_inf"])
            self.assertEqual(by_pkg["AppleCpuFreqPep"]["driver_ver"], "01/01/2027,1.0.0.1")
            self.assertFalse(by_pkg["AppleAgxWddm"]["boot_critical"])
            self.assertFalse(by_pkg["AppleDisplayExt"]["boot_critical"])
            self.assertFalse(by_pkg["AppleDisplayExtIdd"]["boot_critical"])
            self.assertFalse(by_pkg["AppleUsb4"]["boot_critical"])
            self.assertFalse(by_pkg["AppleUsb4Net"]["boot_critical"])
            self.assertFalse(by_pkg["AppleSmcGpio"]["boot_critical"])

    def test_updater_verify_accepts_sku_alias_mu_firmware_manifest(self) -> None:
        """Review fix #5: manifest.json preserves aliases so --verify accepts e.g. j873g -> j873 Mu manifests."""
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            ws = SyntheticWorkspace(root / "ws")
            certs_dir = root / "certs"
            certs_dir.mkdir()
            for src in (ws.root_cert, ws.inter_cert, ws.pub_cert, ws.hal_cert):
                (certs_dir / src.name).write_bytes(src.read_bytes())

            # j873g has mu_target=null and aliases=["j873", "macmini-m6"], while Mu names the device "j873".
            (ws.firmware.parent / "manifest.json").write_text(
                json.dumps(
                    make_mu_manifest(
                        ws.firmware,
                        device="j873",
                        fd_name="J873MACMINI2026_EFI.fd",
                        gpu_local_pool=False,
                    ),
                    indent=2,
                ),
                encoding="utf-8",
            )

            plan = self._run_dry("j873g")
            drivers_root = root / "signed-drivers"
            populate_signed_drivers_for_plan(drivers_root, plan)

            out_dir = root / "out"
            res = run_cmd(
                [
                    sys.executable,
                    str(UPDATE_GLASS),
                    "--sku", "j873g",
                    "--glass-root", str(GLASS_ROOT),
                    "--drivers-root", str(drivers_root),
                    "--certs-dir", str(certs_dir),
                    "--firmware", str(ws.firmware),
                    "--output", str(out_dir),
                    "--json",
                ]
            )
            self.assertEqual(res.returncode, 0, f"update-glass j873g failed:\n{res.stderr}")
            manifest = json.loads(res.stdout)["manifest"]
            self.assertIn("j873", manifest["aliases"])

            for target in (out_dir / "aurora-updater-j873g", out_dir / "aurora-updater-j873g.zip"):
                vres = run_cmd([sys.executable, str(UPDATE_GLASS), "--verify", str(target), "--json"])
                self.assertEqual(vres.returncode, 0, f"verify failed for {target}:\n{vres.stderr}")
                self.assertTrue(json.loads(vres.stdout)["ok"])


if __name__ == "__main__":
    unittest.main()
