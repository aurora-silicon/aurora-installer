#!/usr/bin/env python3
"""Stage Glass ARM64 Windows drivers for a Mac SKU and invoke assemble.py."""

from __future__ import annotations

import argparse
import json
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
from typing import Any


HERE = Path(__file__).resolve().parent
ASSEMBLE = HERE / "assemble.py"
DEFAULT_GLASS_ROOT = HERE.parents[2] / "AuroraSilicon"
DEFAULT_IMAGE_TITLE = "Windows 11 (multi-edition ISO for Arm64 devices)"
DEFAULT_DRY_RUN_EDITIONS = ["1=Windows 11 Home", "6=Windows 11 Pro"]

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


def load_sku_profile(glass_root: Path, sku_query: str) -> dict[str, Any]:
    """Use the trusted Glass checkout's resolver, including aliases and SKU overrides."""
    cli = glass_root / "tools" / "driver"
    if not cli.is_file():
        raise SystemExit(f"missing Glass profile resolver: {cli}")
    result = subprocess.run(
        [sys.executable, str(cli), "profile", "show", "--json", "--", sku_query],
        cwd=glass_root, stdout=subprocess.PIPE, text=True, check=False,
    )
    if result.returncode:
        raise SystemExit(f"Glass could not resolve SKU {sku_query!r}")
    try:
        profile = json.loads(result.stdout)
    except json.JSONDecodeError as exc:
        raise SystemExit(f"invalid Glass profile JSON: {exc}") from None
    if not isinstance(profile, dict) or profile.get("installer_plan_version") != 1:
        raise SystemExit("Glass must provide installer plan version 1. Update the Glass checkout.")
    return profile


def partition_drivers(profile: dict[str, Any]) -> dict[str, Any]:
    """Expand the ordered Glass plan without inferring stages or package names."""
    def identifier(value: str) -> str:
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
    routed = []
    sources = {}
    stages = {}
    for stage in ("storage", "halext", "oobe", "post_setup"):
        names = []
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
            # Profile builds nest one directory per package. A shared flat
            # directory is usable only when it contains this member's INF.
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


