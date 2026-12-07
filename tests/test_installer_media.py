# SPDX-License-Identifier: MIT
# Copyright (c) 2026 The Aurora Silicon Contributors
"""aurora-restore media: package parsing (xar, pbzx, odc cpio), the installer
disk layout and bless, and (as root, with mkfs.hfsplus) a full write to a
loop device from a synthetic InstallAssistant.pkg."""
import hashlib
import lzma
import os
import plistlib
import shutil
import stat
import struct
import subprocess
import sys
import tempfile
import unittest
import zlib

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..", "tools", "restore"))
sys.path.insert(0, os.path.join(HERE, "..", "tools", "whole-disk"))
import installer_media as im  # noqa: E402

APP = "Install macOS Test.app"


def odc(entries):
    """entries: [(name, mode, body)] -> odc cpio bytes."""
    out = bytearray()
    for ino, (name, mode, body) in enumerate(entries + [("TRAILER!!!", 0, b"")], 1):
        n = name.encode() + b"\0"
        out += b"070707" + b"".join(f"{v:0{w}o}".encode() for v, w in (
            (0, 6), (ino, 6), (mode, 6), (0, 6), (0, 6), (1, 6), (0, 6),
            (1700000000, 11), (len(n), 6), (len(body), 11)))
        out += n + body
    return bytes(out)


def pbzx(data, chunk=4096, raw_last=False):
    out = bytearray(b"pbzx" + struct.pack(">Q", chunk))
    pieces = [data[i:i + chunk] for i in range(0, len(data), chunk)]
    for i, p in enumerate(pieces):
        body = p if (raw_last and i == len(pieces) - 1) else lzma.compress(p, format=lzma.FORMAT_XZ)
        out += struct.pack(">QQ", 1 << 24, len(body)) + body
    return bytes(out)


def xar(members, corrupt_toc=False):
    """members: {name: bytes} -> a xar with a SHA-1 TOC checksum and
    unencoded members, like Apple's InstallAssistant.pkg."""
    heap, files, at = bytearray(20), [], 20
    for i, (name, data) in enumerate(members.items(), 1):
        sha = hashlib.sha1(data).hexdigest()
        files.append(f"<file id=\"{i}\"><data><length>{len(data)}</length>"
                     f"<encoding style=\"application/octet-stream\"></encoding>"
                     f"<offset>{at}</offset><size>{len(data)}</size>"
                     f"<extracted-checksum style=\"sha1\">{sha}</extracted-checksum>"
                     f"<archived-checksum style=\"sha1\">{sha}</archived-checksum></data>"
                     f"<type>file</type><name>{name}</name></file>")
        heap += data
        at += len(data)
    toc = ("<?xml version=\"1.0\" encoding=\"UTF-8\"?><xar><toc>"
           "<checksum style=\"sha1\"><offset>0</offset><size>20</size></checksum>"
           + "".join(files) + "</toc></xar>").encode()
    packed = zlib.compress(toc)
    heap[0:20] = hashlib.sha1(packed + (b"x" if corrupt_toc else b"")).digest()
    head = struct.pack(">4sHHQQI", b"xar!", 28, 1, len(packed), len(toc), 1)
    return head + packed + bytes(heap)


def payload_entries():
    base = f"./Applications/{APP}"
    return [(".", 0o40755, b""), ("./Applications", 0o40775, b""), (base, 0o40755, b""),
            (f"{base}/Contents", 0o40755, b""),
            (f"{base}/Contents/Info.plist", 0o100644, b"<plist/>"),
            (f"{base}/Contents/Resources", 0o40755, b""),
            (f"{base}/Contents/Resources/InstallAssistant.icns", 0o100644, b"icns" * 100),
            (f"{base}/Contents/MacOS", 0o40755, b""),
            (f"{base}/Contents/MacOS/InstallAssistant", 0o100755, os.urandom(9000)),
            (f"{base}/Contents/MacOS/link", 0o120777, b"InstallAssistant")]


