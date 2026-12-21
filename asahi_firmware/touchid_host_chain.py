# SPDX-License-Identifier: MIT
"""The host certificate chain a Magic Keyboard with Touch ID pairs with.

The chain is two concatenated DER certificates: the certificate of this Mac's
device attestation key and its intermediate. Chains issued online use the
intermediate "Basic Attestation User Sub CA2"; chains provisioned at the
factory use "Basic Attestation Factory Sub CA3". Both intermediates are
issued by "Basic Attestation User Root CA". The leaf is recognised by Apple's
key usage properties extension (1.2.840.113635.100.8.5), whose attestation
purpose ([10] INTEGER) is 4 for the device attestation key. The same
intermediates also issue certificates for other enclave keys with other
purposes; those never pair a keyboard and are ignored. The leaf is bound to
this Mac's Secure Enclave, so it is per-machine data and is only ever
written into this Mac's own vendor firmware.

macOS keeps the chain on the Hardware volume at MobileActivation/dcrt/dcrt.der,
which is used whenever it holds a valid chain. Without one, the volume is
searched by content: raw DER, and base64 (PEM, or a property list's <data>).
The kernel checks the leaf against the enclave before it uses the chain, so
only the structure is checked here and never the validity dates.
"""
import base64, binascii, logging, os, re, stat
from .core import FWFile

log = logging.getLogger("asahi_firmware.touchid_host_chain")

FILENAME = "apple/stac-host-chain.der"
HARDWARE_ROOT = "/System/Volumes/Hardware"
# The chain's own path on the Hardware volume.
DCRT = ("MobileActivation", "dcrt", "dcrt.der")
ROOT_ISSUER = "Basic Attestation User Root CA"
INTERMEDIATES = ("Basic Attestation User Sub CA2", "Basic Attestation Factory Sub CA3")
# linux drivers/soc/apple/stac_ta_wire.rs limits the full pair to CHAIN_MAX.
MAX_CHAIN = 4096
MAX_CERTIFICATE = 16 << 10
MAX_BASE64_RUN = 1 << 16

OID_CN = b"\x55\x04\x03"
OID_KEY_USAGE_PROPERTIES = bytes.fromhex("2a864886f763640805")  # 1.2.840.113635.100.8.5
PURPOSE_TAG = 0xaa  # [10], constructed, holding an INTEGER
PURPOSE_DEVICE_ATTESTATION = 4
STRING_TAGS = (0x0c, 0x13, 0x16, 0x14)
BASE64_RUN = re.compile(rb"MII[A-Za-z0-9+/\t\n\r ]*(={0,2})")

LEAF, INTERMEDIATE = "leaf", "intermediate"


class ChainError(Exception):
    """Several different chains, a leaf without its intermediate, or a scan
    that reached its bounds."""


class Certificate(object):
    """issuer and subject are the encoded Names, which must match exactly
    for a leaf to chain to an intermediate."""
    __slots__ = ("kind", "der", "issuer", "subject")

    def __init__(self, kind, der, issuer, subject):
        self.kind, self.der, self.issuer, self.subject = kind, der, issuer, subject


def element(b, off, end, long_tags=False):
    """One definite, minimally encoded TLV: (tag, start, end) or None. High
    tag numbers (at most four tag bytes, the tag then being those bytes as
    one big-endian integer) are only read with long_tags."""
    if off < 0 or off + 2 > end:
        return None
    tag, pos = b[off], off + 1
    if tag & 0x1f == 0x1f:
        if not long_tags or b[pos] == 0x80:
            return None
        while True:
            if pos >= end or pos - off > 3:
                return None
            tag = tag << 8 | b[pos]
            pos += 1
            if not tag & 0x80:
                break
        if pos >= end:
            return None
    first = b[pos]
    start, length = pos + 1, first
    if first >= 0x80:
        count = first & 0x7f
        if count < 1 or count > 3 or start + count > end or b[start] == 0:
            return None
        length = int.from_bytes(b[start:start + count], "big")
        if length < 0x80:
            return None
        start += count
    if length > end - start:
        return None
    return tag, start, start + length


def children(b, parent, maximum=64, long_tags=False):
    """The children of a constructed element; they must fill it exactly."""
    _, off, end = parent
    out = []
    while off < end:
        child = element(b, off, end, long_tags) if len(out) < maximum else None
        if child is None:
            return None
        out.append(child)
        off = child[2]
    return out


