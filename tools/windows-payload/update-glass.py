#!/usr/bin/env python3
"""Build and verify one-click Windows 11 ARM64 live driver updater bundles.

Driven strictly from Glass's resolved installer plan (tools/driver profile show
--json), this tool emits a self-contained, board-agnostic updater directory and
deterministic ZIP archive containing:
  - manifest.json (schema 'aurora.windows-updater.v1') with full driver
    inventory, explicit live-zero-reboot vs boot-critical reboot-required
    classification, optional dynamic-RAM Mu .fd metadata, and per-file SHA-256
    checksums.
  - SHA256SUMS.txt covering every payload file plus manifest.json.
  - Update-AuroraDrivers.ps1 and Update-AuroraDrivers.cmd one-click entrypoints.
  - Signing certificate chain (certs/ + certs/certificate.reg) when provided.
  - Verified driver packages under drivers/<PackageName>/.

Use --verify <bundle-dir-or-zip> to fail-closed verify an existing updater
bundle's SHA-256 integrity, manifest parity, NOCLOBBER storage contract,
AppleCpuFreqPep Primitive INF contract, and Mu firmware metadata.
"""

from __future__ import annotations

import argparse
import json
from pathlib import Path
import shutil
import sys
import tempfile
import zipfile
from typing import Any


HERE = Path(__file__).resolve().parent
if str(HERE) not in sys.path:
    sys.path.insert(0, str(HERE))

from glass_packaging import (  # noqa: E402
    CENTAURI_BUNDLE_DIRS,
    EXPECTED_NVME_ADDSERVICE_FLAGS,
    PEP_PACKAGE_NAME,
    certificate_registry,
    classify_driver_package,
    copy_driver_package,
    default_glass_root,
    discover_certificates,
    expected_mu_devices_for_profile,
    list_tree_files,
    load_sku_profile,
    partition_drivers,
    read_der_certificate,
    resolve_driver_source,
    sha256_bytes,
    sha256_file,
    stage_pep_install_script,
    validate_hal_driver,
    validate_mu_firmware,
    validate_pep_driver,
    validate_storage_driver,
)

UPDATER_SCHEMA = "aurora.windows-updater.v1"
STAMP = (2026, 1, 1, 0, 0, 0)
UPDATER_PS1 = HERE / "setup" / "Update-AuroraDrivers.ps1"
UPDATER_CMD = HERE / "setup" / "Update-AuroraDrivers.cmd"


def _windows_crlf(path: Path) -> bytes:
    return path.read_text(encoding="utf-8").replace("\r\n", "\n").replace("\n", "\r\n").encode("utf-8")


def _ordered_plan_entries(parts: dict[str, Any]) -> list[tuple[str, str, str]]:
    """Return ordered (stage, package_name, profile_id) entries in install-safe order.

    Live PnP drivers run in Glass's ordered oobe -> post_setup sequence so bus,
    SMC, DART, and USB4 owners update ahead of display/GPU/audio/media consumers.
    Boot-critical packages (storage, halext) follow at the end with explicit
    reboot-required classification.
    """
    driver_to_id: dict[str, str] = parts["driver_to_profile_id"]
    ordered: list[tuple[str, str, str]] = []
    for stage, key in (
        ("oobe", "oobe_drivers"),
        ("post_setup", "post_setup_drivers"),
        ("storage", "storage"),
        ("halext", "halext"),
    ):
        for pkg in parts[key]:
            ordered.append((stage, pkg, driver_to_id[pkg]))
    return ordered


def _filter_only(
    entries: list[tuple[str, str, str]],
    only_raw: str | None,
    sku: str,
) -> list[tuple[str, str, str]]:
    if not only_raw:
        return entries
    requested = [item.strip().lower() for item in only_raw.split(",") if item.strip()]
    if not requested:
        raise SystemExit("--only must name at least one driver package or profile ID")
    available = {pkg.lower() for _, pkg, _ in entries} | {pid.lower() for _, _, pid in entries}
    unknown = [item for item in requested if item not in available]
    if unknown:
        raise SystemExit(
            f"--only driver(s) not in resolved Glass plan for {sku!r}: {', '.join(unknown)}"
        )
    req_set = set(requested)
    return [
        item
        for item in entries
        if item[1].lower() in req_set or item[2].lower() in req_set
    ]


