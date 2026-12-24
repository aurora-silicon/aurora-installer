#!/usr/bin/env python3
"""Replays the fresh payload/ESP/Recovery finalize stage on a disk image.

Runs the disk stage and startup-container fill, then
aurora-fresh-payload with a synthetic release payload and metadata. Checks
the ESP files, signed app inventory, Stage 1 fill and Mach-O object, the
InstallData manifest/configuration, idempotence, and payload/metadata pin
refusals.

usage: fresh-payload-test.py PAYLOAD_TOOL STARTUP_TOOL DISK_STAGE_TOOL OWNER_TOOL WORKDIR
"""

import errno
import hashlib
import importlib.util
import json
import os
import plistlib
import struct
import subprocess
import sys
import uuid
import zipfile

HERE = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location("fit", os.path.join(HERE, "fresh-image-test.py"))
fit = importlib.util.module_from_spec(spec)
spec.loader.exec_module(fit)
spec = importlib.util.spec_from_file_location("fsi", os.path.join(HERE, "fresh-install-test.py"))
fsi = importlib.util.module_from_spec(spec)
spec.loader.exec_module(fsi)
spec = importlib.util.spec_from_file_location("fst", os.path.join(HERE, "fresh-startup-test.py"))
fst = importlib.util.module_from_spec(spec)
spec.loader.exec_module(fst)
wd = fit.wd
SS = fit.SS

BASE = 0xFFFFFE0007004000


def fail(msg):
    print("FAIL:", msg)
    sys.exit(1)


def le32(value):
    return struct.pack("<I", value)


def le64(value):
    return struct.pack("<Q", value)


def name16(name):
    return name.encode().ljust(16, b"\0")


def segment(name, offset, size):
    return (
        le32(0x19) + le32(72) + name16(name)
        + le64(BASE + offset) + le64(size) + le64(offset) + le64(size)
        + le32(1) + le32(1) + le32(0) + le32(0)
    )


def synthetic_stage1():
    raw = bytearray(b"stage1-head")
    raw += b"AURORA-S1-CFG01\0" + le32(1) + bytes(236) + bytes(4)
    raw += bytes(0x1000 - 8 - len(raw))
    raw += b"STACKBOT"
    assert len(raw) == 0x1000
    return bytes(raw)


def macho_object(raw):
    code = 0x10000
    info = code + len(raw)
    data = info + 0x4000
    linkedit = data + 0x4000
    registers = [0] * 34
    registers[16] = BASE + code
    registers[32] = BASE + 0x10800
    thread = (
        le32(5) + le32(16 + 34 * 8) + le32(6) + le32(0x44)
        + b"".join(le64(v) for v in registers)
    )
    commands = [
        segment("__TEXT", 0, 0x10000),
        segment("__TEXT_EXEC", code, len(raw)),
        segment("__PRELINK_INFO", data, 0x4000),
        segment("__LINKEDIT", linkedit, 0x4000),
        thread,
    ]
    payload = b"".join(commands)
    header = (
        le32(0xFEEDFACF) + le32(0x0100000C) + le32(0xC0000002) + le32(12)
        + le32(len(commands)) + le32(len(payload)) + le32(0) + le32(0)
    )
    body = bytearray(linkedit + 0x4000)
    body[:len(header) + len(payload)] = header + payload
    body[code:code + len(raw)] = raw
    return bytes(body)


def make_payload(d, boot_bytes, root_bytes):
    raw = synthetic_stage1()
    obj = macho_object(raw)
    app_info = plistlib.dumps({
        "CFBundleExecutable": "OmarchyRecovery",
        "CFBundleDisplayName": "Aurora Installer",
        "CFBundleIdentifier": "org.aurora.recovery",
        "CFBundlePackageType": "APPL",
        "OmarchyRecoveryBuildMode": "recovery",
        "OmarchyRecoveryDataLayout": "external-install-data-v1",
    })
    executable = b"#!/bin/sh\nexit 0\n"
    app_files = {
        "Contents/Info.plist": app_info,
        "Contents/MacOS/OmarchyRecovery": executable,
    }
    manifest = {
        "schema": 1,
        "buildMode": "recovery",
        "files": {
            name: {"bytes": len(data), "sha256": hashlib.sha256(data).hexdigest()}
            for name, data in app_files.items()
        },
    }
    members = {
        "boot.img": boot_bytes,
        "root.img": root_bytes,
        "aurora-volume.icns": b"ICNS-test-icon",
        "esp/aurora/stage1.bin": raw,
        "esp/aurora/stage1.macho": obj,
        "esp/m1n1/boot.bin": b"standard-stage2",
        "esp/m1n1/boot-j700.bin": b"j700-stage2",
        "esp/EFI/BOOT/BOOTAA64.EFI": b"MZ" + b"efi",
        "esp/aurora/recovery/omarchy-recovery-app.json": json.dumps(
            manifest, sort_keys=True, separators=(",", ":")).encode(),
    }
    for name, data in app_files.items():
        members["esp/aurora/recovery/Aurora Installer.app/" + name] = data
    meta = {
        "os_list": [{
            "omarchy_target": "apple-silicon-full-os",
            "name": "Aurora Test",
            "package": "payload.zip",
            "icon": "aurora-volume.icns",
            "layout_kind": "alarm-btrfs-v1",
            "installation_profile": "omarchy-hyprland",
            "recovery_gui": "omarchy-native-v1",
            "boot_object": "aura.bin",
            "next_object": "m1n1/boot.bin",
            "partitions": [
                {"name": "EFI", "type": "EFI", "size": "500M", "format": "fat",
                 "source": "esp", "copy_firmware": True, "copy_installer_data": True,
                 "volume_id": "0x4f4d5801"},
                {"name": "Boot", "type": "Linux", "size": "1G", "image": "boot.img"},
                {"name": "Root", "type": "Linux", "size": "30G", "image": "root.img",
                 "expand": True},
            ],
            "aurora_stage1": {
                "kind": "common-raw-v1", "qualified_machines": {"j700ap": ["27.2"]}},
            "aurora_stage2": {
                "kind": "board-file-v1",
                "board_members": {"j700ap": "esp/m1n1/boot-j700.bin"}},
            "aurora_macho_boot": {
                "kind": "padded-ctxr-v1",
                "stage1_member": "esp/aurora/stage1.macho",
                "confined_members": [],
            },
        }]
    }
    payload_path = os.path.join(d, "payload.zip")
    with zipfile.ZipFile(payload_path, "w", compression=zipfile.ZIP_DEFLATED) as archive:
        for name in sorted(members):
            archive.writestr(name, members[name])
    # Include the exact member bytes for the app manifest with no trailing newline.
    meta_path = os.path.join(d, "installer-data.json")
    with open(meta_path, "w") as f:
        json.dump(meta, f, sort_keys=True, separators=(",", ":"))
    return payload_path, meta_path, raw, obj