def boot(board="J700AP", build="26B131", version="27.2.1"):
    return {
        "SystemVersion.plist": plistlib.dumps({"ProductVersion": version,
                                               "ProductBuildVersion": build}),
        "PlatformSupport.plist": plistlib.dumps({"SupportedBoardIds": []}),
        "BuildManifest.plist": plistlib.dumps({"BuildIdentities": [
            {"Info": {"DeviceClass": board.lower()}}, {"Info": {"DeviceClass": "j413ap"}}]}),
    }


class Package(unittest.TestCase):
    def setUp(self):
        self.d = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, self.d)

    def pkg(self, members, **kw):
        p = os.path.join(self.d, "InstallAssistant.pkg")
        with open(p, "wb") as f:
            f.write(xar(members, **kw))
        lf = im.LocalFile(p)
        self.addCleanup(lf.close)
        return lf

    def test_toc_and_members_are_checked(self):
        pay = pbzx(odc(payload_entries()))
        f = self.pkg({"Payload": pay, "SharedSupport.dmg": b"ss" * 1000})
        toc = im.xar_toc(f)
        self.assertEqual(toc["SharedSupport.dmg"]["sha1"], hashlib.sha1(b"ss" * 1000).hexdigest())
        self.assertEqual(im.read_member(f, toc["Payload"], "Payload"), pay)
        toc["Payload"]["sha1"] = "0" * 40
        with self.assertRaisesRegex(im.Refusal, "doesn't match its checksum"):
            im.read_member(f, toc["Payload"], "Payload")

    def test_a_damaged_toc_or_missing_member_is_refused(self):
        with self.assertRaisesRegex(im.Refusal, "table of contents doesn't match"):
            im.xar_toc(self.pkg({"Payload": b"p", "SharedSupport.dmg": b"s"}, corrupt_toc=True))
        with self.assertRaisesRegex(im.Refusal, "no SharedSupport.dmg"):
            im.xar_toc(self.pkg({"Payload": b"p"}))
        with self.assertRaisesRegex(im.Refusal, "isn't a xar"):
            with im.LocalFile(__file__) as lf:
                im.xar_toc(lf)

    def test_pbzx_xz_and_stored_chunks(self):
        data = os.urandom(10000) + bytes(20000)
        self.assertEqual(im.pbzx(pbzx(data)), data)
        self.assertEqual(im.pbzx(pbzx(data, raw_last=True)), data)
        with self.assertRaisesRegex(im.Refusal, "isn't a pbzx"):
            im.pbzx(b"nope")
        with self.assertRaisesRegex(im.Refusal, "ends inside"):
            im.pbzx(pbzx(data)[:-5])

    def test_app_entries_rerooted_and_extracted(self):
        app, ents = im.app_entries(im.cpio_odc(odc(payload_entries())))
        self.assertEqual(app, APP)
        self.assertTrue(all(e[0][0] == APP for e in ents))
        dest = os.path.join(self.d, "vol")
        os.mkdir(dest)
        if os.geteuid() != 0:
            ents = [(p, m, os.getuid(), os.getgid(), t, b) for p, m, _u, _g, t, b in ents]
        im.extract(ents, dest)
        exe = os.path.join(dest, APP, "Contents", "MacOS", "InstallAssistant")
        self.assertEqual(stat.S_IMODE(os.stat(exe).st_mode), 0o755)
        self.assertEqual(os.readlink(os.path.join(dest, APP, "Contents", "MacOS", "link")),
                         "InstallAssistant")

    def test_unsafe_or_unexpected_payloads_are_refused(self):
        with self.assertRaisesRegex(im.Refusal, "unsafe path"):
            im.app_entries(im.cpio_odc(odc([("./Applications/../../etc/x", 0o100644, b"")])))
        with self.assertRaisesRegex(im.Refusal, "expected one"):
            im.app_entries(im.cpio_odc(odc([("./Applications/A.app", 0o40755, b""),
                                            ("./Applications/B.app", 0o40755, b"")])))
        with self.assertRaisesRegex(im.Refusal, "not an Install macOS app"):
            im.app_entries(im.cpio_odc(odc([("./Applications/Evil.app", 0o40755, b"")])))
        with self.assertRaisesRegex(im.Refusal, "special file"):
            _, ents = im.app_entries(im.cpio_odc(odc(
                [(f"./Applications/{APP}", 0o40755, b""),
                 (f"./Applications/{APP}/dev", 0o20644, b"")])))
            im.extract(ents, self.d)
        with self.assertRaisesRegex(im.Refusal, "odc cpio"):
            im.cpio_odc(b"070701" + bytes(100))

    def test_media_info_checks_board_and_build(self):
        info = im.media_info(boot(), "J700AP", "26B131")
        self.assertEqual((info["version"], info["build"], info["boards"]), ("27.2.1", "26B131", 2))
        with self.assertRaisesRegex(im.Refusal, "no identity for J999AP"):
            im.media_info(boot(), "J999AP")
        with self.assertRaisesRegex(im.Refusal, "catalog says"):
            im.media_info(boot(), "J700AP", "26B123")
        with self.assertRaisesRegex(im.Refusal, "has version"):
            im.media_info(boot(version="27\n.2"), "J700AP")


