#!/usr/bin/env python3
"""Replays the startup-container fill stage on a disk image.

Runs the Recovery disk stage on the J473 factory image, then
aurora-fresh-startup with fresh_fake_diskutil.py playing diskutil and the
RestoreImageStubPlan `ok.zip` fixture as the pinned restore image. Checks the
APFS volume graph, every file receipt read back from the volumes, the durable
journal, a second run, a restart after each volume command, refusal to adopt a
mutated container without its journal, a wrong image pin, and the fail-closed
first-owner check.

usage: fresh-startup-test.py STARTUP_TOOL DISK_STAGE_TOOL OWNER_TOOL WORKDIR
"""

import hashlib
import importlib.util
import json
import os
import shutil
import stat
import subprocess
import sys
import zipfile

HERE = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location("fit", os.path.join(HERE, "fresh-image-test.py"))
fit = importlib.util.module_from_spec(spec)
spec.loader.exec_module(fit)
spec = importlib.util.spec_from_file_location("fsi", os.path.join(HERE, "fresh-install-test.py"))
fsi = importlib.util.module_from_spec(spec)
spec.loader.exec_module(fsi)
wd = fit.wd
SS = fit.SS

RECOVERY = os.path.normpath(os.path.join(HERE, "..", "..", "macOS", "Recovery"))
PLAN = os.path.join(RECOVERY, "Tests", "Fixtures", "RestoreImageStubPlan")
FILES = os.path.join(RECOVERY, "Tests", "Fixtures", "RestoreImageStubFiles")
OKZIP = os.path.join(PLAN, "ok.zip")
PHRASE = "remove macos and all its data"


def fail(msg):
    print("FAIL:", msg)
    sys.exit(1)


def state(d):
    return json.load(open(os.path.join(d, "state.json")))


def run_disk_stage(disk_stage, d, disk):
    p = subprocess.run(
        [disk_stage, "--request", os.path.join(d, "request.json"),
         "--journal", os.path.join(d, "journal.json"),
         "--test-tools", os.path.join(d, "tools"), "--test-image", disk.path,
         "--test-skip-preflight"],
        input=PHRASE + "\n", capture_output=True, text=True, timeout=600)
    if p.returncode:
        fail(f"disk stage: {p.returncode}: {p.stdout}\n{p.stderr}")


def startup_request(d):
    expected = json.load(open(os.path.join(PLAN, "expected.json")))
    with zipfile.ZipFile(OKZIP) as z:
        manifest = z.read("BuildManifest.plist")
    return {
        **fit.REQUEST,
        "disk": "disk0",
        "productVersion": expected["version"],
        "deviceClass": expected["device_class"],
        "boardID": expected["board"],
        "chipID": expected["chip"],
        "sourceBytes": os.path.getsize(OKZIP),
        "manifestSHA256": hashlib.sha256(manifest).hexdigest(),
        "build": expected["build"],
        "image": OKZIP,
    }


def run_startup(tool, d, request, journal=None, extra=()):
    rpath = os.path.join(d, "startup-request.json")
    json.dump(request, open(rpath, "w"))
    j = journal or os.path.join(d, "startup-journal.json")
    return subprocess.run(
        [tool, "--request", rpath, "--journal", j,
         "--test-tools", os.path.join(d, "tools"), *extra],
        capture_output=True, text=True, timeout=600)


def restart(d, keep_durable=True):
    j = os.path.join(d, "startup-journal.json")
    if os.path.exists(j):
        os.unlink(j)
    s = state(d)
    s["mounted"] = []
    json.dump(s, open(os.path.join(d, "state.json"), "w"))
    if not keep_durable:
        for root, _, names in os.walk(os.path.join(d, "vols")):
            for name in names:
                if name == "fresh-startup.json":
                    os.unlink(os.path.join(root, name))


def volumes_of(d):
    s = state(d)
    stub = next(u for u, kind in s["kinds"].items() if kind == "stub")
    return s, stub, s["stubVolumes"][stub]


