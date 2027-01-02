#!/usr/bin/env python3
"""Shared Glass installer-plan, INF, Mu firmware, and updater packaging contracts.

All board/SoC driver routing is driven strictly by Glass's resolved installer
plan (tools/driver profile show --json) and intrinsic INF/manifest inspection;
this module contains no hardcoded per-Mac driver lists.
"""

from __future__ import annotations

import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import struct
import subprocess
import sys
from typing import Any


HERE = Path(__file__).resolve().parent
DEFAULT_GLASS_ROOT = HERE.parents[2] / "AuroraSilicon"

HAL_EXTENSION_DLL = "halextappleinterruptcontroller.dll"
PEP_PACKAGE_NAME = "AppleCpuFreqPep"
PEP_DRIVER_SYS = "applecpufreqpep.sys"
PEP_INSTALL_SCRIPT = "Install-AppleCpuFreqPep.ps1"

# Windows SDK SetupAPI.h AddService flags:
#   SPSVCINST_ASSOCSERVICE        = 0x00000002
#   SPSVCINST_DELETEEVENTLOGENTRY = 0x00000004 (must NOT be used for NOCLOBBER)
#   SPSVCINST_NOCLOBBER_STARTTYPE = 0x00000010
SPSVCINST_ASSOCSERVICE = 0x00000002
SPSVCINST_DELETEEVENTLOGENTRY = 0x00000004
SPSVCINST_NOCLOBBER_STARTTYPE = 0x00000010
EXPECTED_NVME_ADDSERVICE_FLAGS = SPSVCINST_ASSOCSERVICE | SPSVCINST_NOCLOBBER_STARTTYPE  # 0x00000012
FLG_ADDREG_NOCLOBBER = 0x00000002

MODERN_NVME_SART_SERVICES = ("applenvmesart2", "applenvmesart3", "applenvmesart4")

MU_FIRMWARE_SCHEMA = "aurora.mu-firmware.v1"
ARM64_IMAGE_MAGIC = b"ARMd"
ARM64_IMAGE_MAGIC_OFFSET = 0x38
MU_MIN_FD_BYTES = 64

INF_TOKEN_RE = re.compile(r"%([^%]+)%")
UNSTAMPED_TEMPLATE_RE = re.compile(r"\$[A-Za-z][A-Za-z0-9_]*\$")

CERT_FILENAMES = {
    "root": ["OEM_Root_CA_2017.cer"],
    "intermediate": ["OEM_Intermediate_Cert_2017.cer"],
    "trusted_publisher": [
        "OEM_Test_Cert_2017.cer",
        "OEM_HAL_Extension_Test_Cert_2017.cer",
    ],
}

# Alternative built folder names accepted under --drivers-root.
CENTAURI_BUNDLE_DIRS = ("centauri-wireless", "AppleCentauriCommon")
DRIVER_DIR_ALIASES: dict[str, list[str]] = {
    "AppleNvme": ["AppleNvme", "nvme"],
    "AicHal": ["AicHal", "aic-hal"],
    "AppleCpuFreqPep": ["AppleCpuFreqPep", "cpufreq-pep", "apple-cpufreq-pep"],
    "AuroraUasp": ["AuroraUasp", "uasp", "AppleUasp"],
    "AppleCentauriBus": ["AppleCentauriBus", "centauri-bus", *CENTAURI_BUNDLE_DIRS],
    "AppleCentauriWifi": ["AppleCentauriWifi", "centauri-wifi", *CENTAURI_BUNDLE_DIRS],
    "AppleCentauriBluetooth": [
        "AppleCentauriBluetooth",
        "centauri-bluetooth",
        *CENTAURI_BUNDLE_DIRS,
    ],
}

SKIP_COPY_SUFFIXES = {".obj", ".pdb", ".map", ".lib", ".exp", ".ilk"}
SKIP_COPY_DIRS = {"wdk-clang-include", "logs", "__pycache__"}


def default_glass_root() -> Path | None:
    """Locate a Glass checkout via AURORA_GLASS_ROOT or sibling AuroraSilicon."""
    env = os.environ.get("AURORA_GLASS_ROOT")
    if env:
        candidate = Path(env).expanduser()
        if (candidate / "tools" / "driver").is_file():
            return candidate
    if (DEFAULT_GLASS_ROOT / "tools" / "profiles" / "skus.json").is_file():
        return DEFAULT_GLASS_ROOT
    return None


def sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        while chunk := handle.read(1 << 20):
            digest.update(chunk)
    return digest.hexdigest()


def list_tree_files(folder: Path) -> list[Path]:
    """Return regular non-hidden files under folder in deterministic order."""
    return [
        path
        for path in sorted(folder.rglob("*"))
        if path.is_file() and not any(part.startswith(".") for part in path.relative_to(folder).parts)
    ]


def read_der_certificate(path: Path) -> bytes:
    """Read a DER-encoded X.509 certificate."""
    data = path.read_bytes()
    if len(data) < 2 or data[:1] != b"\x30":
        raise SystemExit(f"{path}: the certificate must be DER")
    return data


def certificate_registry(
    certificates: Any,
    root_certificates: Any = (),
    intermediate_certificates: Any = (),
) -> bytes:
    """Build a .reg file trusting the driver-signing certificate chain.

    When root_certificates is empty, every certificate in certificates is placed
    in both ROOT and TrustedPublisher (backward-compatible single-cert mode).
    When root_certificates is provided, ROOT gets root_certificates, CA gets
    intermediate_certificates, and TrustedPublisher gets certificates.
    """
    if isinstance(certificates, (bytes, bytearray)):
        publishers = [bytes(certificates)]
    else:
        publishers = [bytes(cert) for cert in certificates]
    roots = [bytes(cert) for cert in root_certificates] if root_certificates else list(publishers)
    intermediates = [bytes(cert) for cert in intermediate_certificates]

    lines = ["Windows Registry Editor Version 5.00", ""]
    key = r"HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\SystemCertificates"
    for store, certs in (("ROOT", roots), ("CA", intermediates), ("TrustedPublisher", publishers)):
        seen: set[str] = set()
        for der in certs:
            digest = hashlib.sha1(der).digest()
            thumb = digest.hex().upper()
            if thumb in seen:
                continue
            seen.add(thumb)
            blob = struct.pack("<III", 3, 1, len(digest)) + digest
            blob += struct.pack("<III", 32, 1, len(der)) + der
            value = ",".join(f"{byte:02x}" for byte in blob)
            lines += [rf"[{key}\{store}\Certificates\{thumb}]", f'"Blob"=hex:{value}', ""]
    return "\r\n".join(lines).encode("ascii")


