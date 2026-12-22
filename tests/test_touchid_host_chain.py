# SPDX-License-Identifier: MIT
"""Touch ID keyboard host certificate chain, on synthetic certificates only.

The certificates are built here (or by a throwaway openssl test CA) with the
chain's subject and issuer names. No Apple-issued certificate is used.
"""
import base64
import errno
import importlib.util
import json
import os
import pathlib
import plistlib
import shutil
import stat
import subprocess
import sys
import tempfile
import unittest
import uuid
from unittest import mock

REPO = pathlib.Path(__file__).resolve().parents[1]
sys.path.insert(0, str(REPO))

from asahi_firmware import touchid_host_chain as thc  # noqa: E402

_spec = importlib.util.spec_from_file_location(
    "stac_host_chain", REPO / "tools" / "stac-host-chain" / "stac_host_chain.py")
tool = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(tool)

CN, O, OU = b"\x55\x04\x03", b"\x55\x04\x0a", b"\x55\x04\x0b"
HEX = "0123456789abcdef" * 4
ONLINE_CA, FACTORY_CA = "Basic Attestation User Sub CA2", "Basic Attestation Factory Sub CA3"
ROOT_CA = "Basic Attestation User Root CA"
DEVICE, OTHER_KEY = 4, 3  # attestation purposes


def tlv(tag, content):
    n = len(content)
    if n < 0x80:
        return bytes([tag, n]) + content
    if n < 0x100:
        return bytes([tag, 0x81, n]) + content
    return bytes([tag, 0x82, n >> 8, n & 0xff]) + content


def name(attrs):
    return tlv(0x30, b"".join(
        tlv(0x31, tlv(0x30, tlv(0x06, oid) + tlv(0x0c, value.encode()))) for oid, value in attrs))


def properties(purpose, extra=b""):
    """Key usage properties carrying an attestation purpose, mixing short and
    high tag numbers like the real extension."""
    items = (tlv(0xa4, tlv(0x02, b"\x0d")) + bytes.fromhex("bf893003020101") + extra
             + bytes.fromhex("bf8b0c0402020100"))
    if purpose is not None:
        items += tlv(0xaa, tlv(0x02, bytes([purpose])))
    return tlv(0x30, tlv(0x06, thc.OID_KEY_USAGE_PROPERTIES) + tlv(0x04, tlv(0x30, items)))


def certificate(subject, issuer, serial, not_before="260101000000Z", signature_size=70,
                extensions=b""):
    alg = tlv(0x30, tlv(0x06, bytes.fromhex("2a8648ce3d040302")))
    validity = tlv(0x30, tlv(0x17, not_before.encode()) + tlv(0x17, b"260102000000Z"))
    key = tlv(0x30, tlv(0x30, tlv(0x06, bytes.fromhex("2a8648ce3d0201"))
                        + tlv(0x06, bytes.fromhex("2a8648ce3d030107")))
              + tlv(0x03, b"\x00\x04" + bytes([serial]) * 64))
    tbs = tlv(0x30, tlv(0xa0, tlv(0x02, b"\x02")) + tlv(0x02, bytes([1, serial])) + alg
              + name(issuer) + validity + name(subject) + key + tlv(0xa3, tlv(0x30, extensions)))
    return tlv(0x30, tbs + alg + tlv(0x03, b"\x00" + b"\x5a" * signature_size))


def leaf(cn=HEX, unit="BAA Certification", issuer=ONLINE_CA,
         serial=1, not_before="260101000000Z", signature_size=70, purpose=DEVICE):
    return certificate([(CN, cn), (OU, unit), (O, "Apple Inc.")],
                       [(CN, issuer), (O, "Apple Inc.")], serial, not_before, signature_size,
                       properties(purpose))


def factory_leaf(**kw):
    """Factory chains name the leaf differently; only the purpose identifies it."""
    return leaf("sik-" + HEX.upper(), "Devices", FACTORY_CA, **kw)


