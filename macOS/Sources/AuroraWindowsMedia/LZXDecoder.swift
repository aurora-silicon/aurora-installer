import Foundation

enum LZXError: Error, Equatable {
  case invalidData
}

/// Decodes one LZX chunk as Windows images store them: a 32 KiB window, no
/// state between chunks, and the x86 call filter always applied.
enum LZXDecoder {
  static let windowBytes = 32768
  private static let mainSymbols = 256 + 8 * 30
  private static let lengthSymbols = 249
  private static let callFilterSize: Int32 = 12_000_000

  static func decode(_ input: [UInt8], outputBytes: Int) throws -> [UInt8] {
    guard outputBytes > 0, outputBytes <= windowBytes else { throw LZXError.invalidData }
    var bits = BitReader(input)
    var output = [UInt8]()
    output.reserveCapacity(outputBytes)
    var mainLengths = [UInt8](repeating: 0, count: mainSymbols)
    var lengthLengths = [UInt8](repeating: 0, count: lengthSymbols)
    var recent = (1, 1, 1)
    while output.count < outputBytes {
      let kind = try bits.read(3)
      let size = try bits.read(1) == 1 ? windowBytes : bits.read(16)
      let end = output.count + size
      guard size > 0, end <= outputBytes else { throw LZXError.invalidData }
      switch kind {
      case 1, 2:
        var aligned: HuffmanTable?
        if kind == 2 {
          var lengths = [UInt8]()
          for _ in 0..<8 { lengths.append(UInt8(try bits.read(3))) }
          aligned = try HuffmanTable(lengths)
        }
        try readLengths(&bits, into: &mainLengths, range: 0..<256)
        try readLengths(&bits, into: &mainLengths, range: 256..<mainSymbols)
        try readLengths(&bits, into: &lengthLengths, range: 0..<lengthSymbols)
        let main = try HuffmanTable(mainLengths)
        let length = try HuffmanTable(lengthLengths)
        while output.count < end {
          let symbol = try main.next(&bits)
          if symbol < 256 {
            output.append(UInt8(symbol))
            continue
          }
          let header = (symbol - 256) & 7
          let slot = (symbol - 256) >> 3
          let matchBytes = header == 7 ? try length.next(&bits) + 9 : header + 2
          let distance: Int
          switch slot {
          case 0: distance = recent.0
          case 1:
            distance = recent.1
            recent = (distance, recent.0, recent.2)
          case 2:
            distance = recent.2
            recent = (distance, recent.1, recent.0)
          default:
            let extra = extraBits(slot)
            var offset = slotBase(slot) - 2
            if let aligned, extra >= 3 {
              offset += try bits.read(extra - 3) << 3
              offset += try aligned.next(&bits)
            } else {
              offset += try bits.read(extra)
            }
            distance = offset
            recent = (distance, recent.0, recent.1)
          }
          guard distance > 0, distance <= output.count, output.count + matchBytes <= end else {
            throw LZXError.invalidData
          }
          for _ in 0..<matchBytes { output.append(output[output.count - distance]) }
        }
      case 3:
        recent = try bits.beginUncompressed()
        output.append(contentsOf: try bits.bytes(size))
      default:
        throw LZXError.invalidData
      }
    }
    undoCallFilter(&output)
    return output
  }

  private static func extraBits(_ slot: Int) -> Int { slot < 4 ? 0 : slot / 2 - 1 }

  private static func slotBase(_ slot: Int) -> Int {
    slot < 4 ? slot : (2 + (slot & 1)) << extraBits(slot)
  }

  /// Code lengths are stored as differences from the previous block's, and
  /// are themselves Huffman coded.
  private static func readLengths(
    _ bits: inout BitReader, into lengths: inout [UInt8], range: Range<Int>
  ) throws {
    var pre = [UInt8]()
    for _ in 0..<20 { pre.append(UInt8(try bits.read(4))) }
    let table = try HuffmanTable(pre)
    func delta(_ symbol: Int, _ index: Int) throws -> UInt8 {
      guard symbol <= 16 else { throw LZXError.invalidData }
      return UInt8((Int(lengths[index]) + 17 - symbol) % 17)
    }
    var index = range.lowerBound
    while index < range.upperBound {
      let symbol = try table.next(&bits)
      let run: Int
      let value: UInt8
      switch symbol {
      case 17: (run, value) = (4 + (try bits.read(4)), 0)
      case 18: (run, value) = (20 + (try bits.read(5)), 0)
      case 19:
        run = 4 + (try bits.read(1))
        value = try delta(try table.next(&bits), index)
      default: (run, value) = (1, try delta(symbol, index))
      }
      guard index + run <= range.upperBound else { throw LZXError.invalidData }
      for position in index..<(index + run) { lengths[position] = value }
      index += run
    }
  }

