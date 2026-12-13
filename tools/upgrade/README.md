# aurora-upgrade

User-facing Linux command to upgrade an installed Aurora startup firmware stub
(e.g. macOS 26.6.2 -> 27.2) in place via `aurora-stub` (`aurora-silicon/apfs`)
and one Recovery visit.

## Usage

```sh
sudo aurora-upgrade --check                  # read-only preflight and plan
sudo aurora-upgrade                          # interactive breaking-change confirm, backup, stage, prepare Recovery
sudo aurora-upgrade --grow-stub              # also grow (or relocate+grow) a cramped stub in place before staging
sudo aurora-upgrade --cancel                 # restore old policy, startup volume, and firmware before Recovery
```

## How it works

### Interrupted preparation

The preflight uses `apfuse info` and `apfuse walk` to check the iSCPreboot policy files. Install `apfuse` alongside `aurora-stub` before you start.

Before disarming or staging, the installer records the original firmware and startup policy inventory in the selected backup directory. This includes `--stage-only`, which leaves the startup selection alone. A failed stage triggers a fresh inspection before the command reports that the original firmware is back. If the journal is missing, the command only inspects the result. If staging stopped before the helper returned and a journal remains unidentified, stay in Linux and keep the backup directory and journal for inspection.

Before you enter Recovery, run `sudo aurora-upgrade --cancel` from the original Linux session to undo a staged upgrade. Use the same backup directory you selected for the upgrade. If cancellation itself stops during a policy rename, you can repeat the command in that session.

If you chose a custom backup directory or helper, use the cancellation command the installer printed. It includes those options and quotes paths with spaces. Without the recovery record, the helper can only undo firmware staging.

If the firmware is back but the startup selection could not be restored, keep the backup directory and retry cancellation. The installer checks the firmware and policies again and skips a startup selection that already succeeded. A later journal or an unexpected startup selection stops the retry. Finish this recovery before starting another upgrade in that directory.

For new upgrades the installer records each intended rename before asking the helper to move the policy. On retry it checks the volume group, file hashes, firmware journal and current startup selection. If the original policy is already back in place, cancellation proceeds directly to firmware rollback. It restores the original startup selection last, after a fresh inspection confirms the original firmware, matching Preboot and Recovery directories, both policy bindings and an empty journal. When the helper lists several generations, each must have a matching boot and Recovery pair. Checks from different generations cannot be combined. An empty journal alone cannot distinguish a completed rollback from a lost journal. Upgrades started with an earlier installer lack these records and retain the earlier cancellation behavior.

Before undo starts, the installer records hashes of the complete journal steps that can remain after an interruption. It checks any pending undo against the last remaining step. A missing journal triggers read-only verification. An unrelated or unrecognized partial journal stops cancellation. Keep the original backup directory and journal if this happens. A partial rollback started before these hashes were saved may require manual review.

The final check also requires a usable startup state and an enrolled Stage 1 bound to its manifest and boot policy. An armed stub can pass if its original enrollment remains intact.

If the policy inventory is ambiguous or the journal or default has changed, keep the fallback selected and preserve the backups and journal for inspection. After Recovery has started, do not cancel or restore an earlier policy. A saved policy alongside a replacement blocks a new upgrade until the earlier upgrade is accounted for. Do not delete the saved policy to make the check pass.

### Upgrade steps

1. Verifies the Mac's system firmware meets the `27.2` floor, the current stub
   is older than `27.2`, the bootloader is 16 KiB aligned, the stub container
   has enough free space (or plans an in-place grow / relocate-and-grow into an
   unallocated GPT extent when `--grow-stub` is passed, keeping the same
   partition, PARTUUID, container UUID, and volume group), and another startup
   volume (macOS or a second stub) is available as a fallback.
2. Takes SHA-256-verified compressed backups of the stub container and
   `iSCPreboot` under `/var/lib/aurora-upgrade` (mode `0600`), plus a GPT dump
   before growing if `--grow-stub` is used.
3. Disarms Finish Installation if armed, then stages the personalized `27.2`
   firmware beside the existing boot directory (`aurora-stub update-firmware
   --stage --personalize --commit`).
4. On a single-stub Mac, temporarily switches the default startup volume to
   macOS (or `--fallback`) and sets aside the stub's old boot policy
   (`aurora-stub policy-retire --from-this-stub --commit`) so Recovery can
   create a fresh `27.2` policy and enroll the bootloader. If preparation fails,
   the installer checks whether it can restore the old state
   automatically.
5. Prints numbered instructions for Recovery, including creating the new `27.2`
   `LocalPolicy` (`bless --mount "/Volumes/<stub>" --setBoot` or Startup Disk)
   before expecting paired `27.2` 1TR.

## Tests

```sh
make -C tools/upgrade check
```
