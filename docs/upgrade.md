# Upgrade an installed Aurora startup volume from Linux

This guide covers upgrading an existing Aurora Linux installation's macOS stub firmware to **27.2** (`aurora-stub upgrade-stub`) and updating **Aura Stage 1** (`aurora-stub upgrade-aura`).

Run the upgrade directly from the Linux installation you want to upgrade, including installations with LUKS-encrypted root filesystems. You do not need a second Linux installation or a fallback stub. Connect AC power before you start, and check the exact name of the target startup volume (two volumes with similar names can belong to different installations).

## Step 1: Update macOS to 27.2 or newer first

Updating the Mac's system firmware from Linux is not part of this release. Before upgrading your Aurora stub:

1. Boot macOS on the Mac.
2. Open **System Settings -> General -> Software Update** and update macOS to **27.2 or newer** (or reinstall macOS 27.2+ from macOS Recovery).
3. Boot back into Aurora Linux.

Both `aurora-stub upgrade-stub` and `aurora-stub upgrade-aura` check the running system firmware version before changing anything on disk. If system firmware is older than 27.2, the tool stops and tells you to update macOS to 27.2 or newer first. Your Aurora stub's own OS firmware can still be older than 27.2 — that is what this upgrade replaces.

## Step 2: Check your system and stage the upgrade

Make sure the `apfs` kernel module is available (`modprobe apfs`) and your distribution's `aurora-stub` / `aurora-upgrade` packages are up to date.

1. **Check the target volume and firmware status:**
   Run `sudo aurora-upgrade --check` (or `sudo aurora-stub upgrade-stub --dry-run`) to confirm the booted volume, system firmware (>= 27.2), available space, and current Stage 1 version.
   - macOS 27.2 is release-approved across supported Macs; no developer override flag is required.
   - If an older, already-finished upgrade left a stale journal behind, `aurora-stub` archives it beside the original path with a `.stale-<timestamp>` suffix and continues instead of blocking the run.
2. **Confirm a Mac owner is present:**
   Check owner records with `sudo aurora-upgrade --owners`. A macOS owner must be at the Mac to authorize policy changes in Recovery. Linux does not ask for the owner's password.
3. **Stage the 27.2 stub (or Stage 1) upgrade:**
   - To upgrade the stub to 27.2 (and Stage 1 together): run `sudo aurora-stub upgrade-stub` (or `sudo aurora-upgrade`).
   - To update Stage 1 only on an existing 27.2 stub: run `sudo aurora-stub upgrade-aura`.
   - Published Aura Stage 1 release archives (`aura-<version>-stage1.zip`) work directly; on Macs whose boot object requires execute-window padding (M4, M5, and M6 families), `aurora-stub` wraps and pads the image and stages the direct execute-window enrollment launcher automatically.
   - Use `--grow-stub` only when the plan reports a suitable adjacent free extent. On a laptop, keep AC power connected and charge the battery above 50% before growing the stub (a mouse or keyboard battery does not count). Growth preserves the partition number, partition UUID, APFS container, and volume group; it never shrinks Linux partitions.
4. **Replacing a staged Stage 1 before entering Recovery (optional):**
   If a newer Stage 1 release becomes available after staging reaches `ReadyForRecovery` and before you reboot into Recovery, run:
   ```sh
   sudo aurora-stub upgrade-stub --restage --version <tag>
   ```
   (or `sudo aurora-stub upgrade-aura --restage --version <tag>`). Add `--dry-run` first to preview the plan. This updates only the staged Stage 1 without changing the target firmware or rolling back a committed policy.

### Checking status and canceling before Recovery

Run `sudo aurora-stub upgrade-stub --status` (or `upgrade-aura --status`) at any time to inspect the current upgrade state (including whether a `--restage` was interrupted and needs to be rerun before entering Recovery).

Before you boot into Recovery, `sudo aurora-stub upgrade-stub --rollback` (or `sudo aurora-upgrade --cancel`) restores the staged state cleanly. Once Recovery has modified a policy, **keep the journal and backups** and never overwrite `iSCPreboot` manually with an older backup.

## Step 3: Authorize and enroll in macOS Recovery

1. **Shut down completely.** Hold the power button until **Loading startup options** appears. Select the exact startup volume printed by the upgrade tool and continue into Recovery.
2. **Pair / authorize if prompted:**
   If Recovery reports that the volume is unpaired, authorize that volume using Apple's **Startup Disk** utility, then shut down and hold the power button again to re-enter Recovery on the same volume. A startup selection alone does not establish pairing. If the disk is missing, requires reinstallation, or authorization fails, stop in Recovery and record the exact message.
