# Startup firmware: pinned builds and slots

The startup firmware is the stub macOS that iBoot starts for Linux. Its Preboot volume holds the firmware iBoot loads for the coprocessors (GPU, DCP, AOP, ANE, AVE, ISP, PMP, SIO, SEP), so it changes only with a new stub. Until now the installer chose a stub once, at installation, and "Update Boot Loader" replaced only Stage 1. This document covers two additions: pinned firmware entries in the sealed policy, and slots, which move an existing installation to newer startup firmware without erasing Linux.

## Pinned entries

macOS 27.2 (26B123) and 27.2.1 (26B131) report the same iBoot version, `mBoot-20457.41.3`, but their DCP and SEP firmware differ. A version string can't tell them apart, so a policy entry may carry a `pin`:

| Field | Meaning |
| --- | --- |
| `build` | `BuildNumber` of the build identity the stub is made from; the source file name must end in `_<build>_Restore.ipsw`. |
| `sourceBytes` | The image's whole size as Apple's server reports it. Checked before any member is read. |
| `manifestSHA256` | SHA-256 of the image's `BuildManifest.plist`. Checked when the stub plan reads it, with the build number of the selected identity. |

`NativeFirmwareSelection` carries the pin to `NativeStubFilePlan`, which refuses a mismatch as `pinnedSourceMismatch` before any disk change ("Apple's server returned a different macOS restore image than build 26B123. Nothing on the disk changed."). Entries without a pin behave as before.

The 25G83 entry (`UniversalMac_26.6.2_25G83_Restore.ipsw`, 19,772,231,540 bytes) sits right after 14.8.3 for qualified J613 (13-inch M3 MacBook Air) installs on macOS 26.6.2 or later (`minimumBoot` `mBoot-18000.161.10`, `minimumRecovery` `25.7.83.0.0,0`). A J613 below macOS 26.6.2 keeps 14.8.3.

The 26B123 entry (`UniversalMac_27.2_26B123_Restore.ipsw`, 25,595,669,503 bytes) is last in the list. Selection keeps the last compatible entry, so a board listed in it takes 26B123 whenever its macOS is 27.2 or later (`minimumBoot` `mBoot-20457.41.3`, `minimumRecovery` `26.2.123.0.0,0`). A Mac below macOS 27.2 keeps its older entry unless its device minimum is 27.2, in which case it is asked to update macOS first. Qualified M1 Mac mini (J274) and M1 MacBook Air (J313) installs on macOS 27.2 or later select 26B123, while J274 and J313 hosts below 27.2 keep 13.5. Qualified 14-inch M3 Pro MacBook Pro (J514s) installs on macOS 27.2 or later select 26B123, while J514s hosts below 27.2 keep 14.8.3. Qualified M2 (T8112) installs on the 13-inch MacBook Air (J413) and Mac mini (J473) select 26B123 and require macOS 27.2 or later; the M2 Pro, M2 Max and M2 Ultra boards (T6020, T6021 and T6022) keep 13.5 until their 27.2 GPU support lands.

For the 15-inch M3 Air (J615) and 13-inch M4 Air (J713), the default requires 26B123 when the release offers it. The installer asks a Mac below macOS 27.2 to update and identifies a system firmware or Recovery shortfall on a Mac already running 27.2. An explicit expert override can still select an older build.

### Which boards

`scripts/firmware-qualification.json` separates hardware-qualified `boards` from `experimental_boards`. A qualified board records the kernel release, distributions and hardware result. An experimental board records its kernel device tree and matching restore-image identity, remains explicitly not hardware-qualified, and must have an installer caution with recovery guidance. The entry's `models` is exactly the union of these two lists; a null list is refused. Both paths retain the same source-size, manifest and build checks.

The experimental 26B123 admissions are J714c, J714s, J716c, J716s, J775c, J775d and J873s, whose Customer identities in the pinned BuildManifest all use T6050; the T8112 boards J415 (chip `0x8112`, board `0x2e`) and J493 (chip `0x8112`, board `0x2a`), whose macOS 27 device trees landed in aurora-silicon/linux#3096 and are ranked automatically by aura 1.0.0b18+; the T8142 boards J704 (chip `0x8142`, board `0x22`), J813 (chip `0x8142`, board `0x24`) and J815 (chip `0x8142`, board `0x26`); the T8152 board J873g (chip `0x8152`, board `0x24`); the T6030 board J516s (chip `0x6030`, board `0x06`); and the T6041 board J616c (chip `0x6041`, board `0x06`). Board IDs are recorded separately. The J413's, J415's, J473's, J493's, J516s's, J616c's, J704's, J813's, J815's and J873g's device minimum is macOS 27.2: below it they are asked to update macOS instead of falling back to an older stub. Everything the J815 runs is 27.2 firmware, and the J704 has been installed only on the 27.2 stub; its GPU and built-in display need aurora-silicon/linux#2093, which is not in the published distribution kernel yet. On the J813's 27.2 stub, the published distribution kernel brings up neither its GPU nor its display driver yet. The M3 Max MacBook Pros (J514c, J514m, J516c, J516m) keep the 14.8.3 stub, and the other M4 Max Macs (J614c, J575c) keep the 26.6.2 stub until tested on 27.2. The J516s has booted Linux directly from the 27.2 stub. The 27.2 AOP and multitouch, G15S graphics and DCP changes are in Linux main (aurora-silicon/linux#3131, #3132 and #3133), and the matching handoff changes are in aura main (aurora-silicon/aura#519 and #523). For the J616c, the 32-core 26B123 GPU firmware admission (aurora-silicon/linux#3496), M4 Max 26B123 AVE encoder admission (aurora-silicon/linux#3596), G17 26B123 chip-table support (aurora-silicon/linux#3745) and ADT-driven T6041 display handoff updates (aurora-silicon/aura#623 and #627) are included in the published Arch and Fedora Testing payloads built with kernel `ca5ea532` and aura `1.0.0b18` (`16648d69`). Both J516s and J616c stay experimental pending fresh-install qualification. These Macs use this universal image rather than the OLED-only 26B8125 image. The existing system-firmware, macOS and Recovery floors still apply: admitting a board does not equate an older `iBoot` version with the required `mBoot` version or prove an installation on that board.

