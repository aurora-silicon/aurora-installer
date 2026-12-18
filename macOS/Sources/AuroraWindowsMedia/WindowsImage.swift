import CryptoKit
import Foundation

public enum WindowsImageError: Error, Equatable {
  case invalidImage
  case unsupportedImage
  case changedContent
  case missingItem(String)
  case itemTooLarge
}

/// Random access to a file that is never modified here.
final class ReadOnlyFile {
  let bytes: UInt64
  private let handle: FileHandle

  init(_ url: URL) throws {
    handle = try FileHandle(forReadingFrom: url)
    bytes = try handle.seekToEnd()
  }

  deinit { try? handle.close() }

  func read(at offset: UInt64, count: Int) throws -> Data {
    guard count >= 0, offset <= bytes, UInt64(count) <= bytes - offset else {
      throw WindowsImageError.invalidImage
    }
    if count == 0 { return Data() }
    try handle.seek(toOffset: offset)
    var result = Data()
    while result.count < count {
      guard let part = try handle.read(upToCount: count - result.count), !part.isEmpty else {
        throw WindowsImageError.invalidImage
      }
      result.append(part)
    }
    return result
  }
}

extension Data {
  func integer<T: FixedWidthInteger & UnsignedInteger>(_ type: T.Type, at offset: Int) throws -> T {
    let size = MemoryLayout<T>.size
    guard offset >= 0, offset <= count - size else { throw WindowsImageError.invalidImage }
    var value: T = 0
    for index in 0..<size {
      value |= T(truncatingIfNeeded: self[startIndex + offset + index]) << T(8 * index)
    }
    return value
  }

  mutating func put<T: FixedWidthInteger & UnsignedInteger>(_ value: T, at offset: Int) {
    for index in 0..<MemoryLayout<T>.size {
      self[startIndex + offset + index] = UInt8(truncatingIfNeeded: value >> T(8 * index))
    }
  }

  mutating func add<T: FixedWidthInteger & UnsignedInteger>(_ value: T) {
    append(Data(count: MemoryLayout<T>.size))
    put(value, at: count - MemoryLayout<T>.size)
  }
}

/// A Windows Imaging (WIM) file, as Microsoft's installation media carries:
/// LZX or uncompressed resources, one part, not solid.
public final class WindowsImage {
  static let headerBytes = 208
  static let entryBytes = 50

  struct Resource: Equatable {
    static let metadata: UInt8 = 0x02
    static let compressed: UInt8 = 0x04
    static let solid: UInt8 = 0x10
    var storedBytes: UInt64
    var flags: UInt8
    var offset: UInt64
    var originalBytes: UInt64

    init(storedBytes: UInt64, flags: UInt8, offset: UInt64, originalBytes: UInt64) {
      self.storedBytes = storedBytes
      self.flags = flags
      self.offset = offset
      self.originalBytes = originalBytes
    }

    init(_ data: Data, at offset: Int) throws {
      let packed = try data.integer(UInt64.self, at: offset)
      storedBytes = packed & 0x00FF_FFFF_FFFF_FFFF
      flags = UInt8(packed >> 56)
      self.offset = try data.integer(UInt64.self, at: offset + 8)
      originalBytes = try data.integer(UInt64.self, at: offset + 16)
    }

    var encoded: Data {
      var data = Data()
      data.add(storedBytes | UInt64(flags) << 56)
      data.add(offset)
      data.add(originalBytes)
      return data
    }
  }

  struct Entry {
    var resource: Resource
    var part: UInt16
    var references: UInt32
    var sha1: Data

    var encoded: Data {
      var data = resource.encoded
      data.add(part)
      data.add(references)
      data.append(sha1)
      return data
    }
  }

  let file: ReadOnlyFile
  let header: Data
  let entries: [Entry]
  let xml: Resource
  public let imageCount: Int

