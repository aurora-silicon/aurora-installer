#!/usr/bin/python3 -I
# SPDX-License-Identifier: MIT
"""Collect the live Hardware volume's Touch ID keyboard certificate chain.

Use apfuse only for info, walk and cat. Never mount the container or search
unallocated space, snapshots, other volumes or an imported disk image.
"""
import argparse
import json
import os
import pathlib
import re
import stat
import subprocess
import sys
import uuid

REPO = pathlib.Path(__file__).resolve().parents[2]
sys.path.insert(0, str(REPO))
sys.path.insert(0, str(REPO / "tools" / "upgrade"))

from asahi_firmware.touchid_host_chain import (  # noqa: E402
    ChainError, ChainScanner, DCRT, FILENAME, is_chain)
from aurora_owner import ISC_TYPE, parse_apfuse_info  # noqa: E402

CHOSEN = pathlib.Path("/sys/firmware/devicetree/base/chosen")
# LEGACY-ASAHI(2027-02-28): aura before the rename writes only the asahi, name.
CHOSEN_ESP = ("aurora,efi-system-partition", "asahi,efi-system-partition")
RUNNING_BUNDLES = ("/lib/firmware/vendor/apple", "/run/aurora-firmware/vendorfw/apple")
DCRT_PATH = "/" + "/".join(DCRT)


class Refused(Exception):
    """Nothing was written."""


def read_command(*args):
    try:
        return subprocess.run(args, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                              stderr=subprocess.DEVNULL, check=True, timeout=30).stdout
    except (OSError, subprocess.SubprocessError):
        raise Refused(f"{os.path.basename(args[0])} read failed") from None


def unique(items, label):
    if len(items) != 1:
        raise Refused(f"expected one {label}, found {len(items)}")
    return items[0]


def esp_identity(chosen):
    try:
        esp = uuid.UUID(bytes=chosen) if len(chosen) == 16 else uuid.UUID(
            chosen.rstrip(b"\0").decode("ascii"))
    except ValueError:
        raise Refused("invalid boot partition identity") from None
    if not esp.int:
        raise Refused("missing boot partition identity")
    return esp


def chosen_esp():
    """The ESP property the bootloader left in /chosen. A name that is
    absent, unreadable or malformed does not hide the next one."""
    refusal = Refused("missing boot partition identity")
    for name in CHOSEN_ESP:
        try:
            chosen = (CHOSEN / name).read_bytes()
            esp_identity(chosen)
        except OSError:
            continue
        except Refused as e:
            refusal = e
            continue
        return chosen
    raise refusal


def internal_isc(rows, chosen):
    """The bootloader names the ESP. Require its physical internal NVMe
    parent and the unique iBoot System Container on that same disk."""
    esp = esp_identity(chosen)
    boot = unique([r for r in rows if (r.get("partuuid") or "").lower() == str(esp)],
                  "boot partition")
    parent = boot.get("pkname") or ""
    if not re.fullmatch(r"/dev/nvme[0-9]+n[0-9]+", parent):
        raise Refused("boot partition is not on NVMe")
    isc = unique([r for r in rows if r.get("pkname") == parent and
                  (r.get("parttype") or "").lower() == ISC_TYPE], "iBoot System Container")
    device = isc.get("name") or ""
    if not re.fullmatch(re.escape(parent) + r"p[0-9]+", device) or not isc.get("partuuid"):
        raise Refused("invalid container partition identity")
    return device, isc["partuuid"]


def verify_internal(device, sys_block=pathlib.Path("/sys/class/block")):
    # Match aurora-touchid-setup. External NVMe drives can have an ESP too.
    node = (sys_block / os.path.basename(device)).resolve(strict=True)
    platform = next((p for p in node.parents if (p / "subsystem").resolve().name == "platform"
                     and (p / "subsystem").exists()), None)
    if platform is None or (platform / "driver").resolve(strict=True).name != "nvme-apple":
        raise Refused("cannot verify the internal Apple NVMe controller")
    source = os.stat(device)
    number = f"{os.major(source.st_rdev)}:{os.minor(source.st_rdev)}"
    if not stat.S_ISBLK(source.st_mode) or (node / "dev").read_text().strip() != number:
        raise Refused("container partition does not match the internal device")


def live_partition():
    rows = json.loads(read_command("lsblk", "-Jlp", "-o", "NAME,PKNAME,PARTTYPE,PARTUUID"))
    device, partuuid = internal_isc(rows["blockdevices"], chosen_esp())
    verify_internal(device)
    return device, partuuid


def hardware_identity(apfuse):
    device, partuuid = live_partition()
    info = read_command(apfuse, "info", device).decode("utf-8")
    volumes = parse_apfuse_info(info)
    if len(volumes) != info.count("\nvolume slot ") or any(not v.role for v in volumes):
        raise Refused("incomplete APFS volume inventory")
    hardware = unique([v for v in volumes if v.role.split("(")[0] == "hardware"],
                      "Hardware role on the internal container")
    if hardware.name != "Hardware" or not hardware.uuid or hardware.encrypted is not False:
        raise Refused("invalid Hardware volume identity")
    xid = unique(re.findall(r"^  xid +([0-9]+)$", info, re.M), "container checkpoint")
    return device, partuuid, xid, hardware.slot, hardware.uuid