def intermediate(serial=2, cn=ONLINE_CA):
    return certificate([(CN, cn), (O, "Apple Inc.")], [(CN, ROOT_CA), (O, "Apple Inc.")], serial)


def chain(l=None, i=None):
    return (l or leaf()) + (i or intermediate())


def factory_chain(**kw):
    return factory_leaf(**kw) + intermediate(5, FACTORY_CA)


def pem(der):
    body = base64.encodebytes(der).decode()
    return f"-----BEGIN CERTIFICATE-----\n{body}-----END CERTIFICATE-----\n"


def result(*blobs):
    s = thc.ChainScanner()
    for b in blobs:
        s.add(b)
    return s.result()


class ParserTest(unittest.TestCase):
    def test_raw_der_inside_other_bytes(self):
        self.assertEqual(result(b"\x30\x82\xff\xff\x00" + chain() + b"\x30\x82\x01"), chain())

    def test_pem_and_xml_plist(self):
        self.assertEqual(result((pem(leaf()) + pem(intermediate())).encode()), chain())
        xml = plistlib.dumps({"HostChain": chain(), "Other": "text"}, fmt=plistlib.FMT_XML)
        self.assertEqual(result(xml), chain())

    def test_binary_plist_with_separate_records(self):
        blob = plistlib.dumps({"certs": [intermediate(), leaf()]}, fmt=plistlib.FMT_BINARY)
        self.assertEqual(result(blob), chain())

    def test_copies_are_one_chain(self):
        self.assertEqual(result(chain(), base64.b64encode(chain()), chain() * 2), chain())

    def test_two_chains_are_ambiguous(self):
        other = chain(leaf("f" * 64, serial=9))
        with self.assertRaises(thc.ChainError):
            result(chain(), other)

    def test_reissued_leaf_is_ambiguous(self):
        old = chain(leaf(serial=3, not_before="250101000000Z"))
        new = chain(leaf(serial=4, not_before="260301000000Z"))
        with self.assertRaises(thc.ChainError):
            result(old, new)
        with self.assertRaises(thc.ChainError):
            result(new, old)

    def test_absent_and_incomplete(self):
        self.assertIsNone(result())
        self.assertIsNone(result(b"nothing"))
        self.assertIsNone(result(intermediate()))
        with self.assertRaises(thc.ChainError):
            result(leaf())
        self.assertEqual(result(leaf(), intermediate()), chain())

    def test_online_and_factory_device_attestation_chains(self):
        for pair in (chain(), factory_chain()):
            self.assertTrue(thc.is_chain(pair))
            self.assertEqual(result(pair), pair)
        # Subject naming is not what identifies the leaf.
        self.assertEqual(result(chain(leaf("A" * 63, "Other"))), chain(leaf("A" * 63, "Other")))

    def test_other_certificates_ignored(self):
        for l in (leaf(purpose=OTHER_KEY), leaf(purpose=None), leaf(purpose=0x44),
                  factory_leaf(purpose=OTHER_KEY), leaf(issuer="Basic Attestation User Sub CA1"),
                  leaf(issuer=ROOT_CA)):
            self.assertIsNone(result(chain(l)))
            self.assertFalse(thc.is_chain(chain(l)))
        self.assertIsNone(result(certificate([(CN, HEX)], [(CN, ONLINE_CA)], 1)))
        # Two purposes, or properties that do not parse, are not a device key.
        for extra in (tlv(0xaa, tlv(0x02, b"\x04")), b"\xbf\x80\x01\x00", b"\xbf\x89"):
            self.assertIsNone(result(certificate([(CN, HEX)], [(CN, ONLINE_CA)], 1,
                                                 extensions=properties(DEVICE, extra))))

    def test_leaf_needs_its_own_intermediate(self):
        self.assertFalse(thc.is_chain(chain(factory_leaf())))
        self.assertFalse(thc.is_chain(leaf() + intermediate(cn=FACTORY_CA)))
        with self.assertRaises(thc.ChainError):
            result(factory_leaf(), intermediate())
        both = factory_leaf() + intermediate() + intermediate(5, FACTORY_CA)
        self.assertEqual(result(both), factory_chain())

    def test_other_enclave_keys_beside_the_device_chain(self):
        other = chain(leaf("e" * 64, serial=9, purpose=OTHER_KEY))
        # A factory chain with an online chain for another key on the volume.
        self.assertEqual(result(other, factory_chain()), factory_chain())
        # Two online chains from the same intermediate.
        self.assertEqual(result(chain(), other), chain())
        self.assertEqual(result(other + chain()), chain())

    def test_malformed_lengths(self):
        self.assertIsNone(result(chain()[:200]))
        padded = b"\x30\x83\x00" + leaf()[2:]
        self.assertIsNone(thc.certificate(padded, 0))
        bad = bytearray(chain())
        bad[6] = 0xff
        self.assertIsNone(thc.certificate(bytes(bad), 0))
        import random
        rng = random.Random(1)
        for _ in range(200):
            noisy = bytearray(chain())
            for _ in range(8):
                noisy[rng.randrange(len(noisy))] = rng.randrange(256)
            try:
                result(bytes(noisy))
            except thc.ChainError:
                pass

    def test_transport_limit(self):
        for size in (4096, 4097):
            # Start with a long-form signature length so the DER header stays the same size.
            base = len(chain(leaf(signature_size=256)))
            pair = chain(leaf(signature_size=256 + size - base))
            self.assertEqual(len(pair), size)
            self.assertEqual(thc.is_chain(pair), size == 4096)
            if size == 4096:
                self.assertEqual(result(pair), pair)
            else:
                with self.assertRaises(thc.ChainError):
                    result(pair)

    def test_is_chain(self):
        self.assertTrue(thc.is_chain(chain()))
        self.assertFalse(thc.is_chain(intermediate() + leaf()))
        self.assertFalse(thc.is_chain(leaf()))
        self.assertFalse(thc.is_chain(chain() + b"\0"))


