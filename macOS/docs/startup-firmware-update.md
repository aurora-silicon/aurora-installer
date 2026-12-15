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

The 25G83 entry (`UniversalMac_26.6.2_25G83_Restore.ipsw`, 19,772,231,540 bytes) sits right after 14.8.3 for qualified J613 (13-inch M3 MacBook Air) installs on macOS 26.6.2 or later (`minimumBoot` `mBoot-18000.161.10`, `minimumRecovery` `25.7.83.0.0,0`). A J613 below macOS 26.6.2 keeps 14.8.3, and the 15-inch M3 MacBook Air (J615) stays on 14.8.3.

The 26B123 entry (`UniversalMac_27.2_26B123_Restore.ipsw`, 25,595,669,503 bytes) is last in the list. Selection keeps the last compatible entry, so a board listed in it takes 26B123 whenever its macOS is 27.2 or later (`minimumBoot` `mBoot-20457.41.3`, `minimumRecovery` `26.2.123.0.0,0`). A Mac below macOS 27.2 keeps its older entry unless its device minimum is 27.2, in which case it is asked to update macOS first. Qualified M1 Mac mini (J274) and M1 MacBook Air (J313) installs on macOS 27.2 or later select 26B123, while J274 and J313 hosts below 27.2 keep 13.5. Qualified 14-inch M3 Pro MacBook Pro (J514s) installs on macOS 27.2 or later select 26B123, while J514s hosts below 27.2 keep 14.8.3. Qualified M2 (T8112) installs on the 13-inch MacBook Air (J413) and Mac mini (J473) select 26B123 and require macOS 27.2 or later; the M2 Pro, M2 Max and M2 Ultra boards (T6020, T6021 and T6022) keep 13.5 until their 27.2 GPU support lands. A qualified 16-inch M4 Pro MacBook Pro (J616s, chip `0x6040`, board `0x06`) install selects 26B123 and requires macOS 27.2 or later. Its 27.2 internal display, GPU, AVE and ANE support is in Linux main (aurora-silicon/linux#5000, #5002 and #5008) and aura main (aurora-silicon/aura#719), and it was tested on the 27.2 stub with the Fedora EDGE kernel `669c36d9743b` (internal panel, GPU, external DisplayPort hotplug, EDID, modeset and DPMS). The published Fedora 44 and 45 Testing kernel `kernel-aurora 7.3.0-58` (Linux `5c54ae5ad223`, tag `aurora-edge-20261209-1223`) carries all three Linux changes. An existing J616s install below macOS 27.2 keeps its 26.6.2 stub for Reset and Update Boot Loader, and the other T6040 Macs (J614s, J773s) keep the 26.6.2 stub until tested on 27.2. A qualified 13-inch M5 MacBook Air (J813, chip `0x8142`, board `0x24`) install selects 26B123 and requires macOS 27.2 or later; it was installed end-to-end with the stock Debian minimal channel (`linux-image-7.3.0-10-aurora`, Linux `84734bd09c79`, aura `1.0.0b20`, `uboot-aurora 2026.07.aurora13-1`) and booted cleanly with built-in DCP display, G17G GPU, ANE, AVE and full vendor firmware extraction (including `apple/centauri/j813-ftab.bin`). Its installer caution remains while automatic probe-time N1 Wi-Fi/Bluetooth boot is tracked in aurora-silicon/linux#4624.

### Which boards

`scripts/firmware-qualification.json` separates hardware-qualified `boards` from `experimental_boards`. A qualified board records the kernel release, distributions and hardware result. An experimental board records its kernel device tree and matching restore-image identity, remains explicitly not hardware-qualified, and must have an installer caution with recovery guidance. The entry's `models` is exactly the union of these two lists; a null list is refused. Both paths retain the same source-size, manifest and build checks.

The experimental 26B123 admissions are J714c, J714s, J716c, J716s, J775c, J775d and J873s, whose Customer identities in the pinned BuildManifest all use T6050; the T8112 boards J415 (chip `0x8112`, board `0x2e`) and J493 (chip `0x8112`, board `0x2a`), whose macOS 27 device trees landed in aurora-silicon/linux#3096 and are ranked automatically by aura 1.0.0b18+; the T8142 boards J704 (chip `0x8142`, board `0x22`) and J815 (chip `0x8142`, board `0x26`); the T8132 board J773g (M4 Mac mini, chip `0x8132`, board `0x2a`); the T8152 board J873g (chip `0x8152`, board `0x24`); the T6030 board J516s (chip `0x6030`, board `0x06`); and the T6041 board J616c (chip `0x6041`, board `0x06`). Board IDs are recorded separately. The J413's, J415's, J473's, J493's, J516s's, J616c's, J616s's, J704's, J773g's, J813's, J815's and J873g's device minimum is macOS 27.2: below it they are asked to update macOS instead of falling back to an older stub. Everything the J815 runs is 27.2 firmware, and the J704 has been installed only on the 27.2 stub; its GPU and built-in display need aurora-silicon/linux#2093, which is not in the published distribution kernel yet. The T6031 M3 Max MacBook Pros J514c (board `0x44`) and J516c (board `0x46`) require 27.2 for fresh installs. Both are experimental pending hardware qualification on 26B123. The T6034 models (J514m and J516m) keep the 14.8.3 stub, and the other M4 Max Macs (J614c, J575c) keep the 26.6.2 stub until tested on 27.2. The J773g has run Linux on its 27.2 stub as a daily test machine (external display over USB-C, GPU compute, committed deep sleep: aurora-silicon/linux#3874, #4031 and #4164); an existing J773g install below macOS 27.2 keeps its 26.6.2 stub for Reset and Update Boot Loader, and the other T8132 Macs (J713, J604, J623, J624, J715) keep the 26.6.2 stub until tested on 27.2. The J516s has booted Linux directly from the 27.2 stub. The 27.2 AOP and multitouch, G15S graphics and DCP changes are in Linux main (aurora-silicon/linux#3131, #3132 and #3133), and the matching handoff changes are in aura main (aurora-silicon/aura#519 and #523). For the J616c, the 32-core 26B123 GPU firmware admission (aurora-silicon/linux#3496), M4 Max 26B123 AVE encoder admission (aurora-silicon/linux#3596), G17 26B123 chip-table support (aurora-silicon/linux#3745) and ADT-driven T6041 display handoff updates (aurora-silicon/aura#623 and #627) are included in the published Arch and Fedora Testing payloads built with kernel `ca5ea532` and aura `1.0.0b18` (`16648d69`). Both J516s and J616c stay experimental pending fresh-install qualification. These Macs use this universal image rather than the OLED-only 26B8125 image. The existing system-firmware, macOS and Recovery floors still apply: admitting a board does not equate an older `iBoot` version with the required `mBoot` version or prove an installation on that board.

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

## From Linux: upgrades and Asahi converts

This section describes the proposed Linux slot workflow for existing installations and Asahi conversions. The partition step and end-to-end validation are still pending. **Keep the current installation unchanged if the layout or boot object has not been qualified.** Meeting the system firmware minimum alone does not qualify a migration.

An [in-place upgrade](../../tools/upgrade/README.md) has separate requirements. It preserves the existing boot object and checks its alignment for a 27.2 target. Neither the installer app name nor the presence of aura on the EFI partition establishes that the existing stub can be upgraded in place.

### 1. System firmware first

A stub can't be newer than the Mac's system firmware. `aurora-stub sysfw status` reads it; below 27.2, `aurora-stub sysfw plan --route <route>` prints the steps:

| Route | For | What the owner does |
| --- | --- | --- |
| `macos-update` | a Mac that still has macOS | Start macOS from the startup options, install macOS 27 in Software Update. The update leaves macOS as the startup disk; put back the old one afterwards (Option, "Always Use"). |
| `installer-usb` | a Mac with no macOS left | Start "Install macOS" from a USB disk built on any Linux machine, and take the firmware-only update it offers. Not yet proven on hardware. |
| `recovery-install` | fallback | Apple's installer from Recovery onto a throwaway volume. |
| `dfu-update` | lab Macs | A non-erase DFU update from a second Linux machine. |

Picking a 27.2 stub on older system firmware doesn't offer the update: on a T8140 Mac with 26.6.2 system firmware it stalled at the Apple logo twice, so `stub-finish` is refused.

### 2. Room for the slot

The slot is an 8 GB APFS partition. In the usual Asahi and Aurora layout the root partition is the last one before the RecoveryOSContainer, so the space comes from the root: btrfs shrinks while mounted, the root partition ends earlier, the new partition fills the gap up to the RecoveryOSContainer, and btrfs grows back to fill its partition. macOS, the old stub, the EFI partition and /boot don't move. These layouts are refused before anything is written:

- an ext4 root (it can't shrink while mounted),
- several Linux installs and no `chosen/asahi,efi-system-partition` to say which one is running,
- a chosen EFI partition that belongs to a different install than the mounted root,
- a root that isn't followed by the RecoveryOSContainer,
- a root too full to give up 8 GB,
- an Aurora stub container that already exists (assess in-place eligibility separately).

This has been rehearsed on a 4096-byte-sector loop disk with the Asahi layout: the untouched partitions were byte-identical afterwards and the root's data unchanged. The rehearsal script uses `sfdisk`; the shipped tool will use `aurora-whole-disk`'s partition table code instead, which keeps Apple's GPT attribute bits.

### 3. The stub, then one Recovery visit

The commands shown below print plans without committing changes. They omit installation-specific inputs. In particular, `aurora-stub create` does not automatically fetch the boot object from the old stub. When given an explicit `--object`, it [prepares the supplied object](https://github.com/aurora-silicon/apfs/blob/e457ef99f4016848b70f93626348f30e71e21b89/crates/aurora-stub/src/create.rs#L226-L281). Only the [raw format gets padded to 16 KiB pages](https://github.com/aurora-silicon/apfs/blob/e457ef99f4016848b70f93626348f30e71e21b89/crates/aurora-stub/src/m1n1.rs#L70-L106). An existing unaligned object or a mismatch between the object format and the installation script needs review before proceeding.

1. `aurora-stub create --device <new partition> --ipsw <27.2 restore image URL> --isc <iSCPreboot partition> --data encrypted` plans a 27.2 stub with System, Preboot, Recovery and an encrypted Data volume. The plan depends on the supplied owner source, boot object and installation files. Stub creation has been tested on an M2 MacBook Air (J413), an M1 Pro MacBook Pro (J316s) and a T8140 Mac.
2. `aurora-stub policy --device <new partition> --isc <iSCPreboot partition>` plans the slot's paired-recovery policy (`--phase plan`, the default); with `--phase commit --commit` it writes it through the Secure Enclave. The commit can't be undone from Linux.
3. One Recovery visit for the owner's password: `bputil` and `kmutil configure-boot`, as after a fresh install. Startup Options' "Options" opens the default volume's Recovery. On a J616s, picking a Linux-made slot that wasn't the default opened the default group's Recovery, which reported the slot as Not Paired. So the slot becomes the temporary default for this visit only, with the old stub kept bootable, and the previous default is put back right after the enrolment, whether it succeeded or failed.
4. Start Linux once through the slot as a one-shot (the default is still the old stub, so a failed start falls back to it). Only after that boot works does the owner make the slot the default. The old stub, Asahi or Aurora, stays as the way back until the owner removes it.

For an Asahi convert, Stage 2 and the root stay where they are: the slot's Stage 1 finds the EFI partition by its UUID.

### Not built yet (Linux side)

The partition step as a shipped command (above), the temporary-default step of the Recovery visit, and an end-to-end hardware row for each case: 13.5 to 27.2, 14.8 to 27.2, a Mac below the firmware floor (the T8140 Mac, via `macos-update`), and an Asahi convert.
