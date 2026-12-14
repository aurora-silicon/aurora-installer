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
import re
import struct
import zipfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
LAYOUT = "windows-setup-v1"
TARGET = ("omarchy_target", "apple-silicon-full-os")
STAMP = (2026, 1, 1, 0, 0, 0)
BOOT_MEMBERS = re.compile(r"esp/aurora/stage1(-secure)?\.(bin|macho)$")


def windows_text(path):
    """Windows' command interpreter needs its own line endings."""
    return path.read_text(encoding="utf-8").replace("\n", "\r\n").encode("utf-8")


def certificate_registry(der):
    """A .reg file that trusts the driver-signing certificate."""
    digest = hashlib.sha1(der).digest()
    blob = struct.pack("<III", 3, 1, len(digest)) + digest
    blob += struct.pack("<III", 32, 1, len(der)) + der
    value = ",".join(f"{byte:02x}" for byte in blob)
    lines = ["Windows Registry Editor Version 5.00", ""]
    for store in ("ROOT", "TrustedPublisher"):
        key = r"HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\SystemCertificates"
        lines += [rf"[{key}\{store}\Certificates\{digest.hex().upper()}]", f'"Blob"=hex:{value}', ""]
    return "\r\n".join(lines).encode("ascii")


def tree(folder, prefix):
    for path in sorted(folder.rglob("*")):
        if path.is_file() and not path.name.startswith("."):
            yield prefix + path.relative_to(folder).as_posix(), path.read_bytes()


def stage2(path):
    data = path.read_bytes()
    if not data.endswith(b"STACKBOT"):
        raise SystemExit(f"{path}: not a Stage 2 without a configuration")
    return data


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
    parser.add_argument("--drivers", type=Path, required=True, help="folder of drivers for the welcome pages")
    parser.add_argument("--drivers-after-setup", type=Path, help="folder of drivers added when setup ends")
    parser.add_argument("--firmware-script", type=Path, help="PowerShell script that gives drivers this Mac's firmware")
    parser.add_argument("--certificate", type=Path, required=True, help="driver-signing certificate (DER)")
    parser.add_argument("--startup-choices", type=Path, required=True, help="BCD made by make-setup-bcd.cmd")
    parser.add_argument("--image", type=Path, required=True, help="Microsoft's disc image, only measured")
    parser.add_argument("--image-title", required=True, help="its name on Microsoft's download page")
    parser.add_argument("--edition", action="append", required=True, metavar="INDEX=NAME")
    parser.add_argument("--setup-image-index", type=int, default=2)
    parser.add_argument("--setup-bytes", type=int, default=10_000_003_072)
    parser.add_argument("--windows-bytes", type=int, default=64_000_000_000)
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()

    drivers = [p for p in args.storage_driver.iterdir() if p.suffix.lower() == ".sys"]
    if len(drivers) != 1:
        raise SystemExit("the storage driver folder needs exactly one .sys file")
    certificate = args.certificate.read_bytes()
    if certificate[:1] != b"\x30":
        raise SystemExit("the certificate must be DER")
    settings = (
        f"set AURORA_STORAGE_SERVICE={args.storage_service}\r\n"
        f"set AURORA_STORAGE_ID={args.storage_id}\r\n"
        f"set AURORA_STORAGE_FILE={drivers[0].name}\r\n"
    )

    document = json.loads(args.base_metadata.read_text(encoding="utf-8"))
    templates = [t for t in document["os_list"] if t.get(TARGET[0]) == TARGET[1]]
    if len(templates) != 1:
        raise SystemExit("the base metadata has no single full installation")
    template = templates[0]

    members = {}
    with zipfile.ZipFile(args.base_payload) as base:
        for name in base.namelist():
            if BOOT_MEMBERS.fullmatch(name) or name == template["icon"]:
                members[name] = base.read(name)
    if "esp/aurora/stage1.macho" not in members or template["icon"] not in members:
        raise SystemExit("the base payload lacks Stage 1 or the icon")
    chain = stage2(args.stage2)
    members["esp/m1n1/boot.bin"] = chain
    members["esp/m1n1/boot-ctxr.bin"] = chain
    members["esp/aurora-windows/Mu.fd"] = args.firmware.read_bytes()
    # The Windows partition starts blank, whatever was there before.
    members["root.img"] = bytes(1 << 20)
    members["windows/BCD"] = args.startup_choices.read_bytes()
    for name in ("start.cmd", "install.cmd", "winpeshl.ini"):
        members["windows/winpe/" + name] = windows_text(HERE / "winpe" / name)
    members["windows/winpe/driver.cmd"] = settings.encode("ascii")
    members["windows/winpe/certificate.reg"] = certificate_registry(certificate)
    members.update(tree(args.storage_driver, "windows/winpe/storage/"))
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
    efi = dict(template["partitions"][0])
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
    metadata = args.output / "installer_data.json"
    metadata.write_text(json.dumps({"os_list": [template]}, indent=2) + "\n", encoding="utf-8")
    print(payload)
    print(metadata)


if __name__ == "__main__":
    main()
