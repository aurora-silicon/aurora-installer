#!/bin/bash
# SPDX-License-Identifier: MIT
# Pack the aurora-whole-disk mkinitcpio hook with the real mkinitcpio inside an
# Arch Linux container:
#   docker run --rm -v "$PWD:/src:ro" archlinux:latest bash /src/tools/whole-disk/mkinitcpio-test.sh
set -euo pipefail

src=${SRC:-/src}
[[ -r $src/tools/whole-disk/Makefile ]] || { echo "no aurora-installer checkout at $src" >&2; exit 2; }

pacman -Sy --noconfirm --needed mkinitcpio linux python util-linux btrfs-progs e2fsprogs gawk make >/dev/null
stage=/tmp/aurora-whole-disk-root
rm -rf "$stage"
make -C "$src/tools/whole-disk" install DESTDIR="$stage" >/dev/null
cp -a "$stage/." /
systemd-analyze verify "$src/tools/whole-disk/mkinitcpio/aurora-whole-disk-initramfs.service" \
  >/tmp/aurora-whole-disk.verify 2>&1 || {
  cat /tmp/aurora-whole-disk.verify >&2
  exit 1
}
echo 'PASS systemd initrd unit verifies'

kver=$(ls /usr/lib/modules | head -1)
[[ -n $kver ]] || { echo 'no kernel module tree' >&2; exit 2; }
cat > /etc/mkinitcpio.conf <<'EOF'
MODULES=()
BINARIES=()
FILES=()
HOOKS=(base systemd modconf block sd-encrypt filesystems fsck)
COMPRESSION=cat
EOF

rm -f /tmp/aurora-whole-disk.img
mkinitcpio -k "$kver" -g /tmp/aurora-whole-disk.img >/tmp/aurora-whole-disk.log 2>&1 || {
  cat /tmp/aurora-whole-disk.log >&2
  exit 1
}
lsinitcpio /tmp/aurora-whole-disk.img > /tmp/aurora-whole-disk.list

fail=0
need() {
  if grep -q "$1" /tmp/aurora-whole-disk.list; then
    echo "PASS $2"
  else
    echo "FAIL $2" >&2
    fail=1
  fi
}

need '^usr/bin/python3' 'Python interpreter is packed'
need '^usr/lib/python.*/encodings/__init__\.py' 'Python stdlib is packed'
need '^usr/bin/aurora-whole-disk' 'command wrapper is packed'
need '^usr/bin/tr' 'device-tree UUID reader is packed'
need '^usr/lib/aurora-whole-disk/initramfs-runner' 'shared runner is packed'
need '^usr/lib/aurora-whole-disk/aurora_whole_disk\.py' 'Python tool is packed'
need '^usr/lib/aurora-whole-disk/apfs_ro\.py' 'APFS reader is packed'
need '^usr/lib/systemd/system/aurora-whole-disk-initramfs\.service' 'systemd initrd service is packed'
need '^usr/lib/systemd/system/sysroot\.mount\.d/aurora-whole-disk\.conf' 'sysroot ordering drop-in is packed'
need '^usr/lib/systemd/system/initrd\.target\.wants/aurora-whole-disk-initramfs\.service' 'initrd service link is packed'
need '^hooks/aurora-whole-disk' 'busybox runtime hook is packed'

if grep -q 'ERROR' /tmp/aurora-whole-disk.log; then
  echo 'FAIL mkinitcpio reported errors' >&2
  cat /tmp/aurora-whole-disk.log >&2
  fail=1
else
  echo 'PASS mkinitcpio built without errors'
fi

exit "$fail"