3. **Enroll Stage 1:**
   - Complete **Finish Installation** when prompted (owner approval may be requested).
   - **Note on older stubs:** If your existing installation was created with an earlier installer whose Finish Installation app skips upgrade enrollment or refuses to restart because your distribution already updated Stage 2 (fixed in [aurora-installer#585](https://github.com/aurora-silicon/aurora-installer/pull/585)), open **Terminal** from the Recovery menu bar and run the staged enrollment launcher printed by `aurora-stub` (`step2.sh`).
4. **Restart into Aurora Linux.**

## Step 4: Verify the upgraded boot before finalizing

Save the `aurora-upgrade --booted-from <UUID>` command printed when staging finished, and run it after returning to Linux:

```sh
aurora-upgrade --booted-from <UUID>
```

It reads the running device tree without root privileges or disk writes and confirms both the expected volume group UUID and OS firmware `27.2`.

Before finalizing the upgrade:
1. Run `sudo aurora-stub upgrade-stub --verify` and confirm the running OS firmware (`27.2`), Stage 1 version, Stage 2 version, selected default startup volume, and enrolled policy manifest all agree.
2. Test normal reboot, display, graphics acceleration, audio, Wi-Fi/Bluetooth, Touch ID (if present), and sleep/wake.
3. Keep the journal and backups if any check fails. Never finalize while the staged bootloader and enrolled object disagree.
4. Once everything checks out, finalize and clean up staging artifacts (`sudo aurora-stub upgrade-stub --finalize`, or `sudo aurora-stub upgrade-aura --finalize` for a Stage 1-only update).

## Check Wi-Fi and Bluetooth after the upgrade

Linux can report the new startup firmware while the radio drivers still use files from the previous release. On systems with [Aurora's radio firmware service](../tools/wifi-firmware/README.md), connect to the network and check the log for the current boot:

```sh
sudo journalctl -b -u aurora-wifi-firmware.service --no-pager
```

- **New files staged for the next boot.** Let the service finish. Verify that the intended startup volume is selected and safe to boot, save your work, and restart normally. Check the log again. Avoid reloading radio drivers in a running session, especially over Wi-Fi.
- **Drivers started with the new files.** Test Wi-Fi and Bluetooth. If the service also confirms that the EFI system partition is current, leave its files in place. A message about the files on disk alone cannot confirm what the running drivers loaded.
- **Deferred, failed, or restored previous files.** Keep the backups and the service log. A deferred download can retry on a later boot with network access. If the service reports a failure or restores files, resolve that result before treating the radios as upgraded.
- **No service or no log.** Follow the distribution's firmware verification procedure. Radio readiness is still unknown.

### When the firmware archive has warnings

If your distribution provides `aurora-firmware-refresh --check`, "no new files" means the comparison found nothing to add. The archive can include Bluetooth variants and camera tuning for many Macs. A skipped Bluetooth entry or a partial camera tuning count alone cannot tell you whether this Mac has the files it needs.

- For Bluetooth, use the radio service result above. On systems with the Aurora radio tool, `sudo aurora-wifi-firmware check` compares the proposed radio files with the installed set without replacing them. If it reports a missing file for your radio, keep the working files and save the diagnostic.
- For the camera, try a preview and check the current boot's kernel messages for a missing sensor tuning file or a fallback. A preview can work with fallback tuning. If you cannot confirm which tuning the driver loaded, leave that check open.

Keep the backups while investigating a device failure. An archive count alone is no reason to replace working firmware.

## Verification status

- An in-place `26.6.2 -> 27.2` stub upgrade from a LUKS-encrypted Arch Linux ARM install on an M4 Pro MacBook Pro (J616s) booted back into `27.2` with Aura Stage 1 `v1.0.0b21`, Stage 2 `1.0.0b21.3`, LUKS unlock, Touch ID, and zero failed units using the Recovery CLI enrollment launcher.
- An earlier `13.5 -> 27.2` conversion on an M1 Pro MacBook Pro (J316s) preserved the original volume group after policy renewal and two owner-led Recovery visits.
- Broader family verification and final automated GUI Recovery enrollment (`#585`) remain in progress for the beta release.
