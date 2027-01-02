# Vendor Firmware Provenance and Recovery Commands

This document describes what the macOS installer records for this Mac's
`vendorfw/firmware.cpio` archive, where those records are stored, and how to
inspect or restore them from paired Recovery.

## What Is Recorded

During installation, the installer assembles `vendorfw/firmware.cpio` in memory
from this Mac's verified firmware and calibration inputs and computes its
SHA-256 digest and exact byte length before writing the archive to the EFI
System Partition (ESP). Alongside the digest and byte length, the installer
records the provenance origin (`native-vendor-firmware-v1`), the installation
plan digest, and the source binding.

## Where It Is Stored

1. **Protected Recovery baseline (`Aurora/Recovery/InstallData/` on the paired stub System volume):**
   - `AuraPayloads/manifest.json` stores `files["vendorfw/firmware.cpio"]`
     (`sha256` and `bytes`) together with `vendorFirmwareProvenance`
     (`origin`, `planDigest`, and `sourceBinding`).
   - `install-config.json` stores `vendorFirmwareCommitment`, binding the
     archive digest, byte length, manifest digest, origin, plan digest, and
     source binding to the target installation's volume and ESP UUIDs.
2. **Recovery enrollment receipt (`Aurora/Recovery/State/installation.json`):**
   - When Recovery enrollment completes, the matching commitment fields are
     written into `installation.json`.
3. **macOS installer handoff screen:**
   - At the end of macOS installation, **Vendor Firmware SHA-256…** displays
     the verified full SHA-256 digest and exact byte length for checking this
     Mac's firmware files.

## Recovery Commands

Both commands run in paired Recovery (`1TR`) and authenticate the macOS volume
owner's password against the local account database before exposing or
restoring firmware data:

- **`aura vendorfw-digest`** — Strictly read-only. Verifies paired Recovery,
  target identity, owner password, and the staged baseline commitment, then
  prints this Mac's verified `vendorfw/firmware.cpio` SHA-256 digest and exact
  byte length for checking this Mac's firmware files.
- **`aura vendorfw-restore`** — Authenticates the owner and verifies the staged
  baseline commitment before mounting read-write. Backs up the existing ESP
  `vendorfw/*` files, restores only the verified `vendorfw/*` files (leaving
  Stage 2 unchanged), and rolls back if a write fails. If this Mac already has
  a Secure Boot vendor firmware pin, restoring a different archive turns its
  radios off on a signed boot until the pin is moved.

Installations created before provenance commitments existed are refused by
`aura vendorfw-digest` and `aura vendorfw-restore`, while `aura recover`
continues to work.
