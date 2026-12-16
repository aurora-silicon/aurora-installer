#!/bin/bash
# SPDX-License-Identifier: MIT
set -euo pipefail
export LC_ALL=C

here=$(dirname "$(realpath "$0")")
repo=$(realpath "$here/../..")
kver=${KVER:-$(uname -r)}
kernel=${KERNEL:-/boot/vmlinuz-$kver}
dracut_dir=${DRACUT_MODULES:-/usr/lib/dracut}
if (( EUID != 0 )) || [[ ! -r $kernel || ! -r /dev/kvm || ! -w /dev/kvm ]]; then
  echo "Run as root on an x86_64 KVM host with a readable kernel and /dev/kvm." >&2
  exit 1
fi
for cmd in qemu-system-x86_64 dracut cpio sfdisk losetup partx mkfs.vfat mkfs.btrfs python3; do
  command -v "$cmd" >/dev/null || { echo "Missing dependency: $cmd" >&2; exit 1; }
done
scratch=$(realpath -m "${1:-${TMPDIR:-/tmp}}")
case "$scratch/" in
  "$repo/"* | *[[:space:],\#\&]*) echo "Use a scratch directory outside the repo without spaces, commas, # or &." >&2; exit 1 ;;
esac
mkdir -p "$scratch"
work=$(mktemp -d "$scratch/aurora-whole-disk-vm.XXXXXX")
echo "VM evidence: $work"
mkdir "$work/mnt" "$work/guest" "$work/guest/chosen"
loop=
cleanup() {
  if mountpoint -q "$work/mnt"; then
    umount "$work/mnt"
  fi
  if [[ -n $loop ]]; then
    losetup -d "$loop"
  fi
}
trap cleanup EXIT

single=$work/single.raw
dual=$work/dual.raw
truncate -s 1800M "$single"
loop=$(losetup --find --show --sector-size 4096 --partscan "$single")
delete_loop() {
  losetup -d "$loop"
  loop=
  udevadm settle
}
sfdisk --quiet "$loop" <<'GPT'
label: gpt
start=256, size=4096, type=69646961-6700-11AA-AA11-00306543ECAC, name=isc
start=285952, size=4096, type=7C3457EF-0000-11AA-AA11-00306543ECAC, name=stub
start=290048, size=16384, type=C12A7328-F81F-11D2-BA4B-00A0C93EC93B, name=esp
start=306432, size=4096, type=0FC63DAF-8483-4772-8E79-3D69D8477DE4, name=boot
start=310528, size=65536, type=0FC63DAF-8483-4772-8E79-3D69D8477DE4, name=root, attrs="RequiredPartition"
start=376064, size=4096, type=52637672-7900-11AA-AA11-00306543ECAC, name=recovery
GPT
mkfs.vfat -F 16 "${loop}p3" >/dev/null
mkfs.btrfs -q "${loop}p5"
mount -t btrfs "${loop}p5" "$work/mnt"
mkdir "$work/mnt"/{proc,sys,dev}
printf 'aurora-root-sentinel\n' > "$work/mnt/sentinel"
umount "$work/mnt"
mount -t vfat "${loop}p3" "$work/mnt"
PYTHONPATH="$repo/tests:$here" python3 - "$loop" "$work" <<'PY'
import json
from pathlib import Path
import sys
import uuid

import aurora_whole_disk as wd
import whole_disk_fixtures as fx

disk, work = sys.argv[1:]
work = Path(work)
gpt = wd.read_gpt(disk)
assert gpt["sector"] == 4096
isc, stub, esp, boot, root, recovery = gpt["parts"]
with open(stub["node"], "wb") as f:
    f.write(fx.container(fx.STUB_VOLUMES))
for part in (isc, boot, recovery):
    with open(part["node"], "wb") as f:
        f.write((part["name"] + "\n").encode())
for name, value in (("aurora,efi-system-partition", esp["uuid"]),
                    ("apfs-preboot-uuid", fx.STUB_GROUP)):
    (work / "guest/chosen" / name).write_bytes(value.encode() + b"\0")
lo = isc["start"] + isc["size"]
record = dict(schema=1, phase="removed", removedPartitionUUID=str(uuid.uuid4()),
              espUUID=esp["uuid"], installationStoreUUID=stub["uuid"],
              freeOffset=lo, freeSize=stub["start"] - lo)
wd.write_atomic(str(work / "mnt" / wd.RECORD),
                dict(record, boot_mode="single_boot", one_shot_initramfs=True))
wd.write_atomic(str(work / "guest/dual.json"),
                dict(record, boot_mode="dual_boot", one_shot_initramfs=False))
for part in gpt["parts"]:
    del part["node"]
(work / "guest/original.json").write_text(json.dumps(gpt["parts"]))
PY
umount "$work/mnt"
delete_loop
cp --sparse=always "$single" "$dual"
loop=$(losetup --find --show --sector-size 4096 --partscan "$dual")
if [[ ! -e /sys/class/block/${loop##*/}/${loop##*/}p3 ]]; then
  partx --add "$loop"
fi
udevadm settle
mount -t vfat "${loop}p3" "$work/mnt"
cp "$work/guest/dual.json" "$work/mnt/aurora/whole-disk/removed.json"
umount "$work/mnt"
delete_loop

# x86 QEMU has no Apple device tree. Supply only the synthetic /chosen path;
# the installed hooks still choose the disk, ESP and root themselves.
prefix=$work/runtime
make -s -C "$here" install PREFIX="$prefix" PYTHON="$(command -v python3)"
sed -i 's# "\$@"$# --chosen /etc/aurora-vm-test/chosen "\$@"#' "$prefix/bin/aurora-whole-disk"
sed -i '2i\if grep -q " /sysroot " /proc/mounts; then exit 2; fi\nprintf "VM: migration hook entered before root mount\\n"' "$prefix/bin/aurora-whole-disk"
cp -as "$dracut_dir" "$work/dracut"
cp -a "$prefix/lib/dracut/modules.d/90aurora-whole-disk" "$work/dracut/modules.d/"

cat > "$work/guest/verify.py" <<'PY'
import json
from pathlib import Path
import re
import subprocess
import sys

sys.path.insert(0, sys.argv[1])
import aurora_whole_disk as wd

case = sys.argv[2]
assert wd.run(["blockdev", "--getpbsz", "/dev/sda"]).strip() == "4096"
gpt = wd.read_gpt("/dev/sda")
assert gpt["sector"] == 4096
original = json.loads(Path("/etc/aurora-vm-test/original.json").read_text())
expected = [dict(p) for p in original]
end = original[4]["start"] + original[4]["size"]
if case != "dual":
    for p, start in zip(expected[1:5], (17, 33, 97, 113)):
        p["start"] = start * 1024**2
    expected[4]["size"] = end - expected[4]["start"]
root = gpt["parts"][4]
rootdev = root["node"]
with open("/proc/mounts") as f:
    assert any(row.split()[:3] == [rootdev, "/sysroot", "btrfs"] for row in f)
assert Path("/sysroot/sentinel").read_text() == "aurora-root-sentinel\n"
assert [{k: v for k, v in p.items() if k != "node"} for p in gpt["parts"]] == expected
superblock = wd.run(["btrfs", "inspect-internal", "dump-super", rootdev])
size = int(re.search(r"^total_bytes\s+(\d+)$", superblock, re.MULTILINE)[1])
assert size == expected[4]["size"], (size, expected[4]["size"])
for p in (gpt["parts"][0], gpt["parts"][3], gpt["parts"][5]):
    with open(p["node"], "rb") as f:
        assert f.readline() == (p["name"] + "\n").encode()
with wd.esp_mounted(gpt["parts"][2]["node"], "/run/aurora-vm-test") as esp:
    removed, claimed = Path(esp) / wd.RECORD, Path(esp) / wd.DONE
    if case == "dual":
        assert removed.read_bytes() == Path("/etc/aurora-vm-test/dual.json").read_bytes()
        assert not claimed.exists()
        marker = "GPT and removal marker unchanged"
    else:
        assert not removed.exists()
        done = json.loads(claimed.read_text())
        assert (done["phase"], done["claimedPartitionUUID"]) == ("claimed", root["uuid"])
        marker = "claimed.json present, removed.json absent"
print(f"VM PASS {case}: 4K sectors; btrfs sentinel intact; size={size}; root end={end}; {marker}")
PY
cat > "$work/99-aurora-vm-verify.sh" <<'SH'
#!/bin/bash
if /usr/bin/python3 -I /etc/aurora-vm-test/verify.py "$(getarg aurora.vm.lib=)" \
  "$(getarg aurora.vm.case=)" >/dev/console 2>&1; then
  sync
  poweroff -f
else
  echo "VM FAIL: post-mount verification" >/dev/console
  poweroff -f
fi
SH
env dracutbasedir="$work/dracut" dracut --force --nostrip --no-hostonly \
  --modules "base rootfs-block kernel-modules aurora-whole-disk" \
  --add-drivers "virtio_pci virtio_scsi sd_mod" --install "poweroff grep" \
  --include "$work/guest" /etc/aurora-vm-test \
  --include "$work/guest/chosen" /etc/aurora-vm-test/chosen \
  --include "$work/99-aurora-vm-verify.sh" /lib/dracut/hooks/pre-pivot/99-aurora-vm-verify.sh \
  "$work/initramfs.img" "$kver" > "$work/dracut.log" 2>&1 || { tail -30 "$work/dracut.log"; exit 1; }

boot_vm() {
  local case=$1 disk=$2 log=$work/$1.log
  timeout 180 qemu-system-x86_64 -accel kvm -cpu host -m 1024 -nodefaults -no-reboot \
    -display none -serial stdio -kernel "$kernel" -initrd "$work/initramfs.img" \
    -append "console=ttyS0 root=/dev/sda5 rootfstype=btrfs ro rd.shell=0 quiet aurora.vm.case=$case aurora.vm.lib=$prefix/lib/aurora-whole-disk" \
    -drive "file=$disk,if=none,id=disk,format=raw" -device virtio-scsi-pci \
    -device scsi-hd,drive=disk,logical_block_size=4096,physical_block_size=4096 \
    > "$log" 2>&1 || { tail -45 "$log"; return 1; }
  if ! grep -q "^VM PASS $case:" "$log" || ! grep -q 'VM: migration hook entered before root mount' "$log"; then
    tail -45 "$log"
    return 1
  fi
  case "$case" in
    single-first)
      for part in 'startup container' 'EFI partition' '/boot partition' 'root partition'; do
        grep -Fq "Moved the $part to byte" "$log" || return 1
      done
      grep -Fq 'Single Boot root migration complete; removal marker cleared.' "$log" || return 1
      ;;
    single-second) grep -Fq 'No removal record; skipping Single Boot migration.' "$log" || return 1 ;;
    dual) grep -Fq 'No Single Boot migration requested; skipping.' "$log" || return 1 ;;
  esac
  grep -E 'VM:|Moved the |Single Boot|VM PASS' "$log" | tr -d '\r'
}
boot_vm single-first "$single"
boot_vm single-second "$single"
boot_vm dual "$dual"
echo "PASS: all three QEMU/KVM boots"
