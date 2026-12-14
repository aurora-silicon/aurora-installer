# Windows

Aurora Installer can put Windows 11 on Arm beside macOS. It is offered in Developer mode only, and only where a signed Windows release lists the Mac. No such release is published yet.

Aurora never ships anything from Microsoft. The signed release names one Microsoft disc image by size and SHA-256. The person downloads that file, chooses it on the plan page, and needs their own license. The app checks the file, and the helper checks its own copy again before it changes the disk.

## What happens

1. The helper runs a normal fresh installation: the same resize, startup container, Stage 1, journal, retry and Recovery handoff as Linux. The three partitions after the startup container keep their names, with other types:

   | Name | Type | Holds |
   | --- | --- | --- |
   | EFI | EFI | Aurora's Stage 2 and Windows' firmware (`aurora-windows/Mu.fd`) |
   | Boot | EFI | Windows Setup's image with Aurora's start files in it, Windows itself and the drivers |
   | Root | Microsoft basic data | Nothing yet |

2. The helper makes Boot from the disc image and the signed payload. It is written in Swift (`AuroraWindowsMedia`): no disk tool, script or VM runs. It also adds one line to the installed Stage 2 that names the firmware by the EFI partition's ID.
3. The person finishes in Recovery and restarts. Stage 2 starts the firmware, which starts Windows Setup's image from Boot.
4. `tools/windows-payload/winpe/install.cmd` formats Root, copies Windows there, adds the storage driver and makes Boot start Windows. Then it restarts.
5. Windows' own first start adds the other drivers, then shows its welcome pages. When setup ends, the copy of Windows on Boot is deleted.

## What protects the disk

- Boot and Root are found by the partition IDs the helper recorded when it made them. Setup doesn't search for a disk.
- Setup refuses a Root partition that holds anything, unless an earlier run of the same setup put it there.
- Until Windows can start, a restart runs setup again from the beginning.
- Erase removes Windows only when its two partitions directly follow Aurora's startup container and EFI partition. Any other Microsoft partition is still refused.

## Building a payload

`tools/windows-payload/assemble.py` builds an unsigned payload and its metadata from a released payload (for Stage 1 and the icon), a Windows Stage 2 without a configuration, `Mu.fd`, signed driver packages, the public signing certificate and startup choices made by `make-setup-bcd.cmd`. Run it with `--help` for its inputs. Signing a catalog for it is a separate release step.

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