class Layout(unittest.TestCase):
    def test_layout_like_createinstallmedia(self):
        (es, el), (hs, hl) = im.layout(32 * 10**9)
        self.assertEqual((es, el), (40, 409600))
        self.assertEqual(hs, 40 + 409600 + 262144)
        self.assertEqual(hl % 8, 0)
        self.assertLessEqual(hs + hl, 32 * 10**9 // 512 - 34 - 262144)

    def test_needed_covers_the_layout(self):
        toc = {"SharedSupport.dmg": {"length": 17791859548}}
        need = im.needed(toc, 38 * 10**6)
        (_, _), (hs, hl) = im.layout(need)
        self.assertGreaterEqual(hl * 512, 17791859548 + 38 * 10**6)

    def test_bless_sets_both_headers(self):
        with tempfile.NamedTemporaryFile() as t:
            size = 4 * im.MIB
            t.truncate(size)
            for off in (1024, size - 1024):
                os.pwrite(t.fileno(), b"H+\x00\x04", off)
            im.bless(t.name, 1234, size)
            for off in (1024, size - 1024):
                fi = struct.unpack(">8I", os.pread(t.fileno(), 32, off + 0x50))
                self.assertEqual((fi[0], fi[5], fi[1]), (1234, 1234, 0))
            os.pwrite(t.fileno(), b"\0\0", 1024)
            with self.assertRaisesRegex(im.Refusal, "No HFS\\+ volume header"):
                im.bless(t.name, 1, size)


MKFS = im.find_tool("mkfs.hfsplus", [os.environ.get("HFSPLUS_BIN", "")])


@unittest.skipUnless(os.geteuid() == 0 and MKFS and im.find_tool("mkfs.vfat"),
                     "root with mkfs.hfsplus and mkfs.vfat (sudo make media-test)")
class LoopWrite(unittest.TestCase):
    """The whole write on a 1 GiB loop device, then read back as a Mac would
    see it: GPT, FAT32 EFI, HFS+ volume, files, cookie, bless, fsck."""

    def test_write_media_on_a_loop_device(self):
        if im.hfsplus_ready():
            self.skipTest("no hfsplus in this kernel")
        d = tempfile.mkdtemp(dir=os.environ.get("MEDIA_TEST_DIR"))
        self.addCleanup(shutil.rmtree, d)
        shared = os.urandom(3 * im.MIB) + bytes(im.CHUNK + 5)
        with open(os.path.join(d, "pkg"), "wb") as fo:
            fo.write(xar({"Payload": pbzx(odc(payload_entries())), "SharedSupport.dmg": shared}))
        f = im.LocalFile(os.path.join(d, "pkg"))
        self.addCleanup(f.close)
        toc = im.xar_toc(f)
        app, ents = im.app_entries(im.cpio_odc(im.pbzx(im.read_member(f, toc["Payload"], "P"))))
        b = boot()
        info = im.media_info(b, "J700AP", "26B131")
        img = os.path.join(d, "disk.img")
        with open(img, "wb") as fo:
            fo.truncate(1 << 30)
        dev = subprocess.run(["losetup", "-f", "--show", "-P", img], capture_output=True,
                             text=True, check=True).stdout.strip()
        self.addCleanup(subprocess.run, ["losetup", "-d", dev])
        size = int(im.run(["blockdev", "--getsize64", dev]))
        need = im.needed(toc, 10000)
        desc = im.check_device(dev, need, im.system_disks(), any_transport=True)
        with self.assertRaisesRegex(im.Refusal, "is a loop, not a whole disk"):
            im.check_device(dev, need, im.system_disks())
        with self.assertRaisesRegex(im.Refusal, "holds this installation"):
            im.check_device(dev, need, [dev], any_transport=True)
        with self.assertRaisesRegex(im.Refusal, "needs at least"):
            im.check_device(dev, 2 << 30, (), any_transport=True)
        log = []
        res = im.write_media(desc["node"], size, f, toc, app, ents, b, info,
                             progress=log.append, mkfs=MKFS)
        self.assertEqual(res["name"], "Install macOS Test")
        parts = im.run(["lsblk", "-lnpo", "NAME,FSTYPE,LABEL,PARTTYPE", dev]).splitlines()
        self.assertIn("vfat", parts[1])
        self.assertIn("EFI", parts[1])
        self.assertIn("hfsplus", parts[2])
        self.assertIn("48465300-0000-11aa-aa11-00306543ecac", parts[2])
        fsck = im.find_tool("fsck.hfsplus", [os.path.dirname(MKFS)])
        if fsck:
            r = subprocess.run([fsck, "-n", res["volume"]], capture_output=True, text=True)
            self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        mnt = os.path.join(d, "mnt")
        os.mkdir(mnt)
        im.run(["mount", "-t", "hfsplus", "-o", "ro", res["volume"], mnt])
        try:
            with open(os.path.join(mnt, ".IAPhysicalMedia"), "rb") as fc:
                self.assertEqual(plistlib.load(fc), {"AppName": APP, "ProductBuildVersion": "26B131",
                                                     "ProductVersion": "27.2.1"})
            ss = os.path.join(mnt, APP, "Contents", "SharedSupport", "SharedSupport.dmg")
            self.assertEqual(im.sha1_file(ss), hashlib.sha1(shared).hexdigest())
            for rel in ("System/Library/CoreServices/SystemVersion.plist",
                        "System/Library/CoreServices/PlatformSupport.plist",
                        "restore/BuildManifest.plist", ".VolumeIcon.icns",
                        ".metadata_never_index", f"{APP}/Contents/MacOS/link"):
                self.assertTrue(os.path.lexists(os.path.join(mnt, rel)), rel)
            cnid = os.stat(os.path.join(mnt, "System", "Library", "CoreServices")).st_ino
        finally:
            im.run(["umount", mnt])
        with open(res["volume"], "rb") as fv:
            fi = struct.unpack(">8I", os.pread(fv.fileno(), 32, 1024 + 0x50))
        self.assertEqual((fi[0], fi[5]), (cnid, cnid))
        self.assertTrue(any("matches" in line for line in log), log)
        with self.assertRaisesRegex(im.Refusal, "is mounted"):
            im.run(["mount", "-t", "hfsplus", "-o", "ro", res["volume"], mnt])
            try:
                im.check_device(dev, need, (), any_transport=True)
            finally:
                im.run(["umount", mnt])


if __name__ == "__main__":
    unittest.main()
