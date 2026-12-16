# SPDX-License-Identifier: MIT
"""Synthetic ESP writer and read-only verifier for esp-job-reset.sh."""
import hashlib
import os
from pathlib import Path
import runpy
import sys
from types import SimpleNamespace
from unittest.mock import patch


def publish(directory, digest):
    # Exercise the installed entry point. Only owner and APFS inputs are synthetic.
    command = runpy.run_path("/usr/bin/aurora-upgrade")
    owner = command["aurora_owner"]
    group = "AAAAAAAA-AAAA-4AAA-8AAA-AAAAAAAAAAAA"
    account = owner.OwnerAccount("example", "11111111-1111-4111-8111-111111111111")
    result = SimpleNamespace(volume_group=group, owners=(account,))
    upgrade = object.__new__(command["Upgrade"])
    upgrade.discover_owners = lambda: result
    upgrade.requested_owner = account.username
    upgrade.esp_dir = directory
    upgrade.name = "Aurora"
    upgrade.stub = "/fixture/stub"
    upgrade.apfuse = "/fixture/apfuse"

    def inspect(argv):
        assert argv[0] == upgrade.apfuse and argv[-1] == upgrade.stub
        outputs = {
            "info": (f"volume slot 1: Aurora\n  group uuid {group}\n"
                     "  uuid BBBBBBBB-BBBB-4BBB-8BBB-BBBBBBBBBBBB\n"
                     "  role system(0x0001)\n  encrypted false\n  sealed false\n"),
            "walk": ("/Finish Installation.app/Contents/Resources/boot.bin"
                     f"\tf\t0644\t0\t80\t1\t3\t0\t0\t0\t8\t{digest}\n"),
        }
        return 0, outputs[argv[1]].encode(), b""

    with patch.object(owner, "_default_run", side_effect=inspect):
        path = upgrade.stage_owner_job(stage1_object="boot.bin", stage1_sha256=digest)
    assert path == directory / "stage1-job.json"
    assert owner.read_stage1_job(path)["stage1_sha256"] == digest


def main(mode):
    root = Path("/mnt")
    if not __debug__ or not root.is_mount() or os.getppid() != 1:
        raise RuntimeError("run only through the QEMU test")
    previous = root / "aurora"
    fresh = root / "transaction"
    control = root / "control"
    if mode == "seed":
        publish(previous, hashlib.sha256(b"old").hexdigest())
        control.write_bytes(b"preserve")
    assert control.read_bytes() == b"preserve"
    if mode in ("replace", "create"):
        publish(previous if mode == "replace" else fresh, hashlib.sha256(b"new").hexdigest())
    inventory = [(str(p.relative_to(root)), hashlib.sha256(p.read_bytes()).hexdigest())
                 for p in sorted(root.rglob("*")) if p.is_file()]
    print("INVENTORY", inventory, flush=True)


if __name__ == "__main__":
    main(sys.argv[1])
