#!/usr/bin/env python3
"""Assemble an unsigned Windows payload and its metadata.

The payload holds what Aurora may ship: the boot chain, the firmware Windows
starts on, drivers and setup scripts. Nothing in it is from Microsoft; the
metadata names the disc image the person downloads. Signing and publishing are
separate steps.
"""

import argparse
import hashlib
import json
import math
import re
import struct
import sys
import zipfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
LAYOUT = "windows-setup-v1"
TARGET = ("omarchy_target", "apple-silicon-full-os")
STAMP = (2026, 1, 1, 0, 0, 0)
BOOT_MEMBERS = re.compile(r"esp/aurora/stage1(-secure)?\.(bin|macho)$")
EFI_HEADROOM_BYTES = 64 << 20
HAL_EXTENSION_DLL = "halextappleinterruptcontroller.dll"
MACHO_BOOT_BOARD_PREFIXES = re.compile(r"^j[678]", re.IGNORECASE)
INF_TOKEN_RE = re.compile(r"%([^%]+)%")


def windows_text(path):
    """Windows' command interpreter needs its own line endings."""
    return path.read_text(encoding="utf-8").replace("\r\n", "\n").replace("\n", "\r\n").encode("utf-8")


def read_der_certificate(path):
    """Read a DER-encoded X.509 certificate."""
    data = path.read_bytes()
    if len(data) < 2 or data[:1] != b"\x30":
        raise SystemExit(f"{path}: the certificate must be DER")
    return data