def pin(path):
    data = open(path, "rb").read()
    return {"source": path, "size": len(data), "sha256": hashlib.sha256(data).hexdigest()}


def run_payload(tool, d, request, vendorfw_dir=None, chip=0x8103):
    """Runs the payload stage on a Mac whose own chip is `chip`."""
    path = os.path.join(d, "payload-request.json")
    with open(path, "w") as f:
        json.dump(request, f)
    hardware = os.path.join(d, "payload-hardware.json")
    with open(hardware, "w") as f:
        json.dump({"chipID": chip, "boardID": 0, "compatible": ["J700AP", "apple,j700"]}, f)
    cmd = [tool, "--request", path, "--test-tools", os.path.join(d, "tools"),
           "--test-hardware", hardware]
    if vendorfw_dir is not None:
        cmd.extend(["--vendorfw-dir", vendorfw_dir])
    return subprocess.run(cmd, capture_output=True, text=True, timeout=600)


def check_preflight(disk_stage, d, disk, req, startup_req, payload_path, meta_path):
    """The disk stage checks every later stage's inputs and this Mac's
    identity, read-only, before it deletes macOS; then it runs."""
    tools = os.path.join(d, "tools")
    listing = plistlib.loads(subprocess.run(
        [os.path.join(tools, "diskutil"), "apfs", "list", "-plist"],
        capture_output=True, check=True).stdout)
    isc = next(v["APFSVolumeUUID"] for c in listing["Containers"] for v in c["Volumes"]
               if v["Name"] == "iSCPreboot")
    sfr = os.path.join(d, "vols", isc, "SFR/current")
    os.makedirs(sfr, exist_ok=True)

    def firmware(version):
        with open(os.path.join(sfr, "SystemVersion.plist"), "wb") as f:
            plistlib.dump({"ProductVersion": version}, f)

    hardware = {"chipID": startup_req["chipID"], "boardID": startup_req["boardID"],
                "compatible": [startup_req["deviceClass"].upper(), "J700AP", "AppleARM"]}
    payload_req = {**req, "disk": "disk0", "payload": pin(payload_path),
                   "metadata": pin(meta_path), "deviceIdentifier": "apple,j700",
                   "firmware": "27.2", "allowCustomBootArguments": True}

    def run(label, needle, startup=startup_req, payload=payload_req, hw=hardware,
            sfr_version="27.2", give=True, vendor=True):
        firmware(sfr_version)
        paths = {}
        for name, value in (("startup", startup), ("payload", payload), ("hardware", hw)):
            paths[name] = os.path.join(d, f"preflight-{name}.json")
            json.dump(value, open(paths[name], "w"))
        extra = ["--test-hardware", paths["hardware"]]
        if vendor:
            extra += ["--vendorfw-dir", vendorfw_dir]
        if give:
            extra += ["--startup-request", paths["startup"],
                      "--payload-request", paths["payload"]]
        before = disk.pread(0, 8 * fsi.SS)
        p = fsi.install(disk_stage, d, disk, phrase=fst.PHRASE, preflight=extra)
        if needle is None:
            if p.returncode or "Preflight passed" not in p.stdout:
                fail(f"{label}: {p.returncode}: {p.stdout}\n{p.stderr}")
            return
        if p.returncode != 2 or needle not in p.stderr or fst.state(d).get("log") \
                or disk.pread(0, 8 * fsi.SS) != before or "Nothing was changed" not in p.stderr:
            fail(f"{label}: {p.returncode}: {p.stdout}\n{p.stderr}")

    vendorfw_dir = os.path.join(d, "vendorfw")
    os.makedirs(vendorfw_dir, exist_ok=True)
    open(os.path.join(vendorfw_dir, "firmware.tar"), "wb").write(b"tar")
    open(os.path.join(vendorfw_dir, "firmware.cpio"), "wb").write(b"cpio")
    open(os.path.join(vendorfw_dir, "manifest.txt"), "wb").write(b"manifest\n")
    run("no later-stage requests", "weren’t given", give=False)
    run("no vendor firmware", "vendor firmware", vendor=False)
    run("payload with another digest", "pinned SHA-256",
        payload=dict(payload_req, payload=dict(payload_req["payload"], sha256="0" * 64)))
    run("metadata with another digest", "metadata",
        payload=dict(payload_req, metadata=dict(payload_req["metadata"], sha256="0" * 64)))
    run("payload pinning another root image", "another root image",
        payload=dict(payload_req, root=payload_req["boot"]))
    run("restore image that isn't there", "",
        startup=dict(startup_req, image=os.path.join(d, "missing.ipsw")))
    run("restore identity for another build", "",
        startup=dict(startup_req, manifestSHA256="0" * 64))
    run("another chip", "chip", hw=dict(hardware, chipID=hardware["chipID"] + 1))
    run("another board", "board", hw=dict(hardware, boardID=hardware["boardID"] + 1))
    run("another device", "apple,j700",
        hw=dict(hardware, compatible=[startup_req["deviceClass"].upper()]))
    run("another system firmware", "system firmware", sfr_version="26.0")
    run("unqualified release firmware", "", payload=dict(payload_req, firmware="26.0"),
        sfr_version="26.0")
    run("all inputs usable", None)


