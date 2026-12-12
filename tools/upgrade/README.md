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
5. Prints numbered instructions for Recovery, including creating the new `27.2`
   `LocalPolicy` (`bless --mount "/Volumes/<stub>" --setBoot` or Startup Disk)
   before expecting paired `27.2` 1TR.

## Tests

```sh
make -C tools/upgrade check
```
