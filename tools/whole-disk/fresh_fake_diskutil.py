#!/usr/bin/env python3
"""A stand-in for diskutil, newfs_msdos, nvram and bputil on one disk image,
for fresh-install-test.py. Only what aurora-fresh-install calls:

  diskutil list -plist disk0 | info -plist (ID | VOLUME-UUID) | apfs list -plist
           apfs listVolumeGroups -plist | apfs deleteContainer REF | mount VOLUME-UUID
           addPartition PREDECESSOR (apfs LABEL | %EFI% %noformat% | %Linux% %noformat%) BYTES
  newfs_msdos -F 32 -v LABEL [-I ID] /dev/rdisk0sN
  nvram -x -p
  bputil -d -v GROUP

Partition N is GPT entry N. The APFS view (which container holds which
volumes) lives in STATE beside the image. A startup container made by
addPartition holds one volume named LABEL, mounted at once, whose files are
the directory vols/VOLUME-UUID beside STATE; STATE["mounted"] lists the
mounted volumes (a restart of recoveryOS empties it, the files stay).
STATE["crash"], when set to a command word, makes that command do its work
and then exit 137, as if Recovery stopped right after the change; it is then
cleared. STATE["nvram"] is the firmware variables nvram prints ("fail": nvram
fails). STATE["recovery"] is which recoveryOS bputil describes: "system"
(the default; not paired with macOS), "macos" (macOS's own, paired),
"garbled" (output without the fields) or "fail".

usage: fresh_fake_diskutil.py IMAGE STATE (diskutil|newfs_msdos|nvram|bputil) ARGS...
"""

import json
import os
import plistlib
import subprocess
import sys
import uuid

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import aurora_whole_disk as wd  # noqa: E402

SS = 4096
TYPES = {wd.ISC: "Apple_APFS_ISC", wd.APFS: "Apple_APFS", wd.RECOVERY: "Apple_APFS_Recovery",
         wd.EFI: "EFI", wd.LINUX: "Linux Filesystem"}
ADD = {"apfs": wd.APFS, "%EFI%": wd.EFI, "%Linux%": wd.LINUX}
VOLS = {"isc": [("iSCPreboot", "Preboot"), ("xART", "xART"), ("Hardware", "Hardware")],
        "sfr": [("Recovery", "Recovery")],
        "macos": [("Macintosh HD", "System"), ("Data", "Data"), ("Preboot", "Preboot"),
                  ("Recovery", "Recovery"), ("Update", "Update"), ("VM", "VM")]}


def die(msg, code=1):
    sys.stderr.write(msg + "\n")
    sys.exit(code)


def table(image):
    size = os.path.getsize(image)
    io = wd.FileIO(image)
    try:
        return wd.gpt_load(io, SS, size), size
    finally:
        io.close()


def entries(image):
    t, _ = table(image)
    return [(i, wd.entry_info(e)) for i, e in enumerate(t["entries"]) if e[:16] != wd.ZERO_GUID]


def store(image, fn):
    t, _ = table(image)
    ents = fn([bytes(e) for e in t["entries"]], t)
    io = wd.FileIO(image)
    try:
        wd.gpt_store(io, t, ents)
    finally:
        io.close()


def out(obj):
    sys.stdout.buffer.write(plistlib.dumps(obj))


def u5(*parts):
    return str(uuid.uuid5(uuid.NAMESPACE_OID, "/".join(parts))).upper()