def name(b, el):
    """An X.501 Name as [(oid, str or None)], or None when malformed."""
    if el[0] != 0x30:
        return None
    sets = children(b, el)
    if sets is None:
        return None
    out = []
    for s in sets:
        attrs = children(b, s) if s[0] == 0x31 else None
        if attrs is None:
            return None
        for a in attrs:
            parts = children(b, a) if a[0] == 0x30 else None
            if parts is None or len(parts) != 2 or parts[0][0] != 0x06:
                return None
            value = None
            if parts[1][0] in STRING_TAGS:
                try:
                    value = bytes(b[parts[1][1]:parts[1][2]]).decode("utf-8")
                except UnicodeDecodeError:
                    value = None
            out.append((bytes(b[parts[0][1]:parts[0][2]]), value))
    return out


def single(attrs, oid):
    values = [v for o, v in attrs if o == oid]
    return values[0] if len(values) == 1 else None


def attestation_purpose(b, extensions):
    """The attestation purpose in the key usage properties of a certificate's
    [3] extensions element, or None when it is missing or malformed."""
    outer = children(b, extensions, 1)
    if not outer or outer[0][0] != 0x30:
        return None
    entries = children(b, outer[0])
    if entries is None:
        return None
    values = []
    for entry in entries:
        parts = children(b, entry, 3) if entry[0] == 0x30 else None
        if not parts or len(parts) < 2 or parts[0][0] != 0x06 or parts[-1][0] != 0x04:
            return None
        if bytes(b[parts[0][1]:parts[0][2]]) == OID_KEY_USAGE_PROPERTIES:
            values.append(parts[-1])
    if len(values) != 1:
        return None
    properties = element(b, values[0][1], values[0][2])
    if properties is None or properties[0] != 0x30 or properties[2] != values[0][2]:
        return None
    items = children(b, properties, long_tags=True)
    purposes = [i for i in items or () if i[0] == PURPOSE_TAG]
    if len(purposes) != 1:
        return None
    number = children(b, purposes[0], 1)
    if not number or number[0][0] != 0x02 or not 1 <= number[0][2] - number[0][1] <= 4:
        return None
    return int.from_bytes(b[number[0][1]:number[0][2]], "big", signed=True)


def certificate(b, off, end=None):
    """The host leaf or its intermediate at `off`, or None."""
    end = len(b) if end is None else end
    outer = element(b, off, end)
    if outer is None or outer[0] != 0x30 or outer[2] - off > MAX_CERTIFICATE:
        return None
    parts = children(b, outer, 3)
    if not parts or len(parts) != 3 or [p[0] for p in parts] != [0x30, 0x30, 0x03]:
        return None
    fields = children(b, parts[0], 10)
    if fields is None:
        return None
    if fields and fields[0][0] == 0xa0:
        fields = fields[1:]
    if len(fields) < 6 or [f[0] for f in fields[:6]] != [0x02, 0x30, 0x30, 0x30, 0x30, 0x30]:
        return None
    previous = 0xa0
    for f in fields[6:]:
        if f[0] <= previous or f[0] > 0xa3:
            return None
        previous = f[0]
    issuer, subject = name(b, fields[2]), name(b, fields[4])
    if issuer is None or subject is None:
        return None
    issuer_cn, subject_cn = single(issuer, OID_CN), single(subject, OID_CN)
    if issuer_cn is None or subject_cn is None:
        return None
    der = bytes(b[off:outer[2]])
    names = bytes(b[fields[2][1]:fields[2][2]]), bytes(b[fields[4][1]:fields[4][2]])
    if subject_cn in INTERMEDIATES and issuer_cn == ROOT_ISSUER:
        return Certificate(INTERMEDIATE, der, *names)
    extensions = [f for f in fields[6:] if f[0] == 0xa3]
    if (issuer_cn in INTERMEDIATES and extensions
            and attestation_purpose(b, extensions[0]) == PURPOSE_DEVICE_ATTESTATION):
        return Certificate(LEAF, der, *names)
    return None


def issued_by(leaf, intermediate):
    return leaf.issuer == intermediate.subject


