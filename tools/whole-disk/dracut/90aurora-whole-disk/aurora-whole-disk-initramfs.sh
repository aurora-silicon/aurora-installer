#!/bin/bash
# SPDX-License-Identifier: MIT

# Dracut sources hooks, including on images where /bin/sh is not Bash.
/bin/bash <<'AURORA_HOOK' || die "Aurora partition geometry is stale or post-switch verification failed; refusing to mount root."
aurora_whole_disk_initramfs() {
  local output rc line
  [[ ! -e /run/aurora-whole-disk/initramfs-ran ]] || return 0
  # The pre-mount hook is too late for LUKS: cryptsetup can start at coldplug.
  if [[ -e /proc/device-tree/chosen/aurora,efi-system-partition ||
        -e /proc/device-tree/chosen/asahi,efi-system-partition ]]; then
    modprobe nvme-apple 2>/dev/null || :
  fi
  rc=0
  output=$(LC_ALL=C /usr/bin/aurora-whole-disk initramfs --yes 2>&1) || rc=$?
  while IFS= read -r line; do
    printf '%s\n' "$line"
    if [[ -w /dev/kmsg ]]; then
      printf '<6>aurora-whole-disk: %s\n' "$line" 2>/dev/null >/dev/kmsg || :
    fi
  done <<< "$output"
  if (( rc == 3 )); then
    reboot -f
    return "$rc"
  elif (( rc == 4 )); then
    return "$rc"
  elif (( rc == 0 )); then
    mkdir -p /run/aurora-whole-disk
    : > /run/aurora-whole-disk/initramfs-ran
  fi
  return 0
}

aurora_whole_disk_initramfs
AURORA_HOOK
