import Foundation

public enum FAT32VolumeError: Error, Equatable {
  case invalidSize
  case invalidName(String)
  case duplicateName(String)
  case fileTooLarge(String)
  case volumeFull
}

/// A new FAT32 volume with every file in one run, written start to end
/// without mounting anything.
public struct FAT32Volume {
  public struct File {
    public let path: String
    public let content: WindowsMediaFile
    public init(path: String, content: WindowsMediaFile) {
      self.path = path
      self.content = content
    }
  }

  private final class Node {
    let name: String
    let content: WindowsMediaFile?
    var children = [Node]()
    var cluster: UInt32 = 0
    var clusters: UInt32 = 0
    var shortName = Data()
    init(name: String, content: WindowsMediaFile?) {
      self.name = name
      self.content = content
    }
  }

  private static let reservedSectors: UInt64 = 32
  private static let endOfChain: UInt32 = 0x0FFF_FFFF

  private let label: Data
  private let volumeID: UInt32
  private let sectorBytes: Int
  private let sectorsPerCluster: Int
  private let totalSectors: UInt64
  private let hiddenSectors: UInt32
  private let tableSectors: UInt64
  private let clusterCount: UInt64
  private let root: Node
  private let folders: [Node]
  private let files: [Node]
  private let usedClusters: UInt32

  private var clusterBytes: Int { sectorBytes * sectorsPerCluster }
  private var dataStart: UInt64 { Self.reservedSectors + 2 * tableSectors }

  /// `hiddenSectors` is where the partition starts on its disk.
  public init(
    files: [File], label: String, volumeID: UInt32, volumeBytes: UInt64, sectorBytes: Int = 4096,
    sectorsPerCluster: Int = 8, hiddenSectors: UInt32 = 0
  ) throws {
    let name = Array(label.uppercased().utf8)
    guard !name.isEmpty, name.count <= 11,
      name.allSatisfy({ Self.isShortCharacter($0) || $0 == 0x20 })
    else { throw FAT32VolumeError.invalidName(label) }
    guard [512, 4096].contains(sectorBytes), [1, 2, 4, 8, 16, 32, 64].contains(sectorsPerCluster),
      volumeBytes % UInt64(sectorBytes) == 0,
      volumeBytes / UInt64(sectorBytes) <= UInt64(UInt32.max)
    else { throw FAT32VolumeError.invalidSize }
    self.label = Data(name + Array(repeating: 0x20, count: 11 - name.count))
    self.volumeID = volumeID
    self.sectorBytes = sectorBytes
    self.sectorsPerCluster = sectorsPerCluster
    self.hiddenSectors = hiddenSectors
    totalSectors = volumeBytes / UInt64(sectorBytes)
    // The table covers itself last: size it for every sector after the
    // reserved ones, which is never too small.
    guard totalSectors > Self.reservedSectors else { throw FAT32VolumeError.invalidSize }
    let most = (totalSectors - Self.reservedSectors) / UInt64(sectorsPerCluster) + 2
    tableSectors = (most * 4 + UInt64(sectorBytes) - 1) / UInt64(sectorBytes)
    let overhead = Self.reservedSectors + 2 * tableSectors
    guard totalSectors > overhead else { throw FAT32VolumeError.invalidSize }
    clusterCount = (totalSectors - overhead) / UInt64(sectorsPerCluster)
    // Fewer clusters than this would read as FAT16.
    guard clusterCount >= 65525, clusterCount < 0x0FFF_FFF5 else {
      throw FAT32VolumeError.invalidSize
    }

    let root = Node(name: "", content: nil)
    for file in files {
      guard file.content.bytes <= UInt64(UInt32.max) else {
        throw FAT32VolumeError.fileTooLarge(file.path)
      }
      var folder = root
      let parts = file.path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
      for (index, part) in parts.enumerated() {
        guard Self.isValid(part) else { throw FAT32VolumeError.invalidName(file.path) }
        let existing = folder.children.first { $0.name.lowercased() == part.lowercased() }
        if index == parts.count - 1 {
          guard existing == nil else { throw FAT32VolumeError.duplicateName(file.path) }
          folder.children.append(Node(name: part, content: file.content))
        } else if let existing {
          guard existing.content == nil else { throw FAT32VolumeError.duplicateName(file.path) }
          folder = existing
        } else {
          let new = Node(name: part, content: nil)
          folder.children.append(new)
          folder = new
        }
      }
    }
    self.root = root
    var folders = [root]
    var contents = [Node]()
    var index = 0
    while index < folders.count {
      let folder = folders[index]
      index += 1
      folder.children.sort { $0.name.uppercased() < $1.name.uppercased() }
      var taken = Set<Data>()
      for child in folder.children {
        child.shortName = try Self.shortName(child.name, taken: taken)
        taken.insert(child.shortName)
      }
      folders += folder.children.filter { $0.content == nil }
      contents += folder.children.filter { $0.content != nil }
    }
    self.folders = folders
    self.files = contents
    var next: UInt64 = 2
    let capacity = clusterCount
    func allocate(_ node: Node, bytes: UInt64) throws {
      let size = UInt64(sectorBytes * sectorsPerCluster)
      let count = (bytes + size - 1) / size
      guard count > 0 else { return }
      guard next - 2 + count <= capacity else { throw FAT32VolumeError.volumeFull }
      node.cluster = UInt32(next)
      node.clusters = UInt32(count)
      next += count
    }
    for folder in folders {
      let records = folder.children.reduce(folder === root ? 1 : 2) {
        $0 + 1 + Self.longRecords($1)
      }
      try allocate(folder, bytes: UInt64(records + 1) * 32)
    }
    for file in contents { try allocate(file, bytes: file.content!.bytes) }
    usedClusters = UInt32(next - 2)
  }