FAKE_DSCL = r"""#!/usr/bin/env python3
# dscl -f DB localonly ...: user and group records as plists under DB, a
# password only ever read from standard input, never from a terminal.
import hashlib, os, plistlib, sys, uuid
try:
    os.open("/dev/tty", os.O_RDWR)
    sys.exit("dscl: has a controlling terminal")
except OSError:
    pass
args = sys.argv[1:]
assert args[0] == "-f" and args[2] == "localonly", args
db, rest = args[1], args[3:]


def path(entry):
    kind, name = entry.split("/")[-2:]
    return os.path.join(db, kind.lower(), name + ".plist")


def load(entry):
    try:
        return plistlib.load(open(path(entry), "rb"))
    except FileNotFoundError:
        return None


def save(entry, record):
    os.makedirs(os.path.dirname(path(entry)), exist_ok=True)
    plistlib.dump(record, open(path(entry), "wb"))


KEYS = {"UniqueID": "uid", "PrimaryGroupID": "gid", "RealName": "realname",
        "NFSHomeDirectory": "home", "UserShell": "shell",
        "AuthenticationAuthority": "authentication_authority",
        "GroupMembership": "users", "GroupMembers": "groupmembers"}
digest = lambda secret: hashlib.sha256(secret).digest()
if not rest:
    lines = sys.stdin.buffer.read().split(b"\n")
    name = lines[1].decode().split()[1]
    print("Password:")
    record = load("Users/" + name) or {}
    if record.get("ShadowHashData") != [digest(lines[2])]:
        print("Authentication for node /Local/Target failed. (-14090, eDSAuthFailed)")
    print("Goodbye")
elif rest[0] == "-list":
    # A new database's node isn't registered yet the first times it's asked.
    racing = os.path.join(os.path.dirname(sys.argv[0]), "dscl-node-races")
    left = int(open(racing).read() or 0) if os.path.exists(racing) else 0
    if left:
        open(racing, "w").write(str(left - 1))
        print("<dscl_cmd> DS Error: -14009 (eDSUnknownNodeName)")
        sys.exit(56)
elif rest[0] == "-create":
    record = load(rest[1])
    if record is None:
        record = {"name": [rest[1].rsplit("/", 1)[1]]}
        if "/Users/" in rest[1]:
            record["generateduid"] = [str(uuid.uuid4()).upper()]
    record[KEYS[rest[2]]] = [rest[3]]
    save(rest[1], record)
elif rest[0] == "-merge":
    record = load(rest[1])
    values = record.setdefault(KEYS[rest[2]], [])
    if rest[3] not in values:
        values.append(rest[3])
    save(rest[1], record)
elif rest[0] == "-delete":
    record = load(rest[1])
    record[KEYS[rest[2]]] = [v for v in record.get(KEYS[rest[2]], []) if v != rest[3]]
    save(rest[1], record)
elif rest[0] == "-passwd":
    if os.path.exists(os.path.join(os.path.dirname(sys.argv[0]), "dscl-stops")):
        sys.exit(1)
    record = load(rest[1])
    record["ShadowHashData"] = [digest(sys.stdin.buffer.read().split(b"\n")[0])]
    save(rest[1], record)
elif rest[0] == "-read":
    record = load(rest[1])
    print("AuthenticationAuthority: " + " ".join(record.get("authentication_authority", [])))
else:
    sys.exit(f"dscl: {rest}")
"""

FAKE_BLESS = r"""#!/usr/bin/env python3
# bless: the startup selection is the file `boot-volume`. With `bless-grants`
# present, --setBoot --user makes that account an APFS volume owner.
import json, os, plistlib, sys
here = os.path.dirname(sys.argv[0])
args = sys.argv[1:]
selection = os.path.join(here, "boot-volume")
if args[:1] == ["--getBoot"]:
    sys.stdout.buffer.write(plistlib.dumps({"Boot Volume": open(selection).read()}))
    sys.exit(0)
with open(os.path.join(here, "bless-log"), "a") as log:
    log.write(" ".join(args) + "\n")
if "--user" not in args:
    # Only the earlier selection is ever put back without an owner.
    open(selection, "w").write(open(os.path.join(here, "previous-boot")).read())
    sys.exit(0)
secret = sys.stdin.readline().rstrip("\n")
if "--device" not in args:
    # By mount point: only an existing owner can select the installation.
    if not os.path.exists(os.path.join(here, "bless-grants")) or secret != "@PASSWORD@" \
            or args[args.index("--mount") + 1] != "@SYSTEMPATH@":
        sys.exit(1)
    open(selection, "w").write("@SYSTEM@")
    sys.exit(0)
# The stand-in diskutil knows volumes by UUID: the System volume's.
assert args[args.index("--device") + 1].startswith("/dev/disk"), args
open(selection, "w").write("@SYSTEM@")
if os.path.exists(os.path.join(here, "bless-grants")):
    name = args[args.index("--user") + 1]
    record = plistlib.load(open(os.path.join("@DB@", "users", name + ".plist"), "rb"))
    state = json.load(open("@STATE@"))
    state["users"] = [{"APFSCryptoUserUUID": record["generateduid"][0],
                       "APFSCryptoUserType": "LocalOpenDirectory", "VolumeOwner": True}]
    state["passphrase"] = secret
    json.dump(state, open("@STATE@", "w"))
"""

FAKE_SEP = r"""#!/usr/bin/env python3
# sep-credential: the native first Secure Access Token stand-in. Writes the
# token into the target node and a local policy marker for bputil -d -v.
import os, plistlib, sys
here = os.path.dirname(sys.argv[0])
node, username, uid = sys.argv[1], sys.argv[2], sys.argv[3]
secret = sys.stdin.buffer.read()
if os.path.exists(os.path.join(here, "sep-fails")):
    print("SEP stand-in failed")
    sys.exit(1)
with open(os.path.join(here, "sep-log"), "a") as log:
    log.write(node + " " + username + " " + uid + "\n")
plistlib.dump({"SecureAccessToken": b"native-token"},
              open(os.path.join(node, "secureaccesstoken.plist"), "wb"))
open(os.path.join(here, "local-policy"), "w").write(
    "Current local policy:\nOS Type                                       : macOS\n")
"""

FAKE_POLICY = r"""#!/usr/bin/env python3
# bputil and kmutil for enrollment. `policy` (or `local-policy` after the
# first owner) is what bputil -d -v reports.
import os, struct, sys
here = os.path.dirname(sys.argv[0])
name = os.path.basename(sys.argv[0])
args = sys.argv[1:]
if name == "bputil" and args[:2] == ["-d", "-v"]:
    for name2 in ("policy", "local-policy"):
        path = os.path.join(here, name2)
        if os.path.exists(path):
            sys.stdout.write(open(path).read())
            sys.exit(0)
    print("Can't get local policy for Volume Group UUID %s" %
          (args[2] if len(args) > 2 else ""))
    sys.exit(1)
if name == "kmutil" and args[:2] == ["configure-boot", "--help"]:
    print("usage: kmutil configure-boot [--compress]")
    sys.exit(0)
if name == "kmutil" and args[:1] == ["inspect"]:
    data = open(args[args.index("-B") + 1], "rb").read()
    count, offset = struct.unpack_from("<I", data, 16)[0], 32
    for _ in range(count):
        command, size = struct.unpack_from("<II", data, offset)
        if command == 0x19 and data[offset + 8:offset + 24].rstrip(b"\0") == b"__TEXT_EXEC":
            vmsize, fileoff = struct.unpack_from("<QQ", data, offset + 32)
            print("kcbz: 0")
            print("kcrz: %d" % (fileoff + vmsize + int(
                os.path.exists(os.path.join(here, "kmutil-differs")))))
        offset += size
    sys.exit(0)
# Owner-authorized: the stand-in for the pseudo-terminal passes the user as
# arguments and the password on standard input.
secret = sys.stdin.readline().rstrip("\n")
staged = args[args.index("-c") + 1] if "-c" in args else None
with open(os.path.join(here, "policy-log"), "a") as log:
    log.write(name + " " + " ".join(args) + (" staged" if staged and os.path.isfile(staged) else "") + "\n")
if name == "bputil":
    # `bputil-unpaired` holds how many more runs fail with a pairing error.
    unpaired = os.path.join(here, "bputil-unpaired")
    left = int(open(unpaired).read() or 0) if os.path.exists(unpaired) else 0
    if left:
        open(unpaired, "w").write(str(left - 1))
        print("Failed to create local policy: pairing (17)")
        sys.exit(17)
sys.exit(0 if secret == "@PASSWORD@" else 1)
"""