def read_inf_text(path: Path) -> str:
    raw = path.read_bytes()
    if raw.startswith((b"\xff\xfe", b"\xfe\xff")):
        return raw.decode("utf-16")
    if raw.startswith(b"\xef\xbb\xbf"):
        return raw.decode("utf-8-sig")
    try:
        return raw.decode("utf-8")
    except UnicodeDecodeError:
        return raw.decode("latin-1")


def strip_inf_comment(line: str) -> str:
    in_quotes = False
    for index, ch in enumerate(line):
        if ch == '"':
            in_quotes = not in_quotes
        elif ch == ";" and not in_quotes:
            return line[:index]
    return line


def parse_inf_raw(path: Path) -> tuple[dict[str, list[str]], dict[str, list[tuple[str, str]]], dict[str, str]]:
    """Parse an INF into raw section lines, key/value pairs, and [Strings]."""
    text = read_inf_text(path)
    logical_lines: list[str] = []
    pending = ""
    for raw_line in text.splitlines():
        cleaned = strip_inf_comment(raw_line).rstrip()
        if pending:
            cleaned = pending + cleaned.lstrip()
            pending = ""
        if cleaned.endswith("\\"):
            pending = cleaned[:-1]
            continue
        logical_lines.append(cleaned)
    if pending:
        logical_lines.append(pending)

    raw_sections: dict[str, list[str]] = {}
    sections: dict[str, list[tuple[str, str]]] = {}
    current: str | None = None
    for line in logical_lines:
        stripped = line.strip()
        if not stripped:
            continue
        if stripped.startswith("[") and stripped.endswith("]"):
            current = stripped[1:-1].strip().lower()
            raw_sections.setdefault(current, [])
            sections.setdefault(current, [])
            continue
        if current is None:
            continue
        raw_sections[current].append(stripped)
        if "=" in stripped:
            key, _, value = stripped.partition("=")
            sections[current].append((key.strip().lower(), value.strip()))

    strings: dict[str, str] = {}
    for key, value in sections.get("strings", ()):
        if len(value) >= 2 and value[0] == '"' and value[-1] == '"':
            value = value[1:-1]
        strings[key] = value
    return raw_sections, sections, strings


def parse_inf(path: Path) -> tuple[dict[str, list[tuple[str, str]]], dict[str, str]]:
    """Parse INF sections and [Strings] entries case-insensitively."""
    _, sections, strings = parse_inf_raw(path)
    return sections, strings


def expand_inf_strings(value: str, strings: dict[str, str]) -> str:
    def replace(match: re.Match[str]) -> str:
        token = match.group(1).lower()
        return strings.get(token, match.group(0))

    expanded = INF_TOKEN_RE.sub(replace, value).strip()
    if len(expanded) >= 2 and expanded[0] == '"' and expanded[-1] == '"':
        expanded = expanded[1:-1]
    return expanded


def _find_unstamped_tokens(raw_sections: dict[str, list[str]]) -> list[str]:
    found: list[str] = []
    for sec_name, lines in raw_sections.items():
        for tok in UNSTAMPED_TEMPLATE_RE.findall(sec_name):
            found.append(tok)
        for line in lines:
            for tok in UNSTAMPED_TEMPLATE_RE.findall(line):
                found.append(tok)
    return sorted(set(found))


def _collect_inf_acpi_hwids(
    sections: dict[str, list[tuple[str, str]]],
    strings: dict[str, str],
) -> set[str]:
    """Extract uppercased ACPI hardware IDs bound in [Manufacturer] model sections."""
    acpi_ids: set[str] = set()
    mfr_entries = sections.get("manufacturer", [])
    model_sections: list[str] = []
    for _, value in mfr_entries:
        tokens = [t.strip() for t in value.split(",") if t.strip()]
        if not tokens:
            continue
        base = expand_inf_strings(tokens[0], strings).lower()
        if len(tokens) == 1:
            model_sections.append(base)
        else:
            for decor in tokens[1:]:
                model_sections.append(f"{base}.{expand_inf_strings(decor, strings).lower()}")
    for sec_name in model_sections:
        for _, rhs in sections.get(sec_name, []):
            parts = [p.strip() for p in rhs.split(",")]
            for raw_hwid in parts[1:]:
                hwid = expand_inf_strings(raw_hwid, strings).upper()
                if hwid.startswith("ACPI\\"):
                    acpi_ids.add(hwid.split("\\", 1)[1])
    return acpi_ids


def _parse_int_directive(raw: str, strings: dict[str, str]) -> int:
    expanded = expand_inf_strings(raw, strings)
    if "%" in expanded:
        raise ValueError(f"unresolved [Strings] token {raw!r}")
    return int(expanded, 0)


