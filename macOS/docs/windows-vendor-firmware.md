# Windows 11 vendor firmware contract

Windows 11 (`windows11-arm64`) consumes the exact same zero-blob `vendorfw/` interchange bundle that `NativeVendorFirmware` writes to the target EFI System Partition (ESP) for Linux installations. No proprietary Apple firmware, calibration blobs, or model tickets are committed to source control or shipped inside payloads.

## ESP interchange inputs

`NativeVendorFirmware` writes the verified archive and manifest to the target FAT32 ESP:

| ESP path | Format | Purpose |
| --- | --- | --- |
| `vendorfw/firmware.tar` | Deterministic USTAR (`'0'` regular files and `'1'` hardlinks only) | Extracted per-model and per-machine vendor firmware and calibration |
| `vendorfw/manifest.txt` | Line-delimited `FILE <path> SHA256 <hex> [SOURCE <src>]` and `LINK <path> <target> [SOURCE <src>]` | Authoritative SHA-256 digest and link inventory |
| `asahi/all_firmware.tar.gz` | Raw restore/factory fallback inputs | Rebuilds the vendor package on the same Mac without re-reading macOS |

When an installation targets a `.windows` distribution profile (`DistributionRegistry.targetFamily(forProfile:) == .windows`), `NativeVendorFirmware` runs `WindowsVendorFirmwareContract.verify(tar:manifest:)` before publishing to the ESP. That check enforces NTFS path safety (no `< > : " | ? *`, no reserved DOS device names, no trailing dots or spaces), NTFS case-insensitive path uniqueness, strict USTAR checksums, rejection of symlinks and special tar entries, and exact SHA-256 parity with `vendorfw/manifest.txt`.

## Windows staging root and driver paths

On Windows 11 ARM64, AuroraSilicon's `tools/stage-aurora-vendorfw.ps1` verifies `ESP:\vendorfw\firmware.tar` against `ESP:\vendorfw\manifest.txt`, materializes `LINK` entries as verified regular copies, and stages the tree atomically into `C:\Windows\System32\drivers\aurora-firmware\` (`\SystemRoot\System32\drivers\aurora-firmware\`), preserving every relative path verbatim:

| Relative path in `vendorfw/firmware.tar` | Windows kernel NT path | Consuming driver |
| --- | --- | --- |
| `apple/isp_2224_01XX.dat` | `\SystemRoot\System32\drivers\aurora-firmware\apple\isp_2224_01XX.dat` | `AppleIsp` (T8142 / IMX958; applies clean-room H17 lens-shading stride fixup in-driver) |
| `apple/aop-als-cal.bin` | `\SystemRoot\System32\drivers\aurora-firmware\apple\aop-als-cal.bin` | `AppleAopSensors` (VD6286 ambient light calibration) |
| `apple/centauri/<model>-ftab.bin` | `\SystemRoot\System32\drivers\aurora-firmware\apple\centauri\<model>-ftab.bin` | `AppleCentauriBus` (N1 Wi-Fi/BT FTAB; requires matching 32-byte `FirmwareSha256` device registry value) |
| `brcm/*` and `apple/bluetooth-taurus-calibration-bf.bin` | `\SystemRoot\System32\drivers\aurora-firmware\brcm\...` | `AppleBcmWifi` / `AppleBcmBluetooth` (M1–M4 Broadcom radios) |
| `apple/tpmtfw-<model>.bin` | `\SystemRoot\System32\drivers\aurora-firmware\apple\tpmtfw-<model>.bin` | `AppleMtpHid` (Multitouch trackpad firmware) |
