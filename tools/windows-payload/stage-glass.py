#!/usr/bin/env python3
"""Stage Glass ARM64 Windows drivers for a Mac SKU and invoke assemble.py."""

from __future__ import annotations

import argparse
import difflib
import json
from pathlib import Path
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

# Canonical Glass driver folder names expanded from tools/profiles driver IDs.
PROFILE_DRIVER_MAP: dict[str, list[str]] = {
    "aic-hal": ["AicHal"],
    "nvme": ["AppleNvme"],
    "agx-wddm": ["AppleAgxWddm"],
    "display": ["AppleDisplay"],
    "display-ext": ["AppleDisplayExt"],
    "display-ext-idd": ["AppleDisplayExtIdd"],
    "dp-audio": ["AppleDpAudio"],
    "mca-audio": ["AppleMcaAudio"],
    "aop-audio": ["AppleAopAudio"],
    "isp": ["AppleIsp"],
    "aop-sensors": ["AppleAopSensors"],
    "mesa-bio": ["AppleMesaBio"],
    "sdhost": ["AppleSdHost"],
    "ane": ["AppleAne"],
    "avd": ["AppleAvd"],
    "ave": ["AppleAve"],
    "mtp-hid": ["AppleMtpHid"],
    "spi3-diag": ["AppleSpi3Diag"],
    "smc-buttons": ["AppleSmcButtons"],
    "kbd-backlight": ["AppleKbdBacklight"],
    "dart": ["AppleDart"],
    "bcm-wifi": ["AppleBcmWifi"],
    "bcm-bluetooth": ["AppleBcmBluetooth"],
    "centauri-wireless": [
        "AppleCentauriBus",
        "AppleCentauriWifi",
        "AppleCentauriBluetooth",
    ],
    "centauri-bus": ["AppleCentauriBus"],
    "centauri-wifi": ["AppleCentauriWifi"],
    "centauri-bluetooth": ["AppleCentauriBluetooth"],
    "centauri-hfp-audio": ["AppleCentauriHfpAudio"],
    "smc-gpio": ["AppleSmcGpio"],
    "smc-sensors": ["AppleSmcSensors"],
    "smc-battery": ["AppleSmcBattery"],
    "pmp": ["ApplePmp"],
    "cpufreq-pep": ["AppleCpuFreqPep"],
    "tso": ["AppleTso"],
    "typec": ["AppleTypeC"],
    "usb4": ["AppleUsb4"],
    "usb4-net": ["AppleUsb4Net"],
    "uasp": ["AuroraUasp"],
    "serial": ["AppleSerial"],
    "sep-attest": ["AppleSepAttest"],
}

# Alternative built folder names accepted under --drivers-root.
DRIVER_DIR_ALIASES: dict[str, list[str]] = {
    "AppleNvme": ["AppleNvme", "nvme"],
    "AicHal": ["AicHal", "aic-hal"],
    "AuroraUasp": ["AuroraUasp", "uasp", "AppleUasp"],
    "AppleCentauriBus": ["AppleCentauriBus", "centauri-bus", "centauri-wireless", "AppleCentauriCommon"],
    "AppleCentauriWifi": ["AppleCentauriWifi", "centauri-wifi", "centauri-wireless", "AppleCentauriCommon"],
    "AppleCentauriBluetooth": [
        "AppleCentauriBluetooth",
        "centauri-bluetooth",
        "centauri-wireless",
        "AppleCentauriCommon",
    ],
}

