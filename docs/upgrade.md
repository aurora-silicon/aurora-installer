# Upgrade an installed Aurora startup volume from Linux

Use the Linux installation booted through the volume you intend to upgrade. Keep a separate working startup volume available. Connect power and check the exact name of the target. Two volumes with similar names can refer to different installations.

## Before changing the disk

1. Run `sudo aurora-upgrade --check`. Check the current volume, system firmware and fallback volume. For a 27.2 upgrade, stop if the system firmware is older than 27.2. The current volume's OS firmware can be older.
2. Check owner records with `sudo aurora-upgrade --owners`. Have an owner available at the Mac. Linux does not need the owner's password.
3. Use a compatible installer and APFS helper. The helper must preserve each Recovery generation's disk image. If a check refuses the hardware, bootloader, space or layout, stop before staging. A hardware trial that used a local build does not qualify a release.
4. Run `sudo aurora-upgrade` and read the breaking-change confirmation. Use `--grow-stub` only when the plan identifies an appropriate free extent. Check the verified backups of the container and iSCPreboot. Growth must also preserve the partition number, partition UUID, container and volume group. The command does not shrink Linux to make space.

On a laptop, keep the power adapter connected. Before growing the stub, charge the battery above 50%. If the command cannot detect the host battery, check that Linux reports the battery and its charge before retrying. A mouse or keyboard battery does not count.

## Staging and policy renewal

The installer stages the new firmware from the restore image and verifies personalized boot objects on Preboot and Recovery. Each existing Recovery directory must keep resolving to its own image throughout staging and rollback. Changing the common image while leaving an older signed root pointing to it breaks that guarantee.

**Retire the old target policy before the first Recovery boot.** The normal upgrade selects and verifies a working fallback, then sets aside only the target group's policy. Keep that fallback selected until Apple authorizes the upgraded volume. Never remove the policy of the current default. A successful `--stage-only` stops before this step. It is a diagnostic checkpoint. Stay in Linux and cancel staging before starting the normal upgrade.

Before entering Recovery, `sudo aurora-upgrade --cancel` can restore the staged state. Once Recovery has changed a policy, preserve the journal and backups. Do not manually restore an older iSCPreboot image over the new policies.

## Authorize and enroll

1. Shut down. Hold the power button until Startup Options loads. Select the exact volume shown by the installer. If Recovery is unpaired, authorize that volume using Apple's Startup Disk. If the disk is missing, requires reinstallation or authorization fails, leave Recovery open and record the message. A startup selection alone does not establish pairing.
2. After successful authorization, shut down. Hold power again, choose the same volume and continue. The installer checks the volume group and paired One True Recovery before attempting Stage 1 enrollment. Apple may need owner approval on both visits.
3. Let Finish Installation complete and restart. Check the running OS firmware, Stage 1 and Stage 2 versions in the chosen device tree. Confirm the selected startup volume and check that both policies match the active firmware and the enrolled object carries the expected manifest. Check the other policy groups as well. A changed policy signature can accompany unchanged boot hashes.
4. Verify normal startup, graphics, display, audio, radio devices and sleep separately. Keep the backups if any check fails. Never finalize while the staged bootloader and enrolled object disagree.

## Evidence boundary

A 13.5 to 27.2 conversion on an M1 Pro preserved the original group and booted Linux after policy renewal and two owner-led Recovery visits. It used a test build, manual preparation of free space, owner records and a local launcher. The trial temporarily selected a fallback and restored the target default before the first Recovery visit. That exception required an owner present to recover the machine. It is unsafe for unattended use. This run does not establish compatibility for another firmware generation or qualify the shipping installer.