  /// Bytes the files take, for choosing a size.
  public var usedBytes: UInt64 { UInt64(usedClusters) * UInt64(clusterBytes) }

  /// Everything after this is unused space, left as it was.
  public var writtenBytes: UInt64 { position(usedClusters + 2) }

  public func write(
    to output: any WindowsMediaOutput, progress: ((UInt64) throws -> Void)? = nil
  ) throws {
    let sector = UInt64(sectorBytes)
    // Nothing recognizes the volume until its first sector is written, last.
    var reserved = Data(count: Int(Self.reservedSectors) * sectorBytes)
    let info = informationSector
    for copy in [0, 6] {
      if copy != 0 {
        reserved.replaceSubrange(
          (copy * sectorBytes)..<((copy + 1) * sectorBytes), with: bootSector)
      }
      reserved.replaceSubrange(
        ((copy + 1) * sectorBytes)..<((copy + 2) * sectorBytes), with: info)
    }
    try output.write(reserved, at: 0)
    let table = allocationTable
    for copy in 0..<UInt64(2) {
      let start = (Self.reservedSectors + copy * tableSectors) * sector
      var offset = 0
      while offset < table.count {
        let end = min(offset + (8 << 20), table.count)
        try output.write(table.subdata(in: offset..<end), at: start + UInt64(offset))
        offset = end
      }
    }
    for folder in folders { try output.write(records(folder), at: position(folder.cluster)) }
    var done: UInt64 = 0
    for file in files where file.clusters > 0 {
      let start = position(file.cluster)
      let size = file.content!.bytes
      try file.content!.stream { data, offset in
        var data = data
        if offset + UInt64(data.count) == size {
          data.append(Data(count: (clusterBytes - data.count % clusterBytes) % clusterBytes))
        }
        try output.write(data, at: start + offset)
        done += UInt64(data.count)
        try progress?(done)
      }
    }
    try output.write(bootSector, at: 0)
  }

  private func position(_ cluster: UInt32) -> UInt64 {
    (dataStart + UInt64(cluster - 2) * UInt64(sectorsPerCluster)) * UInt64(sectorBytes)
  }

  private var bootSector: Data {
    var data = Data(count: sectorBytes)
    data.replaceSubrange(0..<3, with: [0xEB, 0x58, 0x90])
    data.replaceSubrange(3..<11, with: Data("MSWIN4.1".utf8))
    data.put(UInt16(sectorBytes), at: 11)
    data[13] = UInt8(sectorsPerCluster)
    data.put(UInt16(Self.reservedSectors), at: 14)
    data[16] = 2
    data[21] = 0xF8
    data.put(UInt16(63), at: 24)
    data.put(UInt16(255), at: 26)
    data.put(hiddenSectors, at: 28)
    data.put(UInt32(totalSectors), at: 32)
    data.put(UInt32(tableSectors), at: 36)
    data.put(UInt32(2), at: 44)
    data.put(UInt16(1), at: 48)
    data.put(UInt16(6), at: 50)
    data[64] = 0x80
    data[66] = 0x29
    data.put(volumeID, at: 67)
    data.replaceSubrange(71..<82, with: label)
    data.replaceSubrange(82..<90, with: Data("FAT32   ".utf8))
    data[510] = 0x55
    data[511] = 0xAA
    return data
  }

  private var informationSector: Data {
    var data = Data(count: sectorBytes)
    data.put(UInt32(0x4161_5252), at: 0)
    data.put(UInt32(0x6141_7272), at: 484)
    data.put(UInt32(clusterCount) - usedClusters, at: 488)
    data.put(usedClusters + 2, at: 492)
    data.put(UInt32(0xAA55_0000), at: 508)
    return data
  }

  private var allocationTable: Data {
    var table = [UInt32](repeating: 0, count: Int(tableSectors) * sectorBytes / 4)
    table[0] = 0x0FFF_FFF8
    table[1] = Self.endOfChain
    for node in folders + files where node.clusters > 0 {
      let last = node.cluster + node.clusters - 1
      for cluster in node.cluster..<last { table[Int(cluster)] = cluster + 1 }
      table[Int(last)] = Self.endOfChain
    }
    return table.withUnsafeBufferPointer { values in
      var data = Data(capacity: values.count * 4)
      for value in values {
        withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
      }
      return data
    }
  }