def regular_files(listing):
    """Use the same file, depth and byte limits as the native installer."""
    total = 0
    seen = set()
    for row in listing.decode("utf-8").splitlines():
        fields = row.split("\t")
        if len(fields) != 12 or fields[1] not in ("f", "d", "l") or not fields[6].isdecimal():
            raise Refused("invalid Hardware inventory record")
        path = fields[0]
        parts = path.split("/")
        if (not path.startswith("/") or any(p in ("", ".", "..") for p in parts[1:])
                or path in seen or "\ufffd" in path or "\0" in path):
            raise Refused("invalid or duplicate Hardware path")
        seen.add(path)
        if len(seen) > 20000 or len(parts) - 2 > 16:
            raise Refused("Hardware inventory exceeded scan limits")
        size = int(fields[6])
        if fields[1] == "f" and 0 < size <= 1 << 20:
            total += size
            if total > 128 << 20:
                raise Refused("Hardware inventory exceeded the byte limit")
            yield path, size


def collect(apfuse="apfuse"):
    before = hardware_identity(apfuse)
    device, _, _, slot, volume_uuid = before
    pin = (f"--volume={slot}", f"--volume_uuid={volume_uuid}")
    listing = read_command(apfuse, "walk", device, *pin, "--no-content", "--no-xattrs")
    files = list(regular_files(listing))

    def cat(path, size):
        data = read_command(apfuse, "cat", path, device, *pin)
        if len(data) != size:
            raise Refused("Hardware file length changed")
        return data

    # macOS keeps the chain at a fixed path. Search the volume only without it.
    chain, sizes = None, dict(files)
    if DCRT_PATH in sizes:
        data = cat(DCRT_PATH, sizes[DCRT_PATH])
        chain = data if is_chain(data) else None
    if chain is None:
        scanner = ChainScanner()
        for path, size in files:
            scanner.add(cat(path, size))
        chain = scanner.result()
    if hardware_identity(apfuse) != before:
        raise Refused("Hardware source changed during collection")
    return chain


def default_output(roots=RUNNING_BUNDLES):
    name = os.path.basename(FILENAME)
    for root in roots:
        if os.path.isdir(root):
            return os.path.join(root, name)
    return os.path.join(roots[0], name)


def write(path, data, force=False):
    """Atomically writes data, mode 0644 (root:root when run as root).
    Returns False when the same chain is already there. A different
    existing chain is kept unless force."""
    if not is_chain(data):
        raise Refused("refusing to write something that is not a host certificate chain")
    try:
        fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_CLOEXEC)
    except FileNotFoundError:
        fd = None
    except OSError as e:
        raise Refused(f"{path}: {e.strerror}")
    if fd is not None:
        with os.fdopen(fd, "rb") as f:
            if not stat.S_ISREG(os.fstat(f.fileno()).st_mode):
                raise Refused(f"{path} is not a regular file")
            existing = f.read(64 << 10)
        if existing == data:
            return False
        if not force:
            raise Refused(f"{path} holds a different file; pass --force to replace it")
    directory = os.path.dirname(path) or "."
    os.makedirs(directory, mode=0o755, exist_ok=True)
    tmp = os.path.join(directory, f".{os.path.basename(path)}.{os.getpid()}.tmp")
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW | os.O_CLOEXEC, 0o600)
    try:
        with os.fdopen(fd, "wb") as f:
            f.write(data)
            f.flush()
            os.fchmod(f.fileno(), 0o644)
            if os.geteuid() == 0:
                os.fchown(f.fileno(), 0, 0)
            os.fsync(f.fileno())
        os.replace(tmp, path)
    except BaseException:
        try:
            os.unlink(tmp)
        except FileNotFoundError:
            pass
        raise
    dfd = os.open(directory, os.O_RDONLY | os.O_DIRECTORY | os.O_CLOEXEC)
    try:
        os.fsync(dfd)
    finally:
        os.close(dfd)
    return True


def main(argv=None):
    ap = argparse.ArgumentParser(
        prog="stac_host_chain",
        description="Read this Mac's Touch ID keyboard host certificate chain from its "
                    "iBoot System Container (read-only) and write it for the kernel.")
    ap.add_argument("--apfuse", default="apfuse", help="path to Aurora's apfuse reader")
    ap.add_argument("-o", "--output", help=f"output file (default: {default_output()})")
    ap.add_argument("--force", action="store_true", help="replace a different existing chain")
    ap.add_argument("--check", action="store_true", help="find the chain, write nothing")
    a = ap.parse_args(argv)
    try:
        chain = collect(a.apfuse)
    except (ChainError, Refused, OSError, ValueError, KeyError) as e:
        reason = str(e) if isinstance(e, (ChainError, Refused)) else "unreadable source metadata"
        print(f"stac_host_chain: {reason}", file=sys.stderr)
        return 1
    if chain is None:
        print("stac_host_chain: no Touch ID keyboard host certificate chain on the live Hardware volume",
              file=sys.stderr)
        return 2
    if a.check:
        print(f"Found a host certificate chain ({len(chain)} bytes); nothing written")
        return 0
    output = a.output or default_output()
    try:
        changed = write(output, chain, force=a.force)
    except (Refused, OSError) as e:
        reason = str(e) if isinstance(e, Refused) else "output write failed"
        print(f"stac_host_chain: {reason}", file=sys.stderr)
        return 1
    print(f"{output}: {'written' if changed else 'already holds this chain'} ({len(chain)} bytes)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
