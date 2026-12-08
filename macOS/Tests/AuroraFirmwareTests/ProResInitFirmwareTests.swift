import Foundation
import XCTest

@testable import AuroraFirmware

/// Synthetic AppleProResHW-shaped images, built from scratch: made-up rows,
/// made-up addresses and a few hand-assembled instructions. Nothing here
/// comes from macOS.
final class ProResInitFirmwareTests: XCTestCase {
  struct Table {
    var family: String
    var number: Int
    var rows: [(offset: UInt32, mask: UInt32, value: UInt32)]
    var underscore = true
  }

  struct Selector {
    var family: String
    var number: Int
    var soc: UInt32 = 0x6041
    var table: Int  // index into the image's tables
    var otherSoc: UInt32? = nil
    var otherTable: Int? = nil
  }

  static let base: UInt64 = 0xFFFF_FE00_0700_0000
  static let textAddress = base + 0x4000
  static let constAddress = base + 0x8000

  static func rows(_ count: Int, seed: UInt32) -> [(offset: UInt32, mask: UInt32, value: UInt32)] {
    (0..<UInt32(count)).map { (index: UInt32) -> (offset: UInt32, mask: UInt32, value: UInt32) in
      let shift: UInt32 = index % 4 * 8
      let byte: UInt32 = (seed + index) % 0xFF
      return (offset: index * 4 + 0x100, mask: UInt32(0xFF) << shift, value: byte << shift)
    }
  }

  static func standard(seed: UInt32 = 1) -> [Table] {
    [
      Table(family: "scodec_sys", number: 3, rows: rows(82, seed: seed)),
      Table(family: "prores", number: 5, rows: rows(80, seed: seed + 7), underscore: false),
      Table(family: "af_scodecaxi2af", number: 9, rows: rows(62, seed: seed + 13)),
    ]
  }

  static let standardSelectors = [
    Selector(family: "scodec_sys", number: 3, table: 0),
    Selector(family: "prores", number: 5, table: 1),
    Selector(family: "af_scodecaxi2af", number: 9, table: 2),
  ]

  private static func put32(_ data: inout Data, _ value: UInt32) {
    withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
  }

  private static func put64(_ data: inout Data, _ value: UInt64) {
    withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
  }

  private static func name16(_ text: String) -> Data {
    Data(text.utf8) + Data(count: 16 - text.utf8.count)
  }