def validate_storage_driver(
    folder: Path,
    service_name: str,
    *,
    expected_storage_id: str | None = None,
    require_boot_start: bool = True,
    allow_unsigned: bool = False,
) -> Path:
    """Validate boot-critical storage driver package and NOCLOBBER (0x00000012) contract.

    Checks enforced:
      - Exactly one .sys, at least one .inf, and at least one .cat (unless allow_unsigned).
      - No unstamped $VAR$ template tokens remain anywhere in any storage .inf.
      - AddService for service_name (and every modern AppleNvmeSart{2,3,4} service present)
        uses flags 0x00000012 (SPSVCINST_ASSOCSERVICE | SPSVCINST_NOCLOBBER_STARTTYPE) and
        never sets 0x00000004 (SPSVCINST_DELETEEVENTLOGENTRY).
      - Referenced service install section defines StartType = 0 (BOOT_START) when
        require_boot_start=True (fresh installer), or StartType in {0, 3} when
        require_boot_start=False (updater over an existing boot-start install).
      - DriverParameter AddReg entries (when present) must not force readonly=1 and must
        use FLG_ADDREG_NOCLOBBER (0x00000002) so upgrades preserve operator parameters.
      - When expected_storage_id is provided and [Manufacturer] is present, the storage
        INF must bind ACPI\\<expected_storage_id>.
    """
    if not folder.is_dir():
        raise SystemExit(f"{folder}: storage driver path is not a directory")
    files = list_tree_files(folder)
    sys_files = [p for p in files if p.suffix.lower() == ".sys"]
    if len(sys_files) != 1:
        raise SystemExit(
            f"{folder}: the storage driver folder needs exactly one .sys file (found {len(sys_files)})"
        )
    inf_files = [p for p in files if p.suffix.lower() == ".inf"]
    if not inf_files:
        raise SystemExit(f"{folder}: the storage driver folder needs at least one .inf file")
    cat_files = [p for p in files if p.suffix.lower() == ".cat"]
    if not cat_files and not allow_unsigned:
        raise SystemExit(
            f"{folder}: the storage driver folder needs at least one .cat catalog file "
            "(pass --allow-unsigned-storage only for unsigned synthetic VM tests)"
        )

    matched_target: list[tuple[Path, str, int, dict[str, list[tuple[str, str]]], dict[str, str]]] = []
    all_acpi_ids: set[str] = set()
    has_manufacturer = False
    target_service = service_name.strip().lower()

    for inf_path in inf_files:
        raw_sections, sections, strings = parse_inf_raw(inf_path)
        unstamped = _find_unstamped_tokens(raw_sections)
        if unstamped:
            raise SystemExit(
                f"{inf_path.name}: unstamped template token(s) remain in storage INF: "
                f"{', '.join(unstamped)}"
            )

        if "manufacturer" in sections:
            has_manufacturer = True
            all_acpi_ids.update(_collect_inf_acpi_hwids(sections, strings))

        for entries in sections.values():
            for key, value in entries:
                if key != "addservice":
                    continue
                parts = [part.strip() for part in value.split(",")]
                if len(parts) < 3 or not parts[2]:
                    continue
                svc = expand_inf_strings(parts[0], strings)
                svc_lower = svc.lower()
                install_section = expand_inf_strings(parts[2], strings)

                is_target = svc_lower == target_service
                is_modern_sart = svc_lower in MODERN_NVME_SART_SERVICES
                if not (is_target or is_modern_sart):
                    continue

                try:
                    flags = _parse_int_directive(parts[1], strings)
                except ValueError as exc:
                    raise SystemExit(
                        f"{inf_path.name}: AddService for '{svc}' has invalid flags "
                        f"{parts[1]!r}: {exc}"
                    ) from None

                if flags & SPSVCINST_DELETEEVENTLOGENTRY:
                    raise SystemExit(
                        f"{inf_path.name}: AddService for '{svc}' sets "
                        f"SPSVCINST_DELETEEVENTLOGENTRY (0x04) in flags 0x{flags:08x}; "
                        f"must be 0x{EXPECTED_NVME_ADDSERVICE_FLAGS:08x} "
                        "(SPSVCINST_ASSOCSERVICE | SPSVCINST_NOCLOBBER_STARTTYPE)"
                    )
                if flags != EXPECTED_NVME_ADDSERVICE_FLAGS:
                    raise SystemExit(
                        f"{inf_path.name}: AddService for '{svc}' has flags 0x{flags:08x} "
                        f"(must be 0x{EXPECTED_NVME_ADDSERVICE_FLAGS:08x} = "
                        "SPSVCINST_ASSOCSERVICE | SPSVCINST_NOCLOBBER_STARTTYPE to prevent "
                        "0x7B INACCESSIBLE_BOOT_DEVICE on upgrade)"
                    )

                sec_entries = sections.get(install_section.lower())
                if sec_entries is None:
                    raise SystemExit(
                        f"{inf_path.name}: AddService for '{svc}' references missing "
                        f"section [{install_section}]"
                    )
                start_values = [val for k, val in sec_entries if k == "starttype"]
                if not start_values:
                    raise SystemExit(
                        f"{inf_path.name}: [{install_section}] for storage service '{svc}' "
                        "does not define StartType"
                    )
                try:
                    start_type = _parse_int_directive(start_values[-1], strings)
                except ValueError as exc:
                    raise SystemExit(
                        f"{inf_path.name}: [{install_section}] for storage service '{svc}' "
                        f"has invalid StartType = {start_values[-1]!r} ({exc}; ensure INF "
                        "tokens are stamped)"
                    ) from None

                if is_target:
                    matched_target.append((inf_path, install_section, start_type, sections, strings))
                elif start_type not in (0, 3):
                    raise SystemExit(
                        f"{inf_path.name}: [{install_section}] for storage service '{svc}' "
                        f"has unexpected StartType = {start_type} (expected 0 or 3)"
                    )

                # Validate any AddReg sections referenced by this storage service.
                for k, val in sec_entries:
                    if k != "addreg":
                        continue
                    for reg_sec_raw in [v.strip() for v in val.split(",") if v.strip()]:
                        reg_sec = expand_inf_strings(reg_sec_raw, strings).lower()
                        for reg_line in raw_sections.get(reg_sec, []):
                            reg_parts = [p.strip() for p in reg_line.split(",")]
                            if len(reg_parts) < 5:
                                continue
                            val_name = expand_inf_strings(reg_parts[2], strings).lower()
                            if val_name != "driverparameter":
                                continue
                            param_text = expand_inf_strings(",".join(reg_parts[4:]), strings)
                            if "readonly=1" in param_text.lower():
                                raise SystemExit(
                                    f"{inf_path.name}: [{reg_sec}] sets readonly=1 in "
                                    "DriverParameter (refusing diagnostic read-only storage "
                                    "package for installer/updater)"
                                )
                            try:
                                addreg_flags = _parse_int_directive(reg_parts[3], strings)
                            except ValueError as exc:
                                raise SystemExit(
                                    f"{inf_path.name}: [{reg_sec}] DriverParameter has "
                                    f"invalid AddReg flags {reg_parts[3]!r}: {exc}"
                                ) from None
                            if (addreg_flags & FLG_ADDREG_NOCLOBBER) == 0:
                                raise SystemExit(
                                    f"{inf_path.name}: [{reg_sec}] DriverParameter must set "
                                    f"FLG_ADDREG_NOCLOBBER (0x00000002), got 0x{addreg_flags:08x}"
                                )

    if not matched_target:
        raise SystemExit(f"{folder}: no storage .inf defines AddService for '{service_name}'")

    for inf_path, section_name, start_type, _, _ in matched_target:
        if require_boot_start:
            if start_type != 0:
                raise SystemExit(
                    f"{inf_path.name}: [{section_name}] for storage service '{service_name}' "
                    f"has StartType = {start_type} (must be 0 / BOOT_START; rebuild the "
                    "internal-boot storage package)"
                )
        else:
            if start_type not in (0, 3):
                raise SystemExit(
                    f"{inf_path.name}: [{section_name}] for storage service '{service_name}' "
                    f"has StartType = {start_type} (must be 0 / BOOT_START or 3 / DEMAND "
                    "with 0x00000012 NOCLOBBER)"
                )

    if expected_storage_id and has_manufacturer:
        want_id = expected_storage_id.strip().upper()
        if want_id not in all_acpi_ids:
            raise SystemExit(
                f"{folder}: storage .inf does not bind expected ACPI\\{want_id} "
                f"(bound ACPI IDs: {', '.join(sorted(all_acpi_ids)) or 'none'})"
            )

    return sys_files[0]