class Found(object):
    def __init__(self):
        self.leaves = {}          # der: Certificate
        self.intermediates = {}   # der: Certificate
        self.adjacent = []        # (leaf der, intermediate der)


def scan_der(b, found):
    """Every 30 82 that starts a matching certificate. A leaf followed
    directly by its intermediate is recorded as a pair."""
    off, last_leaf = 0, None
    while True:
        off = b.find(b"\x30\x82", off)
        if off < 0:
            return
        cert = certificate(b, off)
        if cert is None:
            off += 1
            continue
        if cert.kind == LEAF:
            found.leaves[cert.der] = cert
            last_leaf = (cert, off + len(cert.der))
        else:
            found.intermediates[cert.der] = cert
            if last_leaf is not None and last_leaf[1] == off and issued_by(last_leaf[0], cert):
                found.adjacent.append((last_leaf[0].der, cert.der))
        off += len(cert.der)


def scan_base64(b, found):
    """Base64 runs (whitespace allowed inside) starting with MII, the
    encoding of a DER SEQUENCE with a two-byte length."""
    off = 0
    while True:
        m = BASE64_RUN.search(b, off)
        if m is None:
            return
        text = re.sub(rb"[\t\n\r ]", b"", m.group(0)[:MAX_BASE64_RUN])
        core = text.rstrip(b"=")
        pad = len(text) - len(core)
        if len(text) % 4:
            text = core[:len(core) - len(core) % 4]
        elif pad == 0:
            text = core
        try:
            scan_der(base64.b64decode(text, validate=True), found)
        except (binascii.Error, ValueError):
            pass
        off = max(m.end(), m.start() + 3)


def certificates(data):
    found = Found()
    data = bytes(data)
    scan_der(data, found)
    scan_base64(data, found)
    return found


def is_chain(data):
    """Exactly a leaf followed by its intermediate, nothing else."""
    if len(data) > MAX_CHAIN:
        return False
    data = bytes(data)
    leaf = certificate(data, 0)
    if leaf is None or leaf.kind != LEAF:
        return False
    inter = certificate(data, len(leaf.der))
    return inter is not None and inter.kind == INTERMEDIATE and issued_by(leaf, inter) \
        and len(leaf.der) + len(inter.der) == len(data)


class ChainScanner(object):
    """Accumulate certificates across files, including identical copies
    and files containing both certificates in separate records."""

    def __init__(self):
        self.leaves = {}
        self.intermediates = {}
        self.paired = {}

    def add(self, data):
        found = certificates(data)
        self.leaves.update(found.leaves)
        self.intermediates.update(found.intermediates)
        for leaf, inter in found.adjacent:
            self.paired.setdefault(leaf, set()).add(inter)
        if not found.adjacent and len(found.leaves) == 1 and len(found.intermediates) == 1:
            (leaf, cert), = found.leaves.items()
            (inter, issuer), = found.intermediates.items()
            if issued_by(cert, issuer):
                self.paired.setdefault(leaf, set()).add(inter)

    def result(self):
        """Only byte-identical copies count as a single leaf."""
        if not self.leaves:
            return None
        if len(self.leaves) != 1:
            raise ChainError(f"{len(self.leaves)} different host certificate chains")
        (leaf, cert), = self.leaves.items()
        candidates = self.paired.get(leaf) or \
            {der for der, inter in self.intermediates.items() if issued_by(cert, inter)}
        if not candidates:
            raise ChainError("a host certificate without its intermediate")
        if len(candidates) != 1:
            raise ChainError(f"{len(candidates)} intermediates for the host certificate")
        chain = leaf + next(iter(candidates))
        if len(chain) > MAX_CHAIN:
            raise ChainError("host certificate chain exceeds the keyboard transport limit")
        return chain


def read_dcrt(root):
    """The chain at DCRT under root when it is a valid chain, else None.
    Symlinks and other mounts are not followed."""
    flags = os.O_RDONLY | getattr(os, "O_CLOEXEC", 0)
    try:
        fd = os.open(root, flags | os.O_DIRECTORY | os.O_NOFOLLOW)
    except OSError:
        return None
    try:
        dev = os.fstat(fd).st_dev
        for part in DCRT[:-1]:
            sub = os.open(part, flags | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=fd)
            os.close(fd)
            fd = sub
            if os.fstat(fd).st_dev != dev:
                return None
        child = os.open(DCRT[-1], flags | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=fd)
        with os.fdopen(child, "rb") as f:
            st = os.fstat(f.fileno())
            if not stat.S_ISREG(st.st_mode) or st.st_dev != dev:
                return None
            data = f.read(MAX_CHAIN + 1)
    except OSError:
        return None
    finally:
        os.close(fd)
    return data if is_chain(data) else None