  /// A thin kext image whose file offsets start at `origin`.
  static func image(
    _ tables: [Table], _ selectors: [Selector], origin: Int = 0, fileType: UInt32 = 0xB,
    callers: [(name: String, selector: Int)] = []
  ) -> Data {
    // __text: one selector function per entry: MOVZ, ADRP + ADD, RET.
    var text = Data()
    var symbols = [(name: String, section: UInt8, value: UInt64)]()
    var tableAddresses = [UInt64]()
    var constData = Data()
    for table in tables {
      tableAddresses.append(constAddress + UInt64(constData.count))
      constData.append(Data(count: (table.rows.count + 1) * 8))
    }
    var figs = [(address: UInt64, row: (offset: UInt32, mask: UInt32, value: UInt32))]()
    var slots = Data()
    var gaps: UInt64 = 1
    for table in tables {
      var tableSlots = Data()
      for row in table.rows {
        // Pseudo-random gaps, so no shifted window of fig entries decodes.
        gaps = gaps &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        constData.append(Data(count: 8 * Int(gaps >> 61)))
        let address = constAddress + UInt64(constData.count)
        constData.append(Data(count: 8))
        figs.append((address, row))
        put64(&tableSlots, address - base)
      }
      put64(&tableSlots, 0)  // the end: no fig entry at the collection base
      slots.append(tableSlots)
    }
    constData.replaceSubrange(0..<slots.count, with: slots)
    for (index, table) in tables.enumerated() {
      symbols.append(
        (
          (table.underscore ? "_" : "") + "tunableh_\(table.family)_figs_\(table.number).figs", 2,
          tableAddresses[index]
        ))
    }
    for fig in figs {
      let name = String(
        format: "_fig_%x_32_%x_%x_null", fig.row.offset, fig.row.mask, fig.row.value)
      symbols.append((name, 2, fig.address))
    }
    var selectorAddresses = [UInt64]()
    for selector in selectors {
      let pc = textAddress + UInt64(text.count)
      selectorAddresses.append(pc)
      symbols.append(("_tunableh_\(selector.family)_figs_\(selector.number)_apply_to", 1, pc))
      if let otherSoc = selector.otherSoc, let otherTable = selector.otherTable {
        let tgtA = tableAddresses[selector.table]
        let tgtB = tableAddresses[otherTable]
        let pagesB = Int64(bitPattern: (tgtB & ~0xFFF) &- ((pc + 24) & ~0xFFF)) >> 12
        let pagesA = Int64(bitPattern: (tgtA & ~0xFFF) &- ((pc + 40) & ~0xFFF)) >> 12
        put32(&text, 0x5280_0009 | (selector.soc & 0xFFFF) << 5)
        put32(&text, 0x6B09_011F)
        put32(&text, 0x5400_0100)
        put32(&text, 0x5280_0009 | (otherSoc & 0xFFFF) << 5)
        put32(&text, 0x6B09_011F)
        put32(&text, 0x5400_0081)
        put32(
          &text,
          0x9000_0008 | UInt32(truncatingIfNeeded: pagesB & 3) << 29
            | UInt32(truncatingIfNeeded: (pagesB >> 2) & 0x7FFFF) << 5)
        put32(&text, 0x9100_0108 | UInt32(tgtB & 0xFFF) << 10)
        put32(&text, 0xD65F_03C0)
        put32(&text, 0x5520_001F)
        put32(
          &text,
          0x9000_0008 | UInt32(truncatingIfNeeded: pagesA & 3) << 29
            | UInt32(truncatingIfNeeded: (pagesA >> 2) & 0x7FFFF) << 5)
        put32(&text, 0x9100_0108 | UInt32(tgtA & 0xFFF) << 10)
        put32(&text, 0xD65F_03C0)
      } else {
        let target = tableAddresses[selector.table]
        let pages = Int64(bitPattern: (target & ~0xFFF) &- ((pc + 4) & ~0xFFF)) >> 12
        let adrp = 0x9000_0008 | UInt32(pages & 3) << 29 | UInt32((pages >> 2) & 0x7FFFF) << 5
        put32(&text, 0x5280_0000 | (selector.soc & 0xFFFF) << 5)
        put32(&text, adrp)
        put32(&text, 0x9100_0108 | UInt32(target & 0xFFF) << 10)
        put32(&text, 0xD65F_03C0)
      }
    }
    for caller in callers {
      let pc = textAddress + UInt64(text.count)
      symbols.append((caller.name, 1, pc))
      let delta = Int64(bitPattern: selectorAddresses[caller.selector] &- pc) >> 2
      put32(&text, 0x1400_0000 | (UInt32(truncatingIfNeeded: delta) & 0x3FF_FFFF))
    }
    if text.isEmpty { put32(&text, 0xD65F_03C0) }

    // Strings and nlist entries.
    var strings = Data([0])
    var nlist = Data()
    for symbol in symbols {
      put32(&nlist, UInt32(strings.count))
      nlist.append(contentsOf: [0x0E, symbol.section, 0, 0])
      put64(&nlist, symbol.value)
      strings.append(Data(symbol.name.utf8) + Data([0]))
    }
    let textOffset = origin + 0x1000
    let constOffset = origin + 0x2000
    let symbolOffset = constOffset + ((constData.count + 0xFFF) & ~0xFFF)
    let stringOffset = symbolOffset + nlist.count

    func segment(_ name: String, _ section: String, _ address: UInt64, _ bytes: Data, _ offset: Int)
      -> Data
    {
      var command = Data()
      put32(&command, 0x19)
      put32(&command, 72 + 80)
      command.append(name16(name))
      put64(&command, address)
      put64(&command, UInt64(bytes.count))
      put64(&command, UInt64(offset))
      put64(&command, UInt64(bytes.count))
      put32(&command, 5)
      put32(&command, 5)
      put32(&command, 1)
      put32(&command, 0)
      command.append(name16(section))
      command.append(name16(name))
      put64(&command, address)
      put64(&command, UInt64(bytes.count))
      put32(&command, UInt32(offset))
      command.append(Data(count: 28))
      return command
    }
    var commands =
      segment("__TEXT_EXEC", "__text", textAddress, text, textOffset)
      + segment("__DATA_CONST", "__const", constAddress, constData, constOffset)
    put32(&commands, 2)
    put32(&commands, 24)
    put32(&commands, UInt32(symbolOffset))
    put32(&commands, UInt32(symbols.count))
    put32(&commands, UInt32(stringOffset))
    put32(&commands, UInt32(strings.count))

    var out = Data()
    for value: UInt32 in [0xFEED_FACF, 0x0100_000C, 0, fileType, 3, UInt32(commands.count), 0, 0] {
      put32(&out, value)
    }
    out.append(commands)
    out.append(Data(count: 0x1000 - out.count))
    out.append(text)
    out.append(Data(count: 0x1000 - text.count))
    out.append(constData)
    out.append(Data(count: symbolOffset - origin - out.count))
    out.append(nlist)
    out.append(strings)
    return out
  }

