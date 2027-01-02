# Bootables.org Catalog & `bootc` Target Support

This document describes how Aurora Installer supports signed `bootc` OCI images
published via the [Bootables](https://bootables.org/) catalog (`https://bootables.org/v1/catalog.json`)
alongside Aurora Silicon's native Stage 1 provisioning. This is plan generation
support only: the shipping GUI does not read the external catalog or install
these images.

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
   - `Codable` / `Sendable` schema matching `https://bootables.org/v1/catalog.json`,
     requiring `schemaVersion == 1` and bounding catalog size at 8 MiB.
   - `entries(forArchitecture:includeHidden:requirePassingCheck:requireAppleSilicon:)`
     normalizing `arm64`/`aarch64` and `amd64`/`x86_64`, and filtering out
     generic `arm64` images that lack an explicit Apple Silicon boot stack.
   - Apple Silicon gating uses the catalog's explicit `hardware` categories
     `aurora` (Aurora Silicon) and `asahi` (Asahi Linux) from bootables.org.
     Legacy entries without `hardware` may declare support with explicit
     `aurora-silicon`/`asahi` keywords or markers in the image tag; bare
     `aurora` (Universal Blue's desktop) and generic `arm64` do not qualify.
   - `BootcInstallPlan.from(entry:rootFilesystem:imageRefOverride:)` refuses
     generic `arm64` images without Asahi/Aurora support, hidden or stale
     entries, entries that have not passed their check, entries without a valid
     pinned `sha256` digest, non-`arm64` entries unless `--image-ref` is given,
     and images outside the entry's repository. It generates a first-boot
     `bootc` plan with:
     - `appleSiliconSupport`: `"aurora"` or `"asahi"`
     - `preserveAuroraESP: true`
     - `preserveVendorFirmware: true`
     - `updateBootBinOnBoot: true`
     - Apple Silicon filesystem enforcement (`ext4` or `btrfs`; rejects `xfs`).
     - Cosign verification metadata (keyless issuer and identity regexp, or a
       public-key URL) from the catalog entry.
   - With `--image-ref`, `targetDigest` is taken only from an explicit
     `@sha256:...` in that reference (never inherited from another tag's catalog
     digest), and the override must stay on the catalog entry's repository.
   - `BootcInstallPlan.from(ociReference:rootFilesystem:backend:appleSiliconSupport:)`
     accepts a validated custom OCI reference (`oci://`, `docker://`, or a bare
     registry/repository:tag or @sha256 digest) without requiring a catalog
     entry. Custom plans have `entryId: "custom"` and no cosign metadata, so
     the caller must verify the image digest/signature before installing.

2. **`AuroraInstallerCLI bootables`**
   (`macOS/Sources/AuroraAppleInstaller/NativeInstallerCLI.swift`):
   ```sh
   # List only Apple Silicon (Aurora/Asahi) bootc images from Bootables (default)
   AuroraInstallerCLI bootables --arch arm64

   # List all generic arm64 images (for inspection only — cannot boot on Macs)
   AuroraInstallerCLI bootables --arch arm64 --apple-silicon 0

   # Generate a bootc first-boot plan for an Aurora image
   AuroraInstallerCLI bootables --id ohio --plan 1 --filesystem ext4 \
     --image-ref ghcr.io/tuna-os/ohio:aurora-experimental

   # Plan a custom OCI image that is not in the catalog
   AuroraInstallerCLI bootables --plan 1 --oci-uri \
     oci://ghcr.io/tuna-os/bonito:gnome-asahi
   AuroraInstallerCLI bootables --plan 1 --oci-uri \
     ghcr.io/tuna-os/aurora-demo@sha256:<64-hex> --support aurora \
     --filesystem btrfs --backend ostree
   ```
   `--plan` and `--apple-silicon` accept only `0`, `1`, `false` or `true`.
   `--plan 1` requires either `--id` or `--oci-uri` (not both); `--filesystem`,
   `--image-ref`, `--oci-uri`, `--support` and `--backend` require `--plan 1`.
   `--support` accepts `aurora` or `asahi` and is needed when a custom OCI
   reference has no Apple Silicon marker; `--backend` accepts `composefs`
   (default) or `ostree`. Custom references skip catalog loading and never
   inherit catalog digests or cosign metadata. Remote `--catalog` URLs must use
   `https://`; local files are accepted for offline fixtures.

## Installation model

The installer does not need to run `bootc install` on the Mac. The intended
backend prepares a root filesystem image from the selected OCI image (or the
distribution's prebuilt raw payload), preserves Aurora's ESP/`vendorfw/` and
Stage 2 boot chain, writes the root filesystem image to the Linux root
partition, and writes the matching boot filesystem/kernel/initramfs and boot
configuration. On Linux, `systemd-sysinstall` or a direct rootfs copy can fill
the same role; the macOS side only needs the validated plan and the raw image
payload.

## Security & Signing Notes

- Remote catalog fetches require HTTPS (including the final response URL after
  redirects), reject credentials and fragments, enforce a 200 status, cap the
  response at 8 MiB, require `schemaVersion == 1`, and decode into the typed
  schema.
- `BootcInstallPlan` carries the entry's validated cosign `issuer` and
  `identityRegexp` (GitHub Actions keyless only) or `cosignPublicKey`
  (`raw.githubusercontent.com` `.pub` only), plus the pinned `targetDigest`
  when present in the catalog.
- Catalog entries are still an external trust input. A production installer
  needs a maintainer-approved catalog signing/pinning policy (for example
  verifying the `publish.yml` cosign bundle) before consuming it automatically.
- Unsigned or experimental images are not offered by default in the shipping
  Aurora Installer UI.