  private static func undoCallFilter(_ data: inout [UInt8]) {
    guard data.count > 10 else { return }
    var index = 0
    while index < data.count - 10 {
      guard data[index] == 0xE8 else {
        index += 1
        continue
      }
      let stored = Int32(
        bitPattern: UInt32(data[index + 1]) | UInt32(data[index + 2]) << 8
          | UInt32(data[index + 3]) << 16 | UInt32(data[index + 4]) << 24)
      if stored >= -Int32(index), stored < callFilterSize {
        let value = UInt32(
          bitPattern: stored >= 0 ? stored - Int32(index) : stored + callFilterSize)
        for byte in 0..<4 {
          data[index + 1 + byte] = UInt8(truncatingIfNeeded: value >> (8 * byte))
        }
      }
      index += 5
    }
  }

  /// Bits come most significant first from little-endian 16-bit words.
  private struct BitReader {
    private let data: [UInt8]
    private var position = 0
    private var buffer: UInt64 = 0
    private var available = 0

    init(_ data: [UInt8]) { self.data = data }

    private mutating func fill(_ count: Int) {
      while available < count {
        // Codes near the end may look past it; a decoded symbol never may.
        let low = position < data.count ? UInt64(data[position]) : 0
        let high = position + 1 < data.count ? UInt64(data[position + 1]) : 0
        position += 2
        buffer = buffer << 16 | high << 8 | low
        available += 16
      }
    }

    mutating func peek(_ count: Int) -> Int {
      guard count > 0 else { return 0 }
      fill(count)
      return Int(buffer >> UInt64(available - count) & ((1 << UInt64(count)) - 1))
    }

    mutating func skip(_ count: Int) throws {
      available -= count
      guard position - available / 8 <= data.count + 1 else { throw LZXError.invalidData }
    }

    mutating func read(_ count: Int) throws -> Int {
      let value = peek(count)
      try skip(count)
      return value
    }

    /// An uncompressed block starts on the next word, with its own distances.
    mutating func beginUncompressed() throws -> (Int, Int, Int) {
      if available % 16 == 0 {
        fill(16)
        available -= 16
      } else {
        available -= available % 16
      }
      position -= available / 8
      available = 0
      buffer = 0
      var values = [Int]()
      for _ in 0..<3 {
        let word = try raw(4)
        values.append(
          Int(word[0]) | Int(word[1]) << 8 | Int(word[2]) << 16 | Int(word[3]) << 24)
      }
      return (values[0], values[1], values[2])
    }

    private mutating func raw(_ count: Int) throws -> [UInt8] {
      guard position >= 0, position + count <= data.count else { throw LZXError.invalidData }
      defer { position += count }
      return Array(data[position..<(position + count)])
    }

    mutating func bytes(_ count: Int) throws -> [UInt8] {
      let value = try raw(count)
      if count % 2 == 1 { position += 1 }
      return value
    }
  }

  private struct HuffmanTable {
    private var entries: [UInt16]
    private var lengths: [UInt8]
    private let width: Int

    init(_ lengths: [UInt8]) throws {
      self.lengths = lengths
      width = Int(lengths.max() ?? 0)
      guard width <= 16 else { throw LZXError.invalidData }
      entries = [UInt16](repeating: .max, count: 1 << width)
      guard width > 0 else { return }
      var next = 0
      for length in 1...width {
        for symbol in lengths.indices where Int(lengths[symbol]) == length {
          let span = 1 << (width - length)
          guard next + span <= entries.count else { throw LZXError.invalidData }
          for entry in next..<(next + span) { entries[entry] = UInt16(symbol) }
          next += span
        }
      }
      guard next == entries.count else { throw LZXError.invalidData }
    }

    func next(_ bits: inout BitReader) throws -> Int {
      guard width > 0 else { throw LZXError.invalidData }
      let symbol = entries[bits.peek(width)]
      guard symbol != .max else { throw LZXError.invalidData }
      try bits.skip(Int(lengths[Int(symbol)]))
      return Int(symbol)
    }
  }
}
