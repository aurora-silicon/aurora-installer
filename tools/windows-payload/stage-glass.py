#!/usr/bin/env python3
"""Stage Glass ARM64 Windows drivers for a Mac SKU and invoke assemble.py.

Optionally emits a paired one-click live driver updater bundle alongside the
installer payload via --emit-updater-bundle.
"""

from __future__ import annotations

import argparse
import json
from pathlib import Path
import subprocess
import sys
import tempfile
from typing import Any


HERE = Path(__file__).resolve().parent
if str(HERE) not in sys.path:
    sys.path.insert(0, str(HERE))

from glass_packaging import (  # noqa: E402
    CENTAURI_BUNDLE_DIRS,
    CERT_FILENAMES,
    DEFAULT_GLASS_ROOT,
    DRIVER_DIR_ALIASES,
    EXPECTED_NVME_ADDSERVICE_FLAGS,
    PEP_INSTALL_SCRIPT,
    PEP_PACKAGE_NAME,
    SKIP_COPY_DIRS,
    SKIP_COPY_SUFFIXES,
    classify_driver_package,
    copy_driver_package,
    default_glass_root,
    discover_certificates,
    expected_mu_devices_for_profile,
    load_sku_profile,
    partition_drivers,
    resolve_driver_source,
    sha256_file,
    stage_pep_install_script,
    validate_mu_firmware,
    validate_pep_driver,
)
from importlib import util as _importlib_util  # noqa: E402


ASSEMBLE = HERE / "assemble.py"
UPDATE_GLASS = HERE / "update-glass.py"
DEFAULT_IMAGE_TITLE = "Windows 11 (multi-edition ISO for Arm64 devices)"
DEFAULT_DRY_RUN_EDITIONS = ["1=Windows 11 Home", "6=Windows 11 Pro"]