  /// A kernel collection holding `entry` as `name`, at file offset 0x4000.
  static func collection(_ entry: Data, name: String = "com.apple.driver.AppleProResHW") -> Data {
    var command = Data()
    let identifier = Data(name.utf8) + Data([0])
    let size = (32 + identifier.count + 7) & ~7
    put32(&command, 0x8000_0035)
    put32(&command, UInt32(size))
    put64(&command, base)
    put64(&command, 0x4000)
    put32(&command, 32)
    put32(&command, 0)
    command.append(identifier)
    command.append(Data(count: size - command.count))
    var out = Data()
    for value: UInt32 in [0xFEED_FACF, 0x0100_000C, 0, 0xC, 1, UInt32(command.count), 0, 0] {
      put32(&out, value)
    }
    out.append(command)
    out.append(Data(count: 0x4000 - out.count))
    out.append(entry)
    return out
  }

  static func expected(_ tables: [Table]) -> Data {
    var out = Data("APRI".utf8)
    for value: UInt32 in [1, 0x6041, 3] { put32(&out, value) }
    for (index, table) in tables.enumerated() {
      put32(&out, UInt32(index + 1))
      put32(&out, UInt32(table.rows.count))
      for row in table.rows {
        put32(&out, row.offset)
        put32(&out, row.mask)
        put32(&out, row.value)
      }
    }
    return out
  }

  func testThinImage() throws {
    let tables = Self.standard()
    let rows = try ProResInitFirmware.extract(from: Self.image(tables, Self.standardSelectors))
    XCTAssertEqual(rows, Self.expected(tables))
    XCTAssertEqual(rows?.count, 2728)
  }

  func testKernelCollectionEntry() throws {
    let tables = Self.standard(seed: 40)
    let entry = Self.image(tables, Self.standardSelectors, origin: 0x4000)
    let rows = try ProResInitFirmware.extract(from: Self.collection(entry.dropFirst(0)))
    XCTAssertEqual(rows, Self.expected(tables))
  }

  func testCollectionWithoutTheKext() throws {
    let entry = Self.image(Self.standard(), Self.standardSelectors, origin: 0x4000)
    XCTAssertNil(
      try ProResInitFirmware.extract(from: Self.collection(entry, name: "com.apple.driver.Other")))
  }

  func testNoT6041Selector() throws {
    let selectors = Self.standardSelectors.map {
      var other = $0
      other.soc = 0x8140
      return other
    }
    XCTAssertNil(try ProResInitFirmware.extract(from: Self.image(Self.standard(), selectors)))
  }

  func testOtherSelectorsAreIgnored() throws {
    // A second table per family, selected only for another SoC.
    let tables =
      Self.standard()
      + Self.standard(seed: 90).map {
        var other = $0
        other.number += 20
        return other
      }
    let selectors =
      Self.standardSelectors
      + (0..<3).map {
        Selector(family: tables[$0 + 3].family, number: 30, soc: 0x8112, table: $0 + 3)
      }
    let rows = try ProResInitFirmware.extract(from: Self.image(tables, selectors))
    XCTAssertEqual(rows, Self.expected(Array(tables.prefix(3))))
  }

