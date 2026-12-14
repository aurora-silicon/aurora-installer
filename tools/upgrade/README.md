# aurora-upgrade

Upgrade the installed Aurora startup firmware stub from Linux using `aurora-stub`. See the [upgrade procedure](../../docs/upgrade.md) before you begin. Allow for two Recovery visits. Apple may ask for owner approval once to authorize the startup disk and again to enroll the bootloader.

Use an `aurora-stub` build whose `inspect` output advertises `update-firmware capability: preserve-recovery-image`. Each existing Recovery generation must still open its original disk image during a firmware change. The helper preserves those links in the image swap transaction. The installer checks for this support before changing disk layout or disarming Finish Installation. Cancellation remains available.

## Usage

```sh
sudo aurora-upgrade --check                  # read-only preflight and plan
sudo aurora-upgrade --owners                 # read-only machine-owner discovery for this volume group
sudo aurora-upgrade                          # interactive breaking-change confirm, backup, stage, prepare Recovery
sudo aurora-upgrade --grow-stub              # also grow (or relocate+grow) a cramped stub in place before staging
sudo aurora-upgrade --cancel                 # restore old policy, startup volume, and firmware before Recovery
```

## Owner discovery and Recovery authorization

Linux never collects, stores, or transmits any macOS password:

1. `aurora_owner.py` (and `aurora-upgrade --owners`) reads the volume group's
   `LocalPolicy` presence in `iSCPreboot` and non-secret owner records in the
   unencrypted `Preboot` volumes (`AdminUserRecoveryInfo.plist` and
   `CryptoUserInfo.plist`, plus unencrypted `Data` Open Directory `name` /
   `generateduid` records when present) read-only via `apfuse`. It works
   identically whether FileVault is on or off and ignores authentication
   secrets.
2. When staging a Stage 1 job on the ESP (`stage1-job.json`), only the verified
   owner short name, owner UUID, volume group UUID, and Stage 1 digest are
   written — never any password or credential.
3. In One True recoveryOS (1TR), `aurora-stage1-enrol.sh` verifies the target
   volume group and displays one plain no-echo prompt:
   `Password for <owner> to authorise the Aurora update: `.
   It passes the password strictly in memory over an anonymous pipe into
   `aurora-auth-pty.sh` for Apple's `bputil` and `kmutil`, retries on wrong
   password, and aborts cleanly without writing the password to files, logs,
   environment variables, command-line arguments, or NVRAM.
4. Lab auto-fill (`--cred`) is refused by default and available only behind the
   explicit `--lab-autofill` CLI flag with a root-owned mode `600` credential
   file.

## How it works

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
   create a fresh `27.2` policy and enroll the bootloader. If any step fails,
   the original default startup volume and old firmware are restored
   automatically.
5. Prints instructions for authorizing the upgraded volume in Apple’s Startup Disk before entering paired Recovery.

## Recovery authorization

The runner checks the selected volume group and reads its pairing status before prompting. In unpaired Recovery, Apple’s Startup Disk is the only prompt. Select the named volume there. If it is missing or requires reinstallation, leave Recovery open. If the app is unavailable, use Apple menu → Startup Disk.

Closing the app returns status 75 to the caller. Enrollment is pending. Do not mark the operation complete, swap the installer markers, retry authentication or restart automatically. Verify the selected disk and the updated policy before entering paired power-button Recovery. Only a verified paired session proceeds to the Stage 1 prompt. An ordinary session cannot be converted to a power-button session by selecting a volume.

## Reading the preflight

If inspection fails for the booted group, resolve the reported helper error before retrying. A partial inspection does not establish that an upgrade is in progress. The enrolled Stage 1 and the installer’s pending `boot.bin` are checked separately.

The preflight uses `apfuse` to check the Recovery app on the target and on other armed stubs, including with `--stage-only`. It reads the executable name from the app’s Info.plist and checks the launcher, step2.sh and boot.bin. An incomplete app can prevent Finish Installation from running even when the directory exists. If a check fails, inspect the named volume before retrying. Cancellation remains available independently.

The normal upgrade also checks fallback volumes, including when you specify `--fallback`. The tool matches startup names to APFS volume groups and looks for a pair of boot and recovery policy files from the same generation in iSCPreboot. A sibling stub also needs a successful inspection that links the active boot directory and enrolled object to its policy. Ambiguous names, missing policies and pending installations can prevent selection. These checks cannot prove that a fallback boots. Keep a tested recovery path available.

## Tests

```sh
make -C tools/upgrade check
```

## Making room for an upgrade

Run `sudo aurora-upgrade --check --grow-stub` to inspect the proposed layout. A container can grow into the unallocated sectors immediately after it. Relocation needs a separate aligned extent large enough for the entire new container. For example, a 2,384 MiB partition growing to 8,192 MiB needs 5,808 MiB directly after it or an 8,192 MiB extent elsewhere on the same disk. Deleting files inside another partition will not create this space.

The installer does not shrink other partitions. Leave disk management tools closed during the upgrade. If the layout changes during backup or relocation, stop and inspect the current layout before retrying. A stopped relocation can leave a copy in the destination extent.