def _write_sha256sums(bundle_dir: Path) -> list[str]:
    lines: list[str] = []
    for path in sorted(bundle_dir.rglob("*")):
        if not path.is_file():
            continue
        rel = path.relative_to(bundle_dir).as_posix()
        if rel == "SHA256SUMS.txt":
            continue
        lines.append(f"{sha256_file(path)}  {rel}")
    (bundle_dir / "SHA256SUMS.txt").write_text("\n".join(lines) + "\n", encoding="utf-8")
    return lines


def _zip_bundle(bundle_dir: Path, zip_path: Path) -> None:
    with zipfile.ZipFile(zip_path, "w") as archive:
        for path in sorted(bundle_dir.rglob("*")):
            if not path.is_file():
                continue
            rel = path.relative_to(bundle_dir).as_posix()
            entry = zipfile.ZipInfo(rel, STAMP)
            entry.external_attr = 0o100644 << 16
            entry.compress_type = zipfile.ZIP_DEFLATED
            archive.writestr(entry, path.read_bytes())


def emit_updater_bundle(
    *,
    sku_query: str,
    glass_root: Path,
    drivers_root: Path | None,
    certs_dir: Path | None,
    output_dir: Path | None,
    firmware: Path | None = None,
    firmware_manifest: Path | None = None,
    allow_static_gpu_pool: bool = False,
    only: str | None = None,
    live_only: bool = False,
    allow_unsigned_storage: bool = False,
    emit_zip: bool = True,
    dry_run: bool = False,
) -> dict[str, Any]:
    """Emit (or dry-run plan) a verifiable one-click live driver updater bundle."""
    resolved = load_sku_profile(glass_root, sku_query)
    parts = partition_drivers(resolved)
    sku = resolved["sku"]
    storage_service = resolved["nvme_storage_service"]
    storage_id = resolved["nvme_storage_id"]
    storage_driver_name = parts["storage"][0]

    resolved_drivers_root = (
        drivers_root.expanduser().resolve()
        if drivers_root is not None
        else (glass_root / "build" / "profiles" / sku)
    )
    entries = _filter_only(_ordered_plan_entries(parts), only, sku)

    firmware_info: dict[str, Any] | None = None
    if firmware is not None:
        firmware_info = validate_mu_firmware(
            firmware.expanduser().resolve(),
            manifest_path=firmware_manifest.expanduser().resolve() if firmware_manifest else None,
            expected_devices=expected_mu_devices_for_profile(resolved),
            allow_static_gpu_pool=allow_static_gpu_pool,
        )

    if dry_run:
        certs = discover_certificates(
            certs_dir.expanduser().resolve() if certs_dir else None,
            dry_run=True,
        )
        planned_drivers: list[dict[str, Any]] = []
        for stage, pkg_name, profile_id in entries:
            src = resolve_driver_source(resolved_drivers_root, pkg_name, profile_id)
            meta = classify_driver_package(
                src,
                package_name=pkg_name,
                profile_id=profile_id,
                stage=stage,
                rel_prefix=f"drivers/{pkg_name}",
            )
            if live_only and meta["boot_critical"]:
                continue
            meta["source_dir"] = str(src or (resolved_drivers_root / pkg_name))
            planned_drivers.append(meta)

        live_count = sum(1 for d in planned_drivers if not d["boot_critical"])
        boot_count = sum(1 for d in planned_drivers if d["boot_critical"])
        return {
            "schema": UPDATER_SCHEMA,
            "dry_run": True,
            "sku": sku,
            "name": resolved["name"],
            "family": resolved["family"],
            "soc": resolved["soc"],
            "marketing_chip": resolved["marketing_chip"],
            "generation": resolved["generation"],
            "form_factor": resolved["form_factor"],
            "mu_target": resolved["mu_target"],
            "aliases": list(resolved.get("aliases", [])),
            "traits": resolved["traits"],
            "live_only": live_only,
            "reboot_required_by_bundle": boot_count > 0 or firmware_info is not None,
            "storage": {
                "driver": storage_driver_name,
                "service": storage_service,
                "acpi_id": storage_id,
                "noclobber_flags": f"0x{EXPECTED_NVME_ADDSERVICE_FLAGS:08x}",
            },
            "firmware": (
                {**firmware_info, "reboot_required": True}
                if firmware_info is not None
                else None
            ),
            "certificates": certs,
            "summary": {
                "total_drivers": len(planned_drivers),
                "live_zero_reboot_drivers": live_count,
                "boot_critical_drivers": boot_count,
            },
            "drivers": planned_drivers,
        }

    if output_dir is None:
        raise SystemExit("--output is required unless --dry-run is set")
    if not resolved_drivers_root.is_dir():
        raise SystemExit(f"drivers directory does not exist: {resolved_drivers_root}")
    if not UPDATER_PS1.is_file() or not UPDATER_CMD.is_file():
        raise SystemExit("missing updater entrypoint templates under tools/windows-payload/setup/")

    certs = (
        discover_certificates(certs_dir.expanduser().resolve(), dry_run=False)
        if certs_dir is not None
        else {"root": [], "intermediate": [], "trusted_publisher": []}
    )

    out_root = output_dir.expanduser().resolve()
    out_root.mkdir(parents=True, exist_ok=True)
    final_bundle_dir = out_root / f"aurora-updater-{sku}"
    final_zip = out_root / f"aurora-updater-{sku}.zip"

    with tempfile.TemporaryDirectory(prefix=f"aurora-updater-{sku}-") as tmp:
        stage_dir = Path(tmp) / f"aurora-updater-{sku}"
        stage_dir.mkdir()

        # 1. Stage one-click PowerShell and CMD entrypoints.
        (stage_dir / "Update-AuroraDrivers.ps1").write_bytes(_windows_crlf(UPDATER_PS1))
        (stage_dir / "Update-AuroraDrivers.cmd").write_bytes(_windows_crlf(UPDATER_CMD))

        # 2. Stage signing certificate chain + certificate.reg when certs_dir provided.
        cert_entries: list[dict[str, Any]] = []
        if certs["trusted_publisher"]:
            certs_out = stage_dir / "certs"
            certs_out.mkdir()
            root_bytes: list[bytes] = []
            inter_bytes: list[bytes] = []
            pub_bytes: list[bytes] = []
            for store, bucket in (
                ("root", root_bytes),
                ("intermediate", inter_bytes),
                ("trusted_publisher", pub_bytes),
            ):
                for cert_path_str in certs[store]:
                    src_cert = Path(cert_path_str)
                    der = read_der_certificate(src_cert)
                    bucket.append(der)
                    dst_cert = certs_out / src_cert.name
                    if not dst_cert.exists():
                        dst_cert.write_bytes(der)
                    cert_entries.append(
                        {
                            "store": store,
                            "path": f"certs/{src_cert.name}",
                            "size": len(der),
                            "sha256": sha256_bytes(der),
                        }
                    )
            reg_bytes = certificate_registry(
                pub_bytes,
                root_certificates=root_bytes,
                intermediate_certificates=inter_bytes,
            )
            (certs_out / "certificate.reg").write_bytes(reg_bytes)

        # 3. Stage and validate every selected driver package.
        drivers_out = stage_dir / "drivers"
        drivers_out.mkdir()
        manifest_drivers: list[dict[str, Any]] = []
        storage_start_type: int | None = None

        for stage, pkg_name, profile_id in entries:
            src = resolve_driver_source(resolved_drivers_root, pkg_name, profile_id)
            if src is None:
                raise SystemExit(
                    f"missing built driver '{pkg_name}' (profile '{profile_id}') "
                    f"under {resolved_drivers_root}"
                )

            # Peek classification before copying so --live-only skips boot-critical packages cleanly.
            pre_meta = classify_driver_package(
                src,
                package_name=pkg_name,
                profile_id=profile_id,
                stage=stage,
            )
            if live_only and pre_meta["boot_critical"]:
                continue

            pkg_dst = drivers_out / pkg_name
            copy_driver_package(src, pkg_dst)

            # Stage-specific and Wave 5-7 fail-closed contract validation.
            if stage == "storage":
                validate_storage_driver(
                    pkg_dst,
                    storage_service,
                    expected_storage_id=storage_id,
                    require_boot_start=False,
                    allow_unsigned=allow_unsigned_storage,
                )
            elif stage == "halext":
                validate_hal_driver(pkg_dst)
            elif pkg_name.lower() == PEP_PACKAGE_NAME.lower():
                stage_pep_install_script(glass_root, pkg_dst)
                validate_pep_driver(
                    pkg_dst,
                    allow_unsigned=allow_unsigned_storage,
                    require_install_script=True,
                )

            pkg_files = list_tree_files(pkg_dst)
            if not any(p.suffix.lower() in (".inf", ".sys", ".dll") for p in pkg_files):
                raise SystemExit(
                    f"driver package '{pkg_name}' under {src} has no .inf, .sys, or .dll files"
                )

            meta = classify_driver_package(
                pkg_dst,
                package_name=pkg_name,
                profile_id=profile_id,
                stage=stage,
                rel_prefix=f"drivers/{pkg_name}",
            )
            if stage == "storage":
                storage_start_type = meta["start_type"]

            meta["files"] = [
                {
                    "path": p.relative_to(stage_dir).as_posix(),
                    "size": p.stat().st_size,
                    "sha256": sha256_file(p),
                }
                for p in pkg_files
            ]
            manifest_drivers.append(meta)

        if not manifest_drivers:
            raise SystemExit(f"updater bundle for {sku!r} selected zero drivers")

        # 4. Stage verified dynamic-RAM Mu .fd firmware (optional).
        manifest_firmware: dict[str, Any] | None = None
        if firmware_info is not None:
            fw_out = stage_dir / "firmware"
            fw_out.mkdir()
            src_fd = Path(firmware_info["path"])
            dst_fd = fw_out / "Mu.fd"
            shutil.copy2(src_fd, dst_fd)
            fw_files = [
                {
                    "path": "firmware/Mu.fd",
                    "size": dst_fd.stat().st_size,
                    "sha256": firmware_info["sha256"],
                }
            ]
            if firmware_info["manifest"]:
                src_mf = Path(firmware_info["manifest"])
                dst_mf = fw_out / "manifest.json"
                shutil.copy2(src_mf, dst_mf)
                fw_files.append(
                    {
                        "path": "firmware/manifest.json",
                        "size": dst_mf.stat().st_size,
                        "sha256": sha256_file(dst_mf),
                    }
                )
            manifest_firmware = {
                "path": "firmware/Mu.fd",
                "original_name": firmware_info["name"],
                "size": firmware_info["size"],
                "sha256": firmware_info["sha256"],
                "device": firmware_info["device"],
                "configuration": firmware_info["configuration"],
                "source_commit": firmware_info["source_commit"],
                "dynamic_ram_default": firmware_info["dynamic_ram_default"],
                "gpu_local_pool": firmware_info["gpu_local_pool"],
                "features_on": firmware_info["features_on"],
                "reboot_required": True,
                "files": fw_files,
            }

        # 5. Record flat deterministic file inventory (excluding manifest.json & SHA256SUMS.txt).
        all_files = [
            {
                "path": p.relative_to(stage_dir).as_posix(),
                "size": p.stat().st_size,
                "sha256": sha256_file(p),
            }
            for p in sorted(stage_dir.rglob("*"))
            if p.is_file()
        ]
        live_count = sum(1 for d in manifest_drivers if not d["boot_critical"])
        boot_count = sum(1 for d in manifest_drivers if d["boot_critical"])

        manifest: dict[str, Any] = {
            "schema": UPDATER_SCHEMA,
            "sku": sku,
            "name": resolved["name"],
            "family": resolved["family"],
            "soc": resolved["soc"],
            "marketing_chip": resolved["marketing_chip"],
            "generation": resolved["generation"],
            "form_factor": resolved["form_factor"],
            "mu_target": resolved["mu_target"],
            "aliases": list(resolved.get("aliases", [])),
            "traits": resolved["traits"],
            "live_only": live_only,
            "reboot_required_by_bundle": boot_count > 0 or manifest_firmware is not None,
            "storage": {
                "driver": storage_driver_name,
                "service": storage_service,
                "acpi_id": storage_id,
                "noclobber_flags": f"0x{EXPECTED_NVME_ADDSERVICE_FLAGS:08x}",
                "start_type": storage_start_type,
            },
            "firmware": manifest_firmware,
            "certificates": cert_entries,
            "summary": {
                "total_drivers": len(manifest_drivers),
                "live_zero_reboot_drivers": live_count,
                "boot_critical_drivers": boot_count,
                "file_count": len(all_files),
                "total_bytes": sum(f["size"] for f in all_files),
            },
            "drivers": manifest_drivers,
            "files": all_files,
        }
        (stage_dir / "manifest.json").write_text(
            json.dumps(manifest, indent=2) + "\n", encoding="utf-8"
        )
        _write_sha256sums(stage_dir)

        if final_bundle_dir.exists():
            shutil.rmtree(final_bundle_dir)
        shutil.copytree(stage_dir, final_bundle_dir)

        zip_sha: str | None = None
        if emit_zip:
            _zip_bundle(final_bundle_dir, final_zip)
            zip_sha = sha256_file(final_zip)

        return {
            "bundle_dir": str(final_bundle_dir),
            "bundle_zip": str(final_zip) if emit_zip else None,
            "bundle_zip_sha256": zip_sha,
            "manifest_path": str(final_bundle_dir / "manifest.json"),
            "manifest_sha256": sha256_file(final_bundle_dir / "manifest.json"),
            "sha256sums_path": str(final_bundle_dir / "SHA256SUMS.txt"),
            "manifest": manifest,
        }