def main():
    image, state_path, prog, *args = sys.argv[1:]
    state = json.load(open(state_path))
    parts = entries(image)
    by_id = {f"disk0s{i + 1}": x for i, x in parts}

    def crash(word):
        if state.get("crash") == word:
            state["crash"] = None
            json.dump(state, open(state_path, "w"))
            die("stand-in stopped right after " + word, 137)

    if prog == "newfs_msdos":
        dev = args[-1]
        ident = dev.removeprefix("/dev/r")
        x = by_id.get(ident)
        if not x or x["type"] != wd.EFI:
            die(f"newfs_msdos: {dev} is not an EFI partition here")
        label = args[args.index("-v") + 1]
        vid = args[args.index("-I") + 1] if "-I" in args else None
        size = (x["last"] + 1 - x["first"]) * SS
        tmp = image + ".fat"
        with open(tmp, "wb") as f:
            f.truncate(size)
        cmd = ["mkfs.vfat", "-F", "32", "-n", label, tmp]
        if vid:
            cmd[1:1] = ["-i", vid.removeprefix("0x")]
        subprocess.run(cmd, check=True, capture_output=True)
        fd = os.open(image, os.O_RDWR)
        try:
            with open(tmp, "rb") as f:
                os.pwrite(fd, f.read(), x["first"] * SS)
            os.fsync(fd)
        finally:
            os.close(fd)
        os.unlink(tmp)
        state.setdefault("log", []).append("newfs_msdos " + ident)
        json.dump(state, open(state_path, "w"))
        crash("newfs_msdos")
        return

    kinds = state["kinds"]
    if prog == "nvram":
        if args != ["-x", "-p"] or state.get("nvram") == "fail":
            die("nvram: can't read the firmware variables")
        # Variables are strings in STATE; nvram prints most as data.
        out({k: v.encode() for k, v in (state.get("nvram") or {"boot-args": "-v"}).items()})
        return
    if prog == "bputil":
        mac = [x for x in by_id.values() if kinds.get(x["uuid"]) == "macos"]
        if args[:2] != ["-d", "-v"] or not mac or args[2] != u5("data", mac[0]["uuid"]):
            die(f"bputil: no policy for {args}")
        which = state.get("recovery", "system")
        if which == "fail":
            die("bputil: failed to communicate with the policy service")
        text = {"system": "Current OS environment: one true recoveryOS\n"
                          "OS Type                                       : macOS\n"
                          "OS Pairing Status                             : Not Paired\n",
                "macos": "Current OS environment: one true recoveryOS\n"
                         "OS Type                                       : macOS\n"
                         "OS Pairing Status                             : Paired\n",
                "garbled": "This build of bputil prints something else\n"}[which]
        sys.stdout.write(text)
        return
    labels = state.setdefault("labels", {})
    mounted = state.setdefault("mounted", [])

    def volumes(ident, x):
        kind = kinds.get(x["uuid"])
        if kind == "stub":
            return [{"APFSVolumeUUID": u5(labels[x["uuid"]], x["uuid"]),
                     "Name": labels[x["uuid"]], "Roles": []}]
        return [{"APFSVolumeUUID": u5("data", x["uuid"]) if role == "Data" else u5(name, x["uuid"]),
                 "Name": name, "Roles": [role]} for name, role in VOLS[kind]]

    def files(vid):
        return os.path.join(os.path.dirname(os.path.abspath(state_path)), "vols", vid)

    all_volumes = {v["APFSVolumeUUID"]: v for ident, x in by_id.items() if kinds.get(x["uuid"])
                   for v in volumes(ident, x)}
    if args[:2] == ["list", "-plist"] and args[2:] == ["disk0"]:
        out({"AllDisksAndPartitions": [{
            "DeviceIdentifier": "disk0", "Content": "GUID_partition_scheme",
            "Partitions": [{"DeviceIdentifier": k} for k in sorted(by_id, key=lambda k: by_id[k]["first"])]}]})
    elif args[:2] == ["info", "-plist"]:
        ident = args[2]
        if ident == "disk0":
            out({"DeviceIdentifier": "disk0", "Size": table(image)[1], "Internal": True})
        elif ident in all_volumes:
            out({"VolumeUUID": ident, "DiskUUID": ident, "VolumeName": all_volumes[ident]["Name"],
                 "MountPoint": files(ident) if ident in mounted else ""})
        elif ident in by_id:
            x = by_id[ident]
            out({"DeviceIdentifier": ident, "ParentWholeDisk": "disk0", "DiskUUID": x["uuid"],
                 "Content": TYPES[x["type"]], "PartitionMapPartitionOffset": x["first"] * SS,
                 "Size": (x["last"] + 1 - x["first"]) * SS})
        else:
            die(f"Could not find disk: {ident}")
    elif args[:3] == ["apfs", "list", "-plist"]:
        cs = []
        for ident, x in by_id.items():
            kind = kinds.get(x["uuid"])
            if not kind:
                continue
            vols = volumes(ident, x)
            cs.append({"APFSContainerUUID": u5("c", x["uuid"]), "ContainerReference": "disk" + str(
                10 + int(ident.rsplit("s", 1)[1])), "PhysicalStores": [{"DeviceIdentifier": ident}],
                "Volumes": vols})
        out({"Containers": cs})
    elif args[:3] == ["apfs", "listVolumeGroups", "-plist"]:
        groups = []
        for ident, x in by_id.items():
            if kinds.get(x["uuid"]) == "macos":
                groups.append({"APFSVolumeGroupUUID": u5("data", x["uuid"]), "Volumes": [
                    {"DiskUUID": u5("Macintosh HD", x["uuid"])},
                    {"DiskUUID": u5("data", x["uuid"])}]})
        out({"Containers": [{"VolumeGroups": groups}]})
    elif args[:2] == ["apfs", "deleteContainer"]:
        ref = args[2]
        # A container reference (diskN) or the partition's GPT UUID.
        hit = [x for ident, x in by_id.items() if kinds.get(x["uuid"]) and (
            "disk" + str(10 + int(ident.rsplit("s", 1)[1])) == ref or x["uuid"] == ref.upper())]
        if len(hit) != 1 or kinds[hit[0]["uuid"]] not in ("macos", "stub"):
            die(f"deleteContainer: {ref} is not an APFS container here")
        target = hit[0]["uuid"]
        store(image, lambda ents, t: [bytes(wd.ENTRY) if e[:16] != wd.ZERO_GUID
                                      and wd.entry_info(e)["uuid"] == target else e for e in ents])
        del kinds[target]
        state.setdefault("log", []).append("deleteContainer " + ref)
        json.dump(state, open(state_path, "w"))
        crash("deleteContainer")
    elif args[:1] == ["addPartition"]:
        pred, kind, size = args[1], args[2], int(args[-1])
        if pred not in by_id or kind not in ADD:
            die(f"addPartition: bad arguments {args}")
        start = (by_id[pred]["last"] + 1) * SS
        nxt = [x["first"] * SS for x in by_id.values() if x["first"] * SS >= start]
        if nxt and start + size > min(nxt):
            die("addPartition: not enough free space after " + pred)
        state["n"] = state.get("n", 0) + 1
        uid = u5("new", str(state["n"]))
        t, _ = table(image)
        store(image, lambda ents, _t: wd.gpt_apply(
            ents, SS, [("add", start, size, ADD[kind], args[3] if kind == "apfs" else "", uid)],
            t["primary"]["first"], t["primary"]["last"]))
        if kind == "apfs":
            kinds[uid] = "stub"
            labels[uid] = args[3]
            vid = u5(args[3], uid)
            os.makedirs(files(vid), exist_ok=True)
            mounted.append(vid)
        state.setdefault("log", []).append("addPartition " + kind)
        json.dump(state, open(state_path, "w"))
        crash("addPartition " + kind)
    elif args[:1] == ["mount"] and len(args) == 2:
        if args[1] not in all_volumes:
            die(f"Unable to find disk for {args[1]}")
        if args[1] not in mounted:
            os.makedirs(files(args[1]), exist_ok=True)
            mounted.append(args[1])
    else:
        die(f"diskutil stand-in: unsupported {args}")
    json.dump(state, open(state_path, "w"))


if __name__ == "__main__":
    main()