@unittest.skipUnless(shutil.which("openssl"), "needs openssl")
class OpensslTest(unittest.TestCase):
    """A real (self-made) CA hierarchy with the chain's names, signed by openssl."""

    def test_openssl_chain(self):
        for ca in (ONLINE_CA, FACTORY_CA):
            with self.subTest(ca=ca):
                self.openssl_chain(ca)

    def openssl_chain(self, ca):
        with tempfile.TemporaryDirectory() as d:
            def run(*args):
                subprocess.run(["openssl", *args], cwd=d, check=True, capture_output=True)

            def key(n):
                run("ecparam", "-name", "prime256v1", "-genkey", "-noout", "-out", n)

            for n in ("root.key", "sub.key", "leaf.key"):
                key(n)
            run("req", "-new", "-x509", "-key", "root.key", "-days", "1", "-out", "root.pem",
                "-subj", f"/CN={ROOT_CA}/O=Apple Inc.")
            pathlib.Path(d, "leaf.ext").write_text(
                "[leaf]\n1.2.840.113635.100.8.5 = DER:"
                + tlv(0x30, bytes.fromhex("bf893003020101") + tlv(0xaa, tlv(0x02, b"\x04"))).hex()
                + "\n")
            for k, subj, issuer, cakey, out, ext in (
                    ("sub.key", f"/CN={ca}/O=Apple Inc.", "root.pem", "root.key", "sub.pem", ()),
                    ("leaf.key", f"/CN={HEX}/OU=BAA Certification/O=Apple Inc.",
                     "sub.pem", "sub.key", "leaf.pem",
                     ("-extfile", "leaf.ext", "-extensions", "leaf"))):
                run("req", "-new", "-key", k, "-subj", subj, "-out", "req.csr")
                run("x509", "-req", "-in", "req.csr", "-CA", issuer, "-CAkey", cakey,
                    "-set_serial", "7", "-days", "1", "-out", out, *ext)
            pems = b""
            ders = []
            for n in ("leaf.pem", "sub.pem", "root.pem"):
                run("x509", "-in", n, "-outform", "DER", "-out", n + ".der")
                ders.append(pathlib.Path(d, n + ".der").read_bytes())
                pems += pathlib.Path(d, n).read_bytes()
            self.assertEqual(result(pems), ders[0] + ders[1])
            self.assertEqual(result(b"".join(ders)), ders[0] + ders[1])


