#!/bin/bash
# Installs Windows from a payload onto a disk image in a virtual machine, using
# the installer's own code for the setup partition, and starts the result.
#
#   test-e2e.sh CHECK PAYLOAD.zip installer_data.json WINDOWS.iso EDITION OUTPUT
#   test-e2e.sh --disk DISK.img OUTPUT
#
# The second form installs from a disk the engine itself partitioned: run
# WindowsDiskImageTests with AURORA_WINDOWS_DISK_TEST set to a folder holding
# payload.zip (with a windows/winpe/shutdown.tag file), installer_data.json and
# windows.iso, then pass that folder's disk.img.
#
# CHECK is the built WindowsSetupCheck. Needs QEMU (hvf) and about 45 GB free.
# Nothing here opens a real disk. The VM has no Apple hardware: this proves the
# installation and that Windows reaches its first page, not that drivers work.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd -P)
made=
if [[ $1 == "--disk" ]]; then
  made=$2 output=$3
else
  check=$1 payload=$2 metadata=$3 image=$4 edition=$5 output=$6
fi
share=$(dirname "$(dirname "$(command -v qemu-system-aarch64)")")/share/qemu
mkdir -p "$output"
output=$(cd "$output" && pwd -P)
read -r offset setup windows < <(python3 -I "$here/test-disk.py" ids)

# The same payload, but setup shuts the machine down instead of restarting.
[[ -n $made ]] || python3 -I - "$payload" "$output/$(basename "$payload")" <<'PY'
import sys
import zipfile

with zipfile.ZipFile(sys.argv[1]) as source, zipfile.ZipFile(sys.argv[2], "w") as target:
    for item in source.infolist():
        target.writestr(item, source.read(item))
    target.writestr("windows/winpe/shutdown.tag", "test\n")
PY

# start NAME SECONDS DISK: runs until the machine stops or the time is up, and
# leaves NAME.png either way it was still running.
start() {
  local name=$1 seconds=$2 disk=$3 waited=0 pid
  cp "$share/edk2-arm-vars.fd" "$output/vars.fd"
  chmod u+w "$output/vars.fd"
  rm -f "$output/monitor" "$output/pid"
  qemu-system-aarch64 -M virt -accel hvf -cpu host -smp 4 -m 4096 \
    -drive "if=pflash,format=raw,readonly=on,file=$share/edk2-aarch64-code.fd" \
    -drive "if=pflash,format=raw,file=$output/vars.fd" \
    -device ramfb -device qemu-xhci -device usb-kbd -device usb-tablet \
    -drive "id=ssd,if=none,format=raw,file=$disk" \
    -device nvme,drive=ssd,serial=E2E,logical_block_size=4096,physical_block_size=4096 \
    -nic none -display none -monitor "unix:$output/monitor,server,nowait" \
    -daemonize -pidfile "$output/pid"
  pid=$(cat "$output/pid")
  while kill -0 "$pid" 2>/dev/null && (( waited < seconds )); do
    sleep 5
    waited=$(( waited + 5 ))
  done
  if kill -0 "$pid" 2>/dev/null; then
    (printf 'screendump %s\n' "$output/$name.ppm"; sleep 2) | nc -U "$output/monitor" >/dev/null
    sips -s format png "$output/$name.ppm" --out "$output/$name.png" >/dev/null
    kill "$pid"
    while kill -0 "$pid" 2>/dev/null; do sleep 1; done
    echo "$name: still running after ${waited}s"
  else
    echo "$name: stopped by itself after ${waited}s"
  fi
}

# log DISK: setup's own log, read from the disk image.
log() {
  local device part folder
  device=$(hdiutil attach -nomount -readonly -imagekey diskimage-class=CRawDiskImage \
    -blocksize 4096 "$1" 2>/dev/null | awk 'NR == 1 { print $1 }')
  # By name: partitions are numbered by when they were made.
  part=$(diskutil list "$device" | awk '/ WINSETUP / { print $NF }')
  diskutil mount readOnly "$part" >/dev/null
  folder=$(diskutil info -plist "$part" | plutil -extract MountPoint raw -)
  tr -d '\r' < "$folder/aurora/setup.log" || true
  diskutil unmount "$part" >/dev/null
  hdiutil detach -quiet "$device"
}

expect() {
  local name=$1 text=$2
  log "$output/disk.img" > "$output/$name.log"
  grep -qF "$text" "$output/$name.log" || { echo "FAILED $name: no \"$text\""; exit 1; }
  echo "ok $name"
}

if [[ -n $made ]]; then
  cp -c "$made" "$output/disk.img" 2>/dev/null || cp "$made" "$output/disk.img"
  start install 1500 "$output/disk.img"
  expect install "Done. Restarting into Windows"
  start welcome "${WELCOME_SECONDS:-240}" "$output/disk.img"
  echo "Look at $output/welcome.png: it must show Windows' first welcome page."
  exit 0
fi

"$check" write "$output/$(basename "$payload")" "$metadata" "$image" "$edition" "$offset" \
  "$setup" "$windows" "$output/setup.img"

echo "== a Windows partition with something on it is refused"
truncate -s 600m "$output/other.img" 2>/dev/null || mkfile -n 600m "$output/other.img"
device=$(hdiutil attach -nomount -imagekey diskimage-class=CRawDiskImage -blocksize 4096 \
  "$output/other.img" 2>/dev/null | awk 'NR == 1 { print $1 }')
newfs_msdos -F 32 -c 1 -v SOMEBODY "$device" >/dev/null
hdiutil detach -quiet "$device"
python3 -I "$here/test-disk.py" make "$output/disk.img" "$output/setup.img" "$output/other.img"
start refused 300 "$output/disk.img"
expect refused "STOPPED: The Windows partition is not empty."

echo "== an interrupted installation starts over"
python3 -I "$here/test-disk.py" make "$output/disk.img" "$output/setup.img"
start interrupted 45 "$output/disk.img"
start install 1500 "$output/disk.img"
expect install "Done. Restarting into Windows"

echo "== Windows starts by itself"
start welcome "${WELCOME_SECONDS:-240}" "$output/disk.img"
rm -f "$output"/{vars.fd,monitor,pid,other.img} "$output"/*.ppm
echo "Look at $output/welcome.png: it must show Windows' first welcome page."