Release templates don't set `supported_fw`, so the model list is the only gate. A release that wants to hold a board back can still list older versions in `supported_fw`.

### Checks

- `NativeStartupFirmwareTests` covers the sealed entry, selection for a listed and an unlisted board, the macOS floor, a renamed source, and the 26B131 size, manifest and build refusals.
- `AURORA_LIVE_FIRMWARE_PIN=1 swift test --filter testOptInLivePinnedImagePlansEveryLabBoard` reads Apple's image (size, directory, manifest; about 35 MB) and plans the stub for the M1 Pro, M2, M3 Pro (J516s), M4 Pro, M4 Max (J616c) and MacBook Neo identities with the pin in force. It writes nothing.

## Slots

A slot is a second startup container, made from the pinned image, beside the installation's own. Its Recovery inputs name the installation's EFI partition and the Stage 1 it already enrolled, so both containers start the same Stage 2, kernel and root file system. The old container stays bootable until the owner removes it, which gives a way back while kernel support for the new firmware settles.

A slot is also the only way to move M1, M2 and M3 installations: their stub containers are 2.5 GB, a 26.0 or later stub needs 6 GB (`stubBytes`), and the EFI partition follows the container, so it can't grow in place.

### Plan (`NativeStartupFirmwareSlot`)

`decide(installation:slots:target:space:)` is the pure part, tested without disks:

- The target must be pinned. The current build comes from `asahi/stub_info.json` on the EFI partition (`manifest_info.build_number`, `system_version.ProductVersion`), which every installer since the native stub stage writes. Without it the installation is refused rather than guessed at.
- Same build: nothing to do. Older target: refused. A slot with the target build already: reported, nothing created. A slot with another build: refused until it is removed.
- Placement: the free extent right after the installation, then the smallest free extent that fits, then a macOS resize of exactly the slot's size. Extents are used from their 1 MiB-aligned start.
- Steps, in order: shrink macOS (if needed), create the container, restore the stub from the pinned image, stage Recovery inputs naming the installation's EFI partition, write the slot's vendor firmware, then the owner's enrollment in the slot's Recovery.

### Vendor firmware

The vendor firmware on the EFI partition (`vendorfw/`, `asahi/all_firmware.tar.gz`) is built from the stub's files plus this Mac's own calibration. A slot doesn't replace it. Its set goes to `aurora/firmware/<build>/` on the same partition, and `aurora/firmware/slots.json` maps the firmware version the device tree reports (`chosen/asahi,os-fw-version`, for example `27.2.0`) to that build. An initramfs that knows the index loads the matching set; one that doesn't keeps loading the top-level set, as today. When the old container is removed, the slot's set becomes the top-level set.

### What the owner does

The same as after a fresh install: shut down, hold the power button until the startup options appear, choose the slot's volume ("Aurora Fedora Remix 27.2"), and let its Recovery enroll Stage 1 with the owner's password (`bputil` and `kmutil configure-boot`, as the installation's own Recovery does). The Mac then starts the slot. To go back, choose the old volume in the startup options, or run `aurora-bless` from Linux.

### Not built yet

The planner, the pin and the selection rules are in place; the executor isn't wired. Before a slot can be made from the app:

1. A helper operation `startupFirmwareSlot` that reuses the fresh-install APFS, stub-file and staging-space stages against a container-only plan, with its own journal and transcript like `NativeStage1UpdateCoordinator`.
2. Recovery inputs for the slot copied from the installation's (`install-config.json` with the slot's system, group and Preboot UUIDs and the same `espUUID`; the enrolled `AuraPayloads`).
3. Slot vendor firmware: run the vendor stage against the slot's stub into `aurora/firmware/<build>/` and update `slots.json`.
4. Recognition and removal: a slot is an Aurora stub container whose Recovery names a recognized installation's EFI partition. Erase Linux and Reset must remove it with the installation; removing the old container alone must keep the EFI partition (the erase rule already keeps an EFI partition a kept startup container names) and promote the slot's vendor firmware.
5. Distribution initramfs: load `aurora/firmware/<build>/` when `slots.json` names the booted firmware version.
6. App: an "Update startup firmware" action beside "Update Boot Loader", shown only when the selection for this Mac is a pinned build newer than the installation's.