STORAGE_DRIVER_IDS = {"nvme"}
HALEXT_DRIVER_IDS = {"aic-hal"}
OOBE_DRIVER_IDS = {
    # Input
    "mtp-hid",
    "spi3-diag",
    "smc-buttons",
    "kbd-backlight",
    # Wireless
    "dart",
    "bcm-wifi",
    "bcm-bluetooth",
    "centauri-wireless",
    "centauri-bus",
    "centauri-wifi",
    "centauri-bluetooth",
    "centauri-hfp-audio",
    # Power / System
    "smc-gpio",
    "smc-sensors",
    "smc-battery",
    "pmp",
    "cpufreq-pep",
    "tso",
    "typec",
    "usb4",
    "usb4-net",
    "uasp",
    "serial",
    "sep-attest",
}
POST_SETUP_DRIVER_IDS = {
    "agx-wddm",
    "display",
    "display-ext",
    "display-ext-idd",
    "dp-audio",
    "mca-audio",
    "aop-audio",
    "isp",
    "aop-sensors",
    "mesa-bio",
    "sdhost",
    "ane",
    "avd",
    "ave",
}

# Default storage service & ACPI ID by SoC family when families.json omits explicit metadata.
FAMILY_STORAGE_BINDINGS: dict[str, tuple[str, str]] = {
    # M1 base die uses SART v2 (NTAS2002); M1 Pro/Max/Ultra (t6000+) introduced SART v3 (NTAS2003).
    "t8103": ("AppleNvmeSart2", "NTAS2002"),
    "t6000": ("AppleNvmeSart3", "NTAS2003"),
    "t6001": ("AppleNvmeSart3", "NTAS2003"),
    "t6002": ("AppleNvmeSart3", "NTAS2003"),
    # M2 - M4, A18 Pro, M5 base die (T8142) -> SART v3 (NTAS2003).
    "t8112": ("AppleNvmeSart3", "NTAS2003"),
    "t6020": ("AppleNvmeSart3", "NTAS2003"),
    "t6021": ("AppleNvmeSart3", "NTAS2003"),
    "t6022": ("AppleNvmeSart3", "NTAS2003"),
    "t8122": ("AppleNvmeSart3", "NTAS2003"),
    "t6030": ("AppleNvmeSart3", "NTAS2003"),
    "t6031": ("AppleNvmeSart3", "NTAS2003"),
    "t6034": ("AppleNvmeSart3", "NTAS2003"),
    "t6032": ("AppleNvmeSart3", "NTAS2003"),
    "t8132": ("AppleNvmeSart3", "NTAS2003"),
    "t6040": ("AppleNvmeSart3", "NTAS2003"),
    "t6041": ("AppleNvmeSart3", "NTAS2003"),
    "t8140": ("AppleNvmeSart3", "NTAS2003"),
    "t8142": ("AppleNvmeSart3", "NTAS2003"),
    # M5 Pro/Max/Ultra (T6050/T6051) and M6 (T8152) -> SART v4 (NTAS2004).
    "t6050": ("AppleNvmeSart4", "NTAS2004"),
    "t6051": ("AppleNvmeSart4", "NTAS2004"),
    "t8152": ("AppleNvmeSart4", "NTAS2004"),
}

SKIP_COPY_SUFFIXES = {".obj", ".pdb", ".map", ".lib", ".exp", ".ilk"}
SKIP_COPY_DIRS = {"wdk-clang-include", "logs", "__pycache__"}


def _dedup_ordered(items: list[str]) -> list[str]:
    seen: set[str] = set()
    out: list[str] = []
    for item in items:
        if item not in seen:
            seen.add(item)
            out.append(item)
    return out