def check_owner(owner, d, tools, request, vols, system, stage1_object):
    """The first owner: a phased account that a retry completes, a refused
    handoff that puts the startup selection back, native Preboot metadata
    that is never made up, and enrollment gated on root, the paired
    recoveryOS, this Mac's chip and the installation's own configuration."""
    password = "correct horse battery staple"
    data = os.path.join(d, "vols", vols["Data"]["uuid"])
    preboot = os.path.join(d, "vols", vols["Preboot"]["uuid"])
    db = os.path.join(data, "private/var/db/dslocal/nodes/Default")
    state_path = os.path.join(d, "state.json")
    for name, text in (("dscl", FAKE_DSCL), ("bless", FAKE_BLESS), ("bputil", FAKE_POLICY),
                       ("kmutil", FAKE_POLICY), ("sep-credential", FAKE_SEP)):
        path = os.path.join(tools, name)
        if os.path.lexists(path):
            os.unlink(path)
        open(path, "w").write(text.replace("@DB@", db).replace("@STATE@", state_path)
                              .replace("@PASSWORD@", password)
                              .replace("@SYSTEM@", vols["System"]["uuid"])
                              .replace("@SYSTEMPATH@", system))
        os.chmod(path, 0o700)

    def put(name, text):
        open(os.path.join(tools, name), "w").write(text)

    def log(name):
        path = os.path.join(tools, name)
        return open(path).read().splitlines() if os.path.exists(path) else []

    for name in ("sep-log", "sep-fails", "local-policy", "policy"):
        path = os.path.join(tools, name)
        if os.path.exists(path):
            os.unlink(path)
    local_owner_policy = (
        "Current local policy:\n"
        "OS Type                                       : macOS\n"
        "Current OS environment: one true recoveryOS\n"
        "OS Pairing Status                             : Paired\n")
    group = vols["System"]["group"].upper()
    lpnh = "5B03" * 24
    rpnh = "077E" * 24
    pre_owner_policy = (
        "Current local policy:\n"
        "OS environment:\n"
        "OS Type                                       : one true recoveryOS\n"
        "OS Pairing Status                             : Not Paired\n"
        "Local Policy Nonce Hash                 (lpnh): " + lpnh + "\n"
        "Remote Policy Nonce Hash                (rpnh): " + rpnh + "\n"
        "Recovery OS Policy Nonce Hash           (ronh): " + "43D4" * 24 + "\n"
        "\n"
        "Local policy:\n"
        "Pairing Integrity                             : Valid\n"
        "Signature Type                                : BAA\n"
        "Volume Group UUID                       (vuid): " + group + "\n"
        "KEK Group UUID                          (kuid): 00000000-0000-0000-0000-000000000000\n"
        "Local Policy Nonce Hash                 (lpnh): " + lpnh + "\n"
        "Remote Policy Nonce Hash                (rpnh): " + rpnh + "\n")

    listing = plistlib.loads(subprocess.run(
        [os.path.join(tools, "diskutil"), "apfs", "list", "-plist"],
        capture_output=True, check=True).stdout)
    previous = next(v["APFSVolumeUUID"] for c in listing["Containers"] for v in c["Volumes"]
                    if v["Name"] == "iSCPreboot")
    put("boot-volume", previous)
    put("previous-boot", previous)
    owner_req = dict(request, username="aurora_owner")
    owner_req_path = os.path.join(d, "owner-request.json")
    json.dump(owner_req, open(owner_req_path, "w"))
    hardware_path = os.path.join(d, "owner-hardware.json")

    def hardware(chip=0x8103, compatible=("J700AP", "apple,j700")):
        json.dump({"chipID": chip, "boardID": 0, "compatible": list(compatible)},
                  open(hardware_path, "w"))

    def run(command, secret=password, accept=True):
        extra = ["--accept-recovery-lockout"] if command == "prepare" and accept else []
        return subprocess.run(
            [owner, command, "--request", owner_req_path, "--test-tools", tools,
             "--test-hardware", hardware_path, *extra],
            input=secret + "\n", capture_output=True, text=True, timeout=120)

    def record():
        return json.load(open(os.path.join(
            data, "private/var/db/omarchy-recovery-account/state.json")))

    hardware()
    # The first owner must be prepared in the new startup container's paired
    # Recovery: in System Recovery the booted group is not the target, so the
    # first-owner policy would be written for the wrong group.
    p = run("prepare")
    if p.returncode != 2 or "paired Recovery" not in p.stderr \
            or "could not confirm" not in p.stderr \
            or os.path.exists(os.path.join(db, "users")) and os.listdir(os.path.join(db, "users")) \
            or os.path.exists(os.path.join(tools, "sep-log")) \
            or os.path.exists(os.path.join(tools, "bless-log")):
        fail(f"owner prepare without a target policy: {p.returncode} {p.stderr}")
    put("policy", "Current OS environment: ordinary recoveryOS\n"
                  "OS Pairing Status                             : Paired\n")
    p = run("prepare")
    if p.returncode != 2 or "paired Recovery" not in p.stderr \
            or "power button" not in p.stderr \
            or os.path.exists(os.path.join(db, "users")) and os.listdir(os.path.join(db, "users")) \
            or os.path.exists(os.path.join(tools, "sep-log")) \
            or os.path.exists(os.path.join(tools, "bless-log")):
        fail(f"owner prepare outside the paired Recovery: {p.returncode} {p.stderr}")
    # Before any KEK group exists, bputil in the target's own 1TR still says
    # Not Paired; the pre-owner proof must name this group, match both
    # nonces, carry a valid Local policy and have no KEK group yet.
    put("policy", pre_owner_policy.replace(
        group, "11111111-2222-4333-8444-555555555555", 1))
    p = run("prepare")
    if p.returncode != 2 or "paired Recovery" not in p.stderr \
            or os.path.exists(os.path.join(db, "users")) and os.listdir(os.path.join(db, "users")) \
            or os.path.exists(os.path.join(tools, "sep-log")) \
            or os.path.exists(os.path.join(tools, "bless-log")):
        fail(f"owner prepare with a policy for another group: {p.returncode} {p.stderr}")
    put("policy", pre_owner_policy)
    # On a real Mac the account left Recovery with no Terminal, so prepare
    # does nothing unless that risk is accepted.
    p = run("prepare", accept=False)
    if p.returncode != 2 or "--accept-recovery-lockout" not in p.stderr \
            or os.path.exists(os.path.join(db, "users")) and os.listdir(os.path.join(db, "users")) \
            or os.path.exists(os.path.join(tools, "sep-log")) \
            or os.path.exists(os.path.join(tools, "bless-log")):
        fail(f"owner prepare without accepting the lockout: {p.returncode} {p.stderr}")
    # A failed encryption request refuses before creating the account or
    # attempting the first token.
    disk_state = json.load(open(state_path))
    disk_state["encryptVolumeFails"] = True
    json.dump(disk_state, open(state_path, "w"))
    p = run("keybag")
    if p.returncode != 2 or "couldn’t be encrypted" not in p.stderr \
            or os.path.exists(os.path.join(db, "users")) and os.listdir(os.path.join(db, "users")) \
            or os.path.exists(os.path.join(tools, "sep-log")) \
            or os.path.exists(os.path.join(tools, "bless-log")):
        fail(f"owner keybag after a failed Data encryption: {p.returncode} {p.stderr}")
    p = run("prepare")
    if p.returncode != 2 or "couldn’t be encrypted" not in p.stderr \
            or os.path.exists(os.path.join(db, "users")) and os.listdir(os.path.join(db, "users")) \
            or os.path.exists(os.path.join(tools, "sep-log")) \
            or os.path.exists(os.path.join(tools, "bless-log")):
        fail(f"owner prepare after a failed Data encryption: {p.returncode} {p.stderr}")
    disk_state = json.load(open(state_path))
    disk_state.pop("encryptVolumeFails", None)
    json.dump(disk_state, open(state_path, "w"))
    # The keybag command runs in System Recovery, before the paired reboot:
    # it creates only the keybag, and a second run does not request another.
    put("policy", "Current OS environment: ordinary recoveryOS\n"
                  "OS Pairing Status                             : Not Paired\n")
    p = run("keybag")
    disk_state = json.load(open(state_path))
    data_volume = next(v for vs in disk_state["stubVolumes"].values() for v in vs
                       if v["uuid"] == vols["Data"]["uuid"])
    if p.returncode or "Enabled APFS encryption" not in p.stdout \
            or not data_volume.get("encryption") \
            or os.path.exists(os.path.join(db, "users")) and os.listdir(os.path.join(db, "users")) \
            or os.path.exists(os.path.join(tools, "sep-log")) \
            or os.path.exists(os.path.join(tools, "bless-log")) \
            or os.path.exists(os.path.join(data, "Aurora/Recovery/State/fresh-owner.json")):
        fail(f"owner keybag: {p.returncode} {p.stdout} {p.stderr}")
    p = run("keybag")
    disk_state = json.load(open(state_path))
    if p.returncode or not p.stdout or len(
            [x for x in disk_state.get("log", []) if x.startswith("encryptVolume ")]) != 1:
        fail(f"owner keybag rerun: {p.returncode} {p.stdout} {p.stderr}")
    put("policy", pre_owner_policy)
    # A first attempt that stops before the password is set leaves a user
    # record; the retry completes it instead of taking it as an account.
    put("dscl-stops", "")
    put("dscl-node-races", "3")
    p = run("prepare")
    if open(os.path.join(tools, "dscl-node-races")).read() != "0":
        fail(f"owner prepare gave up on a new database's node: {p.returncode} {p.stderr}")
    # recoveryOS has no firmlinks: the System volume's var paths lead to Data.
    for link in ("var", "private/var"):
        if os.path.realpath(os.path.join(system, link)) != os.path.realpath(
                os.path.join(data, "private/var")):
            fail(f"System {link} doesn't lead to the Data volume's private/var")
    user = os.path.join(db, "users/aurora_owner.plist")
    if p.returncode != 2 or not os.path.isfile(user) or record()["phase"] != "creating" \
            or "ShadowHashData" in plistlib.load(open(user, "rb")) \
            or os.path.exists(os.path.join(tools, "sep-log")):
        fail(f"owner prepare stopped early: {p.returncode} {p.stdout} {p.stderr}")
    os.unlink(os.path.join(tools, "dscl-stops"))
    # A failed first-owner token handoff refuses before any ownership change.
    put("sep-fails", "")
    p = run("prepare")
    if p.returncode != 2 or "Secure Access Token" not in p.stderr \
            or os.path.exists(os.path.join(tools, "sep-log")) \
            or os.path.exists(os.path.join(tools, "bless-log")) \
            or os.path.exists(os.path.join(db, "secureaccesstoken.plist")) \
            or record()["phase"] != "prepared":
        fail(f"owner prepare without a first token: {p.returncode} {p.stdout} {p.stderr}")
    disk_state = json.load(open(state_path))
    data_volume = next(v for vs in disk_state["stubVolumes"].values() for v in vs
                       if v["uuid"] == vols["Data"]["uuid"])
    if not data_volume.get("encryption") \
            or len([x for x in disk_state.get("log", [])
                    if x.startswith("encryptVolume ")]) != 1:
        fail("owner prepare didn't use the Data volume keybag before the first token")
    os.unlink(os.path.join(tools, "sep-fails"))
    p = run("prepare")
    if p.returncode != 2 or "no existing APFS volume owner" not in p.stderr \
            or "earlier startup selection was put back" not in p.stderr:
        fail(f"owner prepare refusal: {p.returncode} {p.stdout} {p.stderr}")
    if len(log("sep-log")) != 1 or not os.path.isfile(
            os.path.join(db, "secureaccesstoken.plist")) \
            or not os.path.isfile(os.path.join(tools, "local-policy")):
        fail(f"owner prepare didn't create the first token and policy: {log('sep-log')}")
    made = plistlib.load(open(user, "rb"))
    saved = record()
    if saved["phase"] != "awaiting-ownership" or saved["generatedUID"] != made["generateduid"][0] \
            or not made.get("ShadowHashData") or made["gid"] != ["20"] \
            or ";DisabledTags;SecureToken" in made.get("authentication_authority", []):
        fail(f"owner account after retry: {saved} {made}")
    admin = plistlib.load(open(os.path.join(db, "groups/admin.plist"), "rb"))
    if admin["users"] != ["aurora_owner"] or admin["groupmembers"] != made["generateduid"]:
        fail(f"admin membership: {admin}")
    if open(os.path.join(tools, "boot-volume")).read() != previous \
            or not any("--stdinpass" in line for line in log("bless-log")) \
            or any(password in line for line in log("bless-log")):
        fail(f"startup selection after a refused handoff: {log('bless-log')}")
    if not os.path.isfile(os.path.join(system, "Aurora/Recovery/account-target.json")):
        fail("owner prepare did not write its account pointer")
    p = run("prepare", secret="another password")
    if p.returncode != 2 or "did not verify" not in p.stderr \
            or len(log("sep-log")) != 1:
        fail(f"owner prepare with another password: {p.returncode} {p.stderr}")
    put("policy", local_owner_policy)
    p = run("enroll")
    if p.returncode != 2 or log("policy-log"):
        fail(f"enroll without an owner: {p.returncode} {p.stderr}")

    # Own 1TR before ownership still reports Not Paired; bless grants
    # ownership, but Preboot has no native metadata for the owner: nothing
    # is made up, and the run refuses.
    put("policy", pre_owner_policy)
    put("bless-grants", "")
    metadata = os.path.join(preboot, vols["System"]["group"], "var/db")
    p = run("prepare")
    if p.returncode != 2 or "has not been generated" not in p.stderr \
            or os.path.exists(os.path.join(metadata, "AdminUserRecoveryInfo.plist")) \
            or record()["phase"] == "finalized" \
            or len(log("sep-log")) != 1:
        fail(f"owner prepare without Preboot metadata: {p.returncode} {p.stdout} {p.stderr}")
    put("policy", local_owner_policy)
    uid = made["generateduid"][0]
    if ";SecureToken;" not in plistlib.load(open(user, "rb"))["authentication_authority"] \
            or not record()["tokenReconciled"]:
        fail("the Secure Token wasn't recorded once APFS accepted the password")
    os.makedirs(metadata, exist_ok=True)
    for name, value in (("AdminUserRecoveryInfo.plist", {"aurora_owner": {"GeneratedUID": uid}}),
                        ("AllUsersInfo.plist", {uid: {"name": "aurora_owner"}}),
                        ("CryptoUserInfo.plist", {"users": [uid]})):
        plistlib.dump(value, open(os.path.join(metadata, name), "wb"))
    # Without a LocalPolicy the firmware boots recoveryOS, not this install.
    # The pairing report alone is not a LocalPolicy.
    put("policy", "Current OS environment: one true recoveryOS\n"
                  "OS Pairing Status                             : Paired\n")
    os.unlink(os.path.join(tools, "local-policy"))
    p = run("prepare")
    if p.returncode != 2 or "no local boot policy" not in p.stderr \
            or record()["phase"] == "finalized":
        fail(f"owner prepare without a local policy: {p.returncode} {p.stdout} {p.stderr}")
    put("policy", local_owner_policy)
    # Another startup disk is selected when the owner is finalized: the
    # installation is selected with the owner's authorization, then read back.
    put("boot-volume", previous)
    os.unlink(os.path.join(tools, "bless-log"))
    token = {"SecureAccessToken": b"native-token"}
    p = run("prepare")
    if p.returncode or record()["phase"] != "finalized" or plistlib.load(open(
            os.path.join(metadata, "secureaccesstoken.plist"), "rb")) != token \
            or len(log("sep-log")) != 1:
        fail(f"owner prepare: {p.returncode} {p.stdout} {p.stderr}")
    if open(os.path.join(tools, "boot-volume")).read() != vols["System"]["uuid"] \
            or log("bless-log") != [f"--mount {system} --setBoot --user aurora_owner --stdinpass"]:
        fail(f"owner prepare left another startup disk selected: {log('bless-log')}")
    p = run("prepare")
    if p.returncode or len(log("sep-log")) != 1:
        fail(f"owner prepare rerun: {p.returncode} {p.stdout} {p.stderr}")
    # A restart leaves the encrypted Data volume locked; the right password
    # unlocks it before mounting, and a wrong one refuses without mounting.
    disk_state = json.load(open(state_path))
    data_volume = next(v for vs in disk_state["stubVolumes"].values() for v in vs
                       if v["uuid"] == vols["Data"]["uuid"])
    data_volume["locked"] = True
    disk_state["mounted"] = []
    json.dump(disk_state, open(state_path, "w"))
    p = run("prepare", secret="another password")
    if p.returncode != 2 or "didn’t unlock" not in p.stderr \
            or record()["phase"] != "finalized" \
            or json.load(open(state_path))["mounted"]:
        fail(f"owner prepare with a locked Data volume and another password: {p.returncode} {p.stderr}")
    p = run("prepare")
    disk_state = json.load(open(state_path))
    if p.returncode or "Unlocked the startup container’s encrypted Data volume" not in p.stdout \
            or next(v for vs in disk_state["stubVolumes"].values() for v in vs
                    if v["uuid"] == vols["Data"]["uuid"]).get("locked") \
            or len(log("sep-log")) != 1:
        fail(f"owner prepare didn't unlock the encrypted Data volume: {p.returncode} {p.stdout} {p.stderr}")

    # Enrollment. Each refusal runs neither bputil -nc nor kmutil configure-boot.
    paired = ("Current OS environment: one true recoveryOS\n"
              "OS Pairing Status                             : Paired\n")
    marker = os.path.join(system, ".IAPhysicalMedia")
    marked = open(marker, "rb").read()
    staged = os.path.join(system, "Aurora/Recovery/State/fresh-stage1.macho")
    receipt = os.path.join(system, "Aurora/Recovery/State/installation.json")

    def refused(label, needle):
        p = run("enroll")
        if p.returncode != 2 or needle not in p.stderr or log("policy-log") \
                or os.path.exists(staged) or os.path.exists(receipt) \
                or not os.path.exists(marker):
            fail(f"enroll, {label}: {p.returncode} {p.stdout} {p.stderr} {log('policy-log')}")

    put("policy", paired.replace(": Paired", ": Not Paired"))
    refused("another installation's Recovery", "paired Recovery")
    put("policy", paired.replace("one true recoveryOS", "ordinary recoveryOS"))
    refused("ordinary Recovery", "power button")
    put("policy", "something else\n")
    refused("unreadable policy", "verify the recovery environment")
    put("policy", paired)
    hardware(chip=0x8132)
    refused("a chip that needs the other boot object", "chip")
    hardware(compatible=("J999AP", "apple,j999"))
    refused("another device", "apple,j700")
    hardware()
    put("kmutil-differs", "")
    refused("kmutil deriving another layout", "not enrolled")
    os.unlink(os.path.join(tools, "kmutil-differs"))
    p = run("enroll", secret="another password")
    if p.returncode != 2 or "bputil" not in p.stderr or os.path.exists(staged) \
            or os.path.exists(receipt):
        fail(f"enroll with another password: {p.returncode} {p.stderr}")
    os.unlink(os.path.join(tools, "policy-log"))
    # bputil refuses for pairing (17) with another startup disk selected: the
    # installation is selected and bputil tried once more; when that fails
    # too, the earlier selection is put back and nothing is enrolled.
    put("boot-volume", previous)
    put("bputil-unpaired", "2")
    os.unlink(os.path.join(tools, "bless-log"))
    p = run("enroll")
    if p.returncode != 2 or "pairing 17" not in p.stderr or os.path.exists(receipt) \
            or open(os.path.join(tools, "boot-volume")).read() != previous \
            or len(log("bless-log")) != 2 or any("kmutil" in line for line in log("policy-log")):
        fail(f"enroll, unpaired twice: {p.returncode} {p.stderr} {log('bless-log')}")
    # Paired once selected: the second bputil run is the one that counts.
    put("bputil-unpaired", "1")
    os.unlink(os.path.join(tools, "bless-log"))
    os.unlink(os.path.join(tools, "policy-log"))
    json.dump(dict(owner_req, allowCustomBootArguments=False, executeWindow=True),
              open(owner_req_path, "w"))
    p = run("enroll")
    group = vols["System"]["group"].upper()
    calls = log("policy-log")
    if open(os.path.join(tools, "boot-volume")).read() != vols["System"]["uuid"] \
            or log("bless-log") != [f"--mount {system} --setBoot --user aurora_owner --stdinpass"]:
        fail(f"enroll didn't select the installation after a pairing error: {log('bless-log')}")
    if p.returncode or calls != [
            f"bputil -nca -v {group} --test-user aurora_owner",
            f"bputil -nca -v {group} --test-user aurora_owner",
            f"kmutil configure-boot -c {staged} -v {system} --test-user aurora_owner staged"]:
        fail(f"enroll: {p.returncode} {p.stdout} {p.stderr} {calls}")
    done = json.load(open(receipt))
    if done["mode"] != "macho-standard" or done["stage2Path"] != "m1n1/boot.bin" \
            or done["stage1SHA256"] != hashlib.sha256(stage1_object).hexdigest() \
            or os.path.exists(staged) or os.path.exists(marker) \
            or open(os.path.join(system, "IAPhysicalMedia-disabled.plist"), "rb").read() != marked \
            or password in p.stdout + p.stderr:
        fail(f"after enroll: {done} {p.stdout}")
    p = run("enroll")
    if p.returncode or "already enrolled" not in p.stdout or log("policy-log") != calls:
        fail(f"enroll rerun: {p.returncode} {p.stdout} {p.stderr}")

    # A restart into the paired recoveryOS mounts the volumes elsewhere.
    # `diskutil rename` leaves Data at the installation's name, so links made
    # then lead back into the System volume once it is mounted there; enroll
    # points them at the Data volume again before it uses them.
    volumes = os.path.join(d, "vols")

    def mounted_as(names):
        # Each volume's files move to the named mount point; the path this
        # test knows them by stays, as a link to it.
        s = json.load(open(state_path))
        s["mountPoints"] = {}
        for role in ("System", "Data"):
            known = os.path.join(volumes, vols[role]["uuid"])
            os.rename(os.path.realpath(known), os.path.join(volumes, "moving-" + role))
            if os.path.islink(known):
                os.unlink(known)
        for role in ("System", "Data"):
            known = os.path.join(volumes, vols[role]["uuid"])
            if role in names:
                os.rename(os.path.join(volumes, "moving-" + role),
                          os.path.join(volumes, names[role]))
                os.symlink(names[role], known)
                s["mountPoints"][vols[role]["uuid"]] = os.path.join(volumes, names[role])
            else:
                os.rename(os.path.join(volumes, "moving-" + role), known)
        json.dump(s, open(state_path, "w"))

    def links():
        return [os.readlink(os.path.join(system, link)) for link in ("var", "private/var")]

    # The installation as it was before it was enrolled.
    os.unlink(receipt)
    os.rename(os.path.join(system, "IAPhysicalMedia-disabled.plist"), marker)
    put("policy", local_owner_policy)
    mounted_as({"Data": "Aurora", "System": "Aurora 1"})
    p = run("prepare")
    if p.returncode or links() != ["../Aurora/private/var", "../../Aurora/private/var"]:
        fail(f"owner prepare before Data is remounted: {p.returncode} {p.stderr} {links()}")
    mounted_as({"System": "Aurora", "Data": "Aurora - Data"})
    try:
        os.stat(os.path.join(system, "private/var"))
        fail("the stale System account link doesn't loop after a restart")
    except OSError as error:
        if error.errno != errno.ELOOP:
            raise
    os.unlink(os.path.join(tools, "policy-log"))
    p = run("enroll")
    if p.returncode or not os.path.exists(receipt) \
            or links() != ["../Aurora - Data/private/var", "../../Aurora - Data/private/var"] \
            or any(os.path.realpath(os.path.join(system, link)) != os.path.realpath(
                os.path.join(data, "private/var")) for link in ("var", "private/var")):
        fail(f"enroll after a restart: {p.returncode} {p.stdout} {p.stderr} {links()}")
    mounted_as({})