def role_map(vols):
    return {v["roles"][0] if v["roles"] else "initial": v for v in vols}


def check_ready(d, label):
    s, stub, vols = volumes_of(d)
    roles = role_map(vols)
    if set(roles) != {"System", "Data", "Preboot", "Recovery"}:
        fail(f"{label}: roles {set(roles)}")
    data, system = roles["Data"], roles["System"]
    if data["name"] != "Aurora - Data" or system["name"] != "Aurora":
        fail(f"{label}: names {data['name']} / {system['name']}")
    if not data.get("group") or data["group"] != system.get("group"):
        fail(f"{label}: group {data.get('group')} / {system.get('group')}")
    if roles["Preboot"].get("group") or roles["Recovery"].get("group"):
        fail(f"{label}: Preboot/Recovery grouped")
    if len({v["uuid"] for v in vols}) != 4 or len({v["device"] for v in vols}) != 4:
        fail(f"{label}: volume UUIDs or devices are not distinct")
    journal_path = os.path.join(d, "vols", data["uuid"], "Aurora/Recovery/State/fresh-startup.json")
    if not os.path.exists(journal_path):
        fail(f"{label}: durable startup journal is missing at {journal_path}")
    journal = json.load(open(journal_path))
    if journal.get("complete") is not True or journal.get("phase") != 5:
        fail(f"{label}: journal not complete: {journal.get('phase')} {journal.get('complete')}")
    if journal.get("groupUUID") != data["group"]:
        fail(f"{label}: journal group differs")
    if journal.get("volumes") != {
            "System": system["uuid"], "Data": data["uuid"],
            "Preboot": roles["Preboot"]["uuid"], "Recovery": roles["Recovery"]["uuid"]}:
        fail(f"{label}: journal volumes differ")
    working = os.path.join(d, "startup-journal.json")
    if os.path.exists(working) and json.load(open(working)) != journal:
        fail(f"{label}: working and durable journals differ")
    roots = {role: os.path.join(d, "vols", roles[role]["uuid"]) for role in roles}
    checked = 0
    for receipt in (journal.get("files") or []) + (journal.get("systemFiles") or []):
        role = receipt["role"]
        path = os.path.join(roots[role], receipt["path"])
        if receipt.get("linkTarget") is not None:
            if os.readlink(path) != receipt["linkTarget"]:
                fail(f"{label}: link {path} differs")
            target = receipt["linkTarget"]
            if receipt["bytes"] != len(target.encode()) or \
                    receipt["sha256"] != hashlib.sha256(target.encode()).hexdigest():
                fail(f"{label}: link receipt {path} differs")
        else:
            if not os.path.isfile(path):
                fail(f"{label}: missing {path}")
            data_bytes = open(path, "rb").read()
            if len(data_bytes) != receipt["bytes"] or \
                    hashlib.sha256(data_bytes).hexdigest() != receipt["sha256"]:
                fail(f"{label}: receipt mismatch {path}")
        checked += 1
    if checked == 0 or len(journal.get("files") or []) < 10:
        fail(f"{label}: too few receipts ({checked})")
    # Specific owner-independent completion files.
    launcher = os.path.join(roots["System"], "Finish Installation.app/Contents/Resources/step2.sh")
    marker = os.path.join(roots["System"], ".IAPhysicalMedia")
    if os.stat(launcher).st_mode & stat.S_IXUSR == 0:
        fail(f"{label}: launcher not executable")
    if b"Aurora Installer.app/Contents/MacOS/OmarchyRecovery" not in open(launcher, "rb").read():
        fail(f"{label}: launcher target")
    import plistlib
    if plistlib.load(open(marker, "rb")).get("AppName") != "Aurora Installer.app":
        fail(f"{label}: marker AppName")
    restore = os.path.join(roots["System"], "Restore")
    want = os.path.join(roots["Preboot"], data["group"], "Restore")
    if os.readlink(restore) != want:
        fail(f"{label}: System Restore link {os.readlink(restore)} != {want}")
    # Every restore-image member selected by the plan is on its volume with
    # the fixture's member digest (a link is checked through its own receipt).
    expected = json.load(open(os.path.join(PLAN, "expected.json")))["cases"]["ok"]
    sums = json.load(open(os.path.join(FILES, "expected.json")))["plan/ok"]["sha256"]
    links = expected.get("links") or {}
    for copy in expected["copies"]:
        if copy["member"] in links:
            continue
        role = copy["role"]
        rel = copy["path"] if role == "System" else data["group"] + "/" + copy["path"]
        path = os.path.join(roots[role], rel)
        if hashlib.sha256(open(path, "rb").read()).hexdigest() != sums[copy["member"]]:
            fail(f"{label}: {role}:{copy['path']} bytes differ")
    return s, roles, journal