def load_sku_profile(
    glass_root: Path, sku_query: str
) -> tuple[dict[str, Any], dict[str, Any], dict[str, Any], dict[str, Any]]:
    """Resolve SKU -> family -> ordered profile driver IDs from Glass tools/profiles."""
    profiles_dir = glass_root / "tools" / "profiles"
    families_path = profiles_dir / "families.json"
    skus_path = profiles_dir / "skus.json"
    if not families_path.is_file() or not skus_path.is_file():
        raise SystemExit(f"missing Glass profile definitions under {profiles_dir}")

    families_doc = json.loads(families_path.read_text(encoding="utf-8"))
    skus_doc = json.loads(skus_path.read_text(encoding="utf-8"))

    if families_doc.get("schema_version") != 1 or skus_doc.get("schema_version") != 1:
        raise SystemExit("unsupported Glass profile schema_version (expected 1)")

    lookup: dict[str, dict[str, Any]] = {}
    for entry in skus_doc["skus"]:
        sku_id = entry["sku"].strip().lower()
        lookup[sku_id] = entry
        for alias in entry.get("aliases", []):
            lookup[str(alias).strip().lower()] = entry

    key = sku_query.strip().lower()
    if key not in lookup:
        suggestions = difflib.get_close_matches(key, sorted(lookup.keys()), n=5, cutoff=0.5)
        hint = f" (did you mean: {', '.join(suggestions)}?)" if suggestions else ""
        raise SystemExit(f"unknown Glass SKU or alias: {sku_query!r}{hint}")

    raw_sku = lookup[key]
    family_id = raw_sku["family"]
    soc_families = families_doc["soc_families"]
    if family_id not in soc_families:
        raise SystemExit(f"{raw_sku['sku']}: unknown family {family_id!r}")
    family = soc_families[family_id]

    form_factor = raw_sku["form_factor"]
    traits_map = families_doc["traits"]
    active_traits: list[str] = list(family.get("traits", []))
    if form_factor == "laptop":
        active_traits.extend(family.get("laptop_traits", []))
    elif form_factor == "imac":
        active_traits.extend(family.get("imac_traits", []))
    elif form_factor == "desktop":
        desktop_excl = set(family.get("desktop_exclude_traits", []))
        active_traits = [tr for tr in active_traits if tr not in desktop_excl]
        active_traits.extend(family.get("desktop_traits", []))

    sku_excl_traits = set(raw_sku.get("exclude_traits", []))
    active_traits = [tr for tr in active_traits if tr not in sku_excl_traits]
    active_traits.extend(raw_sku.get("traits", []))
    active_traits = _dedup_ordered(active_traits)

    profile_drivers: list[str] = list(families_doc["base"])
    profile_drivers.extend(families_doc["form_factors"][form_factor])
    for tr in active_traits:
        if tr not in traits_map:
            raise SystemExit(f"{raw_sku['sku']}: unknown trait {tr!r}")
        profile_drivers.extend(traits_map[tr])
    profile_drivers.extend(raw_sku.get("include_drivers", []))
    profile_drivers = _dedup_ordered(profile_drivers)

    excl_drivers = set(raw_sku.get("exclude_drivers", []))
    if excl_drivers:
        profile_drivers = [drv for drv in profile_drivers if drv not in excl_drivers]

    resolved = {
        "sku": raw_sku["sku"],
        "name": raw_sku["name"],
        "family": family_id,
        "soc": raw_sku.get("soc", family["soc"]),
        "marketing_chip": raw_sku.get("marketing_chip", family["marketing_chip"]),
        "generation": family["generation"],
        "form_factor": form_factor,
        "status": raw_sku["status"],
        "mu_target": raw_sku.get("mu_target"),
        "traits": active_traits,
        "profile_drivers": profile_drivers,
    }
    return resolved, raw_sku, family, families_doc


def resolve_storage_binding(
    resolved: dict[str, Any],
    family: dict[str, Any],
    raw_override: dict[str, Any] | None = None,
) -> tuple[str, str]:
    """Determine (storage_service, storage_id) from installer metadata or SoC family."""
    sources = [src for src in (raw_override, family) if isinstance(src, dict)]
    for src in sources:
        installer = src.get("installer") if isinstance(src.get("installer"), dict) else {}
        storage_meta = src.get("storage") if isinstance(src.get("storage"), dict) else {}
        if not storage_meta and isinstance(installer.get("storage"), dict):
            storage_meta = installer["storage"]
        svc = (
            src.get("storage_service")
            or installer.get("storage_service")
            or storage_meta.get("service")
        )
        acpi_id = (
            src.get("storage_id")
            or src.get("storage_acpi_id")
            or installer.get("storage_id")
            or installer.get("storage_acpi_id")
            or storage_meta.get("acpi_id")
            or storage_meta.get("id")
        )
        if svc and acpi_id:
            return str(svc), str(acpi_id)

    family_id = resolved["family"]
    if family_id in FAMILY_STORAGE_BINDINGS:
        return FAMILY_STORAGE_BINDINGS[family_id]

    generation = str(resolved.get("generation", "")).upper()
    if generation == "M1":
        return ("AppleNvmeSart2", "NTAS2002")
    if generation in ("M6",):
        return ("AppleNvmeSart4", "NTAS2004")
    return ("AppleNvmeSart3", "NTAS2003")