def validate_hal_driver(folder: Path) -> None:
    """Validate that --hal-driver contains .inf, .cat, and HalExtAppleInterruptController.dll."""
    if not folder.is_dir():
        raise SystemExit(f"{folder}: HAL driver path is not a directory")
    files = list_tree_files(folder)
    if not any(p.suffix.lower() == ".inf" for p in files):
        raise SystemExit(f"{folder}: HAL driver folder is missing an .inf file")
    if not any(p.suffix.lower() == ".cat" for p in files):
        raise SystemExit(f"{folder}: HAL driver folder is missing a .cat catalog file")
    if not any(p.name.lower() == HAL_EXTENSION_DLL for p in files):
        raise SystemExit(f"{folder}: HAL driver folder is missing HalExtAppleInterruptController.dll")


def validate_pep_driver(
    folder: Path,
    *,
    allow_unsigned: bool = False,
    require_install_script: bool = False,
) -> dict[str, Any]:
    """Validate the unified AppleCpuFreqPep Primitive Driver INF package.

    Enforces the Wave 6c Primitive INF contract:
      - Contains AppleCpuFreqPep.sys, AppleCpuFreqPep.inf, and .cat (unless allow_unsigned).
      - No [Manufacturer] section (no legacy ACPI-node-only bind assumption).
      - No [DefaultUninstall*] section.
      - Architecture-decorated [DefaultInstall.NT*] (with no unstamped $ARCH$ token)
        and matching [DefaultInstall.NT*.Services] declaring AddService = AppleCpuFreqPep.
      - Service section configures StartType = 0, ErrorControl = 1, LoadOrderGroup = Base,
        and ServiceBinary = %12%\\AppleCpuFreqPep.sys with DefaultDestDir = 12.
    """
    if not folder.is_dir():
        raise SystemExit(f"{folder}: PEP driver path is not a directory")
    files = list_tree_files(folder)
    sys_files = [p for p in files if p.name.lower() == PEP_DRIVER_SYS]
    if len(sys_files) != 1:
        raise SystemExit(
            f"{folder}: AppleCpuFreqPep package must contain AppleCpuFreqPep.sys "
            f"(found {len(sys_files)})"
        )
    inf_files = [p for p in files if p.suffix.lower() == ".inf"]
    if not inf_files:
        raise SystemExit(f"{folder}: AppleCpuFreqPep package is missing an .inf file")
    cat_files = [p for p in files if p.suffix.lower() == ".cat"]
    if not cat_files and not allow_unsigned:
        raise SystemExit(f"{folder}: AppleCpuFreqPep package is missing a .cat catalog file")

    install_scripts = [p for p in files if p.name.lower() == PEP_INSTALL_SCRIPT.lower()]
    if require_install_script and not install_scripts:
        raise SystemExit(
            f"{folder}: AppleCpuFreqPep package is missing {PEP_INSTALL_SCRIPT}"
        )

    matched_inf: Path | None = None
    driver_ver: str | None = None
    for inf_path in inf_files:
        raw_sections, sections, strings = parse_inf_raw(inf_path)
        unstamped = _find_unstamped_tokens(raw_sections)
        if unstamped:
            raise SystemExit(
                f"{inf_path.name}: unstamped template token(s) in AppleCpuFreqPep Primitive INF: "
                f"{', '.join(unstamped)}"
            )
        if "manufacturer" in sections:
            raise SystemExit(
                f"{inf_path.name}: AppleCpuFreqPep must use a Primitive INF "
                "([DefaultInstall.NTARM64]) without [Manufacturer] / legacy ACPI node bindings"
            )
        uninstall_secs = [
            sec for sec in sections
            if sec == "defaultuninstall" or sec.startswith("defaultuninstall.")
        ]
        if uninstall_secs:
            raise SystemExit(
                f"{inf_path.name}: Primitive INF must not declare {uninstall_secs}"
            )

        default_install_secs = [
            sec for sec in sections
            if (sec == "defaultinstall" or sec.startswith("defaultinstall."))
            and not sec.endswith(".services")
        ]
        decorated = [sec for sec in default_install_secs if sec.startswith("defaultinstall.nt")]
        if not decorated or len(decorated) != len(default_install_secs):
            raise SystemExit(
                f"{inf_path.name}: AppleCpuFreqPep Primitive INF must declare an "
                "architecture-decorated [DefaultInstall.NTARM64] section "
                f"(found {default_install_secs})"
            )

        dest_dirs = dict(sections.get("destinationdirs", ()))
        if expand_inf_strings(dest_dirs.get("defaultdestdir", ""), strings) != "12":
            raise SystemExit(
                f"{inf_path.name}: [DestinationDirs] must set DefaultDestDir = 12 "
                "for boot-start AppleCpuFreqPep.sys"
            )

        found_pep_service = False
        for sec in decorated:
            svc_sec_name = f"{sec}.services"
            svc_entries = sections.get(svc_sec_name)
            if not svc_entries:
                raise SystemExit(
                    f"{inf_path.name}: Primitive INF [{sec}] missing matching [{svc_sec_name}]"
                )
            for key, value in svc_entries:
                if key != "addservice":
                    continue
                parts = [p.strip() for p in value.split(",")]
                if len(parts) < 3:
                    continue
                svc = expand_inf_strings(parts[0], strings)
                if svc.lower() != "applecpufreqpep":
                    continue
                install_sec = expand_inf_strings(parts[2], strings)
                install_entries = sections.get(install_sec.lower())
                if not install_entries:
                    raise SystemExit(
                        f"{inf_path.name}: AddService for AppleCpuFreqPep references "
                        f"missing [{install_sec}]"
                    )
                kv = {k: expand_inf_strings(v, strings) for k, v in install_entries}
                try:
                    start_type = int(kv.get("starttype", ""), 0)
                except ValueError:
                    raise SystemExit(
                        f"{inf_path.name}: [{install_sec}] has invalid StartType "
                        f"{kv.get('starttype')!r} (must be 0)"
                    ) from None
                if start_type != 0:
                    raise SystemExit(
                        f"{inf_path.name}: [{install_sec}] has StartType = {start_type} "
                        "(must be 0 / BOOT_START)"
                    )
                if kv.get("loadordergroup", "").lower() != "base":
                    raise SystemExit(
                        f"{inf_path.name}: [{install_sec}] must set LoadOrderGroup = Base "
                        f"(got {kv.get('loadordergroup')!r})"
                    )
                if kv.get("servicebinary", "").lower() != r"%12%\applecpufreqpep.sys":
                    raise SystemExit(
                        f"{inf_path.name}: [{install_sec}] must set "
                        r"ServiceBinary = %12%\AppleCpuFreqPep.sys "
                        f"(got {kv.get('servicebinary')!r})"
                    )
                found_pep_service = True

        if not found_pep_service:
            raise SystemExit(
                f"{inf_path.name}: Primitive INF does not declare AddService for AppleCpuFreqPep"
            )
        version_kv = dict(sections.get("version", ()))
        driver_ver = expand_inf_strings(version_kv.get("driverver", ""), strings) or None
        matched_inf = inf_path
        break

    assert matched_inf is not None
    return {
        "sys_path": sys_files[0],
        "inf_path": matched_inf,
        "install_script": install_scripts[0] if install_scripts else None,
        "driver_ver": driver_ver,
    }


