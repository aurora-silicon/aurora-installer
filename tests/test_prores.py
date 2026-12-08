# SPDX-License-Identifier: MIT
"""The ProRes initialization-row locator, on synthetic Mach-O images only.

The images are built from scratch: made-up rows, made-up addresses and a few
hand-assembled instructions. Nothing here comes from macOS.
"""
import pathlib
import struct
import sys
import unittest

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1]))

from asahi_firmware import prores as P  # noqa: E402

BASE = 0xFFFFFE0007000000
TEXT = BASE + 0x4000
CONST = BASE + 0x8000


def rows(count, seed):
    return [(i * 4 + 0x100, 0xFF << (i % 4 * 8), ((seed + i) % 0xFF) << (i % 4 * 8))
            for i in range(count)]


def standard(seed=1):
    # (family, number, rows, leading underscore on the table symbol)
    return [["scodec_sys", 3, rows(82, seed), True],
            ["prores", 5, rows(80, seed + 7), False],
            ["af_scodecaxi2af", 9, rows(62, seed + 13), True]]


# (family, number, soc, table index)
SELECTORS = [("scodec_sys", 3, 0x6041, 0), ("prores", 5, 0x6041, 1),
             ("af_scodecaxi2af", 9, 0x6041, 2)]


def segment(name, section, address, data, offset):
    return (struct.pack("<II16sQQQQiiII", 0x19, 152, name, address, len(data), offset,
                        len(data), 5, 5, 1, 0)
            + struct.pack("<16s16sQQIIIIIIII", section, name, address, len(data), offset,
                          0, 0, 0, 0, 0, 0, 0))


def image(tables, selectors, origin=0, filetype=0xB, callers=()):
    const = bytearray()
    addresses = []
    for table in tables:
        addresses.append(CONST + len(const))
        const += bytes((len(table[2]) + 1) * 8)
    symbols, slots, gaps = [], bytearray(), 1
    for table in tables:
        for row in table[2]:
            # Pseudo-random gaps, so no shifted window of fig entries decodes.
            gaps = (gaps * 6364136223846793005 + 1442695040888963407) & (2**64 - 1)
            const += bytes(8 * (gaps >> 61))
            address = CONST + len(const)
            const += bytes(8)
            symbols.append(("_fig_%x_32_%x_%x_null" % row, 2, address))
            slots += struct.pack("<Q", address - BASE)
        slots += struct.pack("<Q", 0)  # the end: no fig entry at the base
    const[:len(slots)] = slots
    for table, address in zip(tables, addresses):
        prefix = "_" if table[3] else ""
        symbols.append((f"{prefix}tunableh_{table[0]}_figs_{table[1]}.figs", 2, address))
    text = bytearray()
    selector_addrs = []
    for sel in selectors:
        pc = TEXT + len(text)
        selector_addrs.append(pc)
        if len(sel) == 4:
            family, number, soc, index = sel
            symbols.append((f"_tunableh_{family}_figs_{number}_apply_to", 1, pc))
            target = addresses[index]
            pages = ((target & ~0xFFF) - ((pc + 4) & ~0xFFF)) >> 12
            text += struct.pack("<IIII", 0x52800000 | (soc & 0xFFFF) << 5,
                                0x90000008 | (pages & 3) << 29 | ((pages >> 2) & 0x7FFFF) << 5,
                                0x91000108 | (target & 0xFFF) << 10, 0xD65F03C0)
        else:
            # Multi-chip selector: (family, number, soc_a, idx_a, soc_b, idx_b)
            # Branches on CMP w8, w9 / B.EQ / B.NE and returns with RETABSPPC.
            family, number, soc_a, idx_a, soc_b, idx_b = sel
            symbols.append((f"_tunableh_{family}_figs_{number}_apply_to", 1, pc))
            tgt_a, tgt_b = addresses[idx_a], addresses[idx_b]
            pages_b = ((tgt_b & ~0xFFF) - ((pc + 24) & ~0xFFF)) >> 12
            pages_a = ((tgt_a & ~0xFFF) - ((pc + 40) & ~0xFFF)) >> 12
            text += struct.pack(
                "<IIIIIIIIIIIII",
                0x52800009 | (soc_a & 0xFFFF) << 5,  # +0:  MOVZ w9, #soc_a
                0x6B09011F,                           # +4:  CMP w8, w9
                0x54000100,                           # +8:  B.EQ +40 (+32 bytes)
                0x52800009 | (soc_b & 0xFFFF) << 5,  # +12: MOVZ w9, #soc_b
                0x6B09011F,                           # +16: CMP w8, w9
                0x54000081,                           # +20: B.NE +36 (+16 bytes)
                0x90000008 | (pages_b & 3) << 29 | ((pages_b >> 2) & 0x7FFFF) << 5,
                0x91000108 | (tgt_b & 0xFFF) << 10,
                0xD65F03C0,                           # +32: RET
                0x5520001F,                           # +36: RETABSPPC #0
                0x90000008 | (pages_a & 3) << 29 | ((pages_a >> 2) & 0x7FFFF) << 5,
                0x91000108 | (tgt_a & 0xFFF) << 10,
                0xD65F03C0,                           # +48: RET
            )
    for caller_name, sel_idx in callers:
        pc = TEXT + len(text)
        symbols.append((caller_name, 1, pc))
        delta = (selector_addrs[sel_idx] - pc) >> 2
        text += struct.pack("<I", 0x14000000 | (delta & 0x3FFFFFF))
    if not text:
        text += struct.pack("<I", 0xD65F03C0)
    strings, nlist = bytearray(b"\0"), bytearray()
    for name, section, value in symbols:
        nlist += struct.pack("<IBBHQ", len(strings), 0x0E, section, 0, value)
        strings += name.encode() + b"\0"
    symoff = origin + 0x2000 + ((len(const) + 0xFFF) & ~0xFFF)
    commands = (segment(b"__TEXT_EXEC", b"__text", TEXT, text, origin + 0x1000)
                + segment(b"__DATA_CONST", b"__const", CONST, const, origin + 0x2000)
                + struct.pack("<IIIIII", 2, 24, symoff, len(symbols), symoff + len(nlist),
                              len(strings)))
    out = bytearray(struct.pack("<IIIIIIII", 0xFEEDFACF, 0x0100000C, 0, filetype, 3,
                                len(commands), 0, 0) + commands)
    out += bytes(0x1000 - len(out)) + text
    out += bytes(0x2000 - len(out)) + const
    out += bytes(symoff - origin - len(out)) + nlist + strings
    return bytes(out)