  public init(url: URL) throws {
    file = try ReadOnlyFile(url)
    header = try file.read(at: 0, count: Self.headerBytes)
    let flags = try header.integer(UInt32.self, at: 16)
    guard header.prefix(8) == Data("MSWIM\0\0\0".utf8),
      try header.integer(UInt32.self, at: 8) == UInt32(Self.headerBytes)
    else { throw WindowsImageError.invalidImage }
    // LZX with 32 KiB chunks, or nothing compressed; a single part.
    guard try header.integer(UInt32.self, at: 12) == 0x0001_0D00,
      flags & 0x2 == 0 || (flags & 0x4_0000 != 0 && flags & 0xA_0000 == 0),
      try flags & 0x2 == 0 || header.integer(UInt32.self, at: 20) == 32768,
      try header.integer(UInt16.self, at: 40) == 1, try header.integer(UInt16.self, at: 42) == 1
    else { throw WindowsImageError.unsupportedImage }
    imageCount = Int(try header.integer(UInt32.self, at: 44))
    let table = try Resource(header, at: 48)
    xml = try Resource(header, at: 72)
    guard table.flags & Resource.compressed == 0, xml.flags & Resource.compressed == 0,
      table.storedBytes == table.originalBytes,
      table.storedBytes % UInt64(Self.entryBytes) == 0, table.storedBytes <= 256 << 20,
      xml.storedBytes <= 64 << 20
    else { throw WindowsImageError.unsupportedImage }
    let bytes = try file.read(at: table.offset, count: Int(table.storedBytes))
    var entries = [Entry]()
    entries.reserveCapacity(bytes.count / Self.entryBytes)
    for start in stride(from: 0, to: bytes.count, by: Self.entryBytes) {
      let resource = try Resource(bytes, at: start)
      guard resource.flags & Resource.solid == 0 else { throw WindowsImageError.unsupportedImage }
      guard resource.offset <= file.bytes, resource.storedBytes <= file.bytes - resource.offset
      else { throw WindowsImageError.invalidImage }
      entries.append(
        Entry(
          resource: resource, part: try bytes.integer(UInt16.self, at: start + 24),
          references: try bytes.integer(UInt32.self, at: start + 26),
          sha1: bytes.subdata(in: (start + 30)..<(start + 50))))
    }
    self.entries = entries
    guard metadataIndexes.count == imageCount, imageCount > 0 else {
      throw WindowsImageError.invalidImage
    }
  }

  /// The images' file trees, in image order.
  var metadataIndexes: [Int] {
    entries.indices.filter { entries[$0].resource.flags & Resource.metadata != 0 }
  }

  /// The image list as Windows wrote it: names, editions, builds.
  public func xmlDocument() throws -> String {
    let data = try file.read(at: xml.offset, count: Int(xml.storedBytes))
    guard let text = String(data: data, encoding: .utf16) else {
      throw WindowsImageError.invalidImage
    }
    return text
  }

  /// A resource's whole content, checked against its recorded digest.
  func content(_ entry: Entry, maximum: Int) throws -> Data {
    let resource = entry.resource
    guard resource.originalBytes <= UInt64(maximum) else { throw WindowsImageError.itemTooLarge }
    let stored = try file.read(at: resource.offset, count: Int(resource.storedBytes))
    let result =
      resource.flags & Resource.compressed == 0
      ? stored : try Self.expand(stored, originalBytes: Int(resource.originalBytes))
    guard result.count == Int(resource.originalBytes),
      Data(Insecure.SHA1.hash(data: result)) == entry.sha1
    else { throw WindowsImageError.changedContent }
    return result
  }

  private static func expand(_ stored: Data, originalBytes: Int) throws -> Data {
    guard originalBytes > 0 else { return Data() }
    let chunkBytes = LZXDecoder.windowBytes
    let chunks = (originalBytes + chunkBytes - 1) / chunkBytes
    let base = (chunks - 1) * 4
    guard base <= stored.count else { throw WindowsImageError.invalidImage }
    var result = Data(capacity: originalBytes)
    for index in 0..<chunks {
      let start = index == 0 ? 0 : Int(try stored.integer(UInt32.self, at: (index - 1) * 4))
      let end =
        index == chunks - 1
        ? stored.count - base : Int(try stored.integer(UInt32.self, at: index * 4))
      let size = min(chunkBytes, originalBytes - index * chunkBytes)
      guard start < end, end <= stored.count - base, end - start <= size else {
        throw WindowsImageError.invalidImage
      }
      let first = stored.startIndex + base
      let chunk = [UInt8](stored[(first + start)..<(first + end)])
      result.append(
        contentsOf: chunk.count == size ? chunk : try LZXDecoder.decode(chunk, outputBytes: size))
    }
    return result
  }
}