  private func records(_ folder: Node) -> Data {
    var data = Data()
    if folder === root {
      data.append(record(label, attributes: 0x08, cluster: 0, bytes: 0))
    } else {
      let parent = folders.first { $0.children.contains { $0 === folder } }!
      let dot = Data(Array(".          ".utf8))
      let dots = Data(Array("..         ".utf8))
      data.append(record(dot, attributes: 0x10, cluster: folder.cluster, bytes: 0))
      data.append(
        record(dots, attributes: 0x10, cluster: parent === root ? 0 : parent.cluster, bytes: 0))
    }
    for child in folder.children {
      data.append(longName(child))
      data.append(
        record(
          child.shortName, attributes: child.content == nil ? 0x10 : 0x20, cluster: child.cluster,
          bytes: UInt32(child.content?.bytes ?? 0)))
    }
    data.append(Data(count: Int(folder.clusters) * clusterBytes - data.count))
    return data
  }

  private func record(_ name: Data, attributes: UInt8, cluster: UInt32, bytes: UInt32) -> Data {
    var data = Data(count: 32)
    data.replaceSubrange(0..<11, with: name)
    data[11] = attributes
    // 1 January 2026: the same input always gives the same volume.
    let date = UInt16((2026 - 1980) << 9 | 1 << 5 | 1)
    for field in [16, 18, 24] { data.put(date, at: field) }
    data.put(UInt16(cluster >> 16), at: 20)
    data.put(UInt16(truncatingIfNeeded: cluster), at: 26)
    data.put(bytes, at: 28)
    return data
  }

  // MARK: Names

  private static func isShortCharacter(_ byte: UInt8) -> Bool {
    (0x30...0x39).contains(byte) || (0x41...0x5A).contains(byte)
      || "$%'-_@~`!(){}^#&".utf8.contains(byte)
  }

  private static func isValid(_ name: String) -> Bool {
    !name.isEmpty && name.utf16.count <= 255 && name != "." && name != ".." && name.last != "."
      && name.last != " "
      && name.unicodeScalars.allSatisfy {
        $0.isASCII && $0.value >= 0x20 && $0.value != 0x7F
          && !"\"*/:<>?\\|".unicodeScalars.contains($0)
      }
  }

  /// The name split at its last dot, when it fits 8.3 as it is.
  private static func plainShortName(_ name: String) -> Data? {
    let parts = name.split(separator: ".", omittingEmptySubsequences: false)
    guard parts.count <= 2 else { return nil }
    let base = Array(parts[0].utf8)
    let type = parts.count == 2 ? Array(parts[1].utf8) : []
    guard (1...8).contains(base.count), type.count <= 3, parts.count == 1 || !type.isEmpty,
      (base + type).allSatisfy(isShortCharacter)
    else { return nil }
    return padded(base, type)
  }

  private static func padded(_ base: [UInt8], _ type: [UInt8]) -> Data {
    Data(
      base + Array(repeating: 0x20, count: 8 - base.count) + type
        + Array(repeating: 0x20, count: 3 - type.count))
  }

  private static func shortName(_ name: String, taken: Set<Data>) throws -> Data {
    if let plain = plainShortName(name), !taken.contains(plain) { return plain }
    let upper = name.uppercased()
    let dot = upper.lastIndex(of: ".")
    let base = upper[..<(dot ?? upper.endIndex)].utf8.filter(isShortCharacter)
    let type = dot.map { Array(upper[$0...].utf8.filter(isShortCharacter).prefix(3)) } ?? []
    for number in 1...999_999 {
      let tail = Array("~\(number)".utf8)
      let candidate = padded(Array(base.prefix(8 - tail.count)) + tail, type)
      if !taken.contains(candidate) { return candidate }
    }
    throw FAT32VolumeError.invalidName(name)
  }

  private static func longRecords(_ node: Node) -> Int {
    (node.name.utf16.count + 12) / 13
  }

  private func longName(_ node: Node) -> Data {
    if Self.plainShortName(node.name) == node.shortName { return Data() }
    let checksum = node.shortName.reduce(UInt8(0)) { ($0 >> 1 | $0 << 7) &+ $1 }
    var units = Array(node.name.utf16)
    if units.count % 13 != 0 {
      units.append(0)
      while units.count % 13 != 0 { units.append(0xFFFF) }
    }
    let count = units.count / 13
    let fields = [1, 3, 5, 7, 9, 14, 16, 18, 20, 22, 24, 28, 30]
    var data = Data()
    for number in (1...count).reversed() {
      var record = Data(count: 32)
      record[0] = UInt8(number) | (number == count ? 0x40 : 0)
      record[11] = 0x0F
      record[13] = checksum
      for (index, field) in fields.enumerated() {
        record.put(units[(number - 1) * 13 + index], at: field)
      }
      data.append(record)
    }
    return data
  }
}