  func testDamagedTable() {
    var tables = Self.standard()
    tables[1].rows[10].value = ~tables[1].rows[10].mask  // outside its mask
    XCTAssertThrowsError(
      try ProResInitFirmware.extract(from: Self.image(tables, Self.standardSelectors))
    ) {
      XCTAssertEqual(
        $0 as? ProResInitFirmware.Failure, .candidates(block: "ProRes core", found: 0))
    }
  }

  func testWrongCount() {
    var tables = Self.standard()
    tables[2].rows.removeLast()
    XCTAssertThrowsError(
      try ProResInitFirmware.extract(from: Self.image(tables, Self.standardSelectors))
    ) {
      XCTAssertEqual(
        $0 as? ProResInitFirmware.Failure, .candidates(block: "SCODEC wrapper", found: 0))
    }
  }

  func testDuplicateOffset() {
    var tables = Self.standard()
    tables[0].rows[5].offset = tables[0].rows[4].offset
    XCTAssertThrowsError(
      try ProResInitFirmware.extract(from: Self.image(tables, Self.standardSelectors)))
  }

  func testTwoT6041Tables() {
    var tables = Self.standard()
    tables.append(Table(family: "prores", number: 6, rows: Self.rows(80, seed: 77)))
    let selectors = Self.standardSelectors + [Selector(family: "prores", number: 6, table: 3)]
    XCTAssertThrowsError(try ProResInitFirmware.extract(from: Self.image(tables, selectors))) {
      XCTAssertEqual(
        $0 as? ProResInitFirmware.Failure, .candidates(block: "ProRes core", found: 2))
    }
  }

  func testMissingFamily() {
    let selectors = Array(Self.standardSelectors.prefix(2))
    XCTAssertThrowsError(
      try ProResInitFirmware.extract(from: Self.image(Self.standard(), selectors)))
  }

  func testTruncatedInput() {
    let image = Self.image(Self.standard(), Self.standardSelectors)
    XCTAssertThrowsError(try ProResInitFirmware.extract(from: image.prefix(0x1800)))
    XCTAssertThrowsError(try ProResInitFirmware.extract(from: Data([1, 2, 3])))
  }

  /// The __text section header of `image`: its address, then its size.
  static let textSectionAddress = 32 + 72 + 32

  private static func replacing(_ image: Data, at offset: Int, with value: UInt64) -> Data {
    var changed = image
    var bytes = Data()
    put64(&bytes, value)
    changed.replaceSubrange(offset..<(offset + 8), with: bytes)
    return changed
  }

  func testFunctionEndingPastTheAddressSpaceIsNotASelector() throws {
    // The only selector's function ends where its section does, and that end
    // wraps: it is far longer than any selector, as asahi_firmware/prores.py
    // (test_section_past_the_address_space) finds too.
    let selector = Selector(family: "prores", number: 5, table: 1)
    let image = Self.replacing(
      Self.image(Self.standard(), [selector]), at: Self.textSectionAddress + 8,
      with: UInt64.max - 0x1000)
    XCTAssertNil(try ProResInitFirmware.extract(from: image))
  }

  func testCodeFurtherIntoASectionThanAnyFileOffsetIsNotRead() throws {
    // A section from address 0 that spans the whole address space places the
    // selectors more than Int.max bytes in, outside any input.
    var image = Self.image(Self.standard(), Self.standardSelectors)
    image = Self.replacing(image, at: Self.textSectionAddress, with: 0)
    image = Self.replacing(image, at: Self.textSectionAddress + 8, with: UInt64.max)
    XCTAssertNil(try ProResInitFirmware.extract(from: image))
  }

  func testFailuresCarryNoRowData() {
    var tables = Self.standard()
    tables[0].rows[0].value = 0x1234_5678
    do {
      _ = try ProResInitFirmware.extract(from: Self.image(tables, Self.standardSelectors))
      XCTFail("damaged table accepted")
    } catch {
      XCTAssertFalse(String(describing: error).contains("12345678"))
    }
  }