def scan_tree(root, max_file=1 << 20, max_entries=20000, max_total=128 << 20, max_depth=16):
    """Bounded walk of one volume. Symlinks, other mounts, special files and
    files over max_file are skipped; unreadable entries are skipped. Returns
    (chain or None, number of unreadable entries)."""
    scanner = ChainScanner()
    try:
        st = os.lstat(root)
    except FileNotFoundError:
        return None, 0
    except OSError:
        return None, 1
    if not stat.S_ISDIR(st.st_mode):
        return None, 0
    dev = st.st_dev
    counts = {"entries": 0, "total": 0, "unreadable": 0}

    def walk(path, depth):
        if depth > max_depth:
            raise ChainError("the scan reached its depth bound")
        try:
            names = sorted(os.listdir(path))
        except OSError:
            counts["unreadable"] += 1
            return
        counts["entries"] += len(names)
        if counts["entries"] > max_entries:
            raise ChainError("the scan reached its file count bound")
        for n in names:
            p = os.path.join(path, n)
            try:
                st = os.lstat(p)
            except OSError:
                counts["unreadable"] += 1
                continue
            if st.st_dev != dev:
                continue
            if stat.S_ISDIR(st.st_mode):
                walk(p, depth + 1)
            elif stat.S_ISREG(st.st_mode) and 0 < st.st_size <= max_file:
                try:
                    fd = os.open(p, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK
                                 | getattr(os, "O_CLOEXEC", 0))
                except OSError:
                    counts["unreadable"] += 1
                    continue
                try:
                    try:
                        f = os.fdopen(fd, "rb")
                    except BaseException:
                        os.close(fd)
                        raise
                    with f:
                        fst = os.fstat(f.fileno())
                        if not stat.S_ISREG(fst.st_mode) or fst.st_dev != dev:
                            continue
                        data = f.read(max_file + 1)
                except OSError:
                    counts["unreadable"] += 1
                    continue
                if len(data) > max_file:
                    continue
                if len(data) > max_total - counts["total"]:
                    raise ChainError("the scan reached its total size bound")
                counts["total"] += len(data)
                scanner.add(data)

    walk(root, 0)
    return scanner.result(), counts["unreadable"]


class TouchIDHostChainFWCollection(object):
    """Absence is valid: a Mac that never paired such a keyboard has no
    chain. Any failure leaves the chain out and is logged once."""

    def __init__(self, path=None):
        self.fwfiles = []
        if path is None:
            self.load()
        else:
            self.update(path)

    def files(self):
        return self.fwfiles

    def _add(self, data):
        if not is_chain(data):
            log.warning("Touch ID keyboard host certificate chain is malformed; not saved")
            return
        self.fwfiles.append((FILENAME, FWFile(FILENAME, data)))

    def update(self, path):
        try:
            with open(os.path.join(path, FILENAME), "rb") as f:
                data = f.read(MAX_CHAIN + 1)
        except FileNotFoundError:
            log.info("No Touch ID keyboard host certificate chain in the firmware archive")
            return
        except OSError as e:
            log.warning(f"Unable to read the Touch ID keyboard host certificate chain: {e}")
            return
        self._add(data)

    def load(self, root=HARDWARE_ROOT):
        chain = read_dcrt(root)
        if chain is not None:
            self._add(chain)
            log.info(f"  Collected {FILENAME} from {'/'.join(DCRT)}")
            return
        try:
            chain, unreadable = scan_tree(root)
        except (ChainError, OSError) as e:
            log.warning(f"Touch ID keyboard host certificate chain not collected: {e}")
            return
        if chain is None:
            log.info("No Touch ID keyboard host certificate chain on the Hardware volume"
                     + (f" ({unreadable} entries unreadable)" if unreadable else ""))
            return
        self._add(chain)
        if self.fwfiles:
            log.info(f"  Collected {FILENAME}")
