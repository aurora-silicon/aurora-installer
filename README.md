# Aurora Installer

A native macOS app for installing Aurora Linux on Apple Silicon Macs alongside macOS.

Start with **Omarchy** (featured first, keyboard-first desktop on Arch Linux ARM and Hyprland) or open **Other distributions** to choose **Aurora Fedora Remix**, **Arch Linux ARM (Aurora Alarm)**, or **Aurora NixOS**, with **KDE Plasma**, **GNOME**, or a **minimal shell** system.

The app and privileged helper use a built-in Swift engine for disk planning, partitioning, image writing, firmware extraction and Recovery setup. Installation runs without a Python runtime or a downloaded engine.

## Screenshots

Screenshots automatically adapt to your GitHub light or dark theme.

### Start

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/aurora-start-dark.png">
  <img alt="Aurora Installer start screen featuring Omarchy with Fedora Remix, Arch Linux ARM, and NixOS chips" src="docs/images/aurora-start-light.png" width="760">
</picture>

### Distribution and desktop choice

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/aurora-distributions-dark.png">
  <img alt="Aurora Installer distribution and desktop chooser showing Arch Linux ARM with KDE Plasma, GNOME, and Minimal options" src="docs/images/aurora-distributions-light.png" width="760">
</picture>

### Disk space

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/aurora-space-dark.png">
  <img alt="Aurora Installer disk space split between macOS and Linux" src="docs/images/aurora-space-light.png" width="760">
</picture>

### Installing

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/aurora-install-dark.png">
  <img alt="Aurora Installer live installation progress" src="docs/images/aurora-install-light.png" width="760">
</picture>

### Done

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/aurora-done-dark.png">
  <img alt="Aurora Installer finish screen confirming Linux starts by default with macOS untouched" src="docs/images/aurora-done-light.png" width="760">
</picture>

## Omarchy Mac flavour

The same codebase and step engine also build the dedicated **Omarchy Mac Installer** (`AURORA_FLAVOUR=omarchy`, see [making a flavour](macOS/docs/making-a-flavour.md)) — a single-target installer with no distribution picker and Omarchy's own Osaka Jade visual theme and progress trace.

| Welcome | Installing | Done |
| :---: | :---: | :---: |
| <picture><source media="(prefers-color-scheme: dark)" srcset="docs/images/omarchy-welcome-dark.png"><img alt="Omarchy Mac Installer welcome screen" src="docs/images/omarchy-welcome-light.png" width="260"></picture> | <picture><source media="(prefers-color-scheme: dark)" srcset="docs/images/omarchy-install-dark.png"><img alt="Omarchy Mac Installer progress screen" src="docs/images/omarchy-install-light.png" width="260"></picture> | <picture><source media="(prefers-color-scheme: dark)" srcset="docs/images/omarchy-done-dark.png"><img alt="Omarchy Mac Installer finish screen" src="docs/images/omarchy-done-light.png" width="260"></picture> |

## Downloads

See [Aurora distributions](https://github.com/aurora-silicon/aurora-distributions) for current downloads, supported Macs and hardware validation. Follow the app's installation and Recovery instructions.

## Optional installation stats

When you reach Recovery setup, choose **Share stats…** to review a one-time report. Only **Send once** sends it. Cancel or continue setup to skip sharing. The report tells Aurora Silicon which distribution and desktop profile reached this step. It does not indicate whether Recovery finished.

The [collector](https://github.com/aurora-silicon/telemetry) receives the profile ID, the stage `recovery_handoff`, event type `installer` and schema version `1`. It adds a receipt time and random event ID and stores the report privately. Cloudflare processes your connection, including your IP address. The installer sends no device ID, account information, volume name or logs. The choice is never saved and the installer does not retry failed submissions.

## Development

The app requires macOS 15+, Swift 6.2+ and XcodeBuildMCP. Build a simulation preview:

```sh
cd macOS
XCODEBUILDMCP=/path/to/xcodebuildmcp bash Packaging/build-aurora-preview.sh /absolute/output
open "/absolute/output/Aurora Installer.app" --args --simulate
```

The preview uses simulated data and does not change disks or register a helper. See [macOS development](macOS/README.md) for tests, packaging and the source layout.

An installed system boots with one picture on screen from power-on to the desktop; [flicker-free boot](https://github.com/aurora-silicon/aurora-distributions/blob/main/docs/flicker-free-boot.md) describes each boot stage, the branding a distribution or downstream configures, and how to verify it.

Existing Linux installations get speaker tuning from `aurora-speaker-upgrade` (speakerguardd), which takes it from the pinned macOS restore image, and keep their Wi-Fi and Bluetooth firmware on their stub firmware's restore image with [aurora-wifi-firmware](tools/wifi-firmware/README.md).

## Credits

Aurora Installer builds on work from the Asahi Linux contributors and the Omarchy macOS installer. Attribution and import history are retained in [provenance](macOS/docs/extraction.md) and the [firmware library notes](macOS/Sources/AuroraFirmware/PROVENANCE.md).

Licensed under [MIT](LICENSE); third-party notices remain with their sources.

## Release channels

A new installation opens on Edge when the selected distribution profile's signed, qualified Edge catalog (built from both Linux and Mesa `aurora-edge` sources) admits the Mac and lists it as family-qualified (its chip family passed the Edge rows on a named machine), and on Testing, shown as Nightly, otherwise. An Edge catalog that cannot be fetched or verified never falls back to Testing, Reset and Update Boot Loader keep the channel an installation came from, and a choice in the Release channel menu always wins.

New Edge catalogs use a separate endpoint from the legacy development URL. Signed channel identity, packaged source revisions/trees and detached qualification evidence separate Edge from Testing. Existing development rollback state is retained for Testing; Edge uses its own rollback floor. No existing Testing set is promoted to Edge by these changes.
