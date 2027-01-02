# Windows

Aurora Installer can put Windows 11 on Arm beside macOS. It is offered in Developer mode only, and only where a signed Windows release lists the Mac. No such release is published yet.

Aurora never ships anything from Microsoft. The signed release names one Microsoft disc image by size and SHA-256. The person downloads that file, chooses it on the plan page, and needs their own license. The app checks the file, and the helper checks its own copy again before it changes the disk.

## What happens

1. The helper runs a normal fresh installation: the same resize, startup container, Stage 1, journal, retry and Recovery handoff as Linux. The three partitions after the startup container keep their names, with other types:

   | Name | Type | Holds |
   | --- | --- | --- |
   | EFI | EFI | Aurora's Stage 2, Windows' firmware (`aurora-windows/Mu.fd`), and this Mac's verified vendor firmware bundle (`vendorfw/firmware.tar` and `vendorfw/manifest.txt`) |
   | Boot | EFI | Windows Setup's image with Aurora's start files, storage driver, and optional HAL extension in it, Windows itself and the drivers |
   | Root | Microsoft basic data | Nothing yet |

2. The helper makes Boot from the disc image and the signed payload. It is written in Swift (`AuroraWindowsMedia`): no disk tool, script or VM runs. It writes `aurora/target.cmd` on Boot with the GPT partition IDs for Boot (`AURORA_SETUP_VOLUME`), Root (`AURORA_WINDOWS_VOLUME`), and Partition 0 (`AURORA_ESP_VOLUME`, the EFI partition), and injects `windows/winpe/storage/*` and optional `windows/winpe/halext/*` into `boot.wim` under `X:\aurora\storage\` and `X:\aurora\halext\`. It also adds one line to the installed Stage 2 that names the firmware by the EFI partition's ID (reserving 256 bytes of headroom inside the execute-window Stage 2 slot).
3. The person finishes in Recovery and restarts. Stage 2 starts the firmware, which starts Windows Setup's image from Boot.
4. `tools/windows-payload/winpe/install.cmd` formats Root, copies Windows there, adds the storage driver (and optional HAL extension from `X:\aurora\halext\` when shipped) and makes Boot start Windows. Then it restarts.
5. Windows' own first start (`drivers.cmd`) imports the driver-signing certificate chain, uses `AURORA_ESP_VOLUME` from `target.cmd` to mount Partition 0 (`EFI`) and run `firmware.ps1` so `vendorfw/firmware.tar` and `vendorfw/manifest.txt` are verified and staged into `C:\Windows\System32\drivers\aurora-firmware\` (see [windows-vendor-firmware.md](windows-vendor-firmware.md)), then adds the remaining drivers before showing Windows' welcome pages. When setup ends, the copy of Windows on Boot is deleted.

## What protects the disk

- Boot, Root, and EFI (`AURORA_ESP_VOLUME`) are found by the partition IDs the helper recorded in `aurora/target.cmd` when it made them. Setup and `drivers.cmd` do not search blindly for a disk or ESP.
- Setup refuses a Root partition that holds anything, unless an earlier run of the same setup put it there.
- Until Windows can start, a restart runs setup again from the beginning.
- Erase removes Windows only when its two partitions directly follow Aurora's startup container and EFI partition. Any other Microsoft partition is still refused.

## Building a payload

`tools/windows-payload/assemble.py` builds an unsigned payload and its metadata from a released payload (for Stage 1 and the icon), a Windows Stage 2 without a configuration, `Mu.fd`, signed driver packages, the public signing certificate chain and startup choices made by `make-setup-bcd.cmd`. Run it with `--help` for its inputs. Signing a catalog for it is a separate release step.

Key options:

- `--hal-driver`: optional HAL extension package folder (such as `AicHal` containing `HalExtAppleInterruptController.dll`, its `.inf`, and `.cat`), staged into `windows/winpe/halext/` in the payload and injected into `boot.wim` at `X:\aurora\halext\`.
- `--pep-driver`: optional unified `AppleCpuFreqPep` Primitive INF package (`[DefaultInstall.NTARM64]`, `StartType = 0`, `LoadOrderGroup = Base`, no `[Manufacturer]` or `[DefaultUninstall]`), staged into `windows/winpe/pep/` and registered offline by `winpe/install.cmd`; `drivers.cmd` / `SetupComplete.cmd` also invoke `Install-AppleCpuFreqPep.ps1` idempotently after `pnputil`.
- `--firmware-manifest`: optional `aurora.mu-firmware.v1` `manifest.json` (also auto-discovered beside `--firmware`). Assembly validates the `Mu.fd` ARM64 boot header (`ARMd`), board/SoC device parity, exact SHA-256, absence of retired split display (`j813-display-device`), and the dynamic-RAM default (`PcdAppleJ813GpuLocalPool=FALSE`, unless `--allow-static-gpu-pool` is explicitly set).
- Storage driver fail-closed gates: `AppleNvme` packages must declare `StartType = 0` for the board's boot SART service, set `AddService` flags `0x00000012` (`SPSVCINST_ASSOCSERVICE | SPSVCINST_NOCLOBBER_STARTTYPE`), bind the board's `ACPI\NTAS200{2,3,4}` hardware ID, preserve `FLG_ADDREG_NOCLOBBER` on `DriverParameter`, and contain no unstamped template tokens or `readonly=1`.
- Repeatable DER certificate flags merged into `certificate.reg`: `--root-certificate` (Root CA store), `--intermediate-certificate` (Intermediate CA store), and `--certificate` (TrustedPublisher / leaf signing certificates, repeatable for separate storage and HAL test-signing certs).

`tools/windows-payload/stage-glass.py` stages a board's Glass/AuroraSilicon build outputs (Stage 2, `Mu.fd`, storage driver, `AicHal` HAL extension, unified `AppleCpuFreqPep` Primitive INF + `Install-AppleCpuFreqPep.ps1`, setup drivers, certificate chain, and `firmware.ps1`) and invokes `assemble.py` to produce the board payload ZIP and `installer_data.json`. Pass `--emit-updater-bundle` to emit a paired one-click live driver updater bundle and `release-manifest.json` in the same run.

`tools/windows-payload/update-glass.py` emits and verifies standalone one-click live driver updater bundles (`aurora-updater-<sku>.zip` with `manifest.json`, `SHA256SUMS.txt`, `Update-AuroraDrivers.ps1`, and `Update-AuroraDrivers.cmd`) for any Apple Silicon Mac SKU resolved by Glass. Non-boot-critical PnP drivers (including GPU/display, USB4, and SMC live-update drivers) are classified `live-zero-reboot` and applied by default with zero reboot, while boot-critical storage (`AppleNvme` with `0x00000012` NOCLOBBER and `CriticalDeviceDatabase` guards), `AppleCpuFreqPep`, `AicHal`, and PE-only drivers are explicitly classified `reboot-required` (or omitted entirely with `--live-only`). Verify any updater directory or archive fail-closed with `python3 tools/windows-payload/update-glass.py --verify aurora-updater-<sku>.zip`.

Update Glass first. Staging executes `tools/driver profile show --json` from
the trusted checkout selected by `--glass-root`, including during a dry run.
Glass installer plan version 1 supplies the board aliases, storage binding,
ordered packages and stages. Staging stops if the resolver is missing or
incompatible. From the installer repository, inspect a board with
`python3 tools/windows-payload/stage-glass.py --glass-root ../AuroraSilicon --sku j516c --dry-run`.

Drivers are test-signed, so both setup and the installed Windows start with test signing on.

## Testing

`tools/windows-payload/test-e2e.sh` runs the payload checks, the disc image check and the partition builder from this package, then installs Windows onto a disk image in QEMU and starts it. It also checks that an occupied partition is refused and that an interrupted installation starts over. It needs the `WindowsSetupCheck` product:

```sh
swift build --product WindowsSetupCheck
../tools/windows-payload/test-e2e.sh "$(swift build --show-bin-path)/WindowsSetupCheck" \
  aurora-windows-j813.zip installer_data.json Windows11.iso 3 /tmp/windows-e2e
```

`WindowsDiskImageTests` runs the engine's partition stage and the setup partition writer with the real disk tools on an attached disk image. It is skipped unless `AURORA_WINDOWS_DISK_TEST` names its folder, and stops if macOS does not report a disk image. `test-e2e.sh --disk` installs Windows from the disk it leaves.

The virtual machine has no Apple hardware. It does not show that the firmware, the storage driver or any other driver works on a Mac.

## Not supported

- Reset and boot loader updates of a Windows installation. Erase it and install again.
- Disk encryption from the installer. BitLocker is untested.
- Wording made for Windows everywhere: some shared pages and the Recovery app still say Aurora Linux.