def _load_updater_module() -> Any:
    spec = _importlib_util.spec_from_file_location("aurora_update_glass", UPDATE_GLASS)
    if spec is None or spec.loader is None:
        raise SystemExit(f"unable to load updater module: {UPDATE_GLASS}")
    module = _importlib_util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def build_assemble_command(
    *,
    sku: str,
    base_payload: str,
    base_metadata: str,
    stage2: str,
    firmware: str,
    firmware_manifest: str | None = None,
    allow_static_gpu_pool: bool = False,
    expected_mu_devices: list[str] | None = None,
    storage_dir: str,
    storage_service: str,
    storage_id: str,
    halext_dir: str | None,
    pep_dir: str | None = None,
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
    if firmware_manifest:
        cmd.extend(["--firmware-manifest", firmware_manifest])
    if allow_static_gpu_pool:
        cmd.append("--allow-static-gpu-pool")
    for dev in expected_mu_devices or ():
        cmd.extend(["--expected-mu-device", dev])
    if allow_unsigned_storage:
        cmd.append("--allow-unsigned-storage")
    if halext_dir:
        cmd.extend(["--hal-driver", halext_dir])
    if pep_dir:
        cmd.extend(["--pep-driver", pep_dir])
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


def _find_pep_in_plan(parts: dict[str, Any]) -> tuple[str | None, str | None]:
    """Locate AppleCpuFreqPep in the resolved Glass plan without hardcoding a stage."""
    for stage, key in (("oobe", "oobe_drivers"), ("post_setup", "post_setup_drivers")):
        for name in parts[key]:
            if name.lower() == PEP_PACKAGE_NAME.lower():
                return stage, name
    return None, None


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--sku", required=True, help="Mac board SKU (e.g. j516c, j813, j313, j804) or alias")
    parser.add_argument(
        "--glass-root",
        type=Path,
        default=default_glass_root(),
        help="trusted Glass source checkout whose tools/driver resolves the staging plan",
    )
    parser.add_argument("--drivers-root", type=Path, help="directory of signed driver folders")
    parser.add_argument("--certs-dir", type=Path, help="directory containing OEM_*_2017.cer DER certificates")
    parser.add_argument("--base-payload", type=Path, help="a released payload ZIP, for Stage 1 and the icon")
    parser.add_argument("--base-metadata", type=Path, help="that payload's installer_data.json")
    parser.add_argument("--stage2", type=Path, help="aura's Windows Stage 2 for that board")
    parser.add_argument("--firmware", type=Path, help="Mu.fd for that board")
    parser.add_argument(
        "--firmware-manifest",
        type=Path,
        help="optional aurora.mu-firmware.v1 manifest.json (auto-discovered beside --firmware if present)",
    )
    parser.add_argument(
        "--allow-static-gpu-pool",
        action="store_true",
        help="allow Mu firmware sealed with static 1 GiB PcdAppleJ813GpuLocalPool=TRUE carveout",
    )
    parser.add_argument("--image", type=Path, help="Microsoft's Windows 11 ARM64 ISO")
    parser.add_argument("--image-title", default=DEFAULT_IMAGE_TITLE, help="ISO title on Microsoft's download page")
    parser.add_argument("--startup-choices", type=Path, help="BCD made by make-setup-bcd.cmd")
    parser.add_argument("--edition", action="append", metavar="INDEX=NAME", help="Windows edition mapping (repeatable)")
    parser.add_argument("--output", type=Path, help="output directory for payload ZIP and installer_data.json")
    parser.add_argument(
        "--emit-updater-bundle",
        action="store_true",
        help="also emit a verifiable one-click live driver updater bundle and release-manifest.json",
    )
    parser.add_argument(
        "--updater-output",
        type=Path,
        help="optional separate output directory for the updater bundle (defaults to --output)",
    )
    parser.add_argument(
        "--updater-live-only",
        action="store_true",
        help="when emitting an updater bundle, include only live-zero-reboot PnP drivers",
    )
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
    pep_stage, pep_driver_name = _find_pep_in_plan(parts)
    expected_mu_devices = sorted(expected_mu_devices_for_profile(resolved))

    firmware_script_path = glass_root / "tools" / "stage-aurora-vendorfw.ps1"
    if not firmware_script_path.is_file() and not args.dry_run:
        raise SystemExit(f"missing Glass vendor firmware staging script: {firmware_script_path}")

    pep_install_script = glass_root / "drivers" / PEP_PACKAGE_NAME / PEP_INSTALL_SCRIPT

    drivers_root = (
        args.drivers_root.expanduser().resolve()
        if args.drivers_root
        else (glass_root / "build" / "profiles" / sku)
    )
    certs = discover_certificates(
        args.certs_dir.expanduser().resolve() if args.certs_dir else None,
        dry_run=args.dry_run,
    )

    editions = list(args.edition) if args.edition else (list(DEFAULT_DRY_RUN_EDITIONS) if args.dry_run else [])

    if args.dry_run:
        storage_src = resolve_driver_source(drivers_root, storage_driver_name, driver_to_id.get(storage_driver_name))
        halext_src = (
            resolve_driver_source(drivers_root, halext_driver_name, driver_to_id.get(halext_driver_name))
            if halext_driver_name
            else None
        )
        pep_src = (
            resolve_driver_source(drivers_root, pep_driver_name, driver_to_id.get(pep_driver_name))
            if pep_driver_name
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
        firmware_info = None
        if args.firmware is not None and args.firmware.expanduser().is_file():
            firmware_info = validate_mu_firmware(
                args.firmware.expanduser().resolve(),
                manifest_path=args.firmware_manifest.expanduser().resolve() if args.firmware_manifest else None,
                expected_devices=set(expected_mu_devices),
                allow_static_gpu_pool=args.allow_static_gpu_pool,
            )

        assemble_cmd = build_assemble_command(
            sku=sku,
            base_payload=str(args.base_payload) if args.base_payload else "<base-payload>",
            base_metadata=str(args.base_metadata) if args.base_metadata else "<base-metadata>",
            stage2=str(args.stage2) if args.stage2 else "<stage2>",
            firmware=str(args.firmware) if args.firmware else "<firmware>",
            firmware_manifest=str(args.firmware_manifest) if args.firmware_manifest else None,
            allow_static_gpu_pool=args.allow_static_gpu_pool,
            expected_mu_devices=expected_mu_devices,
            storage_dir=str(storage_src or (drivers_root / storage_driver_name)),
            storage_service=storage_service,
            storage_id=storage_id,
            halext_dir=str(halext_src or (drivers_root / halext_driver_name)) if halext_driver_name else None,
            pep_dir=f"<staged-{sku}>/pep" if pep_driver_name else None,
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

        # Build reboot-classification preview for every driver in the resolved plan.
        update_classification = []
        for stage_label, pkg_list in (
            ("storage", parts["storage"]),
            ("halext", parts["halext"]),
            ("oobe", parts["oobe_drivers"]),
            ("post_setup", parts["post_setup_drivers"]),
        ):
            for pkg in pkg_list:
                src = resolve_driver_source(drivers_root, pkg, driver_to_id.get(pkg))
                update_classification.append(
                    classify_driver_package(
                        src,
                        package_name=pkg,
                        profile_id=driver_to_id[pkg],
                        stage=stage_label,
                    )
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
            "firmware_verification": firmware_info,
            "storage": {
                "driver": storage_driver_name,
                "service": storage_service,
                "acpi_id": storage_id,
                "noclobber_flags": f"0x{EXPECTED_NVME_ADDSERVICE_FLAGS:08x}",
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
            "pep": (
                {
                    "driver": pep_driver_name,
                    "stage": pep_stage,
                    "primitive_inf": True,
                    "install_script": str(pep_install_script),
                    "source_dir": str(pep_src or (drivers_root / pep_driver_name)),
                }
                if pep_driver_name
                else None
            ),
            "oobe_drivers": parts["oobe_drivers"],
            "oobe_driver_sources": oobe_sources,
            "post_setup_drivers": parts["post_setup_drivers"],
            "post_setup_driver_sources": post_sources,
            "omitted_drivers": [],  # Retained for dry-run consumers. Glass resolves exclusions.
            "update_classification": update_classification,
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

    # Validate Mu firmware metadata before assembling.
    fw_info = validate_mu_firmware(
        args.firmware.expanduser().resolve(),
        manifest_path=args.firmware_manifest.expanduser().resolve() if args.firmware_manifest else None,
        expected_devices=set(expected_mu_devices),
        allow_static_gpu_pool=args.allow_static_gpu_pool,
    )

    with tempfile.TemporaryDirectory(prefix=f"aurora-stage-{sku}-") as staging_tmp:
        stage_root = Path(staging_tmp)
        staged_storage = stage_root / "storage"
        copy_driver_package(storage_src, staged_storage)

        staged_halext: Path | None = None
        if halext_src is not None:
            staged_halext = stage_root / "halext"
            copy_driver_package(halext_src, staged_halext)

        staged_pep: Path | None = None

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
            dest_dir = staged_oobe / dest_name
            copy_driver_package(src, dest_dir)
            if name.lower() == PEP_PACKAGE_NAME.lower():
                stage_pep_install_script(glass_root, dest_dir)
                validate_pep_driver(
                    dest_dir,
                    allow_unsigned=args.allow_unsigned_storage,
                    require_install_script=True,
                )
                staged_pep = stage_root / "pep"
                copy_driver_package(dest_dir, staged_pep)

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
                dest_dir = staged_post / name
                copy_driver_package(src, dest_dir)
                if name.lower() == PEP_PACKAGE_NAME.lower():
                    stage_pep_install_script(glass_root, dest_dir)
                    validate_pep_driver(
                        dest_dir,
                        allow_unsigned=args.allow_unsigned_storage,
                        require_install_script=True,
                    )
                    staged_pep = stage_root / "pep"
                    copy_driver_package(dest_dir, staged_pep)

        cmd = build_assemble_command(
            sku=sku,
            base_payload=str(args.base_payload),
            base_metadata=str(args.base_metadata),
            stage2=str(args.stage2),
            firmware=str(args.firmware),
            firmware_manifest=str(args.firmware_manifest) if args.firmware_manifest else None,
            allow_static_gpu_pool=args.allow_static_gpu_pool,
            expected_mu_devices=expected_mu_devices,
            storage_dir=str(staged_storage),
            storage_service=storage_service,
            storage_id=storage_id,
            halext_dir=str(staged_halext) if staged_halext else None,
            pep_dir=str(staged_pep) if staged_pep else None,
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
        rc = subprocess.run(cmd, check=False).returncode
        if rc != 0:
            return rc

    if args.emit_updater_bundle:
        updater_mod = _load_updater_module()
        updater_out = args.updater_output if args.updater_output else args.output
        updater_res = updater_mod.emit_updater_bundle(
            sku_query=sku,
            glass_root=glass_root,
            drivers_root=drivers_root,
            certs_dir=args.certs_dir,
            output_dir=updater_out,
            firmware=args.firmware,
            firmware_manifest=args.firmware_manifest,
            allow_static_gpu_pool=args.allow_static_gpu_pool,
            live_only=args.updater_live_only,
            allow_unsigned_storage=args.allow_unsigned_storage,
            emit_zip=True,
            dry_run=False,
        )
        payload_zip = args.output / f"aurora-windows-{sku}.zip"
        metadata_json = args.output / "installer_data.json"
        release_manifest = {
            "schema": "aurora.windows-release.v1",
            "sku": sku,
            "soc": resolved["soc"],
            "family": resolved["family"],
            "installer_payload": {
                "path": payload_zip.name,
                "size": payload_zip.stat().st_size,
                "sha256": sha256_file(payload_zip),
            },
            "installer_metadata": {
                "path": metadata_json.name,
                "size": metadata_json.stat().st_size,
                "sha256": sha256_file(metadata_json),
            },
            "firmware": {
                "name": fw_info["name"],
                "size": fw_info["size"],
                "sha256": fw_info["sha256"],
                "device": fw_info["device"],
                "dynamic_ram_default": fw_info["dynamic_ram_default"],
                "gpu_local_pool": fw_info["gpu_local_pool"],
            },
            "updater_bundle": {
                "dir": Path(updater_res["bundle_dir"]).name,
                "zip": Path(updater_res["bundle_zip"]).name if updater_res["bundle_zip"] else None,
                "zip_sha256": updater_res["bundle_zip_sha256"],
                "manifest_sha256": updater_res["manifest_sha256"],
                "live_only": args.updater_live_only,
                "reboot_required_by_bundle": updater_res["manifest"]["reboot_required_by_bundle"],
                "summary": updater_res["manifest"]["summary"],
            },
        }
        release_manifest_path = args.output / "release-manifest.json"
        release_manifest_path.write_text(
            json.dumps(release_manifest, indent=2) + "\n", encoding="utf-8"
        )
        print(updater_res["bundle_zip"] or updater_res["bundle_dir"])
        print(release_manifest_path)

    return 0


if __name__ == "__main__":
    raise SystemExit(main())