def certificate_registry(certificates, root_certificates=(), intermediate_certificates=()):
    """A .reg file that trusts the driver-signing certificate chain.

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
        seen = set()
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


def list_tree_files(folder):
    """Return regular non-hidden files under folder in deterministic order."""
    return [
        path
        for path in sorted(folder.rglob("*"))
        if path.is_file() and not any(part.startswith(".") for part in path.relative_to(folder).parts)
    ]


def tree(folder, prefix):
    for path in list_tree_files(folder):
        yield prefix + path.relative_to(folder).as_posix(), path.read_bytes()


def stage2(path):
    data = path.read_bytes()
    if not data.endswith(b"STACKBOT"):
        raise SystemExit(f"{path}: not a Stage 2 without a configuration")
    return data


def read_inf_text(path):
    raw = path.read_bytes()
    if raw.startswith((b"\xff\xfe", b"\xfe\xff")):
        return raw.decode("utf-16")
    if raw.startswith(b"\xef\xbb\xbf"):
        return raw.decode("utf-8-sig")
    try:
        return raw.decode("utf-8")
    except UnicodeDecodeError:
        return raw.decode("latin-1")


def strip_inf_comment(line):
    in_quotes = False
    for index, ch in enumerate(line):
        if ch == '"':
            in_quotes = not in_quotes
        elif ch == ";" and not in_quotes:
            return line[:index]
    return line


def parse_inf(path):
    """Parse INF sections and [Strings] entries case-insensitively."""
    text = read_inf_text(path)
    logical_lines = []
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

    sections = {}
    current = None
    for line in logical_lines:
        stripped = line.strip()
        if not stripped:
            continue
        if stripped.startswith("[") and stripped.endswith("]"):
            current = stripped[1:-1].strip().lower()
            sections.setdefault(current, [])
            continue
        if current is None or "=" not in stripped:
            continue
        key, _, value = stripped.partition("=")
        sections[current].append((key.strip().lower(), value.strip()))

    strings = {}
    for key, value in sections.get("strings", ()):
        if len(value) >= 2 and value[0] == '"' and value[-1] == '"':
            value = value[1:-1]
        strings[key] = value
    return sections, strings


def expand_inf_strings(value, strings):
    def replace(match):
        token = match.group(1).lower()
        return strings.get(token, match.group(0))

    expanded = INF_TOKEN_RE.sub(replace, value).strip()
    if len(expanded) >= 2 and expanded[0] == '"' and expanded[-1] == '"':
        expanded = expanded[1:-1]
    return expanded


def validate_storage_driver(folder, service_name, *, allow_unsigned=False):
    """Validate storage driver files and confirm StartType = 0 for service_name."""
    if not folder.is_dir():
        raise SystemExit(f"{folder}: storage driver path is not a directory")
    files = list_tree_files(folder)
    sys_files = [p for p in files if p.suffix.lower() == ".sys"]
    if len(sys_files) != 1:
        raise SystemExit(f"{folder}: the storage driver folder needs exactly one .sys file (found {len(sys_files)})")
    inf_files = [p for p in files if p.suffix.lower() == ".inf"]
    if not inf_files:
        raise SystemExit(f"{folder}: the storage driver folder needs at least one .inf file")
    cat_files = [p for p in files if p.suffix.lower() == ".cat"]
    if not cat_files and not allow_unsigned:
        raise SystemExit(
            f"{folder}: the storage driver folder needs at least one .cat catalog file "
            "(pass --allow-unsigned-storage only for unsigned synthetic VM tests)"
        )

    matched = []
    target_service = service_name.strip().lower()
    for inf_path in inf_files:
        sections, strings = parse_inf(inf_path)
        for entries in sections.values():
            for key, value in entries:
                if key != "addservice":
                    continue
                parts = [part.strip() for part in value.split(",")]
                if len(parts) < 3 or not parts[2]:
                    continue
                svc = expand_inf_strings(parts[0], strings)
                if svc.lower() == target_service:
                    install_section = expand_inf_strings(parts[2], strings)
                    matched.append((inf_path, install_section, sections, strings))

    if not matched:
        raise SystemExit(
            f"{folder}: no storage .inf defines AddService for '{service_name}'"
        )

    for inf_path, section_name, sections, strings in matched:
        section_entries = sections.get(section_name.lower())
        if section_entries is None:
            raise SystemExit(
                f"{inf_path.name}: AddService for '{service_name}' references missing section [{section_name}]"
            )
        start_values = [val for key, val in section_entries if key == "starttype"]
        if not start_values:
            raise SystemExit(
                f"{inf_path.name}: [{section_name}] for storage service '{service_name}' does not define StartType"
            )
        raw_start = expand_inf_strings(start_values[-1], strings)
        try:
            start_type = int(raw_start, 0)
        except ValueError as exc:
            raise SystemExit(
                f"{inf_path.name}: [{section_name}] for storage service '{service_name}' has invalid "
                f"StartType = {raw_start!r} (must be 0 / BOOT_START; ensure INF tokens are stamped)"
            ) from exc
        if start_type != 0:
            raise SystemExit(
                f"{inf_path.name}: [{section_name}] for storage service '{service_name}' has "
                f"StartType = {start_type} (must be 0 / BOOT_START; rebuild the internal-boot storage package)"
            )

    return sys_files[0]


def validate_hal_driver(folder):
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


def parse_size_bytes(raw):
    """Parse installer_data.json partition sizes such as '524288000B', '500MB', '512MiB'."""
    if isinstance(raw, int) and not isinstance(raw, bool):
        if raw > 0:
            return raw
        raise SystemExit(f"invalid partition size: {raw!r}")
    if not isinstance(raw, str):
        raise SystemExit(f"invalid partition size: {raw!r}")

    value = raw.upper().replace(" ", "")
    base = 1000
    if value.endswith("IB"):
        base = 1024
        value = value[:-2] + "B"
    for suffix, power in (("TB", 4), ("GB", 3), ("MB", 2), ("KB", 1), ("B", 0)):
        if not value.endswith(suffix):
            continue
        number_text = value[: -len(suffix)]
        try:
            number = float(number_text)
        except ValueError:
            break
        if math.isfinite(number) and number > 0:
            return int(number * (base**power))
        break
    raise SystemExit(f"invalid partition size: {raw!r}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--base-payload", type=Path, required=True, help="a released payload, for Stage 1 and the icon")
    parser.add_argument("--base-metadata", type=Path, required=True, help="that payload's installer_data.json")
    parser.add_argument("--board", required=True, help="the board this is for, such as j813")
    parser.add_argument("--stage2", type=Path, required=True, help="aura's Windows Stage 2 for that board")
    parser.add_argument("--firmware", type=Path, required=True, help="Mu.fd for that board")
    parser.add_argument("--storage-driver", type=Path, required=True, help="folder with the internal SSD driver")
    parser.add_argument("--storage-service", required=True, help="its service name")
    parser.add_argument("--storage-id", required=True, help="the ACPI ID it binds to, such as NTAS2003")
    parser.add_argument(
        "--allow-unsigned-storage",
        action="store_true",
        help="allow a storage driver package without a .cat catalog (synthetic VM tests only)",
    )
    parser.add_argument(
        "--hal-driver",
        type=Path,
        help="folder with the AIC HAL extension (HalExtAppleInterruptController.dll, .inf, .cat)",
    )
    parser.add_argument("--drivers", type=Path, required=True, help="folder of drivers for the welcome pages")
    parser.add_argument("--drivers-after-setup", type=Path, help="folder of drivers added when setup ends")
    parser.add_argument("--firmware-script", type=Path, help="PowerShell script that gives drivers this Mac's firmware")
    parser.add_argument(
        "--certificate",
        type=Path,
        action="append",
        required=True,
        help="driver-signing certificate (DER); repeatable (TrustedPublisher, and ROOT if --root-certificate omitted)",
    )
    parser.add_argument(
        "--root-certificate",
        type=Path,
        action="append",
        default=[],
        help="root CA certificate (DER) for ROOT store; repeatable",
    )
    parser.add_argument(
        "--intermediate-certificate",
        type=Path,
        action="append",
        default=[],
        help="intermediate CA certificate (DER) for CA store; repeatable",
    )
    parser.add_argument("--startup-choices", type=Path, required=True, help="BCD made by make-setup-bcd.cmd")
    parser.add_argument("--image", type=Path, required=True, help="Microsoft's disc image, only measured")
    parser.add_argument("--image-title", required=True, help="its name on Microsoft's download page")
    parser.add_argument("--edition", action="append", required=True, metavar="INDEX=NAME")
    parser.add_argument("--setup-image-index", type=int, default=2)
    parser.add_argument("--setup-bytes", type=int, default=10_000_003_072)
    parser.add_argument("--windows-bytes", type=int, default=64_000_000_000)
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()

    storage_sys = validate_storage_driver(
        args.storage_driver,
        args.storage_service,
        allow_unsigned=args.allow_unsigned_storage,
    )
    if args.hal_driver:
        validate_hal_driver(args.hal_driver)

    certificates = [read_der_certificate(path) for path in args.certificate]
    root_certificates = [read_der_certificate(path) for path in args.root_certificate]
    intermediate_certificates = [read_der_certificate(path) for path in args.intermediate_certificate]

    settings = (
        f"set AURORA_STORAGE_SERVICE={args.storage_service}\r\n"
        f"set AURORA_STORAGE_ID={args.storage_id}\r\n"
        f"set AURORA_STORAGE_FILE={storage_sys.name}\r\n"
    )

    document = json.loads(args.base_metadata.read_text(encoding="utf-8"))
    templates = [t for t in document["os_list"] if t.get(TARGET[0]) == TARGET[1]]
    if len(templates) != 1:
        raise SystemExit("the base metadata has no single full installation")
    template = templates[0]

    chain = stage2(args.stage2)
    firmware_bytes = args.firmware.read_bytes()
    efi = dict(template["partitions"][0])
    if "size" not in efi:
        raise SystemExit("the base metadata EFI partition lacks a size")
    efi_bytes = parse_size_bytes(efi["size"])
    required_efi_bytes = len(chain) * 2 + len(firmware_bytes) + EFI_HEADROOM_BYTES
    if required_efi_bytes > efi_bytes:
        raise SystemExit(
            f"EFI partition size {efi['size']} ({efi_bytes} bytes) is too small for "
            f"Stage 2 x2 ({len(chain) * 2} bytes) + Mu.fd ({len(firmware_bytes)} bytes) + "
            f"64 MiB vendorfw headroom ({EFI_HEADROOM_BYTES} bytes); need at least {required_efi_bytes} bytes"
        )

    members = {}
    with zipfile.ZipFile(args.base_payload) as base:
        for name in base.namelist():
            if BOOT_MEMBERS.fullmatch(name) or name == template["icon"]:
                members[name] = base.read(name)
    if "esp/aurora/stage1.macho" not in members or template["icon"] not in members:
        raise SystemExit("the base payload lacks Stage 1 or the icon")
    members["esp/m1n1/boot.bin"] = chain
    members["esp/m1n1/boot-ctxr.bin"] = chain
    members["esp/aurora-windows/Mu.fd"] = firmware_bytes
    # The Windows partition starts blank, whatever was there before.
    members["root.img"] = bytes(1 << 20)
    members["windows/BCD"] = args.startup_choices.read_bytes()
    for name in ("start.cmd", "install.cmd", "winpeshl.ini"):
        members["windows/winpe/" + name] = windows_text(HERE / "winpe" / name)
    members["windows/winpe/driver.cmd"] = settings.encode("ascii")
    members["windows/winpe/certificate.reg"] = certificate_registry(
        certificates,
        root_certificates=root_certificates,
        intermediate_certificates=intermediate_certificates,
    )
    members.update(tree(args.storage_driver, "windows/winpe/storage/"))
    if args.hal_driver:
        members.update(tree(args.hal_driver, "windows/winpe/halext/"))
    for name in ("unattend.xml", "drivers.cmd", "SetupComplete.cmd"):
        members["windows/setup/" + name] = windows_text(HERE / "setup" / name)
    members.update(tree(args.drivers, "windows/setup/drivers/"))
    if args.drivers_after_setup:
        members.update(tree(args.drivers_after_setup, "windows/setup/drivers-after-setup/"))
    if args.firmware_script:
        members["windows/setup/firmware.ps1"] = args.firmware_script.read_bytes()

    args.output.mkdir(parents=True, exist_ok=True)
    payload = args.output / f"aurora-windows-{args.board}.zip"
    with zipfile.ZipFile(payload, "w") as archive:
        for name in sorted(members):
            entry = zipfile.ZipInfo(name, STAMP)
            entry.external_attr = 0o100644 << 16
            entry.compress_type = zipfile.ZIP_DEFLATED
            archive.writestr(entry, members[name])

    digest = hashlib.sha256()
    with args.image.open("rb") as image:
        while chunk := image.read(8 << 20):
            digest.update(chunk)
    editions = []
    for value in args.edition:
        index, _, name = value.partition("=")
        editions.append({"index": int(index), "name": name})

    board = args.board + "ap"
    template.update(
        {
            "name": "Windows 11",
            "default_os_name": "Windows 11",
            "package": payload.name,
            "layout_kind": LAYOUT,
            "installation_profile": "windows-desktop",
            "allowed_device_classes": [board],
            "partitions": [
                efi,
                {"name": "Boot", "type": "EFI", "size": f"{args.setup_bytes}B", "image": "boot.img"},
                {"name": "Root", "type": "Windows", "size": f"{args.windows_bytes}B", "image": "root.img", "expand": True},
            ],
            "windows_setup": {
                "kind": LAYOUT,
                "image_sha256": digest.hexdigest(),
                "image_bytes": args.image.stat().st_size,
                "image_title": args.image_title,
                "setup_image_index": args.setup_image_index,
                "editions": editions,
            },
        }
    )
    template.pop("aurora_stage2", None)
    if template.get("aurora_macho_boot"):
        template["aurora_macho_boot"]["confined_members"] = ["esp/m1n1/boot-ctxr.bin"]
    elif MACHO_BOOT_BOARD_PREFIXES.match(args.board):
        print(
            f"warning: base metadata lacks aurora_macho_boot for board {args.board} "
            "(M4/M5/M6 CTXR Mach-O boot requires confined_members)",
            file=sys.stderr,
        )
    metadata = args.output / "installer_data.json"
    metadata.write_text(json.dumps({"os_list": [template]}, indent=2) + "\n", encoding="utf-8")
    print(payload)
    print(metadata)


if __name__ == "__main__":
    main()