class CollectionTest(unittest.TestCase):
    def test_update_reads_the_extracted_archive(self):
        with tempfile.TemporaryDirectory() as d:
            col = thc.TouchIDHostChainFWCollection(d)
            self.assertEqual(col.files(), [])
            os.makedirs(os.path.join(d, "apple"))
            with open(os.path.join(d, thc.FILENAME), "wb") as f:
                f.write(chain())
            col = thc.TouchIDHostChainFWCollection(d)
            self.assertEqual([(n, fw.data) for n, fw in col.files()],
                             [(thc.FILENAME, chain())])
            with open(os.path.join(d, thc.FILENAME), "wb") as f:
                f.write(leaf())
            self.assertEqual(thc.TouchIDHostChainFWCollection(d).files(), [])

    def test_tree_scan(self):
        with tempfile.TemporaryDirectory() as d:
            vol, outside = os.path.join(d, "vol"), os.path.join(d, "outside")
            os.makedirs(os.path.join(vol, "a", "b"))
            os.makedirs(outside)
            pathlib.Path(vol, "a", "b", "record.plist").write_bytes(
                plistlib.dumps({"c": chain()}, fmt=plistlib.FMT_XML))
            other = chain(leaf("e" * 64))
            pathlib.Path(outside, "other.der").write_bytes(other)
            os.symlink(os.path.join(outside, "other.der"), os.path.join(vol, "link.der"))
            os.symlink(outside, os.path.join(vol, "linkdir"))
            pathlib.Path(vol, "big.bin").write_bytes(other + bytes(1 << 20))
            self.assertEqual(thc.scan_tree(vol), (chain(), 0))
            with self.assertRaises(thc.ChainError):
                thc.scan_tree(vol, max_entries=2)
            with self.assertRaises(thc.ChainError):
                thc.scan_tree(vol, max_depth=1)
            with self.assertRaises(thc.ChainError):
                thc.scan_tree(vol, max_total=100)
            self.assertEqual(thc.scan_tree(os.path.join(d, "missing")), (None, 0))
            self.assertEqual(self.load(vol), [chain()])

    def test_unreadable_entries_are_counted_not_raised(self):
        class Damaged(object):
            # A regular file whose read fails.
            def __init__(self, f):
                self.f = f

            def __enter__(self):
                return self

            def __exit__(self, *exc):
                self.f.close()

            def fileno(self):
                return self.f.fileno()

            def read(self, n):
                raise OSError(errno.EIO, "read failed")

        with tempfile.TemporaryDirectory() as d:
            vol = os.path.join(d, "vol")
            os.makedirs(vol)
            pathlib.Path(vol, "a.bin").write_bytes(b"damaged")
            pathlib.Path(vol, "b.der").write_bytes(chain())
            real_fstat, real_fdopen, real_lstat = os.fstat, os.fdopen, os.lstat
            damaged = os.stat(os.path.join(vol, "a.bin")).st_ino

            def fstat(fd):
                st = real_fstat(fd)
                if st.st_ino == damaged:
                    raise OSError(errno.EIO, "fstat failed")
                return st

            def fdopen(fd, *args):
                f = real_fdopen(fd, *args)
                return Damaged(f) if real_fstat(fd).st_ino == damaged else f

            def lstat(path, *args, **kwargs):
                if path == vol:
                    raise PermissionError(errno.EACCES, "lstat failed")
                return real_lstat(path, *args, **kwargs)

            # One file fails after it opened: the rest of the volume is still read.
            with mock.patch.object(thc.os, "fstat", side_effect=fstat):
                self.assertEqual(thc.scan_tree(vol), (chain(), 1))
            with mock.patch.object(thc.os, "fdopen", side_effect=fdopen):
                self.assertEqual(thc.scan_tree(vol), (chain(), 1))
            # A root that cannot be examined is one unreadable entry, not an error.
            with mock.patch.object(thc.os, "lstat", side_effect=lstat):
                self.assertEqual(thc.scan_tree(vol), (None, 1))
                self.assertEqual(self.load(vol), [])
            # Any other read failure leaves the chain out as well.
            with mock.patch.object(thc, "scan_tree", side_effect=OSError(errno.EIO, "failed")):
                self.assertEqual(self.load(vol), [])

    def test_fdopen_failure_closes_descriptor_and_counts_once(self):
        real_open, real_fdopen, real_fstat = os.open, os.fdopen, os.fstat

        with tempfile.TemporaryDirectory() as d:
            solo = os.path.join(d, "solo")
            os.makedirs(solo)
            pathlib.Path(solo, "a.bin").write_bytes(b"damaged")
            opened = []

            def open_solo(path, *args, **kwargs):
                fd = real_open(path, *args, **kwargs)
                opened.append(fd)
                return fd

            def fdopen_solo(fd, *args, **kwargs):
                raise OSError(errno.EISDIR, "is a directory")

            try:
                with mock.patch.object(thc.os, "open", side_effect=open_solo), \
                        mock.patch.object(thc.os, "fdopen", side_effect=fdopen_solo):
                    self.assertEqual(thc.scan_tree(solo), (None, 1))
                self.assertEqual(len(opened), 1)
                with self.assertRaises(OSError) as cm:
                    os.fstat(opened[0])
                self.assertEqual(cm.exception.errno, errno.EBADF)
            finally:
                for fd in opened:
                    try:
                        os.close(fd)
                    except OSError:
                        pass

            vol = os.path.join(d, "vol")
            os.makedirs(vol)
            pathlib.Path(vol, "a.bin").write_bytes(b"damaged")
            pathlib.Path(vol, "b.der").write_bytes(chain())
            damaged = os.stat(os.path.join(vol, "a.bin")).st_ino

            def fdopen_damaged(fd, *args, **kwargs):
                if real_fstat(fd).st_ino == damaged:
                    raise OSError(errno.EISDIR, "is a directory")
                return real_fdopen(fd, *args, **kwargs)

            with mock.patch.object(thc.os, "fdopen", side_effect=fdopen_damaged):
                self.assertEqual(thc.scan_tree(vol), (chain(), 1))

    @staticmethod
    def load(root):
        col = thc.TouchIDHostChainFWCollection.__new__(thc.TouchIDHostChainFWCollection)
        col.fwfiles = []
        col.load(root)
        return [fw.data for _, fw in col.files()]

    def test_dcrt_is_preferred(self):
        with tempfile.TemporaryDirectory() as d:
            vol = os.path.join(d, "vol")
            dcrt = pathlib.Path(vol, *thc.DCRT)
            dcrt.parent.mkdir(parents=True)
            logs = pathlib.Path(vol, "MobileActivation", "logs")
            logs.mkdir()
            # An earlier device chain and another key's chain elsewhere.
            older = chain(leaf(serial=3, not_before="250101000000Z"))
            (logs / "old.der").write_bytes(older)
            (logs / "other.pem").write_text(pem(leaf("e" * 64, purpose=OTHER_KEY)))
            for current in (factory_chain(), chain()):
                dcrt.write_bytes(current)
                with self.assertRaises(thc.ChainError):
                    thc.scan_tree(vol)
                self.assertEqual(thc.read_dcrt(vol), current)
                self.assertEqual(self.load(vol), [current])
            alias = pathlib.Path(d, "volume-link")
            alias.symlink_to(vol)
            self.assertIsNone(thc.read_dcrt(alias))
            self.assertEqual(self.load(alias), [])
            # A dcrt.der that is not exactly a device chain falls back to the search.
            (logs / "old.der").unlink()
            (logs / "record.plist").write_bytes(plistlib.dumps({"c": chain()}))
            for content in (chain() + b"\0", chain(leaf(purpose=OTHER_KEY)), leaf()):
                dcrt.write_bytes(content)
                self.assertIsNone(thc.read_dcrt(vol))
                self.assertEqual(self.load(vol), [chain()])
            # Symlinks are not followed.
            elsewhere = pathlib.Path(d, "elsewhere.der")
            elsewhere.write_bytes(factory_chain())
            dcrt.unlink()
            dcrt.symlink_to(elsewhere)
            self.assertIsNone(thc.read_dcrt(vol))
            moved = pathlib.Path(d, "dcrt")
            moved.mkdir()
            (moved / "dcrt.der").write_bytes(factory_chain())
            dcrt.unlink()
            dcrt.parent.rmdir()
            dcrt.parent.symlink_to(moved)
            self.assertIsNone(thc.read_dcrt(vol))
            self.assertIsNone(thc.read_dcrt(os.path.join(d, "missing")))


