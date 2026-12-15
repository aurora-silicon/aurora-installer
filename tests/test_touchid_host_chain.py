# SPDX-License-Identifier: MIT
"""Touch ID keyboard host certificate chain, on synthetic certificates only.

The certificates are built here (or by a throwaway openssl test CA) with the
chain's subject and issuer names. No Apple-issued certificate is used.
"""
import base64
import importlib.util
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


def certificate(subject, issuer, serial, not_before="260101000000Z", signature_size=70):
    alg = tlv(0x30, tlv(0x06, bytes.fromhex("2a8648ce3d040302")))
    validity = tlv(0x30, tlv(0x17, not_before.encode()) + tlv(0x17, b"260102000000Z"))
    key = tlv(0x30, tlv(0x30, tlv(0x06, bytes.fromhex("2a8648ce3d0201"))
                        + tlv(0x06, bytes.fromhex("2a8648ce3d030107")))
              + tlv(0x03, b"\x00\x04" + bytes([serial]) * 64))
    tbs = tlv(0x30, tlv(0xa0, tlv(0x02, b"\x02")) + tlv(0x02, bytes([1, serial])) + alg
              + name(issuer) + validity + name(subject) + key + tlv(0xa3, tlv(0x30, b"")))
    return tlv(0x30, tbs + alg + tlv(0x03, b"\x00" + b"\x5a" * signature_size))


def leaf(cn=HEX, unit="BAA Certification", issuer="Basic Attestation User Sub CA2",
         serial=1, not_before="260101000000Z", signature_size=70):
    return certificate([(CN, cn), (OU, unit), (O, "Apple Inc.")],
                       [(CN, issuer), (O, "Apple Inc.")], serial, not_before, signature_size)


def intermediate(serial=2):
    return certificate([(CN, "Basic Attestation User Sub CA2"), (O, "Apple Inc.")],
                       [(CN, "Basic Attestation User Root CA"), (O, "Apple Inc.")], serial)


def chain(l=None):
    return (l or leaf()) + intermediate()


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

    def test_other_certificates_ignored(self):
        for l in (leaf("A" * 64), leaf("a" * 63), leaf(unit="Other"),
                  leaf(issuer="Basic Attestation User Sub CA1")):
            self.assertIsNone(result(chain(l)))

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
        with tempfile.TemporaryDirectory() as d:
            def run(*args):
                subprocess.run(["openssl", *args], cwd=d, check=True, capture_output=True)

            def key(n):
                run("ecparam", "-name", "prime256v1", "-genkey", "-noout", "-out", n)

            for n in ("root.key", "sub.key", "leaf.key"):
                key(n)
            run("req", "-new", "-x509", "-key", "root.key", "-days", "1", "-out", "root.pem",
                "-subj", "/CN=Basic Attestation User Root CA/O=Apple Inc.")
            for k, subj, ca, cakey, out in (
                    ("sub.key", "/CN=Basic Attestation User Sub CA2/O=Apple Inc.",
                     "root.pem", "root.key", "sub.pem"),
                    ("leaf.key", f"/CN={HEX}/OU=BAA Certification/O=Apple Inc.",
                     "sub.pem", "sub.key", "leaf.pem")):
                run("req", "-new", "-key", k, "-subj", subj, "-out", "req.csr")
                run("x509", "-req", "-in", "req.csr", "-CA", ca, "-CAkey", cakey,
                    "-set_serial", "7", "-days", "1", "-out", out)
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
            col = thc.TouchIDHostChainFWCollection.__new__(thc.TouchIDHostChainFWCollection)
            col.fwfiles = []
            col.load(vol)
            self.assertEqual([fw.data for _, fw in col.files()], [chain()])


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
