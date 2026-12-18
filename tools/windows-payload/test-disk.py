#!/usr/bin/env python3
"""A disk image laid out as Aurora Installer leaves a Mac, for test-e2e.sh.

test-disk.py ids                          prints the partition IDs and offset
test-disk.py make OUTPUT SETUP-IMAGE [FILL]  writes the disk; FILL puts that
                                          file at the start of the Windows partition
"""

import struct
import sys
import uuid
import zlib

SECTOR = 4096
TYPES = {
    "system": "69646961-6700-11AA-AA11-00306543ECAC",
    "apfs": "7C3457EF-0000-11AA-AA11-00306543ECAC",
    "efi": "C12A7328-F81F-11D2-BA4B-00A0C93EC93B",
    "basic": "EBD0A0A2-B9E5-4433-87C0-68B6B72699C7",
    "recovery": "52637672-7900-11AA-AA11-00306543ECAC",
}
PARTS = [
    ("system", 128_000),
    ("apfs", 8_000_000),
    ("apfs", 1_500_000),
    ("efi", 128_000),
    ("efi", 2_441_407),
    ("basic", 15_625_000),
    ("recovery", 1_310_720),
]


def identity(index):
    return uuid.uuid5(uuid.NAMESPACE_OID, f"aurora-windows-e2e-{index}")


def layout():
    start = 6
    for index, (kind, count) in enumerate(PARTS):
        yield index, kind, start, count
        start += count


def header(own, other, table, last, crc):
    data = struct.pack(
        "<8sIIIIQQQQ16sQIII", b"EFI PART", 0x10000, 92, 0, 0, own, other, 6, last,
        identity("disk").bytes_le, table, 128, 128, crc,
    )
    return data[:16] + struct.pack("<I", zlib.crc32(data)) + data[20:]


def make(output, setup, fill):
    rows = list(layout())
    total = rows[-1][2] + rows[-1][3] + 5
    table = b"".join(
        uuid.UUID(TYPES[kind]).bytes_le + identity(index).bytes_le
        + struct.pack("<QQQ", start, start + count - 1, 0) + bytes(72)
        for index, kind, start, count in rows
    ).ljust(128 * 128, b"\0")
    crc = zlib.crc32(table)
    protective = bytearray(SECTOR)
    protective[446:462] = b"\0\0\2\0\xee\xff\xff\xff" + struct.pack("<II", 1, total - 1)
    protective[510:512] = b"\x55\xaa"
    with open(output, "wb") as disk:
        disk.truncate(total * SECTOR)
        for sector, data in [
            (0, bytes(protective)),
            (1, header(1, total - 1, 2, total - 6, crc)),
            (2, table),
            (total - 5, table),
            (total - 1, header(total - 1, 1, total - 5, total - 6, crc)),
        ]:
            disk.seek(sector * SECTOR)
            disk.write(data)
        for index, path in [(4, setup), (5, fill)]:
            if path:
                disk.seek(rows[index][2] * SECTOR)
                with open(path, "rb") as source:
                    while chunk := source.read(16 << 20):
                        disk.write(chunk)


if __name__ == "__main__":
    if sys.argv[1:] == ["ids"]:
        rows = list(layout())
        print(rows[4][2] * SECTOR, identity(4), identity(5))
    elif len(sys.argv) in (4, 5) and sys.argv[1] == "make":
        make(sys.argv[2], sys.argv[3], sys.argv[4] if len(sys.argv) == 5 else None)
    else:
        sys.exit(__doc__)
