# Bootables.org Catalog & `bootc` Target Support

This document describes how Aurora Installer supports `bootc` OCI images
published via the [Bootables](https://bootables.org/) catalog (`https://bootables.org/v1/catalog.json`)
alongside Aurora Silicon's native Stage 1 provisioning. The CLI can plan and
prepare installable raw images and a complete GPT disk image without running
`bootc install` on the Mac. The shipping GUI does not yet read the external
catalog automatically.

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
     pinned `sha256` digest, non-`arm64` entries (including with `--image-ref`),
     and images outside the entry's repository. It generates a first-boot
     `bootc` plan with:
     - `appleSiliconSupport`: `"aurora"` or `"asahi"`
     - `preserveAuroraESP: true`
     - `preserveVendorFirmware: true`
     - `updateBootBinOnBoot: true`
     - Apple Silicon filesystem enforcement (`ext4` or `btrfs`; rejects `xfs`).
     - Cosign verification metadata (keyless issuer and identity regexp, or a
       public-key URL) from the catalog entry.
   - With `--image-ref`, a pinned `@sha256:...` is required, `targetDigest` is
     taken only from that reference (never inherited from another tag's catalog
     digest), the override must stay on the catalog entry's repository, and a
     different digest does not inherit the catalog's cosign metadata (it is
     marked `experimental: true`).
   - `BootcInstallPlan.from(ociReference:rootFilesystem:backend:appleSiliconSupport:allowUnpinnedOCI:)`
     accepts a validated custom OCI reference (`oci://`, `docker://`, or a bare
     registry/repository:tag or @sha256 digest) without requiring a catalog
     entry. Custom plans require a pinned `@sha256:` digest unless
     `--allow-unpinned-oci 1` is passed explicitly; they always have
     `entryId: "custom"` and `experimental: true`, with no cosign metadata, so
     the caller must verify the image digest/signature before installing.

2. **`AuroraInstallerCLI bootables`**
   (`macOS/Sources/AuroraAppleInstaller/NativeInstallerCLI.swift`):
   ```sh
   # List only Apple Silicon (Aurora/Asahi) bootc images from Bootables (default)
   AuroraInstallerCLI bootables --arch arm64

   # List all generic arm64 images (for inspection only — cannot boot on Macs)
   AuroraInstallerCLI bootables --arch arm64 --apple-silicon 0

   # Generate a bootc first-boot plan for an Aurora image
   AuroraInstallerCLI bootables --id aurora-demo --plan 1 --filesystem ext4 \
     --image-ref ghcr.io/tuna-os/aurora-demo:aurora-silicon@sha256:<64-hex>

   # Plan, prepare raw root/boot/ESP images and write a bootable GPT disk image
   AuroraInstallerCLI bootables --id bonito-gnome --plan 1 --prepare /path/to/output \
     --disk-image /path/to/output/disk.img

   # Also package a native Aurora installer payload (metadata + stored ZIP)
   AuroraInstallerCLI bootables --id aurora-demo --plan 1 --prepare /path/to/output \
     --native-payload /path/to/output/native

   # Plan and prepare images for a custom pinned OCI image
   AuroraInstallerCLI bootables --plan 1 --oci-uri \
     ghcr.io/tuna-os/aurora-demo@sha256:<64-hex> --support aurora \
     --filesystem ext4 --backend ostree --prepare /path/to/output
   ```
   `--plan` and `--apple-silicon` accept only `0`, `1`, `false` or `true`.
   `--plan 1` requires either `--id` or `--oci-uri` (not both); `--filesystem`,
   `--image-ref`, `--oci-uri`, `--support`, `--backend`, `--prepare`,
   `--disk-image` and `--native-payload` require `--plan 1`.
   `--support` accepts `aurora` or `asahi` and is needed when a custom OCI
   reference has no Apple Silicon marker; `--backend` accepts `composefs`
   (default) or `ostree`. `--allow-unpinned-oci 1` is the explicit opt-in for
   tag-only custom references; otherwise `@sha256:` is required. Custom
   references skip catalog loading and never inherit catalog digests or cosign
   metadata. Remote `--catalog` URLs must use `https://`, only standard ports,
   and same-host HTTPS-only redirects; local catalog files must be regular
   non-symlink files within the size limit. `--catalog-sha256 HEX` pins the exact
   catalog bytes (64 lowercase hex, with or without `sha256:`) before decoding,
   for remote or local catalogs. `--prepare DIR` fetches the OCI
   image, extracts its rootfs and writes `root.img`, `boot.img`, `esp/`,
   `plan.json` and `images.json` using the built-in Swift ext4 writer and boot
   chain assembly. `--disk-image FILE` additionally writes a complete bootable
   GPT disk with a FAT32 ESP, boot image and root image (`disk.json` records
   the layout); it can be booted directly under QEMU or copied to a disk with
   `dd`. `--native-payload DIR` writes the native Aurora installer format
   (`installer_data.json` plus a stored ZIP `payload.zip`) for `aurora` bootc
   images that carry Aurora Stage 1 files. This currently supports `ext4` root
   filesystems; btrfs still needs a Swift or Linux-side filesystem builder.