def build_assemble_command(
    *,
    sku: str,
    base_payload: str,
    base_metadata: str,
    stage2: str,
    firmware: str,
    storage_dir: str,
    storage_service: str,
    storage_id: str,
    halext_dir: str | None,
    oobe_dir: str,
    post_setup_dir: str | None,
    firmware_script: str | None,
    certs: dict[str, list[str]],
    startup_choices: str,
    image: str,
    image_title: str,
    editions: list[str],
    output: str,
    setup_image_index: int | None = None,
    setup_bytes: int | None = None,
    windows_bytes: int | None = None,
    allow_unsigned_storage: bool = False,
) -> list[str]:
    cmd = [
        sys.executable,
        str(ASSEMBLE),
        "--base-payload", base_payload,
        "--base-metadata", base_metadata,
        "--board", sku,
        "--stage2", stage2,
        "--firmware", firmware,
        "--storage-driver", storage_dir,
        "--storage-service", storage_service,
        "--storage-id", storage_id,
    ]
    if allow_unsigned_storage:
        cmd.append("--allow-unsigned-storage")
    if halext_dir:
        cmd.extend(["--hal-driver", halext_dir])
    cmd.extend(["--drivers", oobe_dir])
    if post_setup_dir:
        cmd.extend(["--drivers-after-setup", post_setup_dir])
    if firmware_script:
        cmd.extend(["--firmware-script", firmware_script])
    for cert in certs["root"]:
        cmd.extend(["--root-certificate", cert])
    for cert in certs["intermediate"]:
        cmd.extend(["--intermediate-certificate", cert])
    for cert in certs["trusted_publisher"]:
        cmd.extend(["--certificate", cert])
    cmd.extend(
        [
            "--startup-choices", startup_choices,
            "--image", image,
            "--image-title", image_title,
        ]
    )
    for edition in editions:
        cmd.extend(["--edition", edition])
    if setup_image_index is not None:
        cmd.extend(["--setup-image-index", str(setup_image_index)])
    if setup_bytes is not None:
        cmd.extend(["--setup-bytes", str(setup_bytes)])
    if windows_bytes is not None:
        cmd.extend(["--windows-bytes", str(windows_bytes)])
    cmd.extend(["--output", output])
    return cmd


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--sku", required=True, help="Mac board SKU (e.g. j516c, j813, j313, j804) or alias")
    parser.add_argument(
        "--glass-root",
        type=Path,
        default=DEFAULT_GLASS_ROOT if (DEFAULT_GLASS_ROOT / "tools" / "profiles" / "skus.json").is_file() else None,
        help="trusted Glass source checkout whose tools/driver resolves the staging plan",
    )
    parser.add_argument("--drivers-root", type=Path, help="directory of signed driver folders")
    parser.add_argument("--certs-dir", type=Path, help="directory containing OEM_*_2017.cer DER certificates")
    parser.add_argument("--base-payload", type=Path, help="a released payload ZIP, for Stage 1 and the icon")
    parser.add_argument("--base-metadata", type=Path, help="that payload's installer_data.json")
    parser.add_argument("--stage2", type=Path, help="aura's Windows Stage 2 for that board")
    parser.add_argument("--firmware", type=Path, help="Mu.fd for that board")
    parser.add_argument("--image", type=Path, help="Microsoft's Windows 11 ARM64 ISO")
    parser.add_argument("--image-title", default=DEFAULT_IMAGE_TITLE, help="ISO title on Microsoft's download page")
    parser.add_argument("--startup-choices", type=Path, help="BCD made by make-setup-bcd.cmd")
    parser.add_argument("--edition", action="append", metavar="INDEX=NAME", help="Windows edition mapping (repeatable)")
    parser.add_argument("--output", type=Path, help="output directory for payload ZIP and installer_data.json")
    parser.add_argument("--setup-image-index", type=int)
    parser.add_argument("--setup-bytes", type=int)
    parser.add_argument("--windows-bytes", type=int)
    parser.add_argument("--allow-unsigned-storage", action="store_true")
    parser.add_argument("--dry-run", action="store_true", help="emit JSON staging plan without assembling")
    args = parser.parse_args()

    if args.glass_root is None:
        raise SystemExit("--glass-root is required (default sibling AuroraSilicon repo not found)")
    glass_root = args.glass_root.expanduser().resolve()

    resolved = load_sku_profile(glass_root, args.sku)
    parts = partition_drivers(resolved)
    driver_to_id = parts["driver_to_profile_id"]
    sku = resolved["sku"]
    storage_service = resolved["nvme_storage_service"]
    storage_id = resolved["nvme_storage_id"]
    storage_driver_name = parts["storage"][0]
    halext_driver_name = parts["halext"][0] if parts["halext"] else None

    firmware_script_path = glass_root / "tools" / "stage-aurora-vendorfw.ps1"
    if not firmware_script_path.is_file() and not args.dry_run:
        raise SystemExit(f"missing Glass vendor firmware staging script: {firmware_script_path}")

    drivers_root = (
        args.drivers_root.expanduser().resolve()
        if args.drivers_root
        else (glass_root / "build" / "profiles" / sku)
    )
    certs = discover_certificates(args.certs_dir.expanduser().resolve() if args.certs_dir else None, dry_run=args.dry_run)

    editions = list(args.edition) if args.edition else (list(DEFAULT_DRY_RUN_EDITIONS) if args.dry_run else [])

    if args.dry_run:
        storage_src = resolve_driver_source(drivers_root, storage_driver_name, driver_to_id.get(storage_driver_name))
        halext_src = (
            resolve_driver_source(drivers_root, halext_driver_name, driver_to_id.get(halext_driver_name))
            if halext_driver_name
            else None
        )
        oobe_sources = {
            name: str(src) if (src := resolve_driver_source(drivers_root, name, driver_to_id.get(name))) else str(drivers_root / name)
            for name in parts["oobe_drivers"]
        }
        post_sources = {
            name: str(src) if (src := resolve_driver_source(drivers_root, name, driver_to_id.get(name))) else str(drivers_root / name)
            for name in parts["post_setup_drivers"]
        }
        assemble_cmd = build_assemble_command(
            sku=sku,
            base_payload=str(args.base_payload) if args.base_payload else "<base-payload>",
            base_metadata=str(args.base_metadata) if args.base_metadata else "<base-metadata>",
            stage2=str(args.stage2) if args.stage2 else "<stage2>",
            firmware=str(args.firmware) if args.firmware else "<firmware>",
            storage_dir=str(storage_src or (drivers_root / storage_driver_name)),
            storage_service=storage_service,
            storage_id=storage_id,
            halext_dir=str(halext_src or (drivers_root / halext_driver_name)) if halext_driver_name else None,
            oobe_dir=f"<staged-{sku}>/drivers",
            post_setup_dir=f"<staged-{sku}>/drivers-after-setup" if parts["post_setup_drivers"] else None,
            firmware_script=str(firmware_script_path),
            certs=certs,
            startup_choices=str(args.startup_choices) if args.startup_choices else "<startup-choices>",
            image=str(args.image) if args.image else "<image>",
            image_title=args.image_title,
            editions=editions,
            output=str(args.output) if args.output else "<output>",
            setup_image_index=args.setup_image_index,
            setup_bytes=args.setup_bytes,
            windows_bytes=args.windows_bytes,
            allow_unsigned_storage=args.allow_unsigned_storage,
        )
        plan = {
            "schema_version": 1,
            "dry_run": True,
            "sku": sku,
            "name": resolved["name"],
            "family": resolved["family"],
            "soc": resolved["soc"],
            "marketing_chip": resolved["marketing_chip"],
            "generation": resolved["generation"],
            "form_factor": resolved["form_factor"],
            "status": resolved["status"],
            "mu_target": resolved["mu_target"],
            "traits": resolved["traits"],
            "glass_root": str(glass_root),
            "drivers_root": str(drivers_root),
            "firmware_script": str(firmware_script_path),
            "storage": {
                "driver": storage_driver_name,
                "service": storage_service,
                "acpi_id": storage_id,
                "source_dir": str(storage_src or (drivers_root / storage_driver_name)),
            },
            "halext": (
                {
                    "driver": halext_driver_name,
                    "source_dir": str(halext_src or (drivers_root / halext_driver_name)),
                }
                if halext_driver_name
                else None
            ),
            "oobe_drivers": parts["oobe_drivers"],
            "oobe_driver_sources": oobe_sources,
            "post_setup_drivers": parts["post_setup_drivers"],
            "post_setup_driver_sources": post_sources,
            "omitted_drivers": [],  # Retained for dry-run consumers. Glass resolves exclusions.
            "certificates": certs,
            "editions": editions,
            "assemble_command": assemble_cmd,
        }
        print(json.dumps(plan, indent=2))
        return 0

    required_flags = {
        "--base-payload": args.base_payload,
        "--base-metadata": args.base_metadata,
        "--stage2": args.stage2,
        "--firmware": args.firmware,
        "--image": args.image,
        "--startup-choices": args.startup_choices,
        "--output": args.output,
    }
    missing_flags = [flag for flag, value in required_flags.items() if value is None]
    if not editions:
        missing_flags.append("--edition")
    if missing_flags:
        raise SystemExit(f"missing required arguments for staging: {', '.join(missing_flags)}")
    if not drivers_root.is_dir():
        raise SystemExit(f"drivers directory does not exist: {drivers_root}")

    storage_src = resolve_driver_source(drivers_root, storage_driver_name, driver_to_id.get(storage_driver_name))
    if storage_src is None:
        raise SystemExit(f"missing built storage driver '{storage_driver_name}' under {drivers_root}")

    halext_src = None
    if halext_driver_name:
        halext_src = resolve_driver_source(drivers_root, halext_driver_name, driver_to_id.get(halext_driver_name))
        if halext_src is None:
            raise SystemExit(f"missing built HAL extension '{halext_driver_name}' under {drivers_root}")

    with tempfile.TemporaryDirectory(prefix=f"aurora-stage-{sku}-") as staging_tmp:
        stage_root = Path(staging_tmp)
        staged_storage = stage_root / "storage"
        copy_driver_package(storage_src, staged_storage)

        staged_halext: Path | None = None
        if halext_src is not None:
            staged_halext = stage_root / "halext"
            copy_driver_package(halext_src, staged_halext)

        staged_oobe = stage_root / "drivers"
        staged_oobe.mkdir()
        copied_oobe_sources: set[Path] = set()
        for name in parts["oobe_drivers"]:
            src = resolve_driver_source(drivers_root, name, driver_to_id.get(name))
            if src is None:
                raise SystemExit(f"missing built OOBE driver '{name}' under {drivers_root}")
            resolved_src = src.resolve()
            if resolved_src in copied_oobe_sources:
                continue
            copied_oobe_sources.add(resolved_src)
            dest_name = src.name if src.name in CENTAURI_BUNDLE_DIRS else name
            copy_driver_package(src, staged_oobe / dest_name)

        staged_post: Path | None = None
        if parts["post_setup_drivers"]:
            staged_post = stage_root / "drivers-after-setup"
            staged_post.mkdir()
            copied_post_sources: set[Path] = set()
            for name in parts["post_setup_drivers"]:
                src = resolve_driver_source(drivers_root, name, driver_to_id.get(name))
                if src is None:
                    raise SystemExit(f"missing built post-setup driver '{name}' under {drivers_root}")
                resolved_src = src.resolve()
                if resolved_src in copied_post_sources:
                    continue
                copied_post_sources.add(resolved_src)
                copy_driver_package(src, staged_post / name)

        cmd = build_assemble_command(
            sku=sku,
            base_payload=str(args.base_payload),
            base_metadata=str(args.base_metadata),
            stage2=str(args.stage2),
            firmware=str(args.firmware),
            storage_dir=str(staged_storage),
            storage_service=storage_service,
            storage_id=storage_id,
            halext_dir=str(staged_halext) if staged_halext else None,
            oobe_dir=str(staged_oobe),
            post_setup_dir=str(staged_post) if staged_post else None,
            firmware_script=str(firmware_script_path),
            certs=certs,
            startup_choices=str(args.startup_choices),
            image=str(args.image),
            image_title=args.image_title,
            editions=editions,
            output=str(args.output),
            setup_image_index=args.setup_image_index,
            setup_bytes=args.setup_bytes,
            windows_bytes=args.windows_bytes,
            allow_unsigned_storage=args.allow_unsigned_storage,
        )
        return subprocess.run(cmd, check=False).returncode


if __name__ == "__main__":
    raise SystemExit(main())