  func testT8152ThinAndCollection() throws {
    let sc8152 = Self.rows(82, seed: 5)
    let sc8142 = Self.rows(82, seed: 41)
    let pr8152 = Self.rows(80, seed: 13)
    let pr8142 = Self.rows(80, seed: 53)
    let ced8152 = Self.rows(11, seed: 21)
    let ced8142 = Self.rows(11, seed: 61)
    let cedVal = Self.rows(11, seed: 71)
    let ssw8152: [(offset: UInt32, mask: UInt32, value: UInt32)] = [(0x0, 0xFF, 0x42)]
    let sswOther: [(offset: UInt32, mask: UInt32, value: UInt32)] = [(0x4, 0xFF, 0x24)]
    let tables = [
      Table(family: "scodec_sys", number: 32, rows: sc8152),
      Table(family: "scodec_sys", number: 31, rows: sc8142),
      Table(family: "prores", number: 54, rows: pr8152, underscore: false),
      Table(family: "prores", number: 53, rows: pr8142),
      Table(family: "ced", number: 273, rows: ced8152),
      Table(family: "ced", number: 271, rows: ced8142),
      Table(family: "ced", number: 272, rows: cedVal),
      Table(family: "ssw", number: 1, rows: ssw8152),
      Table(family: "ssw", number: 2, rows: sswOther),
    ]
    let selectors = [
      Selector(
        family: "scodec_sys", number: 37, soc: 0x8152, table: 0, otherSoc: 0x8142, otherTable: 1),
      Selector(
        family: "prores", number: 59, soc: 0x8152, table: 2, otherSoc: 0x8142, otherTable: 3),
      Selector(family: "ced", number: 283, soc: 0x8152, table: 4, otherSoc: 0x8142, otherTable: 5),
      Selector(family: "ced", number: 282, soc: 0x8152, table: 6, otherSoc: 0x8142, otherTable: 5),
      Selector(family: "ssw", number: 5, soc: 0x8152, table: 7, otherSoc: 0x8142, otherTable: 7),
      Selector(family: "ssw", number: 18, soc: 0x8152, table: 8),
    ]
    let callers = [
      (name: "_tunableh_die_0_soc_subsystem2_scodec_scodec_ced_default_apply_to", selector: 2),
      (
        name: "_tunableh_die_0_soc_subsystem2_scodec_scodec_ced_cllt_validation_apply_to",
        selector: 3
      ),
      (name: "_tunableh_die_0_soc_subsystem2_scodec_scodec_sys_ssw_default_apply_to", selector: 4),
      (name: "_tunableh_die_0_soc_subsystem1_display_ext0_ssw_default_apply_to", selector: 5),
    ]
    let raw = Self.image(tables, selectors, callers: callers)
    let blob = try ProResInitFirmware.extract(from: raw, chipID: 0x8152)
    let ctrl =
      ced8152 + ssw8152.map { (offset: $0.offset + 0x1000, mask: $0.mask, value: $0.value) }
    var expected = Data("APRI".utf8)
    for value: UInt32 in [1, 0x8152, 4] { Self.put32(&expected, value) }
    let blocks: [(UInt32, [(offset: UInt32, mask: UInt32, value: UInt32)])] = [
      (1, sc8152), (2, pr8152), (3, []), (4, ctrl),
    ]
    for (bid, blk) in blocks {
      Self.put32(&expected, bid)
      Self.put32(&expected, UInt32(blk.count))
      for row in blk {
        Self.put32(&expected, row.offset)
        Self.put32(&expected, row.mask)
        Self.put32(&expected, row.value)
      }
    }
    XCTAssertEqual(blob, expected)
    XCTAssertEqual(blob?.count, 2136)
    XCTAssertEqual(
      try ProResInitFirmware.extract(from: Self.collection(raw), chipID: 0x8152), expected)
    XCTAssertNil(try ProResInitFirmware.extract(from: raw, chipID: 0x6041))
  }