def _verify_bundle_dir(
    bundle_dir: Path,
    *,
    allow_unsigned_storage: bool = False,
    allow_static_gpu_pool: bool = False,
) -> dict[str, Any]:
    manifest_path = bundle_dir / "manifest.json"
    sums_path = bundle_dir / "SHA256SUMS.txt"
    if not manifest_path.is_file():
        raise SystemExit(f"{bundle_dir}: missing manifest.json")
    if not sums_path.is_file():
        raise SystemExit(f"{bundle_dir}: missing SHA256SUMS.txt")

    try:
        manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    except json.JSONDecodeError as exc:
        raise SystemExit(f"{manifest_path}: invalid JSON: {exc}") from None

    if not isinstance(manifest, dict) or manifest.get("schema") != UPDATER_SCHEMA:
        raise SystemExit(
            f"{manifest_path}: unsupported schema {manifest.get('schema')!r} "
            f"(expected {UPDATER_SCHEMA!r})"
        )

    # 1. Verify flat manifest.files against exact disk contents (detect missing, tampered, OR extra files).
    expected_files: dict[str, tuple[int, str]] = {}
    for entry in manifest.get("files", []):
        rel = entry.get("path")
        if not isinstance(rel, str) or ".." in Path(rel).parts or Path(rel).is_absolute():
            raise SystemExit(f"{manifest_path}: unsafe file path {rel!r}")
        if rel in expected_files:
            raise SystemExit(f"{manifest_path}: duplicate file entry {rel!r}")
        expected_files[rel] = (int(entry["size"]), str(entry["sha256"]).lower())

    actual_files = {
        rel: p
        for p in sorted(bundle_dir.rglob("*"))
        if p.is_file()
        and (rel := p.relative_to(bundle_dir).as_posix()) not in ("manifest.json", "SHA256SUMS.txt")
    }
    missing = sorted(set(expected_files) - set(actual_files))
    extra = sorted(set(actual_files) - set(expected_files))
    if missing:
        raise SystemExit(f"{bundle_dir}: missing file(s) listed in manifest.json: {', '.join(missing)}")
    if extra:
        raise SystemExit(f"{bundle_dir}: unexpected file(s) not listed in manifest.json: {', '.join(extra)}")

    for rel, (exp_size, exp_sha) in sorted(expected_files.items()):
        path = actual_files[rel]
        actual_size = path.stat().st_size
        if actual_size != exp_size:
            raise SystemExit(
                f"{bundle_dir}: size mismatch for {rel} (actual={actual_size}, manifest={exp_size})"
            )
        actual_sha = sha256_file(path).lower()
        if actual_sha != exp_sha:
            raise SystemExit(
                f"{bundle_dir}: SHA-256 mismatch for {rel} (actual={actual_sha}, manifest={exp_sha})"
            )

    # 2. Verify SHA256SUMS.txt matches every payload file plus manifest.json.
    sums_map: dict[str, str] = {}
    for lineno, raw in enumerate(sums_path.read_text(encoding="utf-8").splitlines(), start=1):
        if not raw.strip():
            continue
        parts = raw.split("  ", 1)
        if len(parts) != 2:
            raise SystemExit(f"{sums_path}:{lineno}: malformed SHA256SUMS.txt line")
        sums_map[parts[1]] = parts[0].lower()

    expected_sums_keys = set(expected_files) | {"manifest.json"}
    if set(sums_map) != expected_sums_keys:
        raise SystemExit(
            f"{sums_path}: file set disagrees with manifest.json "
            f"(missing={sorted(expected_sums_keys - set(sums_map))}, "
            f"extra={sorted(set(sums_map) - expected_sums_keys)})"
        )
    for rel, exp_sha in sorted(sums_map.items()):
        actual_sha = sha256_file(bundle_dir / rel).lower()
        if actual_sha != exp_sha:
            raise SystemExit(
                f"{sums_path}: SHA-256 mismatch for {rel} (actual={actual_sha}, expected={exp_sha})"
            )

    # 3. Verify required one-click entrypoints exist.
    for req in ("Update-AuroraDrivers.ps1", "Update-AuroraDrivers.cmd"):
        if req not in expected_files:
            raise SystemExit(f"{bundle_dir}: missing required updater entrypoint {req}")

    # 4. Re-validate boot-critical driver contracts inside the bundle.
    storage_meta = manifest.get("storage", {})
    for drv in manifest.get("drivers", []):
        pkg = drv["package"]
        stage = drv["stage"]
        pkg_dir = bundle_dir / "drivers" / pkg
        if not pkg_dir.is_dir():
            raise SystemExit(f"{bundle_dir}: missing driver directory drivers/{pkg}")
        if stage == "storage":
            if not drv.get("boot_critical") or drv.get("update_policy") != "reboot-required":
                raise SystemExit(f"{bundle_dir}: storage driver {pkg} must be classified reboot-required")
            validate_storage_driver(
                pkg_dir,
                storage_meta["service"],
                expected_storage_id=storage_meta.get("acpi_id"),
                require_boot_start=False,
                allow_unsigned=allow_unsigned_storage,
            )
        elif stage == "halext":
            if not drv.get("boot_critical") or drv.get("update_policy") != "reboot-required":
                raise SystemExit(f"{bundle_dir}: HAL extension {pkg} must be classified reboot-required")
            validate_hal_driver(pkg_dir)
        elif pkg.lower() == PEP_PACKAGE_NAME.lower() or drv.get("is_primitive_inf"):
            if not drv.get("boot_critical") or drv.get("update_policy") != "reboot-required":
                raise SystemExit(f"{bundle_dir}: PEP driver {pkg} must be classified reboot-required")
            validate_pep_driver(
                pkg_dir,
                allow_unsigned=allow_unsigned_storage,
                require_install_script=True,
            )

    # 5. Re-validate bundled Mu firmware if present.
    fw = manifest.get("firmware")
    if fw is not None:
        fw_fd = bundle_dir / fw["path"]
        fw_mf = bundle_dir / "firmware" / "manifest.json"
        expected_devs = {manifest["sku"]}
        if manifest.get("mu_target"):
            expected_devs.add(manifest["mu_target"])
        for alias in manifest.get("aliases", []):
            if isinstance(alias, str) and alias.strip():
                expected_devs.add(alias.strip().lower())
        validate_mu_firmware(
            fw_fd,
            manifest_path=fw_mf if fw_mf.is_file() else None,
            expected_devices=expected_devs,
            allow_static_gpu_pool=allow_static_gpu_pool,
        )

    return {
        "ok": True,
        "sku": manifest["sku"],
        "soc": manifest["soc"],
        "verified_files": len(expected_files) + 1,
        "driver_count": len(manifest.get("drivers", [])),
        "live_only": bool(manifest.get("live_only")),
        "reboot_required_by_bundle": bool(manifest.get("reboot_required_by_bundle")),
    }


