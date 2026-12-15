# Touch ID keyboard certificate chain for an existing install

A Magic Keyboard with Touch ID needs this Mac’s attestation certificate chain for first pairing. New installs try to collect it from the live macOS Hardware volume. The [installer firmware inputs](../../macOS/docs/FIRMWARE-INPUTS.md) describe how it travels in the same Mac’s firmware package.

On an existing Linux installation, run the check from a checkout of this repository. It needs Python 3, util-linux and [Aurora’s apfuse](https://github.com/aurora-silicon/apfs) with volume UUID selection. Use `--apfuse PATH` if it is outside the system search path.

```sh
sudo python3 -I tools/stac-host-chain/stac_host_chain.py --check
```

The check writes nothing. After a successful check, omit `--check` to install the file on this Mac. Neither command initiates pairing.

## How the tool chooses a source

1. Match the ESP identified by the bootloader to one partition. Require a single iBoot System Container by GPT type on the same NVMe disk. Verify the internal Apple controller and the partition’s device number.
2. Require one unencrypted volume with the Hardware role and name. This is the live volume mounted at `/System/Volumes/Hardware` by macOS. The collector uses `apfuse info`, `walk` and `cat` without mounting the container. Each read selects both the slot and volume UUID. The partition, checkpoint and volume must still match after collection.
3. Look for DER and base64 certificates in live regular files up to 1 MiB, within the installer’s scan limits. Record paths can change. Deleted records, snapshots, sibling volumes and disk images are excluded. A failed read stops collection.
4. Require one distinct host leaf and one corresponding intermediate, together at most 4,096 bytes. Identical copies count once. Different leaves are ambiguous even when the subjects match and the dates differ.

A successful check establishes source and structure. The [kernel](https://github.com/aurora-silicon/linux/pull/6313) checks the leaf against the Secure Enclave’s public host object during pairing. The keyboard checks the signatures. Pairing can replace another operating system’s pairing, and reverting the driver leaves pairing and enrolment state in place.

## Results

| Exit | Meaning |
| --- | --- |
| 0 | Found with `--check`, written or already present |
| 1 | Source unverified, ambiguous or incomplete, or output failed |
| 2 | No matching leaf on the live Hardware volume |

The default output is `stac-host-chain.der` under the first available directory of `/lib/firmware/vendor/apple` and `/run/aurora-firmware/vendorfw/apple`. If neither exists the tool uses the first path. Use `-o FILE` for another local location. Writes are atomic, mode 0644. An existing different file is preserved unless you pass `--force`. That option never resolves input ambiguity.

The next vendor firmware unpack may replace the file. For persistence, use a package collected on this Mac. Keep certificates and firmware packages on the originating machine and out of reports.