  typealias Row = (offset: UInt32, mask: UInt32, value: UInt32)

  static func apri(_ soc: UInt32, _ blocks: [[Row]]) -> Data {
    var out = Data("APRI".utf8)
    for value: UInt32 in [1, soc, UInt32(blocks.count)] { put32(&out, value) }
    for (index, block) in blocks.enumerated() {
      put32(&out, UInt32(index + 1))
      put32(&out, UInt32(block.count))
      for row in block {
        put32(&out, row.offset)
        put32(&out, row.mask)
        put32(&out, row.value)
      }
    }
    return out
  }

  /// Two engines take core rows for 0x6050: the SCODEC ProRes engine (table 1)
  /// and a second engine (table 2). Only the first is the driver's.
  static func t6050Image(codecWrapper: Bool = true) -> ([Table], Data) {
    let ssw: [Row] = [(0x0, 0xFF, 0x11)]
    let tables = [
      Table(family: "scodec_sys", number: 40, rows: rows(82, seed: 7)),
      Table(family: "prores", number: 53, rows: rows(80, seed: 17)),
      Table(family: "prores", number: 88, rows: rows(80, seed: 29)),
      Table(family: "af_scodecaxi2af", number: 41, rows: rows(62, seed: 37)),
      Table(family: "ced", number: 271, rows: rows(11, seed: 43)),
      Table(family: "ssw", number: 1, rows: ssw),
    ]
    let selectors = [
      Selector(family: "scodec_sys", number: 50, soc: 0x6050, table: 0),
      Selector(family: "prores", number: 79, soc: 0x6050, table: 1),
      Selector(family: "prores", number: 93, soc: 0x6050, table: 2),
      Selector(family: "af_scodecaxi2af", number: 51, soc: 0x6050, table: 3),
      Selector(family: "ced", number: 283, soc: 0x6050, table: 4),
      Selector(family: "ssw", number: 5, soc: 0x6050, table: 5),
    ]
    var callers = [
      (
        name: "_tunableh_die_0_soc_subsystem3_s_codec_prores0_default_apply_to",
        selector: 1
      ),
      (
        name: "_tunableh_die_0_soc_subsystem4_other_prores_default_apply_to",
        selector: 2
      ),
      (name: "_tunableh_die_0_soc_subsystem3_scodec_scodec_ced_default_apply_to", selector: 4),
      (name: "_tunableh_die_0_soc_subsystem3_scodec_scodec_sys_ssw_default_apply_to", selector: 5),
    ]
    if !codecWrapper { callers.removeAll { $0.name.contains("prores0") } }
    return (tables, image(tables, selectors, callers: callers))
  }

  func testT6050CoreFromTheCodecEngine() throws {
    let (tables, raw) = Self.t6050Image()
    let ctrl =
      tables[4].rows
      + tables[5].rows.map { (offset: $0.offset + 0x1000, mask: $0.mask, value: $0.value) }
    let expected = Self.apri(0x6050, [tables[0].rows, tables[1].rows, tables[3].rows, ctrl])
    XCTAssertEqual(try ProResInitFirmware.extract(from: raw, chipID: 0x6050), expected)
    XCTAssertEqual(expected.count, 2880)
    XCTAssertEqual(
      try ProResInitFirmware.extract(from: Self.collection(raw), chipID: 0x6050), expected)
    XCTAssertNil(try ProResInitFirmware.extract(from: raw, chipID: 0x6041))
  }

  func testT6050CoreNeedsTheCodecEngineWrapper() {
    let (_, raw) = Self.t6050Image(codecWrapper: false)
    XCTAssertThrowsError(try ProResInitFirmware.extract(from: raw, chipID: 0x6050))
  }