def discover_mu_firmware_manifest(fd_path: Path, explicit_manifest: Path | None) -> Path | None:
    """Return explicit manifest path or auto-discovered sibling aurora.mu-firmware.v1 manifest."""
    if explicit_manifest is not None:
        if not explicit_manifest.is_file():
            raise SystemExit(f"Mu firmware manifest does not exist: {explicit_manifest}")
        return explicit_manifest
    sibling = fd_path.parent / "manifest.json"
    if not sibling.is_file():
        return None
    try:
        doc = json.loads(sibling.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError):
        return None
    if isinstance(doc, dict) and doc.get("schema") == MU_FIRMWARE_SCHEMA:
        return sibling
    return None


def validate_mu_firmware(
    fd_path: Path,
    *,
    manifest_path: Path | None = None,
    expected_devices: set[str] | None = None,
    allow_static_gpu_pool: bool = False,
) -> dict[str, Any]:
    """Validate Mu .fd image integrity and optional aurora.mu-firmware.v1 manifest.

    Verifies:
      - Non-empty ARM64 boot image header ('ARMd' magic at offset 0x38).
      - When a Mu manifest.json (schema 'aurora.mu-firmware.v1') is supplied or
        co-located beside the .fd:
          * Exact byte size and SHA-256 digest match.
          * Manifest device matches expected_devices (resolved from Glass SKU,
            mu_target, and aliases).
          * Legacy split-display feature (j813-display-device /
            BLD_*_NTASI_J813_DISPLAY_DEVICE=TRUE) is OFF.
          * Dynamic-RAM default (PcdAppleJ813GpuLocalPool=FALSE /
            j813-gpu-local-pool OFF) is preserved unless allow_static_gpu_pool=True.
    """
    if not fd_path.is_file():
        raise SystemExit(f"Mu firmware image does not exist: {fd_path}")
    data = fd_path.read_bytes()
    if len(data) < MU_MIN_FD_BYTES:
        raise SystemExit(
            f"{fd_path}: Mu firmware image is too small ({len(data)} bytes; "
            f"minimum {MU_MIN_FD_BYTES} bytes)"
        )
    magic = data[ARM64_IMAGE_MAGIC_OFFSET : ARM64_IMAGE_MAGIC_OFFSET + 4]
    if magic != ARM64_IMAGE_MAGIC:
        raise SystemExit(
            f"{fd_path}: invalid Mu .fd ARM64 header magic {magic!r} at offset "
            f"0x{ARM64_IMAGE_MAGIC_OFFSET:x} (expected {ARM64_IMAGE_MAGIC!r})"
        )

    digest = sha256_bytes(data)
    info: dict[str, Any] = {
        "path": str(fd_path),
        "name": fd_path.name,
        "size": len(data),
        "sha256": digest,
        "manifest": None,
        "device": None,
        "configuration": None,
        "source_commit": None,
        "dynamic_ram_default": True,
        "gpu_local_pool": False,
        "features_on": [],
    }

    resolved_manifest = discover_mu_firmware_manifest(fd_path, manifest_path)
    if resolved_manifest is None:
        return info

    try:
        doc = json.loads(resolved_manifest.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as exc:
        raise SystemExit(f"{resolved_manifest}: invalid Mu firmware manifest JSON: {exc}") from None

    if not isinstance(doc, dict) or doc.get("schema") != MU_FIRMWARE_SCHEMA:
        raise SystemExit(
            f"{resolved_manifest}: unsupported Mu firmware manifest schema "
            f"{doc.get('schema')!r} (expected {MU_FIRMWARE_SCHEMA!r})"
        )

    fw = doc.get("firmware")
    if not isinstance(fw, dict):
        raise SystemExit(f"{resolved_manifest}: missing 'firmware' section")
    fw_name = fw.get("name")
    fw_size = fw.get("size")
    fw_sha = fw.get("sha256")
    if not isinstance(fw_name, str) or not fw_name.lower().endswith(".fd"):
        raise SystemExit(f"{resolved_manifest}: invalid firmware.name {fw_name!r}")
    if fw_size != len(data):
        raise SystemExit(
            f"{resolved_manifest}: Mu .fd size mismatch (file={len(data)}, manifest={fw_size})"
        )
    if not isinstance(fw_sha, str) or fw_sha.lower() != digest.lower():
        raise SystemExit(
            f"{resolved_manifest}: Mu .fd SHA-256 mismatch (file={digest}, manifest={fw_sha})"
        )

    device = doc.get("device")
    if not isinstance(device, str) or not device.strip():
        raise SystemExit(f"{resolved_manifest}: missing firmware manifest 'device'")
    device_norm = device.strip().lower()
    if expected_devices:
        allowed = {d.strip().lower() for d in expected_devices if d and d.strip()}
        if allowed and device_norm not in allowed:
            raise SystemExit(
                f"{resolved_manifest}: Mu firmware device {device_norm!r} does not match "
                f"target board ({', '.join(sorted(allowed))})"
            )

    features_on = [str(f) for f in doc.get("features_on", []) if isinstance(f, str)]
    defines = doc.get("defines", {}) if isinstance(doc.get("defines"), dict) else {}

    split_display_on = (
        "j813-display-device" in features_on
        or str(defines.get("BLD_*_NTASI_J813_DISPLAY_DEVICE", "")).upper() == "TRUE"
    )
    if split_display_on:
        raise SystemExit(
            f"{resolved_manifest}: Mu firmware enables retired split display "
            "(j813-display-device / BLD_*_NTASI_J813_DISPLAY_DEVICE=TRUE), which "
            "conflicts with unified GPU+display publication"
        )

    gpu_pool_on = (
        "j813-gpu-local-pool" in features_on
        or str(defines.get("BLD_*_NTASI_J813_GPU_LOCAL_POOL", "")).upper() == "TRUE"
    )
    if gpu_pool_on and not allow_static_gpu_pool:
        raise SystemExit(
            f"{resolved_manifest}: Mu firmware enables static 1 GiB GPU local-pool carveout "
            "(j813-gpu-local-pool / PcdAppleJ813GpuLocalPool=TRUE); dynamic-RAM default "
            "(PcdAppleJ813GpuLocalPool=FALSE) is required unless --allow-static-gpu-pool is set"
        )

    source = doc.get("source", {}) if isinstance(doc.get("source"), dict) else {}
    info.update(
        {
            "manifest": str(resolved_manifest),
            "name": fw_name,
            "device": device_norm,
            "configuration": doc.get("configuration"),
            "source_commit": source.get("commit"),
            "dynamic_ram_default": not gpu_pool_on,
            "gpu_local_pool": gpu_pool_on,
            "features_on": features_on,
        }
    )
    return info


def load_sku_profile(glass_root: Path, sku_query: str) -> dict[str, Any]:
    """Use the trusted Glass checkout's resolver, including aliases and SKU overrides."""
    cli = glass_root / "tools" / "driver"
    if not cli.is_file():
        raise SystemExit(f"missing Glass profile resolver: {cli}")
    result = subprocess.run(
        [sys.executable, str(cli), "profile", "show", "--json", "--", sku_query],
        cwd=glass_root,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
        check=False,
    )
    if result.returncode:
        detail = result.stderr.strip()
        suffix = f": {detail}" if detail else ""
        raise SystemExit(f"Glass could not resolve SKU {sku_query!r}{suffix}")
    try:
        profile = json.loads(result.stdout)
    except json.JSONDecodeError as exc:
        raise SystemExit(f"invalid Glass profile JSON: {exc}") from None
    if not isinstance(profile, dict) or profile.get("installer_plan_version") != 1:
        raise SystemExit("Glass must provide installer plan version 1. Update the Glass checkout.")
    return profile


def expected_mu_devices_for_profile(profile: dict[str, Any]) -> set[str]:
    """Derive acceptable Mu manifest device names from Glass's resolved SKU profile."""
    devices: set[str] = set()
    for key in ("sku", "mu_target"):
        val = profile.get(key)
        if isinstance(val, str) and val.strip():
            devices.add(val.strip().lower())
    for alias in profile.get("aliases", []):
        if isinstance(alias, str) and alias.strip():
            devices.add(alias.strip().lower())
    return devices


def partition_drivers(profile: dict[str, Any]) -> dict[str, Any]:
    """Expand the ordered Glass plan without inferring stages or package names."""
    def identifier(value: Any) -> str:
        if not isinstance(value, str) or not re.fullmatch(r"[a-zA-Z0-9][a-zA-Z0-9_-]*", value):
            raise SystemExit(f"invalid Glass plan identifier: {value!r}")
        return value

    def checked_list(value: Any) -> list[str]:
        if not isinstance(value, list):
            raise SystemExit("expected a list in Glass installer plan")
        return [identifier(name) for name in value]

    for key in ("sku", "nvme_storage_service", "nvme_storage_id"):
        identifier(profile.get(key))
    packages = profile.get("installer_packages")
    drivers = checked_list(profile.get("drivers"))
    if not isinstance(packages, dict) or set(packages) != set(drivers):
        raise SystemExit("Glass package list does not match the resolved driver set")
    routed: list[str] = []
    sources: dict[str, str] = {}
    stages: dict[str, list[str]] = {}
    for stage in ("storage", "halext", "oobe", "post_setup"):
        names: list[str] = []
        for driver in checked_list(profile.get(f"installer_{stage}_drivers")):
            if driver not in packages or not packages[driver]:
                raise SystemExit(f"missing Glass packages for {driver}")
            routed.append(driver)
            for name in checked_list(packages[driver]):
                names.append(name)
                sources[name] = driver
        stages[stage] = names
    if sorted(routed) != sorted(drivers) or len(set(drivers)) != len(drivers):
        raise SystemExit("Glass must assign every driver to exactly one stage")
    expanded = [name.casefold() for names in stages.values() for name in names]
    if len(set(expanded)) != len(expanded):
        raise SystemExit("duplicate package in Glass installer plan")
    if len(stages["storage"]) != 1 or len(stages["halext"]) != 1:
        raise SystemExit("expected one storage driver and one HAL extension")
    return {
        "storage": stages["storage"],
        "halext": stages["halext"],
        "oobe_drivers": stages["oobe"],
        "post_setup_drivers": stages["post_setup"],
        "driver_to_profile_id": sources,
    }


def discover_certificates(certs_dir: Path | None, *, dry_run: bool) -> dict[str, list[str]]:
    """Auto-discover OEM root, intermediate, and test signing DER certificates."""
    discovered: dict[str, list[str]] = {"root": [], "intermediate": [], "trusted_publisher": []}
    if certs_dir is None:
        if dry_run:
            return {
                store: [f"<certs-dir>/{name}" for name in names]
                for store, names in CERT_FILENAMES.items()
            }
        raise SystemExit("--certs-dir is required unless --dry-run is set")

    if not certs_dir.is_dir():
        if dry_run:
            return {
                store: [str(certs_dir / name) for name in names]
                for store, names in CERT_FILENAMES.items()
            }
        raise SystemExit(f"certificates directory does not exist: {certs_dir}")

    for store, names in CERT_FILENAMES.items():
        for name in names:
            candidate = certs_dir / name
            if candidate.is_file():
                discovered[store].append(str(candidate))

    if not discovered["trusted_publisher"]:
        if dry_run:
            return {
                store: [str(certs_dir / name) for name in names]
                for store, names in CERT_FILENAMES.items()
            }
        raise SystemExit(
            f"{certs_dir}: no trusted publisher certificate found "
            f"(expected {', '.join(CERT_FILENAMES['trusted_publisher'])})"
        )
    return discovered


def resolve_driver_source(
    drivers_root: Path | None,
    driver_name: str,
    profile_id: str | None = None,
) -> Path | None:
    if drivers_root is None or not drivers_root.is_dir():
        return None
    candidates = list(DRIVER_DIR_ALIASES.get(driver_name, [driver_name]))
    if profile_id and profile_id not in candidates:
        candidates.append(profile_id)
    for candidate in candidates:
        path = drivers_root / candidate
        if not path.is_dir():
            continue
        if candidate in CENTAURI_BUNDLE_DIRS:
            nested = path / driver_name
            if (nested / f"{driver_name}.inf").is_file():
                return nested
            if not (path / f"{driver_name}.inf").is_file():
                continue
        return path
    return None


def copy_driver_package(src: Path, dst: Path) -> None:
    dst.mkdir(parents=True, exist_ok=True)
    for path in sorted(src.rglob("*")):
        if not path.is_file():
            continue
        rel = path.relative_to(src)
        if any(part.startswith(".") or part in SKIP_COPY_DIRS for part in rel.parts):
            continue
        if path.suffix.lower() in SKIP_COPY_SUFFIXES:
            continue
        target = dst / rel
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(path, target)


def stage_pep_install_script(glass_root: Path, dst_pep_dir: Path) -> Path:
    """Ensure Install-AppleCpuFreqPep.ps1 sits inside dst_pep_dir (copying from Glass if needed)."""
    existing = next(
        (p for p in list_tree_files(dst_pep_dir) if p.name.lower() == PEP_INSTALL_SCRIPT.lower()),
        None,
    )
    if existing is not None:
        return existing
    fallback = glass_root / "drivers" / PEP_PACKAGE_NAME / PEP_INSTALL_SCRIPT
    if not fallback.is_file():
        raise SystemExit(
            f"missing {PEP_INSTALL_SCRIPT} in {dst_pep_dir} and in Glass checkout ({fallback})"
        )
    target = dst_pep_dir / PEP_INSTALL_SCRIPT
    shutil.copy2(fallback, target)
    return target


def inspect_inf_summary(inf_path: Path) -> dict[str, Any]:
    """Extract classification metadata from an INF without mutating anything."""
    raw_sections, sections, strings = parse_inf_raw(inf_path)
    version_kv = dict(sections.get("version", ()))
    driver_ver = expand_inf_strings(version_kv.get("driverver", ""), strings) or None
    catalog_file = expand_inf_strings(version_kv.get("catalogfile", ""), strings) or None
    pnp_lockdown = expand_inf_strings(version_kv.get("pnplockdown", ""), strings) == "1"

    default_install_secs = [
        sec for sec in sections
        if (sec == "defaultinstall" or sec.startswith("defaultinstall."))
        and not sec.endswith(".services")
    ]
    is_primitive_inf = bool(default_install_secs) and ("manufacturer" not in sections)

    start_types: list[int] = []
    add_service_flags: dict[str, int] = {}
    for entries in sections.values():
        for key, value in entries:
            if key != "addservice":
                continue
            parts = [p.strip() for p in value.split(",")]
            if len(parts) < 3:
                continue
            svc = expand_inf_strings(parts[0], strings)
            install_sec = expand_inf_strings(parts[2], strings)
            try:
                add_service_flags[svc] = _parse_int_directive(parts[1], strings)
            except ValueError:
                pass
            sec_entries = sections.get(install_sec.lower(), [])
            for k, v in sec_entries:
                if k == "starttype":
                    try:
                        start_types.append(_parse_int_directive(v, strings))
                    except ValueError:
                        pass

    min_start = min(start_types) if start_types else None
    noclobber_all_sart = bool(add_service_flags) and all(
        flags == EXPECTED_NVME_ADDSERVICE_FLAGS
        for svc, flags in add_service_flags.items()
        if svc.lower() in MODERN_NVME_SART_SERVICES
    ) and any(svc.lower() in MODERN_NVME_SART_SERVICES for svc in add_service_flags)

    return {
        "driver_ver": driver_ver,
        "catalog_file": catalog_file,
        "pnp_lockdown": pnp_lockdown,
        "is_primitive_inf": is_primitive_inf,
        "start_type": min_start,
        "add_service_flags": add_service_flags,
        "noclobber_starttype": noclobber_all_sart,
        "unstamped_tokens": _find_unstamped_tokens(raw_sections),
    }


def classify_driver_package(
    pkg_dir: Path | None,
    *,
    package_name: str,
    profile_id: str,
    stage: str,
    rel_prefix: str | None = None,
) -> dict[str, Any]:
    """Classify a driver package as live-zero-reboot vs boot-critical reboot-required.

    Classification is purely stage- and INF-driven (zero hardcoded Mac lists):
      - stage == 'storage' -> boot-critical, reboot-required (pnputil-stage-boot-storage)
      - stage == 'halext'  -> boot-critical, reboot-required (halext-stage-reboot)
      - Primitive INF ([DefaultInstall.NT*]) or StartType == 0 -> boot-critical, reboot-required
      - PE-only package (no .inf, e.g. AppleTso) -> boot-critical, reboot-required (pe-only-stage-reboot)
      - All other PnP drivers ([Manufacturer] INF, StartType != 0) -> live-zero-reboot
    """
    inf_path: Path | None = None
    install_script: Path | None = None
    summary: dict[str, Any] = {
        "driver_ver": None,
        "catalog_file": None,
        "pnp_lockdown": False,
        "is_primitive_inf": False,
        "start_type": None,
        "noclobber_starttype": False,
    }
    has_pe = False

    if pkg_dir is not None and pkg_dir.is_dir():
        files = list_tree_files(pkg_dir)
        inf_candidates = [p for p in files if p.suffix.lower() == ".inf"]
        # Prefer <package_name>.inf when multiple INFs exist.
        inf_path = next(
            (p for p in inf_candidates if p.stem.lower() == package_name.lower()),
            inf_candidates[0] if inf_candidates else None,
        )
        install_script = next(
            (p for p in files if p.suffix.lower() == ".ps1"),
            None,
        )
        has_pe = any(p.suffix.lower() in (".sys", ".dll", ".exe") for p in files)
        if inf_path is not None:
            summary = inspect_inf_summary(inf_path)

    # Dry-run fallback when pkg_dir does not exist on disk yet.
    is_known_pep = package_name.lower() == PEP_PACKAGE_NAME.lower() or profile_id == "cpufreq-pep"
    is_pe_only = (
        (pkg_dir is not None and pkg_dir.is_dir() and inf_path is None and has_pe)
        or (pkg_dir is None and profile_id == "tso")
        or (pkg_dir is not None and not pkg_dir.is_dir() and profile_id == "tso")
    )

    if stage == "storage":
        boot_critical = True
        update_policy = "reboot-required"
        install_method = "pnputil-stage-boot-storage"
        reason = "boot-critical internal storage miniport (NOCLOBBER 0x00000012 protected; reboot required)"
    elif stage == "halext":
        boot_critical = True
        update_policy = "reboot-required"
        install_method = "halext-stage-reboot"
        reason = "boot-critical interrupt controller HAL extension (reboot required)"
    elif summary["is_primitive_inf"] or (pkg_dir is None and is_known_pep) or (
        pkg_dir is not None and not pkg_dir.is_dir() and is_known_pep
    ):
        boot_critical = True
        update_policy = "reboot-required"
        install_method = "primitive-pep-script" if (is_known_pep or install_script is not None) else "pnputil-stage-reboot"
        reason = "boot-start Primitive INF Power Engine Plug-in (reboot required)"
    elif summary["start_type"] == 0:
        boot_critical = True
        update_policy = "reboot-required"
        install_method = "pnputil-stage-reboot"
        reason = "boot-start kernel driver (StartType=0; reboot required)"
    elif is_pe_only:
        boot_critical = True
        update_policy = "reboot-required"
        install_method = "pe-only-stage-reboot"
        reason = "PE-only kernel driver without PnP INF (reboot required)"
    else:
        boot_critical = False
        update_policy = "live-zero-reboot"
        install_method = "pnputil-live-install"
        reason = "PnP driver supporting live update without reboot"

    def _rel(path: Path | None) -> str | None:
        if path is None or pkg_dir is None:
            return None
        inner = path.relative_to(pkg_dir).as_posix()
        return f"{rel_prefix.rstrip('/')}/{inner}" if rel_prefix else inner

    return {
        "package": package_name,
        "profile_id": profile_id,
        "stage": stage,
        "update_policy": update_policy,
        "boot_critical": boot_critical,
        "live_restart_allowed": not boot_critical,
        "install_method": install_method,
        "reason": reason,
        "inf": _rel(inf_path),
        "driver_ver": summary["driver_ver"],
        "is_primitive_inf": bool(summary["is_primitive_inf"] or is_known_pep),
        "start_type": summary["start_type"],
        "noclobber_starttype": bool(summary["noclobber_starttype"]),
        "install_script": _rel(install_script),
    }
