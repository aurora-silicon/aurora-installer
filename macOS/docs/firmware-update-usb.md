# Raising a Mac's system firmware with an installer USB disk, from Linux

**Status:** the disk is built and checked on Linux (loop-device test, Apple's 27.2.1 package parsed file for file). The first run on a Mac below the floor is still to come.

## When you need it

Aurora's startup container (the stub) is a macOS 27.2 one. A Mac's own system firmware (the boot loaders and the system recovery that Apple updates with macOS) must be at least as new as that, or the stub refuses to start. `aurora-stub sysfw status` tells you where your Mac stands. If it says the firmware is below the target and the Mac has no macOS left to run Software Update in, this is the way up that needs nothing but a USB disk.

It works because Apple's own installer checks the firmware: started from an installer disk, it notices the firmware is older than the macOS it carries and offers to update just the firmware. Apple makes such disks with `createinstallmedia` on a Mac. `aurora-restore media` makes the same kind of disk on Linux.

## What you need

- A USB disk of 32 GB or more whose contents you can lose. It is erased.
- About 18 GB of download (Apple's installer package for the version you pick; nothing else is fetched from anywhere).
- On the Linux computer that writes the disk (the Mac itself or any other): `mkfs.hfsplus` (package `hfsplus-tools` on Fedora, `hfsprogs` on Arch, Debian and Ubuntu), `mkfs.vfat` (dosfstools), a kernel with HFS+ support.

## Steps

1. Check what it would do, without a disk:

   ```sh
   aurora-restore media 27.2.1
   ```

   On the Mac itself it reads the Mac's board from the device tree. On another computer, name the Mac: `--for J700AP` (from `apple,j700` in the Mac's `/proc/device-tree/compatible`). It looks the version up in Apple's Software Update catalog, checks the installer's BuildManifest lists the Mac, and prints the size it needs.

2. Plug the USB disk in, find its name (`lsblk -o NAME,SIZE,TRAN,MODEL`), and write it:

   ```sh
   sudo aurora-restore media 27.2.1 --device /dev/sda
   ```

   It shows the disk and what is on it, and asks you to type `erase sda`. It refuses anything that is not a USB whole disk, a disk this system runs from, a disk with a mounted or in-use partition, and a disk that is too small. It then writes the partition table and the volume, downloads the installer into it (checked against the SHA-1 in Apple's package, whose own table of contents is checked too), and reads the big file back to check the disk. Plan on 20 to 60 minutes, mostly the download and the USB write.

   Already have `InstallAssistant.pkg`? `--pkg <file>` uses it instead of downloading, if its table of contents is the same as the one on Apple's server.

3. On the Mac: plug the disk in and shut down. Press and hold the power button until the startup options appear. Select the installer disk ("Install macOS ...") and continue.

4. The installer says a firmware update is needed first and offers to update only the firmware. Choose that: it does not install macOS. The Mac restarts, possibly more than once.

5. Back in Startup Options, select your Aurora system, hold the Option key and choose "Always Use", so it stays the default.

6. In Aurora: `aurora-stub sysfw status` should now report the new firmware. Then the 27.2 stub can be made.

## What it writes

GPT with an EFI system partition (FAT32, 200 MiB) and one HFS+ volume named after the installer app, the layout `createinstallmedia` uses. On the volume: the installer app from the package's Payload with `Contents/SharedSupport/SharedSupport.dmg`, `/.IAPhysicalMedia` (app name, version, build), the update's `SystemVersion.plist` and `PlatformSupport.plist` in `/System/Library/CoreServices` and with its `BuildManifest.plist` in `/restore`, the volume icon, `.metadata_never_index`, and `/System/Library/CoreServices` blessed in the volume header. Apple's files are written to your disk only; they are not stored or redistributed by Aurora.

## Other ways up

- The Mac still has macOS: its Software Update raises the firmware with the macOS update.
- A second computer with a USB-C cable: a DFU "update" restore (`aurora-restore dfu-help`) keeps the disk and replaces the firmware. Proven from Linux on an M1 Pro and an M4 Pro.
