import Foundation

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#endif

public struct BootcDiskImage: Codable, Sendable, Equatable {
  public let url: URL
  public let bytes: UInt64
  public let espOffsetBytes: UInt64
  public let espBytes: UInt64
  public let bootOffsetBytes: UInt64
  public let bootBytes: UInt64
  public let rootOffsetBytes: UInt64
  public let rootBytes: UInt64
}

public enum BootcDiskImageError: Error, CustomStringConvertible, Equatable, Sendable {
  case invalidImage(String)
  case invalidESP(String)
  case writeFailed(String)

  public var description: String {
    switch self {
    case .invalidImage(let reason): return "invalid bootc disk image input: \(reason)"
    case .invalidESP(let reason): return "invalid bootc ESP: \(reason)"
    case .writeFailed(let reason): return "bootc disk image write failed: \(reason)"
    }
  }
}

/// Writes a complete GPT disk image with a FAT32 ESP, an ext4 /boot and the
/// ext4 root image. This is the installer's raw-disk output: it can be booted
/// directly (for example under QEMU) or copied to a disk with `dd`.
public final class BootcDiskImageBuilder {
  public static let sectorBytes: UInt64 = 512
  public static let alignmentSectors: UInt64 = 2048
  public static let defaultESPSectors: UInt64 = 1_048_576  // 512 MiB
  private static let fatSectorsPerCluster: UInt32 = 8
  private static let fatReservedSectors: UInt32 = 32
  private static let fatCount: UInt32 = 2
  private static let dosDate: UInt16 = 24098  // 2027-01-02
  private static let dosTime: UInt16 = 0

  public init() {}