def expand_driver_names(driver_id: str) -> list[str]:
    if driver_id in PROFILE_DRIVER_MAP:
        return list(PROFILE_DRIVER_MAP[driver_id])
    # Deterministic fallback: convert kebab-case id into PascalCase name.
    return ["".join(part.capitalize() for part in driver_id.split("-"))]


def partition_drivers(
    profile_drivers: list[str],
    families_doc: dict[str, Any],
) -> dict[str, Any]:
    """Partition resolved Glass profile drivers into storage, halext, oobe, post-setup."""
    installer_meta = families_doc.get("installer") if isinstance(families_doc.get("installer"), dict) else {}
    stage_overrides: dict[str, str] = {}
    if isinstance(installer_meta.get("driver_stages"), dict):
        stage_overrides = {
            str(k).strip().lower(): str(v).strip().lower()
            for k, v in installer_meta["driver_stages"].items()
        }

    has_unified_dcp = "agx-wddm" in profile_drivers
    storage: list[str] = []
    halext: list[str] = []
    oobe: list[str] = []
    post_setup: list[str] = []
    omitted: list[dict[str, str]] = []
    driver_to_profile_id: dict[str, str] = {}

    for drv_id in profile_drivers:
        expanded = expand_driver_names(drv_id)
        for name in expanded:
            driver_to_profile_id.setdefault(name, drv_id)

        if drv_id == "display" and has_unified_dcp:
            for name in expanded:
                omitted.append(
                    {
                        "driver": name,
                        "profile_id": drv_id,
                        "reason": "AppleAgxWddm owns unified DCP",
                    }
                )
            continue

        override = stage_overrides.get(drv_id)
        if override == "storage" or (override is None and drv_id in STORAGE_DRIVER_IDS):
            storage.extend(expanded)
        elif override == "halext" or (override is None and drv_id in HALEXT_DRIVER_IDS):
            halext.extend(expanded)
        elif override == "oobe" or (override is None and drv_id in OOBE_DRIVER_IDS):
            oobe.extend(expanded)
        elif override in ("post_setup", "post-setup", "after_setup") or (
            override is None and drv_id in POST_SETUP_DRIVER_IDS
        ):
            post_setup.extend(expanded)
        else:
            print(
                f"warning: unclassified Glass driver '{drv_id}'; routing to post_setup_drivers",
                file=sys.stderr,
            )
            post_setup.extend(expanded)

    return {
        "storage": _dedup_ordered(storage),
        "halext": _dedup_ordered(halext),
        "oobe_drivers": _dedup_ordered(oobe),
        "post_setup_drivers": _dedup_ordered(post_setup),
        "omitted_drivers": omitted,
        "driver_to_profile_id": driver_to_profile_id,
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
        if path.is_dir():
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
        help="path to the AuroraSilicon (Glass) repository",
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

    resolved, raw_sku, family, families_doc = load_sku_profile(glass_root, args.sku)
    sku = resolved["sku"]
    storage_service, storage_id = resolve_storage_binding(resolved, family, raw_override=raw_sku)
    parts = partition_drivers(resolved["profile_drivers"], families_doc)
    driver_to_id = parts["driver_to_profile_id"]

    if not parts["storage"]:
        raise SystemExit(f"{sku}: SKU profile contains no storage driver")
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
            "omitted_drivers": parts["omitted_drivers"],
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
            dest_name = src.name if src.name != name and driver_to_id.get(name) == "centauri-wireless" else name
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