3. **`BootcOCI`, `Ext4ImageWriter`, `BootcImageBuilder` and `BootcDiskImageBuilder`**
   (`macOS/Sources/AuroraAppleInstaller/Bootc/`):
   - Pulls OCI manifests/layers with digest verification, bearer auth and
     bounded-parallel layer downloads/decompression, then applies layers in
     manifest order with whiteouts, hardlinks and xattrs.
   - Writes ext4 `root.img` and `boot.img` directly in Swift (no `mkfs` on the
     Mac), assembles the m1n1/U-Boot stage 2 ESP payload, GRUB configuration and
     kernel/initramfs/DTB boot tree.
   - Writes a GPT disk image with a Swift FAT32 ESP writer and embeds the ext4
     images. Layer decompression uses libzstd via `dlopen` or a zstd/gzip
     fallback.
   - `BootcNativePayload.swift` writes the native Aurora installer
     `installer_data.json` and stored ZIP payload, including Aurora Stage 1
     qualification from the sealed policy, `aurora_macho_boot` metadata and the
     volume icon member.

## Installation model

The installer does not run `bootc install` on the Mac. It pulls the OCI image
layers directly, applies them to a rootfs tree, builds ext4 `root.img` and
`boot.img` images and the ESP boot files in Swift (`BootcOCI`,
`Ext4ImageWriter`, `BootcImageBuilder`), then writes a complete GPT disk image
(`BootcDiskImageBuilder`) or leaves the raw partition images for deployment.
The boot chain is assembled from the image's m1n1/Aura payload, Apple DTBs,
the kernel, initramfs and GRUB EFI binary. Container image layers do not carry
SELinux xattrs; when none are present the generated kernel command line adds
`selinux=0` so the unlabeled tree can boot, while labeled images keep enforcing
mode. For btrfs, the filesystem layout is accepted by the plan but image
creation currently rejects it until a btrfs writer is added.

## Security & Signing Notes

- Remote catalog fetches require HTTPS (including the final response URL after
  redirects), reject credentials and fragments, enforce a 200 status, cap the
  response at 8 MiB, require `schemaVersion == 1`, and decode into the typed
  schema.
- `BootcInstallPlan` carries the entry's validated cosign `issuer` and
  `identityRegexp` (GitHub Actions keyless only, anchored and bound to the
  entry's source owner/repo) or `cosignPublicKey` (`raw.githubusercontent.com`
  `.pub` only, pinned to a 40-hex commit in the same source repo), plus the
  pinned `targetDigest` when present in the catalog. Plan decoding revalidates
  all invariants.
- Catalog entries are still an external trust input. A production installer
  needs a maintainer-approved catalog signing/pinning policy (for example
  verifying the `publish.yml` cosign bundle) before consuming it automatically.
- Unsigned or experimental images are not offered by default in the shipping
  Aurora Installer UI.
