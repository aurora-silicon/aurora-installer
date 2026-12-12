# aurora-upgrade

User-facing Linux command to upgrade an installed Aurora startup firmware stub
(e.g. macOS 26.6.2 -> 27.2) in place via `aurora-stub` (`aurora-silicon/apfs`)
and one Recovery visit.

## Usage

```sh
sudo aurora-upgrade --check     # read-only preflight and plan
sudo aurora-upgrade             # interactive breaking-change confirm, backup, stage, prepare Recovery
sudo aurora-upgrade --cancel    # restore old policy, startup volume, and firmware before Recovery
```

## How it works

1. Verifies the Mac's system firmware meets the `27.2` floor, the current stub
   is older than `27.2`, the bootloader is 16 KiB aligned, and another startup
   volume (macOS or a second stub) is available as a fallback.
2. Takes SHA-256-verified compressed backups of the stub container and
   `iSCPreboot` under `/var/lib/aurora-upgrade` (mode `0600`).
3. Disarms Finish Installation if armed, then stages the personalized `27.2`
   firmware beside the existing boot directory (`aurora-stub update-firmware
   --stage --personalize --commit`).
4. On a single-stub Mac, temporarily switches the default startup volume to
   macOS (or `--fallback`) and sets aside the stub's old boot policy
   (`aurora-stub policy-retire --from-this-stub --commit`) so Recovery can
   create a fresh `27.2` policy and enroll the bootloader. If any step fails,
   the original default startup volume and old firmware are restored
   automatically.
5. Prints numbered instructions for the one Recovery visit.

## Tests

```sh
make -C tools/upgrade check
```
