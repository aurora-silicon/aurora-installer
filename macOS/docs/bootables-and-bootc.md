# Bootables.org Catalog & `bootc` Target Support

This document describes how Aurora Installer supports `bootc` OCI images
published via the [Bootables](https://bootables.org/) catalog
(`https://bootables.org/v1/catalog.json`) alongside Aurora Silicon's native
Stage 1 provisioning. The CLI can plan and prepare installable raw images and a
complete GPT disk image without running `bootc install` on the Mac. The shipping
GUI does not yet read the external catalog automatically.

## Why

Projects such as **Escape Hatch** (`tuna-os/escape-hatch`) and **TunaOS**
(`tuna-os/ohio`, built with `-o arch aarch64 -o aurora true`) deploy immutable
`composefs`/`ostree` `bootc` images onto Apple Silicon Macs. Instead of
maintaining a separate APFS resizer, firmware extractor, and `recoveryOS`
handoff, those front ends can share Aurora Installer's native Swift engine
(`AuroraAppleInstallerTrustCore` / `AuroraBootc` / `AuroraInstallerCLI`) or
build directly as an Aurora flavour (see
[`making-a-flavour.md`](making-a-flavour.md)).

## What Was Added

1. **`BootablesCatalog` & `BootcInstallPlan`**
   (`macOS/Sources/AuroraBootc/BootablesCatalog.swift`):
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
     - `sourceRepository`: the GitHub owner/repo the catalog entry names
     - `preserveAuroraESP: true`
     - `preserveVendorFirmware: true`
     - `updateBootBinOnBoot: true`
     - Apple Silicon filesystem enforcement (`ext4` or `btrfs` in the plan;
       image creation currently implements `ext4` and rejects `btrfs`).
     - Validated cosign metadata (keyless issuer and identity regexp, or a
       pinned public-key URL) copied from the catalog entry. Preparation uses
       this policy to verify the image's real cosign signature; see Security notes.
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
     `entryId: "custom"`, `experimental: true`, and no cosign metadata.

2. **`AuroraInstallerCLI bootables`**
   (`macOS/Sources/AuroraBootc/BootablesCLI.swift`):
   ```sh
   # List only Apple Silicon (Aurora/Asahi) bootc images from a pinned catalog
   AuroraInstallerCLI bootables --catalog https://bootables.org/v1/catalog.json \
     --catalog-sha256 <64-hex> --arch arm64

   # Generate a bootc first-boot plan for an Aurora image
   AuroraInstallerCLI bootables --catalog catalog.json --id aurora-demo --plan 1 \
     --filesystem ext4

   # Plan and prepare raw root/boot/ESP images and a bootable GPT disk image;
   # the plan's cosign policy is verified automatically.
   AuroraInstallerCLI bootables --catalog catalog.json --id bonito-gnome --plan 1 \
     --prepare /path/to/output --disk-image /path/to/output/disk.img

   # Also package a native Aurora installer payload (metadata + stored ZIP)
   AuroraInstallerCLI bootables --catalog catalog.json --id aurora-demo --plan 1 \
     --prepare /path/to/output --stage1-qualification qualification.json \
     --native-payload /path/to/output/native

   # Plan and prepare images for a custom pinned OCI image
   AuroraInstallerCLI bootables --plan 1 --oci-uri \
     ghcr.io/tuna-os/aurora-demo@sha256:<64-hex> --support aurora \
     --filesystem ext4 --backend ostree --allow-unverified-image 1 \
     --prepare /path/to/output
   ```
   - `--plan` and `--apple-silicon` accept only `0`, `1`, `false` or `true`.
   - `--plan 1` requires either `--id` or `--oci-uri` (not both); `--filesystem`,
     `--image-ref`, `--oci-uri`, `--support`, `--backend`,
     `--allow-unpinned-oci`, `--allow-unverified-image`,
     `--stage1-qualification`, `--selinux`, `--prepare`, `--disk-image` and
     `--native-payload` require `--plan 1`.
   - `--oci-uri` cannot be combined with `--catalog` or `--catalog-sha256`.
   - `--support` accepts `aurora` or `asahi` and is needed when a custom OCI
     reference has no Apple Silicon marker; `--backend` accepts `composefs`
     (default) or `ostree`. `--allow-unpinned-oci 1` is the explicit opt-in for
     tag-only custom references; otherwise `@sha256:` is required.
   - Remote catalogs are restricted to `https://bootables.org/...` (including
     its subdomains) and **require** `--catalog-sha256 HEX` pinning the exact
     reviewed catalog bytes. Local `--catalog FILE` inputs are also checked
     against `--catalog-sha256` when supplied and must be regular non-symlink
     files within the 8 MiB limit.
   - `--prepare DIR` is required before `--disk-image` or `--native-payload`;
     there is no implicit sibling-directory default. When the plan carries
     cosign metadata (keyless issuer + identity regexp, or a pinned public key
     URL), preparation always verifies the image's cosign signature before
     downloading layers; no opt-in flag is needed or accepted as a bypass.
     Plans without a cosign policy (custom OCI URIs or digest overrides that
     dropped catalog trust) require `--allow-unverified-image 1`. The supporting
     library entrypoints (`BootcOCIClient.fetchRootfs`,
     `BootcImageBuilder.prepare` and `BootcNativePayloadBuilder.build`) fail
     closed by default unless the caller passes a cosign policy or explicit
     `allowUnverifiedImage: true`.
   - `--selinux enforcing` is the default and fails if the rootfs has no
     `security.selinux` xattrs. Pass `--selinux disabled` to explicitly add
     `selinux=0` for unlabeled images; this is never done silently.
   - `--prepare DIR` fetches the pinned OCI image, extracts its rootfs and
     writes `root.img`, `boot.img`, `esp/`, `plan.json` and `images.json` using
     the built-in Swift ext4 writer and boot chain assembly. `--disk-image FILE`
     additionally writes a complete bootable GPT disk with a FAT32 ESP, boot
     image and root image (`disk.json` records the layout); it can be booted
     directly under QEMU or copied to a disk with `dd`. `--native-payload DIR`
     writes the native Aurora installer format (`installer_data.json` plus a
     stored ZIP `payload.zip`) for `aurora` bootc images that carry Aurora
     Stage 1 files. It requires `--stage1-qualification FILE` containing:
     ```json
     {
       "schemaVersion": 1,
       "stage1Sha256": "sha256:<64-hex>",
       "machoBootSha256": "sha256:<64-hex>",
       "secureMachoSha256": "sha256:<64-hex>",
       "qualifiedMachines": {"j274ap": ["27.2", "13.5"]}
     }
     ```
     The builder verifies both digests against `esp/aurora/stage1.bin` and
     `esp/aurora/stage1.macho` (and that the Mach-O has a valid Mach-O/fat
     magic) before writing `aurora_stage1.qualified_machines`. If the image
     also carries `esp/aurora/stage1-secure.macho`, `secureMachoSha256` is
     mandatory and verified too; pinning `secureMachoSha256` when the file is
     absent fails closed. Qualification decoding runs the same
     schema/digest/board checks; on macOS board ids and firmware versions must
     match the sealed inspection policy. It never fabricates board/firmware
     qualification from the host policy.

3. **`BootcOCI`, `Ext4ImageWriter`, `BootcImageBuilder` and `BootcDiskImageBuilder`**
   (`macOS/Sources/AuroraBootc/`):
   - Pulls OCI manifests/layers over HTTPS with public-host checks (including
     NAT64/6to4/Teredo/private IPv6, IPv4-mapped/translated/compatible forms and
     IPv4 ranges), HTTPS-only redirects (stripping Authorization on cross-host
     hops), auth realms restricted to an explicit registry/auth-host allowlist
     (same host plus Docker Hub `auth.docker.io`), bearer tokens keyed by
     `(registry, repo)`, bounded manifest/config/token reads, strict
     `sha256:<64-hex>` descriptor validation, and layer digest + size
     verification. Layers stream to disk through a capped URLSession data
     delegate so oversized responses are aborted before exhausting disk; layer
     count and aggregate compressed/uncompressed bytes are capped before
     extraction, and layers apply strictly in manifest order so whiteouts stay
     correct.
   - Decompresses gzip via the system `/usr/bin/gzip` with output size limits
     and zstd only via root-owned absolute `dlopen` paths (no relative
     `libzstd.1.dylib`, no Homebrew/user-writable paths or executables).
   - Tar extraction validates header checksums, rejects negative/overflowing
     GNU base-256 and PAX numeric fields, reads USTAR `prefix` only with valid
     USTAR magic, bounds PAX metadata/entries/nodes/hardlinks and symlink
     expansion, rejects directory hardlinks and path traversal, resolves
     symlinks with cycle limits (preserving merged-`/usr` links), strips
     setuid/setgid from non-root entries, and skips device/FIFO/socket nodes.
   - Writes ext4 `root.img` and `boot.img` directly in Swift (no `mkfs` on the
     Mac), including depth-1 extent trees for files with more than four extents,
     failing closed on block exhaustion. It assembles the m1n1/U-Boot stage 2
     ESP payload, GRUB configuration and kernel/initramfs/DTB boot tree, and
     validates kernel versions and Stage 2 config lines.
   - Writes a GPT disk image with a Swift FAT32 ESP writer and embeds the ext4
     images. Root/boot/disk/payload outputs use exclusive temporary files with
     `O_NOFOLLOW` and atomic rename; ESP member names are path-validated.
   - `BootcNativePayload.swift` writes the native Aurora installer
     `installer_data.json` and stored ZIP payload, including explicit
     digest-bound Stage 1 qualification, `aurora_macho_boot` metadata and the
     volume icon member.

## Installation model

The installer does not run `bootc install` on the Mac. It pulls the OCI image
layers directly, applies them to a rootfs tree, builds ext4 `root.img` and
`boot.img` images and the ESP boot files in Swift (`BootcOCI`,
`Ext4ImageWriter`, `BootcImageBuilder`), then writes a complete GPT disk image
(`BootcDiskImageBuilder`) or leaves the raw partition images for deployment.
The boot chain is assembled from the image's m1n1/Aura payload, Apple DTBs,
the kernel, initramfs and GRUB EFI binary. Container image layers normally carry
no SELinux xattrs; the default `--selinux enforcing` fails closed for an
unlabeled tree, and `--selinux disabled` is the explicit opt-in that adds
`selinux=0`. For btrfs, the plan model accepts it but image creation currently
rejects it until a btrfs writer is added.

## Security & Signing Notes

- Remote catalog fetches require HTTPS (including every redirect hop), reject
  credentials, fragments, non-443 ports, IP literals/`localhost`/private DNS
  names, enforce a 200 status, cap the response at 8 MiB, require
  `schemaVersion == 1`, and decode into the typed schema. Remote catalogs must
  also be pinned with `--catalog-sha256`.
- `BootcInstallPlan` carries the entry's validated cosign `issuer` and
  `identityRegexp` (GitHub Actions keyless only, anchored to one literal
  `sourceRepository` owner/repo, no alternation/grouping/wildcards, and a
  literal workflow/branch pattern) or `cosignPublicKey`
  (`raw.githubusercontent.com/<source-owner>/<source-repo>/<40-hex-commit>/cosign.pub`),
  plus the pinned `targetDigest`. Plan decoding revalidates all invariants,
  including that `sourceRepository` is present for any cosign metadata.
- **Real cosign verification** (`SigstoreCosign.swift`, `SigstoreDER.swift`):
  - Discovers modern Sigstore bundle v0.3 OCI referrer artifacts via the
    referrers API or the `sha256-<digest>` fallback tag, and classic
    `sha256-<digest>.sig` simple-signing manifests.
  - Verifies the DSSE PAE signature (or classic payload signature) against the
    embedded pinned Sigstore TrustedRoot (`SigstoreTrustedRoot.swift`, source
    SHA-256 `6494e21ea73fa7ee769f85f57d5a3e6a08725eae1e38c755fc3517c9e6bc0b66`):
    leaf X.509 chain to the Fulcio roots, keyless SAN URI against the catalog
    identity regexp and Fulcio OIDC issuer extension, or a pinned public key
    fetched from its validated `raw.githubusercontent.com` URL.
  - Verifies the in-toto/cosign subject digest, Rekor Signed Entry Timestamp,
    Merkle inclusion proof and checkpoint signature; certificate validity is
    checked at the Rekor integrated time. Classic simple-signing signatures
    verify their Rekor hashedrekord bundle the same way.
  - Plans with cosign metadata cannot bypass verification with
    `--allow-unverified-image`; that opt-in is only for plans with no cosign
    policy (custom OCI URIs or digest overrides that drop catalog trust).
  - The embedded trust root is updated only by reviewed code changes; updating
    it is required when Sigstore rotates roots/log keys.
- Catalog entries remain an external trust input. Automatic consumption by the
  shipping GUI still requires a maintainer-approved catalog signing/pinning
  policy (for example verifying the `publish.yml` cosign bundle) before being
  wired into the app.
- Synthetic bootc images are never given fabricated Stage 1 board/firmware
  qualification; the native payload builder requires explicit digest-bound
  `--stage1-qualification` metadata and still requires human owner sign-off
  before being treated as a hardware trust boundary in the shipping installer.