def collection(entry, name="com.apple.driver.AppleProResHW"):
    identifier = name.encode() + b"\0"
    size = (32 + len(identifier) + 7) & ~7
    command = struct.pack("<IIQQII", 0x80000035, size, BASE, 0x4000, 32, 0) + identifier
    command += bytes(size - len(command))
    out = struct.pack("<IIIIIIII", 0xFEEDFACF, 0x0100000C, 0, 0xC, 1, len(command), 0, 0)
    out += command
    return out + bytes(0x4000 - len(out)) + entry


def expected(tables):
    out = bytearray(struct.pack("<4sIII", b"APRI", 1, 0x6041, 3))
    for index, table in enumerate(tables):
        out += struct.pack("<II", index + 1, len(table[2]))
        for row in table[2]:
            out += struct.pack("<III", *row)
    return bytes(out)


class ProResTest(unittest.TestCase):
    def test_thin_image(self):
        tables = standard()
        blob = P.extract(image(tables, SELECTORS))
        self.assertEqual(blob, expected(tables))
        self.assertEqual(len(blob), 2728)

    def test_kernel_collection_entry(self):
        tables = standard(40)
        self.assertEqual(P.extract(collection(image(tables, SELECTORS, origin=0x4000))),
                         expected(tables))

    def test_collection_without_the_kext(self):
        entry = image(standard(), SELECTORS, origin=0x4000)
        self.assertIsNone(P.extract(collection(entry, "com.apple.driver.Other")))

    def test_no_t6041_selector(self):
        selectors = [(f, n, 0x8140, i) for f, n, _s, i in SELECTORS]
        self.assertIsNone(P.extract(image(standard(), selectors)))

    def test_other_selectors_are_ignored(self):
        others = standard(90)
        for table in others:
            table[1] += 20
        selectors = SELECTORS + [(t[0], 30, 0x8112, i + 3) for i, t in enumerate(others)]
        tables = standard() + others
        self.assertEqual(P.extract(image(tables, selectors)), expected(tables[:3]))

    def test_damaged_table(self):
        tables = standard()
        offset, mask, _value = tables[1][2][10]
        tables[1][2][10] = (offset, mask, ~mask & 0xFFFFFFFF)
        with self.assertRaisesRegex(P.ProResError, "ProRes core: .* found 0"):
            P.extract(image(tables, SELECTORS))

    def test_wrong_count(self):
        tables = standard()
        tables[2][2].pop()
        with self.assertRaisesRegex(P.ProResError, "SCODEC wrapper: .* found 0"):
            P.extract(image(tables, SELECTORS))

    def test_duplicate_offset(self):
        tables = standard()
        tables[0][2][5] = (tables[0][2][4][0],) + tables[0][2][5][1:]
        with self.assertRaises(P.ProResError):
            P.extract(image(tables, SELECTORS))

    def test_two_t6041_tables(self):
        tables = standard() + [["prores", 6, rows(80, 77), True]]
        with self.assertRaisesRegex(P.ProResError, "ProRes core: .* found 2"):
            P.extract(image(tables, SELECTORS + [("prores", 6, 0x6041, 3)]))

    def test_missing_family(self):
        with self.assertRaises(P.ProResError):
            P.extract(image(standard(), SELECTORS[:2]))

    def test_truncated_input(self):
        with self.assertRaises(P.ProResError):
            P.extract(image(standard(), SELECTORS)[:0x1800])
        with self.assertRaises(P.ProResError):
            P.extract(b"\1\2\3")

    def test_section_past_the_address_space(self):
        # The native reader has the same two cases
        # (ProResInitFirmwareTests.swift): a function that runs to the end of
        # a section which wraps is no selector, and code further into a
        # section than any file offset is not read.
        address = 32 + 72 + 32  # the __text section header: address, then size
        data = bytearray(image(standard(), [("prores", 5, 0x6041, 1)]))
        struct.pack_into("<Q", data, address + 8, 2**64 - 1 - 0x1000)
        self.assertIsNone(P.extract(bytes(data)))
        data = bytearray(image(standard(), SELECTORS))
        struct.pack_into("<QQ", data, address, 0, 2**64 - 1)
        self.assertIsNone(P.extract(bytes(data)))

    def test_failures_carry_no_row_data(self):
        tables = standard()
        tables[0][2][0] = (0x100, 0xFF, 0x12345678)
        with self.assertRaises(P.ProResError) as caught:
            P.extract(image(tables, SELECTORS))
        self.assertNotIn("12345678", str(caught.exception))

    def test_chips(self):
        self.assertEqual(P.CHIPS, {0x6040, 0x6041, 0x6050, 0x8132, 0x8142, 0x8152})
        self.assertEqual(P.name_for(0x6040), "apple/prores-t6041-init.bin")
        self.assertEqual(P.name_for(0x6041), "apple/prores-t6041-init.bin")
        self.assertEqual(P.name_for(0x6050), "apple/prores-t6050-init.bin")
        self.assertEqual(P.name_for(0x8132), "apple/prores-t8132-init.bin")
        self.assertEqual(P.name_for(0x8142), "apple/prores-t8142-init.bin")
        self.assertEqual(P.name_for(0x8152), "apple/prores-t8152-init.bin")
        self.assertIsNone(P.name_for(0x6000))
        for chip in (0x6000, 0x6020, 0x6031, 0x8103, 0x8140):
            self.assertNotIn(chip, P.CHIPS)

    def test_t8132_thin_and_collection(self):
        tables = [["scodec_sys", 4, rows(82, 3), True],
                  ["prores", 6, rows(80, 11), False],
                  ["af_scodecaxi2af", 10, rows(48, 19), True]]
        selectors = [("scodec_sys", 4, 0x8132, 0),
                     ("prores", 6, 0x8132, 1),
                     ("af_scodecaxi2af", 10, 0x8132, 2)]
        raw = image(tables, selectors)
        blob = P.extract(raw, chip=0x8132)
        exp = bytearray(struct.pack("<4sIII", b"APRI", 1, 0x8132, 3))
        for idx, tbl in enumerate(tables):
            exp += struct.pack("<II", idx + 1, len(tbl[2]))
            for row in tbl[2]:
                exp += struct.pack("<III", *row)
        self.assertEqual(blob, bytes(exp))
        self.assertEqual(len(blob), 2560)
        self.assertEqual(P.extract(collection(raw), chip=0x8132), bytes(exp))
        self.assertIsNone(P.extract(raw, chip=0x6041))

    def test_t8152_thin_and_collection(self):
        # Multi-chip selectors (0x8152 + 0x8142) plus distractor ced/ssw
        # callers to exercise branch isolation and SCODEC caller scoping.
        sc_8152 = rows(82, 5)
        sc_8142 = rows(82, 41)
        pr_8152 = rows(80, 13)
        pr_8142 = rows(80, 53)
        ced_8152 = rows(11, 21)
        ced_8142 = rows(11, 61)
        ced_val = rows(11, 71)
        ssw_8152 = [(0x0, 0xFF, 0x42)]
        ssw_other = [(0x4, 0xFF, 0x24)]
        tables = [
            ["scodec_sys", 32, sc_8152, True],
            ["scodec_sys", 31, sc_8142, True],
            ["prores", 54, pr_8152, False],
            ["prores", 53, pr_8142, True],
            ["ced", 273, ced_8152, True],
            ["ced", 271, ced_8142, True],
            ["ced", 272, ced_val, True],
            ["ssw", 1, ssw_8152, True],
            ["ssw", 2, ssw_other, True],
        ]
        selectors = [
            ("scodec_sys", 37, 0x8152, 0, 0x8142, 1),
            ("prores", 59, 0x8152, 2, 0x8142, 3),
            ("ced", 283, 0x8152, 4, 0x8142, 5),
            ("ced", 282, 0x8152, 6, 0x8142, 5),
            ("ssw", 5, 0x8152, 7, 0x8142, 7),
            ("ssw", 18, 0x8152, 8),
        ]
        callers = [
            ("_tunableh_die_0_soc_subsystem2_scodec_scodec_ced_default_apply_to", 2),
            ("_tunableh_die_0_soc_subsystem2_scodec_scodec_ced_cllt_validation_apply_to", 3),
            ("_tunableh_die_0_soc_subsystem2_scodec_scodec_sys_ssw_default_apply_to", 4),
            ("_tunableh_die_0_soc_subsystem1_display_ext0_ssw_default_apply_to", 5),
        ]
        raw = image(tables, selectors, callers=callers)
        blob = P.extract(raw, chip=0x8152)
        ctrl = ced_8152 + [(o + 0x1000, m, v) for o, m, v in ssw_8152]
        exp = bytearray(struct.pack("<4sIII", b"APRI", 1, 0x8152, 4))
        for bid, blk in ((1, sc_8152), (2, pr_8152), (3, ()), (4, ctrl)):
            exp += struct.pack("<II", bid, len(blk))
            for row in blk:
                exp += struct.pack("<III", *row)
        self.assertEqual(blob, bytes(exp))
        self.assertEqual(len(blob), 2136)
        self.assertEqual(P.extract(collection(raw), chip=0x8152), bytes(exp))
        self.assertIsNone(P.extract(raw, chip=0x6041))

    @staticmethod
    def apri(soc, blocks):
        out = bytearray(struct.pack("<4sIII", b"APRI", 1, soc, len(blocks)))
        for bid, blk in enumerate(blocks, 1):
            out += struct.pack("<II", bid, len(blk))
            for row in blk:
                out += struct.pack("<III", *row)
        return bytes(out)

    def t6050_image(self, callers=True):
        # Two engines take core rows for 0x6050: the SCODEC ProRes engine
        # (table 1) and a second engine (table 2). Only the first is ours.
        tables = [["scodec_sys", 40, rows(82, 7), True],
                  ["prores", 53, rows(80, 17), True],
                  ["prores", 88, rows(80, 29), True],
                  ["af_scodecaxi2af", 41, rows(62, 37), True],
                  ["ced", 271, rows(11, 43), True],
                  ["ssw", 1, [(0x0, 0xFF, 0x11)], True]]
        selectors = [("scodec_sys", 50, 0x6050, 0),
                     ("prores", 79, 0x6050, 1),
                     ("prores", 93, 0x6050, 2),
                     ("af_scodecaxi2af", 51, 0x6050, 3),
                     ("ced", 283, 0x6050, 4),
                     ("ssw", 5, 0x6050, 5)]
        wrappers = [
            ("_tunableh_die_0_soc_subsystem3_s_codec_prores0_default_apply_to", 1),
            ("_tunableh_die_0_soc_subsystem4_other_prores_default_apply_to", 2),
            ("_tunableh_die_0_soc_subsystem3_scodec_scodec_ced_default_apply_to", 4),
            ("_tunableh_die_0_soc_subsystem3_scodec_scodec_sys_ssw_default_apply_to", 5),
        ]
        if not callers:
            wrappers = [w for w in wrappers if "prores0" not in w[0]]
        return tables, image(tables, selectors, callers=wrappers)

    def test_t6050_core_from_the_codec_engine(self):
        tables, raw = self.t6050_image()
        ctrl = tables[4][2] + [(o + 0x1000, m, v) for o, m, v in tables[5][2]]
        exp = self.apri(0x6050, [tables[0][2], tables[1][2], tables[3][2], ctrl])
        self.assertEqual(P.extract(raw, chip=0x6050), exp)
        self.assertEqual(len(exp), 2880)
        self.assertEqual(P.extract(collection(raw), chip=0x6050), exp)
        self.assertIsNone(P.extract(raw, chip=0x6041))

    def test_t6050_core_needs_the_codec_engine_wrapper(self):
        _tables, raw = self.t6050_image(callers=False)
        with self.assertRaisesRegex(P.ProResError, "1 T6050 block"):
            P.extract(raw, chip=0x6050)

    def test_t8142_thin_and_collection(self):
        # T8142 shares a CED selector with T8152 and has its own 38-row wrapper.
        tables = [["scodec_sys", 31, rows(82, 41), True],
                  ["prores", 53, rows(80, 53), True],
                  ["af_scodecaxi2af", 12, rows(38, 59), True],
                  ["ced", 271, rows(11, 61), True],
                  ["ced", 273, rows(11, 21), True],
                  ["ssw", 1, [(0x0, 0xFF, 0x42)], True]]
        selectors = [("scodec_sys", 37, 0x8142, 0),
                     ("prores", 59, 0x8142, 1),
                     ("af_scodecaxi2af", 14, 0x8142, 2),
                     ("ced", 283, 0x8152, 4, 0x8142, 3),
                     ("ssw", 5, 0x8152, 5, 0x8142, 5)]
        callers = [
            ("_tunableh_die_0_soc_subsystem2_scodec_scodec_ced_default_apply_to", 3),
            ("_tunableh_die_0_soc_subsystem2_scodec_scodec_sys_ssw_default_apply_to", 4),
        ]
        raw = image(tables, selectors, callers=callers)
        ctrl = tables[3][2] + [(0x1000, 0xFF, 0x42)]
        exp = self.apri(0x8142, [tables[0][2], tables[1][2], tables[2][2], ctrl])
        self.assertEqual(P.extract(raw, chip=0x8142), exp)
        self.assertEqual(len(exp), 2592)
        self.assertEqual(P.extract(collection(raw), chip=0x8142), exp)
        self.assertIsNone(P.extract(raw, chip=0x6050))

    def test_chip_comes_from_the_root_compatible(self):
        from unittest import mock
        for blob, expected in [
            (b"apple,j614s\0apple,t6040\0apple,arm-platform\0", 0x6040),
            (b"apple,j616c\0apple,t6041\0apple,arm-platform\0", 0x6041),
            (b"apple,j71\0apple,s5l8960x\0", None),
        ]:
            with mock.patch("builtins.open", mock.mock_open(read_data=blob)):
                self.assertEqual(P.chip(), expected)
        with mock.patch("builtins.open", side_effect=OSError):
            self.assertIsNone(P.chip())


if __name__ == "__main__":
    unittest.main()