  func testT8142ThinAndCollection() throws {
    // T8142 shares a CED selector with T8152 and has its own 38-row wrapper.
    let ssw: [Row] = [(0x0, 0xFF, 0x42)]
    let tables = [
      Table(family: "scodec_sys", number: 31, rows: Self.rows(82, seed: 41)),
      Table(family: "prores", number: 53, rows: Self.rows(80, seed: 53)),
      Table(family: "af_scodecaxi2af", number: 12, rows: Self.rows(38, seed: 59)),
      Table(family: "ced", number: 271, rows: Self.rows(11, seed: 61)),
      Table(family: "ced", number: 273, rows: Self.rows(11, seed: 21)),
      Table(family: "ssw", number: 1, rows: ssw),
    ]
    let selectors = [
      Selector(family: "scodec_sys", number: 37, soc: 0x8142, table: 0),
      Selector(family: "prores", number: 59, soc: 0x8142, table: 1),
      Selector(family: "af_scodecaxi2af", number: 14, soc: 0x8142, table: 2),
      Selector(family: "ced", number: 283, soc: 0x8152, table: 4, otherSoc: 0x8142, otherTable: 3),
      Selector(family: "ssw", number: 5, soc: 0x8152, table: 5, otherSoc: 0x8142, otherTable: 5),
    ]
    let callers = [
      (name: "_tunableh_die_0_soc_subsystem2_scodec_scodec_ced_default_apply_to", selector: 3),
      (name: "_tunableh_die_0_soc_subsystem2_scodec_scodec_sys_ssw_default_apply_to", selector: 4),
    ]
    let raw = Self.image(tables, selectors, callers: callers)
    let ctrl = tables[3].rows + [(offset: UInt32(0x1000), mask: UInt32(0xFF), value: UInt32(0x42))]
    let expected = Self.apri(0x8142, [tables[0].rows, tables[1].rows, tables[2].rows, ctrl])
    XCTAssertEqual(try ProResInitFirmware.extract(from: raw, chipID: 0x8142), expected)
    XCTAssertEqual(expected.count, 2592)
    XCTAssertEqual(
      try ProResInitFirmware.extract(from: Self.collection(raw), chipID: 0x8142), expected)
    XCTAssertNil(try ProResInitFirmware.extract(from: raw, chipID: 0x6050))
  }

  func testChips() throws {
    XCTAssertTrue(ProResInitFirmware.applies(toChipID: 0x6040))
    XCTAssertTrue(ProResInitFirmware.applies(toChipID: 0x6041))
    XCTAssertTrue(ProResInitFirmware.applies(toChipID: 0x6050))
    XCTAssertTrue(ProResInitFirmware.applies(toChipID: 0x8132))
    XCTAssertTrue(ProResInitFirmware.applies(toChipID: 0x8142))
    XCTAssertTrue(ProResInitFirmware.applies(toChipID: 0x8152))
    XCTAssertEqual(ProResInitFirmware.name(forChipID: 0x6040), "apple/prores-t6041-init.bin")
    XCTAssertEqual(ProResInitFirmware.name(forChipID: 0x6041), "apple/prores-t6041-init.bin")
    XCTAssertEqual(ProResInitFirmware.name(forChipID: 0x6050), "apple/prores-t6050-init.bin")
    XCTAssertEqual(ProResInitFirmware.name(forChipID: 0x8132), "apple/prores-t8132-init.bin")
    XCTAssertEqual(ProResInitFirmware.name(forChipID: 0x8142), "apple/prores-t8142-init.bin")
    XCTAssertEqual(ProResInitFirmware.name(forChipID: 0x8152), "apple/prores-t8152-init.bin")
    for chip: UInt64 in [0x6000, 0x6020, 0x6031, 0x8103, 0x8140] {
      XCTAssertFalse(ProResInitFirmware.applies(toChipID: chip), String(chip, radix: 16))
    }
    // asahi_firmware/prores.py keys the Linux-side collection on the same chips.
    let python = try String(
      contentsOf: URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("asahi_firmware/prores.py"),
      encoding: .utf8)
    let line = try XCTUnwrap(
      python.split(separator: "\n").first { $0.hasPrefix("CHIPS = frozenset({") })
    let listed = try line.dropFirst("CHIPS = frozenset({".count).prefix { $0 != "}" }
      .split(separator: ",").map {
        try XCTUnwrap(UInt64($0.trimmingCharacters(in: .whitespaces).dropFirst(2), radix: 16))
      }
    XCTAssertEqual(Set(listed), ProResInitFirmware.chipIDs)
  }
}