def fresh_case(workdir, disk_stage, name, lba):
    d, disk = fsi.setup(workdir, name, lba)
    run_disk_stage(disk_stage, d, disk)
    return d, disk


def main():
    startup, disk_stage, owner, workdir = sys.argv[1:5]
    os.makedirs(workdir, exist_ok=True)
    lba = fit.table_bytes("j473")
    lines = []

    # Apple's key service redirects once to its CDN: one redirect between
    # the admitted hosts is followed, anything else is refused.
    key = "/fcs-keys/abc="
    for count, url, want in [
        (1, "https://fcs-keys-pub-prod.cdn-apple.com" + key, 0),
        (1, "https://wkms-public.apple.com" + key, 0),
        (2, "https://fcs-keys-pub-prod.cdn-apple.com" + key, 2),
        (1, "http://fcs-keys-pub-prod.cdn-apple.com" + key, 2),
        (1, "https://fcs-keys-pub-prod.cdn-apple.com.example.com" + key, 2),
        (1, "https://example.com" + key, 2),
        (1, "https://fcs-keys-pub-prod.cdn-apple.com:8443" + key, 2),
        (1, "https://user@fcs-keys-pub-prod.cdn-apple.com" + key, 2),
        (1, "https://fcs-keys-pub-prod.cdn-apple.com" + key + "?a=b", 2),
        (1, "https://fcs-keys-pub-prod.cdn-apple.com" + key + "#a", 2),
    ]:
        p = subprocess.run([startup, "--test-key-redirect", str(count), url])
        if p.returncode != want:
            fail(f"release key redirect {count} to {url}: {p.returncode}")

    d, disk = fresh_case(workdir, disk_stage, "full", lba)
    req = startup_request(d)
    before_bad = state(d)["log"]
    bad = dict(req, manifestSHA256="0" * 64)
    p = run_startup(startup, d, bad)
    if p.returncode != 2 or state(d)["log"] != before_bad or "match this release" not in p.stderr:
        fail(f"wrong manifest pin: {p.returncode} {p.stdout} {p.stderr}")
    lines.append("wrong restore manifest pin: refused (exit 2), no command run")

    p = run_startup(startup, d, req, extra=("--dry-run",))
    if p.returncode or "Dry run" not in p.stdout or state(d)["log"] != before_bad:
        fail(f"dry run: {p.returncode} {p.stdout} {p.stderr}")
    lines.append("dry run: plan printed, no command run")

    p = run_startup(startup, d, req)
    if p.returncode:
        fail(f"full startup fill: {p.returncode} {p.stdout}\n{p.stderr}")
    s, roles, journal = check_ready(d, "full")
    log = list(s["log"])
    commands = [x for x in log
                if x.startswith(("changeVolumeRole", "rename", "unmount", "addVolume"))]
    # Data is remounted under its new name before System takes the old one.
    if commands != ["changeVolumeRole", "rename", "unmount Aurora - Data", "addVolume Aurora",
                     "addVolume Preboot", "addVolume Recovery"]:
        fail(f"volume commands {commands}")
    lines.append("full fill: " + " -> ".join(commands) + f" ({len(journal['files'])} files verified)")

    p = run_startup(startup, d, req)
    if p.returncode or state(d)["log"] != log:
        fail(f"second run: {p.returncode} {state(d)['log']} {p.stderr}")
    check_ready(d, "second run")
    lines.append("second run: all receipts re-verified, no command run")

    # Owner check on the completed disk: no users is blocked, an existing
    # volume owner is classified, and neither runs a command.
    opath = os.path.join(d, "owner-request.json")
    json.dump({**fit.REQUEST, "disk": "disk0"}, open(opath, "w"))
    p = subprocess.run(
        [owner, "check", "--request", opath, "--test-tools", os.path.join(d, "tools")],
        capture_output=True, text=True, timeout=120)
    if p.returncode != 2 or "no native mechanism" not in p.stderr \
            or "nothing was changed" not in p.stderr or state(d)["log"] != log:
        fail(f"owner blocked: {p.returncode} {p.stdout} {p.stderr}")
    lines.append("first owner after macOS is gone: blocked (exit 2), no mechanism, no command run")
    s = state(d)
    s["users"] = [{
        "APFSCryptoUserUUID": "11111111-1111-4111-8111-111111111111",
        "APFSCryptoUserType": "LocalOpenDirectory", "VolumeOwner": True}]
    json.dump(s, open(os.path.join(d, "state.json"), "w"))
    p = subprocess.run(
        [owner, "check", "--request", opath, "--test-tools", os.path.join(d, "tools")],
        capture_output=True, text=True, timeout=120)
    if p.returncode != 0 or "already has APFS volume owner" not in p.stdout \
            or state(d)["log"] != log:
        fail(f"existing owner: {p.returncode} {p.stdout} {p.stderr}")
    lines.append("existing APFS volume owner: classified, no command run")

    # A restart right after every volume command, with its journal kept on
    # the startup container, resumes to the same layout and files.
    for word in ("changeVolumeRole", "rename", "addVolume Aurora",
                 "addVolume Preboot", "addVolume Recovery"):
        name = "crash-" + "".join(c if c.isalnum() else "-" for c in word)
        d2, disk2 = fresh_case(workdir, disk_stage, name, lba)
        s2 = state(d2)
        s2["crash"] = word
        json.dump(s2, open(os.path.join(d2, "state.json"), "w"))
        p = run_startup(startup, d2, startup_request(d2))
        if p.returncode == 0:
            fail(f"crash at {word} did not stop the run")
        restart(d2)
        p = run_startup(startup, d2, startup_request(d2))
        if p.returncode:
            fail(f"resume after {word}: {p.returncode} {p.stdout}\n{p.stderr}")
        check_ready(d2, f"resume after {word}")
        lines.append(f"stopped right after {word}, restarted recoveryOS: resumed, layout and files verified")
        shutil.rmtree(d2)

    # A mutated startup container with every startup journal copy gone is
    # refused and never written.
    d3, disk3 = fresh_case(workdir, disk_stage, "lost-journal", lba)
    s3 = state(d3)
    s3["crash"] = "rename"
    json.dump(s3, open(os.path.join(d3, "state.json"), "w"))
    p = run_startup(startup, d3, startup_request(d3))
    if p.returncode == 0:
        fail("lost-journal setup did not stop")
    log3 = list(state(d3)["log"])
    restart(d3, keep_durable=False)
    p = run_startup(startup, d3, startup_request(d3))
    if p.returncode != 2 or state(d3)["log"] != log3 or "journal" not in p.stderr:
        fail(f"mutated container without journal: {p.returncode} {p.stderr} {state(d3)['log']}")
    lines.append("startup container already changed with no startup journal: refused, no command run")
    shutil.rmtree(d3)

    for root, _, names in os.walk(workdir):
        for name in names:
            if name == "disk.img":
                os.unlink(os.path.join(root, name))
    print("\n".join(lines))
    print(f"fresh-startup-test: PASS ({len(lines)} lines)")


if __name__ == "__main__":
    main()