def verify_updater_bundle(
    target: Path,
    *,
    allow_unsigned_storage: bool = False,
    allow_static_gpu_pool: bool = False,
) -> dict[str, Any]:
    """Fail-closed verify an updater bundle directory or ZIP archive."""
    resolved = target.expanduser().resolve()
    if resolved.is_dir():
        return _verify_bundle_dir(
            resolved,
            allow_unsigned_storage=allow_unsigned_storage,
            allow_static_gpu_pool=allow_static_gpu_pool,
        )
    if resolved.is_file() and resolved.suffix.lower() == ".zip":
        with tempfile.TemporaryDirectory(prefix="aurora-verify-updater-") as tmp:
            extract_root = Path(tmp) / "bundle"
            extract_root.mkdir()
            with zipfile.ZipFile(resolved) as archive:
                for info in archive.infolist():
                    name = info.filename
                    if name.endswith("/"):
                        continue
                    rel = Path(name)
                    if rel.is_absolute() or ".." in rel.parts:
                        raise SystemExit(f"{resolved}: unsafe ZIP member path {name!r}")
                    dst = extract_root / rel
                    dst.parent.mkdir(parents=True, exist_ok=True)
                    dst.write_bytes(archive.read(info))
            return _verify_bundle_dir(
                extract_root,
                allow_unsigned_storage=allow_unsigned_storage,
                allow_static_gpu_pool=allow_static_gpu_pool,
            )
    raise SystemExit(f"updater bundle path must be an existing directory or .zip: {target}")


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--sku", help="Mac board SKU (e.g. j813, j313, j714s, j804) or alias")
    parser.add_argument(
        "--glass-root",
        type=Path,
        default=default_glass_root(),
        help="trusted Glass source checkout whose tools/driver resolves the staging plan",
    )
    parser.add_argument("--drivers-root", type=Path, help="directory of signed driver folders")
    parser.add_argument("--certs-dir", type=Path, help="directory containing OEM_*_2017.cer DER certificates")
    parser.add_argument("--firmware", type=Path, help="optional Mu.fd to validate and bundle")
    parser.add_argument("--firmware-manifest", type=Path, help="optional Mu aurora.mu-firmware.v1 manifest.json")
    parser.add_argument("--allow-static-gpu-pool", action="store_true")
    parser.add_argument("--only", help="comma-separated subset of driver packages or profile IDs")
    parser.add_argument(
        "--live-only",
        action="store_true",
        help="include only live-zero-reboot PnP drivers (omit boot-critical storage/PEP/HAL/PE-only)",
    )
    parser.add_argument("--allow-unsigned-storage", action="store_true")
    parser.add_argument("--output", type=Path, help="output directory for updater bundle dir and .zip")
    parser.add_argument("--no-zip", action="store_true", help="emit bundle directory without .zip archive")
    parser.add_argument("--dry-run", action="store_true", help="emit JSON updater bundle plan without writing files")
    parser.add_argument("--verify", type=Path, help="verify an existing updater bundle directory or .zip")
    parser.add_argument("--json", action="store_true", help="emit machine-readable JSON output")
    args = parser.parse_args()

    if args.verify is not None:
        report = verify_updater_bundle(
            args.verify,
            allow_unsigned_storage=args.allow_unsigned_storage,
            allow_static_gpu_pool=args.allow_static_gpu_pool,
        )
        if args.json:
            print(json.dumps(report, indent=2))
        else:
            print(
                f"VERIFIED updater bundle ({report['sku']} / {report['soc']}): "
                f"{report['driver_count']} driver(s), {report['verified_files']} file(s), "
                f"reboot_required={report['reboot_required_by_bundle']}"
            )
        return 0

    if not args.sku:
        raise SystemExit("--sku is required unless --verify is set")
    if args.glass_root is None:
        raise SystemExit("--glass-root is required (default sibling AuroraSilicon repo not found)")

    result = emit_updater_bundle(
        sku_query=args.sku,
        glass_root=args.glass_root.expanduser().resolve(),
        drivers_root=args.drivers_root,
        certs_dir=args.certs_dir,
        output_dir=args.output,
        firmware=args.firmware,
        firmware_manifest=args.firmware_manifest,
        allow_static_gpu_pool=args.allow_static_gpu_pool,
        only=args.only,
        live_only=args.live_only,
        allow_unsigned_storage=args.allow_unsigned_storage,
        emit_zip=not args.no_zip,
        dry_run=args.dry_run,
    )

    if args.dry_run or args.json:
        print(json.dumps(result, indent=2))
    else:
        print(result["bundle_dir"])
        if result["bundle_zip"]:
            print(result["bundle_zip"])
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