  public func build(
    images: BootcPreparedImages,
    outputURL: URL,
    additionalRootPartitionBytes: UInt64 = 2 << 30,
    log: @Sendable (String) -> Void = { _ in }
  ) throws -> BootcDiskImage {
    let rootSize = try imageSize(images.rootImageURL, name: "root.img")
    let bootSize = try imageSize(images.bootImageURL, name: "boot.img")
    let espSerial = try parseESPUUID(images.espUUID)

    let espOffset = Self.alignmentSectors * Self.sectorBytes
    let espBytes = Self.defaultESPSectors * Self.sectorBytes
    let bootOffset = espOffset + espBytes
    let bootSectors =
      alignUp(bootSize, to: Self.alignmentSectors * Self.sectorBytes) / Self.sectorBytes
    let bootBytes = bootSectors * Self.sectorBytes
    let rootOffset = bootOffset + bootBytes
    let rootBytes = alignUp(
      rootSize + additionalRootPartitionBytes, to: Self.alignmentSectors * Self.sectorBytes)
    let rootSectors = rootBytes / Self.sectorBytes
    let rootStartSector = rootOffset / Self.sectorBytes
    let rootEndSector = rootStartSector + rootSectors - 1
    let totalSectors = rootEndSector + 1 + Self.alignmentSectors
    let totalBytes = totalSectors * Self.sectorBytes

    for name in images.espFiles.keys where !Self.isSafeMemberName(name) {
      throw BootcDiskImageError.invalidESP("unsafe ESP member name '\(name)'")
    }
    log("writing disk image \(totalBytes) bytes")
    try FileManager.default.createDirectory(
      at: outputURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    let temporaryURL = outputURL.deletingLastPathComponent().appendingPathComponent(
      ".\(outputURL.lastPathComponent).\(UUID().uuidString).tmp")
    let fd = open(temporaryURL.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
    guard fd >= 0 else {
      throw BootcDiskImageError.writeFailed("cannot create \(temporaryURL.path)")
    }
    let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
    do {
      try handle.truncate(atOffset: totalBytes)

      let diskGUID = UUID()
      let partitions = [
        GPTPartition(
          type: "C12A7328-F81F-11D2-BA4B-00A0C93EC93B", unique: UUID(),
          firstLBA: espOffset / Self.sectorBytes,
          lastLBA: (espOffset + espBytes) / Self.sectorBytes - 1, name: "EFI"),
        GPTPartition(
          type: "0FC63DAF-8483-4772-8E79-3D69D8477DE4", unique: UUID(),
          firstLBA: bootOffset / Self.sectorBytes,
          lastLBA: (bootOffset + bootBytes) / Self.sectorBytes - 1, name: "Boot"),
        GPTPartition(
          type: "0FC63DAF-8483-4772-8E79-3D69D8477DE4", unique: UUID(),
          firstLBA: rootStartSector, lastLBA: rootEndSector, name: "Root"),
      ]
      try writeGPT(
        handle: handle, totalSectors: totalSectors, diskGUID: diskGUID, partitions: partitions)

      log("writing FAT32 ESP")
      try writeFAT32(
        handle: handle, partitionOffset: espOffset, totalSectors: Self.defaultESPSectors,
        serial: espSerial, files: images.espFiles)
      log("copying boot.img")
      try copyFile(images.bootImageURL, expected: bootSize, to: handle, at: bootOffset)
      log("copying root.img")
      try copyFile(images.rootImageURL, expected: rootSize, to: handle, at: rootOffset)
      try handle.synchronize()
      try handle.close()
      guard rename(temporaryURL.path, outputURL.path) == 0 else {
        throw BootcDiskImageError.writeFailed("cannot rename \(outputURL.path)")
      }
      return BootcDiskImage(
        url: outputURL, bytes: totalBytes,
        espOffsetBytes: espOffset, espBytes: espBytes,
        bootOffsetBytes: bootOffset, bootBytes: bootBytes,
        rootOffsetBytes: rootOffset, rootBytes: rootBytes)
    } catch {
      try? handle.close()
      try? FileManager.default.removeItem(at: temporaryURL)
      throw error
    }
  }

  // MARK: - Helpers

  private static func isSafeMemberName(_ name: String) -> Bool {
    guard !name.isEmpty, name.utf8.count <= 512, !name.hasPrefix("/"),
      !name.contains("\\"), !name.utf8.contains(0)
    else { return false }
    return name.split(separator: "/", omittingEmptySubsequences: false).allSatisfy {
      !$0.isEmpty && $0 != "." && $0 != ".."
    }
  }

  private func imageSize(_ url: URL, name: String) throws -> UInt64 {
    guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
      values.isRegularFile == true, let size = values.fileSize, size > 0
    else {
      throw BootcDiskImageError.invalidImage("\(name) is missing or empty")
    }
    return UInt64(size)
  }

  private func parseESPUUID(_ value: String) throws -> UInt32 {
    let cleaned = value.replacingOccurrences(of: "-", with: "")
    guard cleaned.count == 8, let serial = UInt32(cleaned, radix: 16) else {
      throw BootcDiskImageError.invalidESP("invalid ESP UUID \(value)")
    }
    return serial
  }

  private func alignUp(_ value: UInt64, to alignment: UInt64) -> UInt64 {
    ((value + alignment - 1) / alignment) * alignment
  }

  private func copyFile(_ source: URL, expected: UInt64, to output: FileHandle, at offset: UInt64)
    throws
  {
    let input = try FileHandle(forReadingFrom: source)
    defer { try? input.close() }
    try output.seek(toOffset: offset)
    var remaining = expected
    while remaining > 0 {
      guard let chunk = try input.read(upToCount: Int(min(remaining, 4 << 20))), !chunk.isEmpty
      else {
        throw BootcDiskImageError.writeFailed("short read from \(source.lastPathComponent)")
      }
      try output.write(contentsOf: chunk)
      remaining -= UInt64(chunk.count)
    }
  }

  // MARK: - GPT

  private struct GPTPartition {
    let type: String
    let unique: UUID
    let firstLBA: UInt64
    let lastLBA: UInt64
    let name: String
  }

  private func writeGPT(
    handle: FileHandle, totalSectors: UInt64, diskGUID: UUID, partitions: [GPTPartition]
  ) throws {
    var mbr = [UInt8](repeating: 0, count: 512)
    mbr[446 + 2] = 0x02
    mbr[446 + 4] = 0xEE
    mbr[446 + 5] = 0xFF
    mbr[446 + 6] = 0xFF
    mbr[446 + 7] = 0xFF
    let protectedSectors = min(totalSectors - 1, UInt64(UInt32.max))
    putLE32(&mbr, 446 + 8, 1)
    putLE32(&mbr, 446 + 12, UInt32(protectedSectors))
    mbr[510] = 0x55
    mbr[511] = 0xAA
    try handle.seek(toOffset: 0)
    try handle.write(contentsOf: Data(mbr))

    var entries = [UInt8](repeating: 0, count: 128 * 128)
    for (index, partition) in partitions.enumerated() {
      let base = index * 128
      guard let type = guidBytes(partition.type) else { continue }
      let unique = uuidBytes(partition.unique)
      for i in 0..<16 { entries[base + i] = type[i] }
      for i in 0..<16 { entries[base + 16 + i] = unique[i] }
      putLE64(&entries, base + 32, partition.firstLBA)
      putLE64(&entries, base + 40, partition.lastLBA)
      for (i, unit) in partition.name.utf16.prefix(36).enumerated() {
        entries[base + 56 + i * 2] = UInt8(unit & 0xFF)
        entries[base + 56 + i * 2 + 1] = UInt8(unit >> 8)
      }
    }
    let entriesCRC = crc32(entries)
    let primaryEntriesLBA: UInt64 = 2
    let backupEntriesLBA = totalSectors - 33
    let backupHeaderLBA = totalSectors - 1
    let firstUsable: UInt64 = 34
    let lastUsable = totalSectors - 34

    func header(current: UInt64, backup: UInt64, entriesLBA: UInt64) -> [UInt8] {
      var h = [UInt8](repeating: 0, count: 512)
      for (i, byte) in "EFI PART".utf8.enumerated() { h[i] = byte }
      putLE32(&h, 8, 0x0001_0000)
      putLE32(&h, 12, 92)
      putLE64(&h, 24, current)
      putLE64(&h, 32, backup)
      putLE64(&h, 40, firstUsable)
      putLE64(&h, 48, lastUsable)
      let disk = uuidBytes(diskGUID)
      for i in 0..<16 { h[56 + i] = disk[i] }
      putLE64(&h, 72, entriesLBA)
      putLE32(&h, 80, 128)
      putLE32(&h, 84, 128)
      putLE32(&h, 88, entriesCRC)
      putLE32(&h, 16, crc32(Array(h[0..<92])))
      return h
    }

    let primary = header(current: 1, backup: backupHeaderLBA, entriesLBA: primaryEntriesLBA)
    let backup = header(current: backupHeaderLBA, backup: 1, entriesLBA: backupEntriesLBA)
    try handle.seek(toOffset: 512)
    try handle.write(contentsOf: Data(primary))
    try handle.seek(toOffset: primaryEntriesLBA * 512)
    try handle.write(contentsOf: Data(entries))
    try handle.seek(toOffset: backupEntriesLBA * 512)
    try handle.write(contentsOf: Data(entries))
    try handle.seek(toOffset: backupHeaderLBA * 512)
    try handle.write(contentsOf: Data(backup))
  }

  private func uuidBytes(_ uuid: UUID) -> [UInt8] {
    let u = uuid.uuid
    return [u.0, u.1, u.2, u.3, u.4, u.5, u.6, u.7, u.8, u.9, u.10, u.11, u.12, u.13, u.14, u.15]
  }

  private func guidBytes(_ text: String) -> [UInt8]? {
    guard let uuid = UUID(uuidString: text) else { return nil }
    let raw = uuidBytes(uuid)
    return [
      raw[3], raw[2], raw[1], raw[0], raw[5], raw[4], raw[7], raw[6],
      raw[8], raw[9], raw[10], raw[11], raw[12], raw[13], raw[14], raw[15],
    ]
  }

  // MARK: - FAT32

  private final class FATNode {
    let isDirectory: Bool
    var data: Data
    var children: [String: FATNode]
    init(isDirectory: Bool, data: Data = Data(), children: [String: FATNode] = [:]) {
      self.isDirectory = isDirectory
      self.data = data
      self.children = children
    }
  }

  private struct FATDirEntry {
    let name: String
    let shortName: [UInt8]
    let isDirectory: Bool
    let firstCluster: UInt32
    let size: UInt32
    var attributes: UInt8? = nil
  }

  private func writeFAT32(
    handle: FileHandle, partitionOffset: UInt64, totalSectors: UInt64, serial: UInt32,
    files: [String: Data]
  ) throws {
    let sector = Self.sectorBytes
    let bytesPerCluster = UInt64(Self.fatSectorsPerCluster) * sector
    let root = FATNode(isDirectory: true)
    for (path, data) in files.sorted(by: { $0.key < $1.key }) {
      try insertFATFile(root, path: path, data: data)
    }
    var fatSectors: UInt32 = 1
    for _ in 0..<8 {
      let dataSectors =
        totalSectors - UInt64(Self.fatReservedSectors) - UInt64(Self.fatCount) * UInt64(fatSectors)
      let clusters = dataSectors / UInt64(Self.fatSectorsPerCluster)
      fatSectors = UInt32(((clusters + 2) * 4 + 511) / 512)
    }
    let dataSectors =
      totalSectors - UInt64(Self.fatReservedSectors) - UInt64(Self.fatCount) * UInt64(fatSectors)
    let clusterCount = dataSectors / UInt64(Self.fatSectorsPerCluster)
    guard clusterCount > 2, clusterCount < 0x0FFF_FFF5 else {
      throw BootcDiskImageError.invalidESP("invalid cluster count \(clusterCount)")
    }
    let dataOffset =
      partitionOffset + UInt64(Self.fatReservedSectors) * sector
      + UInt64(Self.fatCount) * UInt64(fatSectors) * sector
    var fat = [UInt32](repeating: 0, count: Int(clusterCount) + 2)
    fat[0] = 0x0FFF_FFF8
    fat[1] = 0x0FFF_FFFF
    var nextCluster: UInt32 = 2

    func allocate(_ count: UInt32) throws -> [UInt32] {
      guard count > 0 else { return [] }
      guard UInt64(nextCluster) + UInt64(count) <= clusterCount + 2 else {
        throw BootcDiskImageError.invalidESP("ESP is full")
      }
      var chain = [UInt32]()
      chain.reserveCapacity(Int(count))
      let first = nextCluster
      for index in 0..<count {
        let current = first + index
        let next = index + 1 < count ? current + 1 : 0x0FFF_FFFF
        fat[Int(current)] = next
        chain.append(current)
      }
      nextCluster += count
      return chain
    }

    func writeClusters(_ data: Data, chain: [UInt32]) throws {
      guard !chain.isEmpty else { return }
      var offset = 0
      for cluster in chain {
        let remaining = data.count - offset
        let take = max(0, min(remaining, Int(bytesPerCluster)))
        var chunk = take > 0 ? data.subdata(in: offset..<(offset + take)) : Data()
        if chunk.count < Int(bytesPerCluster) {
          chunk.append(Data(count: Int(bytesPerCluster) - chunk.count))
        }
        try handle.seek(toOffset: dataOffset + UInt64(cluster - 2) * bytesPerCluster)
        try handle.write(contentsOf: chunk)
        offset += take
      }
    }

    func makeShortName(_ name: String, used: inout Set<String>) -> [UInt8] {
      let allowed = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-~!#$%&'()@^".utf8)
      let upper = Array(name.uppercased().utf8)
      func clean(_ bytes: [UInt8]) -> String {
        String(decoding: bytes.map { allowed.contains($0) ? $0 : UInt8(ascii: "_") }, as: UTF8.self)
      }
      let text = clean(upper)
      let pieces = text.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false)
      var base = pieces.isEmpty ? "FILE" : String(pieces[0])
      if base.isEmpty { base = "FILE" }
      let ext = pieces.count > 1 ? String(pieces[1].filter { $0 != "." }.prefix(3)) : ""
      if base.count <= 8, ext.count <= 3 {
        let short =
          base + String(repeating: " ", count: 8 - base.count) + ext
          + String(repeating: " ", count: 3 - ext.count)
        let key = String(decoding: Array(short.utf8), as: UTF8.self)
        if !used.contains(key) {
          used.insert(key)
          return Array(key.utf8)
        }
      }
      let stem = String(base.prefix(6))
      for number in 1...9999 {
        let suffix = "~\(number)"
        let shortBase = String(stem.prefix(max(0, 8 - suffix.count))) + suffix
        let short =
          shortBase + String(repeating: " ", count: 8 - shortBase.count) + ext
          + String(repeating: " ", count: 3 - ext.count)
        if !used.contains(short) {
          used.insert(short)
          return Array(short.utf8)
        }
      }
      let fallback = "FILE~999" + String(repeating: " ", count: 0) + "   "
      return Array(fallback.prefix(11).utf8)
    }

    func lfnChecksum(_ shortName: [UInt8]) -> UInt8 {
      var sum: UInt8 = 0
      for byte in shortName {
        let carry: UInt8 = (sum & 1) == 1 ? 0x80 : 0
        sum = carry &+ (sum >> 1) &+ byte
      }
      return sum
    }

    func directoryBytes(_ entries: [FATDirEntry]) -> [UInt8] {
      var bytes = [UInt8]()
      for entry in entries {
        // Long file name entries, in reverse order.
        let utf16 = Array(entry.name.utf16)
        let chunkCount = max(1, (utf16.count + 12) / 13)
        let checksum = lfnChecksum(entry.shortName)
        let isVolumeLabel = entry.attributes == 0x08
        for chunk in stride(from: chunkCount - 1, through: 0, by: -1)
        where entry.name != "." && entry.name != ".." && !isVolumeLabel {
          var lfn = [UInt8](repeating: 0xFF, count: 32)
          lfn[0] = UInt8(chunk + 1) | (chunk == chunkCount - 1 ? 0x40 : 0)
          lfn[11] = 0x0F
          lfn[12] = 0
          lfn[13] = checksum
          lfn[26] = 0
          lfn[27] = 0
          let offsets = [1, 3, 5, 7, 9, 14, 16, 18, 20, 22, 24, 28, 30]
          for (index, offset) in offsets.enumerated() {
            let characterIndex = chunk * 13 + index
            let value: UInt16
            if characterIndex < utf16.count {
              value = utf16[characterIndex]
            } else if characterIndex == utf16.count {
              value = 0
            } else {
              value = 0xFFFF
            }
            lfn[offset] = UInt8(value & 0xFF)
            lfn[offset + 1] = UInt8(value >> 8)
          }
          bytes.append(contentsOf: lfn)
        }
        var short = [UInt8](repeating: 0, count: 32)
        for i in 0..<11 { short[i] = i < entry.shortName.count ? entry.shortName[i] : 0x20 }
        short[11] = entry.attributes ?? (entry.isDirectory ? 0x10 : 0x20)
        putLE16(&short, 14, Self.dosTime)
        putLE16(&short, 16, Self.dosDate)
        putLE16(&short, 18, Self.dosDate)
        putLE16(&short, 22, Self.dosTime)
        putLE16(&short, 24, Self.dosDate)
        short[20] = UInt8((entry.firstCluster >> 16) & 0xFF)
        short[21] = UInt8((entry.firstCluster >> 24) & 0xFF)
        short[26] = UInt8(entry.firstCluster & 0xFF)
        short[27] = UInt8((entry.firstCluster >> 8) & 0xFF)
        putLE32(&short, 28, entry.size)
        bytes.append(contentsOf: short)
      }
      return bytes
    }

    func writeDirectory(
      _ node: FATNode, selfCluster: UInt32, parentCluster: UInt32, isRoot: Bool
    ) throws {
      var entries = [FATDirEntry]()
      var usedShortNames = Set<String>()
      if isRoot {
        usedShortNames.insert("EFI        ")
        entries.append(
          FATDirEntry(
            name: "EFI", shortName: Array("EFI        ".utf8), isDirectory: false,
            firstCluster: 0, size: 0, attributes: 0x08))
      } else {
        entries.append(
          FATDirEntry(
            name: ".", shortName: Array(".          ".utf8), isDirectory: true,
            firstCluster: selfCluster, size: 0))
        entries.append(
          FATDirEntry(
            name: "..", shortName: Array("..         ".utf8), isDirectory: true,
            firstCluster: parentCluster, size: 0))
      }
      for name in node.children.keys.sorted() {
        guard let child = node.children[name] else { continue }
        let short = makeShortName(name, used: &usedShortNames)
        if child.isDirectory {
          let chain = try allocate(1)
          let first = chain[0]
          try writeDirectory(child, selfCluster: first, parentCluster: selfCluster, isRoot: false)
          entries.append(
            FATDirEntry(
              name: name, shortName: short, isDirectory: true, firstCluster: first, size: 0))
        } else {
          let count = UInt32((UInt64(child.data.count) + bytesPerCluster - 1) / bytesPerCluster)
          let chain = try allocate(count)
          if let first = chain.first {
            try writeClusters(child.data, chain: chain)
            entries.append(
              FATDirEntry(
                name: name, shortName: short, isDirectory: false, firstCluster: first,
                size: UInt32(truncatingIfNeeded: child.data.count)))
          } else {
            entries.append(
              FATDirEntry(
                name: name, shortName: short, isDirectory: false, firstCluster: 0, size: 0))
          }
        }
      }
      var bytes = directoryBytes(entries)
      guard bytes.count <= Int(bytesPerCluster) else {
        throw BootcDiskImageError.invalidESP("directory \(node) has too many entries")
      }
      bytes.append(contentsOf: [UInt8](repeating: 0, count: Int(bytesPerCluster) - bytes.count))
      try handle.seek(toOffset: dataOffset + UInt64(selfCluster - 2) * bytesPerCluster)
      try handle.write(contentsOf: Data(bytes))
    }

    // Root directory always owns cluster 2.
    fat[2] = 0x0FFF_FFFF
    nextCluster = 3
    try writeDirectory(root, selfCluster: 2, parentCluster: 0, isRoot: true)

    // Write FAT copies.
    var fatBytes = Data(capacity: fat.count * 4)
    for value in fat {
      var le = value.littleEndian
      withUnsafeBytes(of: &le) { fatBytes.append(contentsOf: $0) }
    }
    for copy in 0..<Int(Self.fatCount) {
      let offset =
        partitionOffset + UInt64(Self.fatReservedSectors) * sector
        + UInt64(copy) * UInt64(fatSectors) * sector
      try handle.seek(toOffset: offset)
      try handle.write(contentsOf: fatBytes)
    }

    // Boot sector, FSInfo and backup copies.
    var boot = [UInt8](repeating: 0, count: 512)
    boot[0] = 0xEB
    boot[1] = 0x58
    boot[2] = 0x90
    for (i, byte) in "MSWIN4.1".utf8.enumerated() { boot[3 + i] = byte }
    putLE16(&boot, 11, 512)
    boot[13] = UInt8(Self.fatSectorsPerCluster)
    putLE16(&boot, 14, UInt16(Self.fatReservedSectors))
    boot[16] = UInt8(Self.fatCount)
    putLE16(&boot, 17, 0)
    putLE16(&boot, 19, 0)
    boot[21] = 0xF8
    putLE16(&boot, 22, 0)
    putLE16(&boot, 24, 63)
    putLE16(&boot, 26, 255)
    putLE32(&boot, 28, 0)
    putLE32(&boot, 32, UInt32(totalSectors))
    putLE32(&boot, 36, fatSectors)
    putLE16(&boot, 40, 0)
    putLE16(&boot, 42, 0)
    putLE32(&boot, 44, 2)
    putLE16(&boot, 48, 1)
    putLE16(&boot, 50, 6)
    boot[64] = 0x80
    boot[66] = 0x29
    putLE32(&boot, 67, serial)
    for (i, byte) in "EFI        ".utf8.enumerated() { boot[71 + i] = byte }
    for (i, byte) in "FAT32   ".utf8.enumerated() { boot[82 + i] = byte }
    boot[510] = 0x55
    boot[511] = 0xAA

    var fsinfo = [UInt8](repeating: 0, count: 512)
    putLE32(&fsinfo, 0, 0x4161_5252)
    putLE32(&fsinfo, 484, 0x6141_7272)
    putLE32(&fsinfo, 488, UInt32(max(0, Int(clusterCount) - (Int(nextCluster) - 2))))
    putLE32(&fsinfo, 492, nextCluster)
    putLE32(&fsinfo, 508, 0xAA55_0000)

    try handle.seek(toOffset: partitionOffset)
    try handle.write(contentsOf: Data(boot))
    try handle.seek(toOffset: partitionOffset + 1 * sector)
    try handle.write(contentsOf: Data(fsinfo))
    try handle.seek(toOffset: partitionOffset + 6 * sector)
    try handle.write(contentsOf: Data(boot))
    try handle.seek(toOffset: partitionOffset + 7 * sector)
    try handle.write(contentsOf: Data(fsinfo))
  }

  private func insertFATFile(_ root: FATNode, path: String, data: Data) throws {
    let components = path.split(separator: "/").map(String.init)
    guard !components.isEmpty, components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." })
    else {
      throw BootcDiskImageError.invalidESP("unsafe ESP path \(path)")
    }
    var node = root
    for directory in components.dropLast() {
      if let existing = node.children[directory] {
        guard existing.isDirectory else {
          throw BootcDiskImageError.invalidESP("\(directory) is not a directory")
        }
        node = existing
      } else {
        let created = FATNode(isDirectory: true)
        node.children[directory] = created
        node = created
      }
    }
    node.children[components.last!] = FATNode(isDirectory: false, data: data)
  }
}

// MARK: - Little-endian and CRC helpers

private func putLE16(_ bytes: inout [UInt8], _ offset: Int, _ value: UInt16) {
  bytes[offset] = UInt8(value & 0xFF)
  bytes[offset + 1] = UInt8((value >> 8) & 0xFF)
}

private func putLE32(_ bytes: inout [UInt8], _ offset: Int, _ value: UInt32) {
  for i in 0..<4 { bytes[offset + i] = UInt8((value >> (8 * i)) & 0xFF) }
}

private func putLE64(_ bytes: inout [UInt8], _ offset: Int, _ value: UInt64) {
  for i in 0..<8 { bytes[offset + i] = UInt8((value >> (8 * i)) & 0xFF) }
}

private func crc32(_ bytes: [UInt8]) -> UInt32 {
  var crc: UInt32 = 0xFFFF_FFFF
  for byte in bytes {
    crc ^= UInt32(byte)
    for _ in 0..<8 {
      crc = (crc & 1) == 1 ? (crc >> 1) ^ 0xEDB8_8320 : crc >> 1
    }
  }
  return ~crc
}
