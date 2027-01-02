# Bootables.org Catalog & `bootc` Target Support

This document describes how Aurora Installer supports signed `bootc` OCI images
published via the [Bootables](https://bootables.org/) catalog (`https://bootables.org/v1/catalog.json`)
alongside Aurora Silicon's native Stage 1 provisioning.

## Why

Projects such as **Escape Hatch** (`tuna-os/escape-hatch`) and **TunaOS**
(`tuna-os/ohio`, built with `-o arch aarch64 -o aurora true`) deploy immutable
`composefs`/`ostree` `bootc` images onto Apple Silicon Macs. Instead of
maintaining a separate APFS resizer, firmware extractor, and `recoveryOS`
handoff, those front ends can share Aurora Installer's native Swift engine
(`AuroraAppleInstallerTrustCore` / `AuroraInstallerCLI`) or build directly as an
Aurora flavour (see [`making-a-flavour.md`](making-a-flavour.md)).

## What Was Added

1. **`BootablesCatalog` & `BootcInstallPlan`**
   (`macOS/Sources/AuroraAppleInstaller/Distributions/BootablesCatalog.swift`):
   - `Codable` / `Sendable` schema matching `https://bootables.org/v1/catalog.json`.
   - `entries(forArchitecture:includeHidden:requirePassingCheck:)` filter
     normalizing `arm64`/`aarch64` and `amd64`/`x86_64`.
   - `BootcInstallPlan.from(entry:rootFilesystem:imageRefOverride:)` generating
     a first-boot `bootc` plan with:
     - `preserveAuroraESP: true`
     - `preserveVendorFirmware: true`
     - `updateBootBinOnBoot: true`
     - Apple Silicon filesystem enforcement (`ext4` or `btrfs`; rejects `xfs`).

2. **`AuroraInstallerCLI bootables`**
   (`macOS/Sources/AuroraAppleInstaller/NativeInstallerCLI.swift`):
   ```sh
   # List arm64 bootc images from the live Bootables catalog
   AuroraInstallerCLI bootables --arch arm64

   # Generate a bootc first-boot plan for a specific entry
   AuroraInstallerCLI bootables --id ohio --plan --filesystem ext4 \
     --image-ref ghcr.io/tuna-os/ohio:aurora-experimental
   ```

## Security & Signing Notes

- `BootcInstallPlan` carries the entry's `cosignIssuer`,
  `cosignIdentityRegexp`, and pinned `targetDigest` when present in the catalog.
- Unsigned or experimental images are not offered by default in the shipping
  Aurora Installer UI.
