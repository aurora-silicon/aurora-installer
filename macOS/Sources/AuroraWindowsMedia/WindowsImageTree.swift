import CryptoKit
import Foundation

/// An image's file tree. New items are added by rewriting only the folders
/// that gain one: each such folder's list is written again at the end, with
/// the new names in order, and the folder is pointed at it.
struct WindowsImageTree {
  private static let fixedBytes = 102
  private static let folder: UInt32 = 0x10
  private static let normal: UInt32 = 0x80

  private(set) var data: Data
  private let root: Int
  private let timestamp: UInt64

  init(_ data: Data) throws {
    self.data = data
    let security = Int(try data.integer(UInt32.self, at: 0))
    root = (max(security, 8) + 7) & ~7
    guard try data.integer(UInt64.self, at: root) >= UInt64(Self.fixedBytes),
      try data.integer(UInt32.self, at: root + 8) & Self.folder != 0
    else { throw WindowsImageError.invalidImage }
    timestamp = try data.integer(UInt64.self, at: root + 56)
  }

  private struct Item {
    let offset: Int
    /// Including the alternate streams that follow it.
    let bytes: Int
    let name: String
  }

  private func items(of folder: Int) throws -> [Item] {
    let start = try data.integer(UInt64.self, at: folder + 16)
    guard start != 0 else { return [] }
    guard start < UInt64(data.count) else { throw WindowsImageError.invalidImage }
    var offset = Int(start)
    var result = [Item]()
    while true {
      let length = try data.integer(UInt64.self, at: offset)
      if length <= 8 { return result }
      guard length >= UInt64(Self.fixedBytes), length < UInt64(data.count - offset) else {
        throw WindowsImageError.invalidImage
      }
      var end = offset + (Int(length) + 7) & ~7
      for _ in 0..<(try data.integer(UInt16.self, at: offset + 96)) {
        let stream = try data.integer(UInt64.self, at: end)
        guard stream >= 38, stream < UInt64(data.count - end) else {
          throw WindowsImageError.invalidImage
        }
        end += (Int(stream) + 7) & ~7
      }
      let nameBytes = Int(try data.integer(UInt16.self, at: offset + 100))
      guard nameBytes % 2 == 0, offset + Self.fixedBytes + nameBytes <= end, end <= data.count
      else { throw WindowsImageError.invalidImage }
      let first = data.startIndex + offset + Self.fixedBytes
      guard
        let name = String(data: data[first..<(first + nameBytes)], encoding: .utf16LittleEndian)
      else { throw WindowsImageError.invalidImage }
      result.append(Item(offset: offset, bytes: end - offset, name: name))
      offset = end
    }
  }

  private func find(_ name: String, in folder: Int) throws -> Item? {
    try items(of: folder).first { $0.name.uppercased() == name.uppercased() }
  }

  private func record(name: String, isFolder: Bool, sha1: Data, like folder: Int) throws -> Data {
    let encoded = name.data(using: .utf16LittleEndian)!
    var item = Data(count: (Self.fixedBytes + encoded.count + 2 + 7) & ~7)
    item.put(UInt64(item.count), at: 0)
    item.put(isFolder ? Self.folder : Self.normal, at: 8)
    // The same access rules as the folder it goes in.
    item.put(try data.integer(UInt32.self, at: folder + 12), at: 12)
    for field in [40, 48, 56] { item.put(timestamp, at: field) }
    item.replaceSubrange(64..<84, with: sha1)
    item.put(UInt16(encoded.count), at: 100)
    item.replaceSubrange(Self.fixedBytes..<(Self.fixedBytes + encoded.count), with: encoded)
    return item
  }

  /// Adds or replaces one name in a folder and returns where it is now.
  private mutating func insert(_ record: Data, named name: String, into folder: Int) throws -> Int {
    let existing = try items(of: folder)
    var list = Data()
    var position: Int?
    let key = name.uppercased()
    while data.count % 8 != 0 { data.append(0) }
    let start = data.count
    for item in existing {
      let other = item.name.uppercased()
      if position == nil, !(other.utf16.lexicographicallyPrecedes(key.utf16)) {
        position = start + list.count
        list.append(record)
      }
      if other == key { continue }
      let first = data.startIndex + item.offset
      list.append(data[first..<(first + item.bytes)])
    }
    if position == nil {
      position = start + list.count
      list.append(record)
    }
    list.add(UInt64(0))
    data.append(list)
    data.put(UInt64(start), at: folder + 16)
    return position!
  }

  /// The digest of a file already in the tree, or nil.
  func digest(of path: String) throws -> Data? {
    var current = root
    for part in path.split(separator: "/") {
      guard let item = try find(String(part), in: current) else { return nil }
      current = item.offset
    }
    let first = data.startIndex + current + 64
    return Data(data[first..<(first + 20)])
  }

  mutating func add(path: String, sha1: Data) throws {
    let parts = path.split(separator: "/").map(String.init)
    guard let name = parts.last, parts.allSatisfy({ $0 != "." && $0 != ".." }), sha1.count == 20
    else { throw WindowsImageError.missingItem(path) }
    var current = root
    for part in parts.dropLast() {
      if let item = try find(part, in: current) {
        guard try data.integer(UInt32.self, at: item.offset + 8) & Self.folder != 0 else {
          throw WindowsImageError.missingItem(path)
        }
        current = item.offset
      } else {
        let folder = try record(
          name: part, isFolder: true, sha1: Data(count: 20), like: current)
        current = try insert(folder, named: part, into: current)
      }
    }
    _ = try insert(
      try record(name: name, isFolder: false, sha1: sha1, like: current), named: name,
      into: current)
  }
}