class TrackingDict(dict):
    """Records which files the tool reads."""

    def __init__(self, files, read):
        super().__init__(files)
        self.read = read

    def __getitem__(self, path):
        self.read.append(path)
        return super().__getitem__(path)


class ToolTest(unittest.TestCase):
    def setUp(self):
        self.esp = uuid.uuid4()
        self.parent = "/dev/nvme1n1"
        self.boot = dict(name=self.parent + "p8", pkname=self.parent, partuuid=str(self.esp))
        self.isc = dict(name=self.parent + "p2", pkname=self.parent, parttype=tool.ISC_TYPE,
                        partuuid=str(uuid.uuid4()))
        self.volume = str(uuid.uuid4())
        self.info = ("container\n  xid          121\nvolume slot 7: Hardware\n"
                     f"  uuid         {self.volume}\n  role         hardware(0x0140)\n"
                     "  encrypted    false\n").encode()

    def test_boot_store_binding(self):
        rows = [self.boot, self.isc, dict(self.isc, pkname="/dev/nvme0n1")]
        for chosen in (str(self.esp).upper().encode() + b"\0", self.esp.bytes):
            self.assertEqual(tool.internal_isc(rows, chosen),
                             (self.isc["name"], self.isc["partuuid"]))

    def test_boot_partition_name_prefers_aurora_and_keeps_the_legacy_alias(self):
        legacy = uuid.uuid4()
        rows = {"blockdevices": [self.boot, self.isc]}
        with tempfile.TemporaryDirectory() as d:
            chosen = pathlib.Path(d)
            aurora = chosen / "aurora,efi-system-partition"
            asahi = chosen / "asahi,efi-system-partition"
            with mock.patch.object(tool, "CHOSEN", chosen), \
                    mock.patch.object(tool, "read_command",
                                      return_value=json.dumps(rows).encode()), \
                    mock.patch.object(tool, "verify_internal"):
                # Neither name: a refusal with a reason, not a missing file.
                with self.assertRaises(tool.Refused):
                    tool.live_partition()
                # The current name alone is enough.
                aurora.write_bytes(str(self.esp).encode() + b"\0")
                self.assertEqual(tool.live_partition(),
                                 (self.isc["name"], self.isc["partuuid"]))
                # It wins over the alias when both are there.
                asahi.write_bytes(str(legacy).encode() + b"\0")
                self.assertEqual(tool.live_partition(),
                                 (self.isc["name"], self.isc["partuuid"]))
                # A malformed current name does not hide a usable alias.
                aurora.write_bytes(b"not-a-uuid\0")
                asahi.write_bytes(self.esp.bytes)
                self.assertEqual(tool.live_partition(),
                                 (self.isc["name"], self.isc["partuuid"]))
                # The alias alone still works.
                aurora.unlink()
                self.assertEqual(tool.live_partition(),
                                 (self.isc["name"], self.isc["partuuid"]))
                asahi.write_bytes(b"not-a-uuid\0")
                with self.assertRaises(tool.Refused):
                    tool.live_partition()

    def test_internal_controller_and_device_number(self):
        with tempfile.TemporaryDirectory() as directory:
            root = pathlib.Path(directory)
            platform = root / "ans"
            part = platform / "disk" / "part"
            part.mkdir(parents=True)
            (root / "platform").mkdir()
            (root / "nvme-apple").mkdir()
            (platform / "subsystem").symlink_to(root / "platform")
            (platform / "driver").symlink_to(root / "nvme-apple")
            (part / "dev").write_text("0:0")
            with self.assertRaises(tool.Refused):
                tool.verify_internal(str(part), part.parent)
            node = mock.Mock(st_mode=stat.S_IFBLK, st_rdev=os.makedev(7, 3))
            real_stat = os.stat

            def inspect(path, *args, **kw):
                return node if path == str(part) and not kw else real_stat(path, *args, **kw)

            with mock.patch.object(tool.os, "stat", side_effect=inspect):
                with self.assertRaises(tool.Refused):
                    tool.verify_internal(str(part), part.parent)
                (part / "dev").write_text("7:3")
                tool.verify_internal(str(part), part.parent)
                (platform / "driver").unlink()
                (platform / "driver").symlink_to(root / "platform")
                with self.assertRaises(tool.Refused):
                    tool.verify_internal(str(part), part.parent)

    def test_refuse_wrong_or_ambiguous_store(self):
        for rows in ([self.boot], [self.isc], [self.boot, self.isc, self.isc],
                     [self.boot, self.isc, self.boot],
                     [self.boot, dict(self.isc, pkname="/dev/nvme0n1")],
                     [self.boot, dict(self.isc, parttype="other")]):
            with self.assertRaises(tool.Refused):
                tool.internal_isc(rows, self.esp.bytes)

    @staticmethod
    def entry(path, size, kind="f"):
        return f"{path}\t{kind}\t0600\t0\t0\t1\t{size}\t0\t0\t0\t8\t-\n".encode()

    def collect(self, files, *, infos=None, listing=None):
        inventory = iter(infos or [self.info, self.info])

        def read(reader, action, *args):
            self.assertEqual(reader, "apfuse")
            self.assertIn(self.isc["name"], args)
            if action == "info":
                return next(inventory)
            self.assertIn("--volume=7", args)
            self.assertIn("--volume_uuid=" + self.volume.upper(), args)
            if action == "walk":
                self.assertIn("--no-content", args)
                self.assertIn("--no-xattrs", args)
                if listing is not None:
                    return listing
                return b"".join(self.entry(p, len(data)) for p, data in files.items())
            self.assertEqual(action, "cat")
            return files[args[0]]

        partition = self.isc["name"], self.isc["partuuid"]
        with mock.patch.object(tool, "live_partition", return_value=partition), \
                mock.patch.object(tool, "read_command", side_effect=read):
            return tool.collect()

    def test_live_volume_only(self):
        listing = (self.entry("/live", len(chain())) + self.entry("/link", 1, "l")
                   + self.entry("/large", (1 << 20) + 1) + self.entry("/dir", 0, "d"))
        self.assertEqual(self.collect({"/live": chain()}, listing=listing), chain())
        self.assertIsNone(self.collect({}))
        self.assertEqual(self.collect({"/one": chain(), "/copy": chain()}), chain())

    def test_dcrt_is_preferred(self):
        older = chain(leaf(serial=3, not_before="250101000000Z"))
        other = pem(leaf("e" * 64, purpose=OTHER_KEY)).encode()
        for current in (factory_chain(), chain()):
            files = {"/MobileActivation/logs/old.der": older,
                     "/MobileActivation/logs/other.pem": other,
                     tool.DCRT_PATH: current}
            read = []
            self.assertEqual(self.collect(TrackingDict(files, read)), current)
            self.assertEqual(read, [tool.DCRT_PATH])
        # Without a usable dcrt.der the volume is searched.
        files = {"/MobileActivation/logs/old.der": older, "/MobileActivation/logs/other.pem": other,
                 tool.DCRT_PATH: chain() + b"\0"}
        with self.assertRaises(thc.ChainError):
            self.collect(files)
        files.pop("/MobileActivation/logs/old.der")
        self.assertEqual(self.collect(files), chain())

    def test_multiple_live_leaves_refused_even_with_same_subject(self):
        with self.assertRaises(thc.ChainError):
            self.collect({"/one": chain(), "/two": chain(leaf(serial=4))})

    def test_refuse_missing_duplicate_unreadable_or_wrong_role(self):
        for info in (b"container\n", self.info + self.info,
                     self.info + b"volume slot 1 (oid 42): unreadable\n",
                     self.info.replace(b"hardware", b"preboot"),
                     self.info.replace(b"Hardware", b"Preboot"),
                     self.info.replace(b"false", b"true")):
            with self.assertRaises(tool.Refused):
                self.collect({}, infos=[info])

    def test_recheck_checkpoint_and_uuid(self):
        for changed in (self.info.replace(b"121\n", b"122\n"),
                        self.info.replace(self.volume.encode(), str(uuid.uuid4()).encode())):
            with self.assertRaises(tool.Refused):
                self.collect({"/one": chain()}, infos=[self.info, changed])

    def test_refuse_partial_or_malformed_listing(self):
        for listing in (b"truncated", self.entry("/../bad", 1), self.entry("/one", 1),
                        self.entry("/file", 0) * 2, self.entry("/sub/" * 18, 0)):
            with self.assertRaises(tool.Refused):
                self.collect({"/one": chain()}, listing=listing)

    def test_write_is_atomic_and_keeps_a_different_chain(self):
        with tempfile.TemporaryDirectory() as d:
            out = os.path.join(d, "apple", "stac-host-chain.der")
            self.assertTrue(tool.write(out, chain()))
            self.assertEqual(pathlib.Path(out).read_bytes(), chain())
            self.assertEqual(os.stat(out).st_mode & 0o777, 0o644)
            self.assertFalse(tool.write(out, chain()))
            other = chain(leaf("e" * 64))
            with self.assertRaises(tool.Refused):
                tool.write(out, other)
            self.assertEqual(pathlib.Path(out).read_bytes(), chain())
            self.assertTrue(tool.write(out, other, force=True))
            self.assertEqual(pathlib.Path(out).read_bytes(), other)
            with self.assertRaises(tool.Refused):
                tool.write(out, leaf(), force=True)
            self.assertEqual(sorted(os.listdir(os.path.dirname(out))), ["stac-host-chain.der"])

    def test_default_output_follows_running_bundles(self):
        with tempfile.TemporaryDirectory() as d:
            second = os.path.join(d, "run")
            os.makedirs(second)
            self.assertEqual(tool.default_output((os.path.join(d, "lib"), second)),
                             os.path.join(second, "stac-host-chain.der"))

    def test_main_check_writes_nothing(self):
        with tempfile.TemporaryDirectory() as d:
            out = os.path.join(d, "out.der")
            with mock.patch.object(tool, "collect", return_value=chain()):
                self.assertEqual(tool.main(["-o", out, "--check"]), 0)
                self.assertFalse(os.path.exists(out))
                self.assertEqual(tool.main(["-o", out]), 0)
                self.assertEqual(pathlib.Path(out).read_bytes(), chain())
            for failure, status in ((None, 2), (thc.ChainError("ambiguous"), 1)):
                with mock.patch.object(tool, "collect", side_effect=[failure]):
                    self.assertEqual(tool.main(["-o", out, "--force"]), status)
                    self.assertEqual(pathlib.Path(out).read_bytes(), chain())


if __name__ == "__main__":
    unittest.main()