def main():
    payload_tool, startup, disk_stage, owner, workdir = sys.argv[1:6]
    os.makedirs(workdir, exist_ok=True)
    d, disk = fsi.setup(workdir, "payload", fit.table_bytes("j473"))
    # Small deterministic boot/root images, with the exact pins in the request.
    boot_data, boot_sha = fit.payload("boot.img", 1 << 20)
    root_data, root_sha = fit.payload("root.img", 1 << 20)
    req_path = os.path.join(d, "request.json")
    req = json.load(open(req_path))
    for role, data, digest in (("boot", boot_data, boot_sha), ("root", root_data, root_sha)):
        path = os.path.join(d, role + ".img")
        open(path, "wb").write(data)
        req[role] = {"source": path, "size": len(data), "sha256": digest}
    json.dump(req, open(req_path, "w"))
    startup_req = fst.startup_request(d)
    payload_path, meta_path, raw, obj = make_payload(d, boot_data, root_data)
    check_preflight(disk_stage, d, disk, req, startup_req, payload_path, meta_path)
    p = fst.run_startup(startup, d, startup_req)
    if p.returncode:
        fail(f"startup fill: {p.returncode}: {p.stdout}\n{p.stderr}")
    tools = os.path.join(d, "tools")
    codesign = os.path.join(tools, "codesign")
    open(codesign, "w").write("#!/bin/sh\nexit 0\n")
    os.chmod(codesign, 0o700)
    payload_pin = pin(payload_path)
    meta_pin = pin(meta_path)
    request = {
        **req,
        "disk": "disk0",
        "payload": payload_pin,
        "metadata": meta_pin,
        "deviceIdentifier": "apple,j700",
        "firmware": "27.2",
        "executeWindow": False,
        "allowCustomBootArguments": True,
    }
    vendorfw_dir = os.path.join(d, "vendorfw")
    os.makedirs(os.path.join(vendorfw_dir, "u-boot/asmedia"), exist_ok=True)
    open(os.path.join(vendorfw_dir, "firmware.tar"), "wb").write(b"tar")
    open(os.path.join(vendorfw_dir, "firmware.cpio"), "wb").write(b"cpio")
    open(os.path.join(vendorfw_dir, "manifest.txt"), "wb").write(b"manifest\n")
    open(os.path.join(vendorfw_dir, "u-boot/asmedia/asm2214a-apple.bin"), "wb").write(b"uboot")
    p = run_payload(payload_tool, d, request)
    if p.returncode != 2 or "--vendorfw-dir" not in p.stderr:
        fail(f"missing vendorfw-dir refusal: {p.returncode} {p.stdout}\n{p.stderr}")
    # Firmware updates add an Update volume to a filled startup container,
    # which then has macOS's System-plus-Update shape. The stages after the
    # disk stage still plan the disk, on their journal's word.
    late = fst.state(d)
    stub = next(u for u, kind in late["kinds"].items() if kind == "stub")
    late["stubVolumes"][stub].append(
        {"uuid": "0D0C0B0A-0908-4706-8504-030201000F0E", "name": "Update", "roles": ["Update"],
         "group": None})
    json.dump(late, open(os.path.join(d, "state.json"), "w"))
    # The boot object is this Mac's chip's, whatever the request says.
    before = fst.state(d).get("log")
    for label, bad, chip in (
            ("a request for the other boot object", dict(request, executeWindow=True), 0x8103),
            ("a request naming another chip", dict(request, chipID=0x8132), 0x8103),
            ("a chip that needs the other boot object", request, 0x8132)):
        p = run_payload(payload_tool, d, bad, vendorfw_dir=vendorfw_dir, chip=chip)
        if p.returncode != 2 or "another chip or boot object" not in p.stderr \
                or fst.state(d).get("log") != before:
            fail(f"{label}: {p.returncode} {p.stdout}\n{p.stderr}")
    silent = {k: v for k, v in request.items() if k != "executeWindow"}
    p = run_payload(payload_tool, d, silent, vendorfw_dir=vendorfw_dir)
    if p.returncode:
        fail(f"payload stage: {p.returncode}\n{p.stdout}\n{p.stderr}")
    state = fst.state(d)
    stub = next(u for u, kind in state["kinds"].items() if kind == "stub")
    vols = {v["roles"][0]: v for v in state["stubVolumes"][stub]}
    # Locate the ESP volume uuid from the fake diskutil state through its entry.
    entries = disk.entries()
    esp_entry = sorted(entries, key=lambda e: e[1]["first"])[2][1]
    esp_root = os.path.join(d, "esp", esp_entry["uuid"])

    def read_esp(rel):
        return open(os.path.join(esp_root, rel), "rb").read()

    if read_esp("m1n1/boot.bin") != b"j700-stage2":
        fail("selected board Stage 2 wasn't written to ESP m1n1/boot.bin")
    if read_esp("EFI/BOOT/BOOTAA64.EFI") != b"MZefi":
        fail("EFI payload missing")
    if read_esp("vendorfw/firmware.tar") != b"tar" or read_esp("vendorfw/manifest.txt") != b"manifest\n":
        fail("ESP vendor firmware missing")
    system = os.path.join(d, "vols", vols["System"]["uuid"])

    def read_sys(rel):
        return open(os.path.join(system, rel), "rb").read()

    if read_sys(".VolumeIcon.icns") != b"ICNS-test-icon":
        fail("System icon differs")
    app = os.path.join(system, "Aurora Installer.app")
    if not os.path.isfile(os.path.join(app, "Contents/MacOS/OmarchyRecovery")):
        fail("Recovery executable missing")
    if os.stat(os.path.join(app, "Contents/MacOS/OmarchyRecovery")).st_mode & 0o111 == 0:
        fail("Recovery executable is not executable")
    filled_raw = read_sys("Finish Installation.app/Contents/Resources/boot.bin")
    if filled_raw == raw or b"m1n1/boot.bin" not in filled_raw:
        fail("Stage 1 was not filled with the ESP and Stage 2 path")
    filled_obj = read_sys("Finish Installation.app/Contents/Resources/boot.macho")
    if filled_obj == obj or len(filled_obj) != len(obj):
        fail("Mach-O Stage 1 object was not filled")
    install = os.path.join(system, "Aurora/Recovery/InstallData")
    config = json.load(open(os.path.join(install, "install-config.json")))
    if (config.get("schema") != 2 or config.get("bootMode") != "macho-standard"
            or config.get("stage2Path") != "m1n1/boot.bin"
            or config.get("bootstrap", "missing") is not None
            or config.get("allowCustomBootArguments") is not True):
        fail(f"install-config.json invalid: {config}")
    if config.get("groupUUID") != vols["Data"]["group"].upper():
        fail("install-config group differs")
    if config.get("systemUUID") != vols["System"]["uuid"].upper():
        fail("install-config System UUID differs")
    manifest = json.load(open(os.path.join(install, "AuraPayloads/manifest.json")))
    required = {"raw/aura-raw.bin", "raw/boot.bin", "macho/aura-boot.macho",
                "vendorfw/firmware.tar", "vendorfw/firmware.cpio",
                "vendorfw/manifest.txt"}
    if manifest.get("schema") != 2 or manifest.get("defaultMode") != "macho-standard" \
            or not required.issubset(manifest.get("files", {})) \
            or manifest.get("nestedVirtualization") is not False:
        fail(f"AuraPayloads manifest invalid: {manifest}")
    if open(os.path.join(install, "AuraPayloads/raw/boot.bin"), "rb").read() != b"j700-stage2":
        fail("raw/boot.bin differs")
    if open(os.path.join(install, "AuraPayloads/raw/aura-raw.bin"), "rb").read() != filled_raw:
        fail("raw/aura-raw.bin differs")
    journal = json.load(open(os.path.join(
        d, "vols", vols["Data"]["uuid"], "Aurora/Recovery/State/fresh-payload.json")))
    if journal.get("complete") is not True:
        fail("payload journal not complete")
    before = state["log"]
    p = run_payload(payload_tool, d, request, vendorfw_dir=vendorfw_dir)
    if p.returncode or state["log"] != before:
        fail(f"second payload run: {p.returncode} {p.stdout}\n{p.stderr}")
    bad = dict(request, payload=dict(payload_pin, sha256="0" * 64))
    p = run_payload(payload_tool, d, bad, vendorfw_dir=vendorfw_dir)
    if p.returncode != 2 or "pinned SHA-256" not in p.stderr:
        fail(f"wrong payload pin: {p.returncode} {p.stderr}")
    bad = dict(request, metadata=dict(meta_pin, sha256="0" * 64))
    p = run_payload(payload_tool, d, bad, vendorfw_dir=vendorfw_dir)
    if p.returncode != 2 or "metadata" not in p.stderr:
        fail(f"wrong metadata pin: {p.returncode} {p.stderr}")
    check_owner(owner, d, tools, request, vols, system, filled_obj)
    print("fresh-payload-test: PASS")
    print("  ESP files, signed Recovery app, Stage 1/Mach-O fill, InstallData config/manifest,")
    print("  idempotent rerun, pin refusals, phased first-owner account with retry, startup selection")
    print("  put back after a refused handoff, native Preboot metadata, and gated enrollment verified.")


if __name__ == "__main__":
    main()
