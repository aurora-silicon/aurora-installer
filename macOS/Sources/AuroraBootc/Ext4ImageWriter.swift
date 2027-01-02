import Foundation

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#endif

/// A file payload for an ext4 image. Large payloads can live in a shared blob
/// file and be referenced by offset and length.
public struct Ext4FileSource: Equatable, Sendable {
  public let url: URL
  public let offset: UInt64
  public let length: UInt64
  public init(url: URL, offset: UInt64 = 0, length: UInt64) {
    self.url = url
    self.offset = offset
    self.length = length
  }
}

/// A tree node written by `Ext4ImageWriter`. Hard links are represented by the
/// same node object appearing under more than one directory entry.
public final class Ext4Node {
  public enum Kind: Equatable, Sendable {
    case directory
    case regular
    case symlink
    case character(device: UInt32)
    case block(device: UInt32)
    case fifo
    case socket
  }

  public var kind: Kind
  public var permissions: UInt16
  public var uid: UInt32
  public var gid: UInt32
  public var mtime: UInt32
  public var xattrs: [String: Data]
  public var source: Ext4FileSource?
  public var inlineData: Data?
  public var symlinkTarget: String?
  public var children: [String: Ext4Node]
  public var childOrder: [String]

  public init(
    kind: Kind, permissions: UInt16, uid: UInt32 = 0, gid: UInt32 = 0,
    mtime: UInt32 = UInt32(Date().timeIntervalSince1970), xattrs: [String: Data] = [:],
    source: Ext4FileSource? = nil, inlineData: Data? = nil, symlinkTarget: String? = nil
  ) {
    self.kind = kind
    self.permissions = permissions
    self.uid = uid
    self.gid = gid
    self.mtime = mtime
    self.xattrs = xattrs
    self.source = source
    self.inlineData = inlineData
    self.symlinkTarget = symlinkTarget
    self.children = [:]
    self.childOrder = []
  }

  public func setChild(_ name: String, _ node: Ext4Node) {
    if children[name] == nil { childOrder.append(name) }
    children[name] = node
  }

  public func removeChild(_ name: String) {
    children.removeValue(forKey: name)
    childOrder.removeAll { $0 == name }
  }

  public var dataLength: UInt64 {
    switch kind {
    case .regular:
      if let inlineData { return UInt64(inlineData.count) }
      return source?.length ?? 0
    case .symlink:
      return UInt64(symlinkTarget?.utf8.count ?? 0)
    default:
      return 0
    }
  }
}

public enum Ext4ImageError: Error, CustomStringConvertible, Equatable, Sendable {
  case invalidTree(String)
  case nameTooLong(String)
  case xattrTooLarge(String)
  case fileTooLarge(String)
  case writeFailed
  case noSpace

  public var description: String {
    switch self {
    case .invalidTree(let reason): return "invalid ext4 tree: \(reason)"
    case .nameTooLong(let name): return "ext4 name too long: \(name)"
    case .xattrTooLarge(let name): return "ext4 xattrs too large for \(name)"
    case .fileTooLarge(let name): return "ext4 file too large: \(name)"
    case .writeFailed: return "ext4 image write failed"
    case .noSpace: return "ext4 image ran out of free blocks"
    }
  }
}

/// Minimal pure-Swift ext4 image writer. It writes a single ext4 filesystem
/// with 4 KiB blocks, extent trees, linear directories and external xattr
/// blocks; it does not create a journal or checksums.
public final class Ext4ImageWriter {
  public static let blockSize = 4096
  public static let blocksPerGroup = 32768
  public static let inodesPerGroup = 8192
  public static let inodeSize = 256
  public static let inodeTableBlocks = (inodesPerGroup * inodeSize) / blockSize
  public static let extentMagic: UInt16 = 0xF30A

  public let uuid: UUID
  public let volumeName: String
  public let timestamp: UInt32
  /// Maximum blocks per allocated extent run. Production keeps contiguous
  /// runs up to 32768 blocks; tests lower it to exercise depth-1 extent trees.
  var maxExtentRunLength: UInt64 = 32768

  private var file: FileHandle!
  private var totalGroups = 0
  private var gdtBlocks = 0
  private var metadataBlocksPerGroup = 0
  private var totalBlocks = 0
  private var totalInodes = 0
  private var nodesByInode: [UInt32: Ext4Node] = [:]
  private var inodeForNode: [ObjectIdentifier: UInt32] = [:]
  private var linkCounts: [ObjectIdentifier: UInt16] = [:]
  private var nodeParent: [ObjectIdentifier: ObjectIdentifier] = [:]
  private var usedInodesInGroup: [Int] = []
  private var directoriesInGroup: [Int] = []
  private var blockBitmaps: [[UInt8]] = []
  private var inodeBitmaps: [[UInt8]] = []
  private var groupFreeBlocks: [Int] = []
  private var groupFreeInodes: [Int] = []
  private var nextDataBlock: UInt32 = 0
  private var inodeBlocks: [UInt32: InodeData] = [:]
  private var nextInode: UInt32 = 12
  private var lostAndFoundNode: Ext4Node?

  public init(uuid: UUID = UUID(), volumeName: String = "AURORA_ROOT", timestamp: UInt32? = nil) {
    self.uuid = uuid
    self.volumeName = volumeName
    self.timestamp = timestamp ?? UInt32(Date().timeIntervalSince1970)
  }

  /// Writes `root` as an ext4 image at `url`. The image size is rounded up to
  /// whole block groups and includes at least `additionalFreeBytes` extra data.
  public func write(_ root: Ext4Node, to url: URL, additionalFreeBytes: UInt64 = 64 << 20) throws {
    try prepareTree(root)
    try layoutFilesystem(additionalFreeBytes: additionalFreeBytes)
    let directory = url.deletingLastPathComponent()
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let temporaryURL = directory.appendingPathComponent(
      ".\(url.lastPathComponent).\(UUID().uuidString).tmp")
    let fd = open(temporaryURL.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
    guard fd >= 0 else { throw Ext4ImageError.writeFailed }
    let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
    file = handle
    do {
      try allocateAndWriteData()
      try writeSuperblockAndDescriptors()
      try writeBitmaps()
      try writeInodes()
      try writeXattrs()
      try handle.truncate(atOffset: UInt64(totalBlocks) * UInt64(Ext4ImageWriter.blockSize))
      try handle.close()
      guard rename(temporaryURL.path, url.path) == 0 else {
        throw Ext4ImageError.writeFailed
      }
    } catch {
      try? handle.close()
      try? FileManager.default.removeItem(at: temporaryURL)
      throw error
    }
  }

  // MARK: - Tree preparation

  private func prepareTree(_ root: Ext4Node) throws {
    guard root.kind == .directory else {
      throw Ext4ImageError.invalidTree("root is not a directory")
    }
    // Create or reuse /lost+found with inode 11.
    let lost: Ext4Node
    if let existing = root.children["lost+found"], existing.kind == .directory {
      lost = existing
    } else {
      lost = Ext4Node(kind: .directory, permissions: 0o700, uid: 0, gid: 0, mtime: timestamp)
      root.setChild("lost+found", lost)
    }
    lostAndFoundNode = lost
    inodeForNode[ObjectIdentifier(root)] = 2
    nodesByInode[2] = root
    inodeForNode[ObjectIdentifier(lost)] = 11
    nodesByInode[11] = lost
    precondition(nodeParent.isEmpty)
    var visited: Set<ObjectIdentifier> = []
    try assignInodes(root, parent: root, visited: &visited)
  }

  private func assignInodes(
    _ node: Ext4Node, parent: Ext4Node, visited: inout Set<ObjectIdentifier>
  ) throws {
    let id = ObjectIdentifier(node)
    if node !== parent {
      let current = linkCounts[id, default: 0]
      guard current < UInt16.max - 1 else {
        throw Ext4ImageError.invalidTree("too many hard links to one inode")
      }
      linkCounts[id] = current + 1
    }
    if visited.contains(id) {
      if node.kind == .directory { throw Ext4ImageError.invalidTree("hard-linked directory") }
      return
    }
    visited.insert(id)
    if node.kind == .directory {
      nodeParent[id] = ObjectIdentifier(parent)
      for name in node.childOrder {
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/") else {
          throw Ext4ImageError.invalidTree("bad name \(name)")
        }
        guard name.utf8.count <= 255 else { throw Ext4ImageError.nameTooLong(name) }
        guard let child = node.children[name] else { continue }
        if inodeForNode[ObjectIdentifier(child)] == nil {
          guard nextInode < UInt32(Ext4ImageWriter.inodesPerGroup) * 65536 else {
            throw Ext4ImageError.invalidTree("too many inodes")
          }
          let ino = nextInode
          nextInode += 1
          inodeForNode[ObjectIdentifier(child)] = ino
          nodesByInode[ino] = child
        }
        try assignInodes(child, parent: node, visited: &visited)
      }
    }
  }

  // MARK: - Layout

  private func layoutFilesystem(additionalFreeBytes: UInt64) throws {
    // Estimate file data blocks generously before choosing the number of groups.
    var dataBlocks: UInt64 = 0
    for node in nodesByInode.values {
      let blocks =
        (node.dataLength + UInt64(Ext4ImageWriter.blockSize) - 1)
        / UInt64(Ext4ImageWriter.blockSize)
      dataBlocks += blocks
      if node.kind == .directory {
        let dirBytes = directoryByteCount(node)
        dataBlocks +=
          (UInt64(dirBytes) + UInt64(Ext4ImageWriter.blockSize) - 1)
          / UInt64(Ext4ImageWriter.blockSize)
      }
      if !node.xattrs.isEmpty { dataBlocks += 1 }
      if blocks > 4 { dataBlocks += (blocks / 340) + 1 }
    }
    let extraBlocks =
      (additionalFreeBytes + UInt64(Ext4ImageWriter.blockSize) - 1)
      / UInt64(Ext4ImageWriter.blockSize)
    let needed = dataBlocks + extraBlocks + (dataBlocks > 0 ? 16 : 0)
    let usedInodeCount = UInt64(nextInode - 1)
    let dataGroups = Int(
      (needed + UInt64(Ext4ImageWriter.blocksPerGroup) - 1) / UInt64(Ext4ImageWriter.blocksPerGroup)
    )
    let inodeGroups = Int(
      (usedInodeCount + UInt64(Ext4ImageWriter.inodesPerGroup) - 1)
        / UInt64(Ext4ImageWriter.inodesPerGroup))
    totalGroups = max(1, dataGroups, inodeGroups)
    totalBlocks = totalGroups * Ext4ImageWriter.blocksPerGroup
    totalInodes = totalGroups * Ext4ImageWriter.inodesPerGroup
    gdtBlocks = (totalGroups * 32 + Ext4ImageWriter.blockSize - 1) / Ext4ImageWriter.blockSize
    metadataBlocksPerGroup = 3 + gdtBlocks + Ext4ImageWriter.inodeTableBlocks
    // Check that the requested allocation fits after metadata.
    let usablePerGroup = Ext4ImageWriter.blocksPerGroup - metadataBlocksPerGroup
    while Double(totalGroups) * Double(max(1, usablePerGroup))
      < Double(needed + UInt64(totalGroups * metadataBlocksPerGroup))
    {
      totalGroups += 1
      totalBlocks = totalGroups * Ext4ImageWriter.blocksPerGroup
      totalInodes = totalGroups * Ext4ImageWriter.inodesPerGroup
      gdtBlocks = (totalGroups * 32 + Ext4ImageWriter.blockSize - 1) / Ext4ImageWriter.blockSize
      metadataBlocksPerGroup = 3 + gdtBlocks + Ext4ImageWriter.inodeTableBlocks
    }
    let usable = Ext4ImageWriter.blocksPerGroup - metadataBlocksPerGroup
    guard usable > 0 else { throw Ext4ImageError.invalidTree("block group metadata too large") }

    blockBitmaps = Array(
      repeating: [UInt8](repeating: 0, count: Ext4ImageWriter.blockSize), count: totalGroups)
    var inodeBitmapTemplate = [UInt8](repeating: 0, count: Ext4ImageWriter.blockSize)
    for i in (Ext4ImageWriter.inodesPerGroup / 8)..<Ext4ImageWriter.blockSize {
      inodeBitmapTemplate[i] = 0xFF
    }
    inodeBitmaps = Array(repeating: inodeBitmapTemplate, count: totalGroups)
    usedInodesInGroup = Array(repeating: 0, count: totalGroups)
    directoriesInGroup = Array(repeating: 0, count: totalGroups)
    groupFreeBlocks = Array(repeating: Ext4ImageWriter.blocksPerGroup, count: totalGroups)
    groupFreeInodes = Array(repeating: Ext4ImageWriter.inodesPerGroup, count: totalGroups)

    // Mark metadata blocks in each group.
    for g in 0..<totalGroups {
      let base = g * Ext4ImageWriter.blocksPerGroup
      if g == 0 {
        for b in 0..<metadataBlocksPerGroup { markBlockUsed(group: g, index: b) }
      } else {
        for b in 0..<metadataBlocksPerGroup { markBlockUsed(group: g, index: b) }
      }
      _ = base
    }

    // Mark reserved/assigned inodes.
    for ino: UInt32 in 1...11 { markInodeUsed(ino) }
    for (ino, node) in nodesByInode {
      if ino <= 11 { continue }
      markInodeUsed(ino)
      if node.kind == .directory { markInodeUsed(ino) }
    }
    for node in nodesByInode.values where node.kind == .directory {
      if let ino = inodeForNode[ObjectIdentifier(node)] { _ = ino }
    }
    for (ino, node) in nodesByInode {
      if node.kind == .directory {
        let g = Int(ino - 1) / Ext4ImageWriter.inodesPerGroup
        if g < directoriesInGroup.count { directoriesInGroup[g] += 1 }
      }
    }
    // Ensure all directories are counted exactly once (hardlinks cannot be dirs).
    _ = visitedDirsCount
    nextDataBlock = findFirstFreeBlock(from: 0)
  }

  private var visitedDirsCount: Void { () }

  private func markBlockUsed(group: Int, index: Int) {
    blockBitmaps[group][index / 8] |= UInt8(1 << (index % 8))
    groupFreeBlocks[group] -= 1
  }

  private func markInodeUsed(_ ino: UInt32) {
    guard ino > 0, ino <= UInt32(totalInodes) else { return }
    let g = Int(ino - 1) / Ext4ImageWriter.inodesPerGroup
    let idx = Int(ino - 1) % Ext4ImageWriter.inodesPerGroup
    if inodeBitmaps[g][idx / 8] & UInt8(1 << (idx % 8)) == 0 {
      inodeBitmaps[g][idx / 8] |= UInt8(1 << (idx % 8))
      groupFreeInodes[g] -= 1
      usedInodesInGroup[g] += 1
    }
  }

  private func blockUsed(_ block: UInt32) -> Bool {
    let g = Int(block) / Ext4ImageWriter.blocksPerGroup
    let idx = Int(block) % Ext4ImageWriter.blocksPerGroup
    return blockBitmaps[g][idx / 8] & UInt8(1 << (idx % 8)) != 0
  }

  private func findFirstFreeBlock(from start: UInt32) -> UInt32 {
    var b = start
    while b < UInt32(totalBlocks) {
      if !blockUsed(b) { return b }
      b += 1
    }
    return UInt32(totalBlocks)
  }

  /// Allocates `count` contiguous blocks if possible, splitting only at group
  /// boundaries. Returns persistent extents in allocation order.
  private func allocateBlocks(_ count: UInt64) throws -> [(
    logical: UInt32, length: UInt32, physical: UInt32
  )] {
    if count == 0 { return [] }
    var remaining = count
    var extents: [(logical: UInt32, length: UInt32, physical: UInt32)] = []
    var logical: UInt32 = 0
    var cursor = nextDataBlock
    while remaining > 0 && cursor < UInt32(totalBlocks) {
      let group = Int(cursor) / Ext4ImageWriter.blocksPerGroup
      guard group < totalGroups else { break }
      let groupEnd = UInt32(min((group + 1) * Ext4ImageWriter.blocksPerGroup, totalBlocks))
      let dataStart = UInt32(group * Ext4ImageWriter.blocksPerGroup + metadataBlocksPerGroup)
      if cursor < dataStart { cursor = dataStart }
      if cursor >= groupEnd {
        if group + 1 < totalGroups {
          cursor = UInt32((group + 1) * Ext4ImageWriter.blocksPerGroup + metadataBlocksPerGroup)
        } else {
          break
        }
        continue
      }
      var end = cursor
      while end < groupEnd && !blockUsed(end) { end += 1 }
      let runLength = UInt64(end - cursor)
      guard runLength > 0 else {
        if group + 1 < totalGroups {
          cursor = UInt32((group + 1) * Ext4ImageWriter.blocksPerGroup + metadataBlocksPerGroup)
        } else {
          break
        }
        continue
      }
      let take = min(min(remaining, runLength), maxExtentRunLength)
      let length = UInt32(take)
      for i in 0..<Int(take) {
        let b = Int(cursor) + i
        let gg = b / Ext4ImageWriter.blocksPerGroup
        let idx = b % Ext4ImageWriter.blocksPerGroup
        blockBitmaps[gg][idx / 8] |= UInt8(1 << (idx % 8))
        groupFreeBlocks[gg] -= 1
      }
      extents.append((logical: logical, length: length, physical: cursor))
      logical &+= length
      remaining -= take
      cursor = cursor &+ length
    }
    nextDataBlock = cursor
    if remaining != 0 { throw Ext4ImageError.noSpace }
    return extents
  }

  private func directoryByteCount(_ node: Ext4Node) -> Int {
    var count =
      directoryEntrySize(name: ".", fileType: 2) + directoryEntrySize(name: "..", fileType: 2)
    for name in node.childOrder {
      guard let child = node.children[name] else { continue }
      count += directoryEntrySize(name: name, fileType: fileType(child))
    }
    return count
  }

  private func directoryEntrySize(name: String, fileType: UInt8) -> Int {
    align4(8 + name.utf8.count)
  }

  // MARK: - Writing

  private func writeSuperblockAndDescriptors() throws {
    // Build GDT once.
    var gdt = [UInt8](repeating: 0, count: gdtBlocks * Ext4ImageWriter.blockSize)
    var freeBlocksTotal = 0
    var freeInodesTotal = 0
    for g in 0..<totalGroups {
      freeBlocksTotal += groupFreeBlocks[g]
      freeInodesTotal += groupFreeInodes[g]
      let base = g * Ext4ImageWriter.blocksPerGroup
      let blockBitmap = base + 1 + gdtBlocks
      let inodeBitmap = base + 2 + gdtBlocks
      let inodeTable = base + 3 + gdtBlocks
      var d = [UInt8](repeating: 0, count: 32)
      putLE32(&d, 0, UInt32(blockBitmap))
      putLE32(&d, 4, UInt32(inodeBitmap))
      putLE32(&d, 8, UInt32(inodeTable))
      putLE16(&d, 12, UInt16(groupFreeBlocks[g]))
      putLE16(&d, 14, UInt16(groupFreeInodes[g]))
      putLE16(&d, 16, UInt16(directoriesInGroup[g]))
      putLE16(&d, 18, 4)  // EXT4_BG_INODE_ZEROED
      for i in 0..<32 { gdt[g * 32 + i] = d[i] }
    }
    let sb = buildSuperblock(freeBlocks: freeBlocksTotal, freeInodes: freeInodesTotal, group: 0)
    // Primary superblock at offset 1024.
    try writeData(Data(sb), at: 1024)
    try writeData(Data(gdt), at: UInt64(Ext4ImageWriter.blockSize))
    for g in 1..<totalGroups {
      let base = UInt64(g * Ext4ImageWriter.blocksPerGroup) * UInt64(Ext4ImageWriter.blockSize)
      var backupSB = buildSuperblock(
        freeBlocks: freeBlocksTotal, freeInodes: freeInodesTotal, group: UInt16(g))
      try writeData(Data(backupSB), at: base)
      backupSB.removeAll()
      try writeData(Data(gdt), at: base + UInt64(Ext4ImageWriter.blockSize))
    }
    _ = sb
  }

  private func buildSuperblock(freeBlocks: Int, freeInodes: Int, group: UInt16) -> [UInt8] {
    var sb = [UInt8](repeating: 0, count: 1024)
    putLE32(&sb, 0, UInt32(totalInodes))
    putLE32(&sb, 4, UInt32(totalBlocks))
    putLE32(&sb, 8, UInt32(totalBlocks / 20))
    putLE32(&sb, 12, UInt32(freeBlocks))
    putLE32(&sb, 16, UInt32(freeInodes))
    putLE32(&sb, 20, 0)  // first data block
    putLE32(&sb, 24, 2)  // log block size
    putLE32(&sb, 28, 2)  // log cluster size
    putLE32(&sb, 32, UInt32(Ext4ImageWriter.blocksPerGroup))
    putLE32(&sb, 36, UInt32(Ext4ImageWriter.blocksPerGroup))
    putLE32(&sb, 40, UInt32(Ext4ImageWriter.inodesPerGroup))
    putLE32(&sb, 44, 0)
    putLE32(&sb, 48, timestamp)
    putLE16(&sb, 52, 0)
    putLE16(&sb, 54, 0xFFFF)
    putLE16(&sb, 56, 0xEF53)
    putLE16(&sb, 58, 1)
    putLE16(&sb, 60, 1)
    putLE16(&sb, 62, 0)
    putLE32(&sb, 64, timestamp)
    putLE32(&sb, 68, 0)
    putLE32(&sb, 72, 0)
    putLE32(&sb, 76, 1)
    putLE32(&sb, 84, 11)
    putLE16(&sb, 88, UInt16(Ext4ImageWriter.inodeSize))
    putLE16(&sb, 90, group)
    putLE32(&sb, 92, 0x8)  // ext_attr
    putLE32(&sb, 96, 0x42)  // filetype + extent
    putLE32(&sb, 100, 0x2)  // large_file
    let u = uuid.uuid
    let uuidBytes: [UInt8] = [
      u.0, u.1, u.2, u.3, u.4, u.5, u.6, u.7, u.8, u.9, u.10, u.11, u.12, u.13, u.14, u.15,
    ]
    for i in 0..<16 { sb[104 + i] = uuidBytes[i] }
    let volume = Array(volumeName.utf8.prefix(16))
    for i in 0..<volume.count { sb[120 + i] = volume[i] }
    putLE32(&sb, 256, 0x0000_000C)  // default mount opts user_xattr|acl
    putLE32(&sb, 264, timestamp)
    putLE16(&sb, 348, 32)
    putLE16(&sb, 350, 32)
    return sb
  }

  private func writeBitmaps() throws {
    for g in 0..<totalGroups {
      let base = UInt64(g * Ext4ImageWriter.blocksPerGroup) * UInt64(Ext4ImageWriter.blockSize)
      let blockBitmapBlock = base + UInt64(1 + gdtBlocks) * UInt64(Ext4ImageWriter.blockSize)
      let inodeBitmapBlock = base + UInt64(2 + gdtBlocks) * UInt64(Ext4ImageWriter.blockSize)
      try writeData(Data(blockBitmaps[g]), at: blockBitmapBlock)
      try writeData(Data(inodeBitmaps[g]), at: inodeBitmapBlock)
    }
  }

  private func allocateAndWriteData() throws {
    // Allocate and write each unique node's data, directories, and xattrs.
    let allNodes = nodesByInode.sorted { $0.key < $1.key }
    for (ino, node) in allNodes {
      guard ino != 0 else { continue }
      if node.kind == .directory {
        let blocks = try buildDirectoryBlocks(node)
        let extents = try allocateBlocks(UInt64(blocks.count))
        guard !extents.isEmpty || blocks.isEmpty else { throw Ext4ImageError.writeFailed }
        var blockIndex = 0
        var data = Data()
        for block in blocks { data.append(block) }
        for extent in extents {
          let byteLength = Int(extent.length) * Ext4ImageWriter.blockSize
          let slice = data.subdata(
            in: blockIndex
              * Ext4ImageWriter.blockSize..<(blockIndex * Ext4ImageWriter.blockSize
              + min(byteLength, data.count - blockIndex * Ext4ImageWriter.blockSize)))
          try writeData(slice, at: UInt64(extent.physical) * UInt64(Ext4ImageWriter.blockSize))
          blockIndex += Int(extent.length)
        }
        let byteSize = UInt64(blocks.count * Ext4ImageWriter.blockSize)
        var inode = makeExtentInodeBase(ino: ino, node: node)
        inode.size = byteSize
        inode.extents = extents.map { ($0.logical, $0.length, $0.physical) }
        inode.dataBlockCount = UInt64(blocks.count)
        try buildExtentTreeIfNeeded(&inode)
        inode.links = directoryLinkCount(node)
        inodeBlocks[ino] = inode
        _ = blockIndex
      } else if node.kind == .regular {
        let extents = try allocateBlocks(
          (node.dataLength + UInt64(Ext4ImageWriter.blockSize) - 1)
            / UInt64(Ext4ImageWriter.blockSize))
        if let source = node.source {
          try writeFileSource(source, extents: extents)
        } else if let inline = node.inlineData {
          try writeInlineData(inline, extents: extents)
        }
        var inode = makeExtentInodeBase(ino: ino, node: node)
        inode.size = node.dataLength
        inode.extents = extents.map { ($0.logical, $0.length, $0.physical) }
        inode.dataBlockCount = extents.reduce(UInt64(0)) { $0 + UInt64($1.length) }
        try buildExtentTreeIfNeeded(&inode)
        inode.links = linkCounts[ObjectIdentifier(node)] ?? 1
        inodeBlocks[ino] = inode
      } else if node.kind == .symlink {
        let target = Data((node.symlinkTarget ?? "").utf8)
        if target.count < 60 {
          var inode = InodeData()
          inode.mode = modeFor(node)
          inode.uid = node.uid
          inode.gid = node.gid
          inode.mtime = node.mtime
          inode.size = UInt64(target.count)
          inode.links = linkCounts[ObjectIdentifier(node)] ?? 1
          inode.extents = []
          inode.fastSymlinkData = target
          inodeBlocks[ino] = inode
        } else {
          let blocks = (target.count + Ext4ImageWriter.blockSize - 1) / Ext4ImageWriter.blockSize
          let extents = try allocateBlocks(UInt64(blocks))
          try writeInlineData(target, extents: extents)
          var inode = makeExtentInodeBase(ino: ino, node: node)
          inode.size = UInt64(target.count)
          inode.extents = extents.map { ($0.logical, $0.length, $0.physical) }
          inode.dataBlockCount = extents.reduce(UInt64(0)) { $0 + UInt64($1.length) }
          try buildExtentTreeIfNeeded(&inode)
          inode.links = linkCounts[ObjectIdentifier(node)] ?? 1
          inodeBlocks[ino] = inode
        }
      } else {
        var inode = InodeData()
        inode.mode = modeFor(node)
        inode.uid = node.uid
        inode.gid = node.gid
        inode.mtime = node.mtime
        inode.links = linkCounts[ObjectIdentifier(node)] ?? 1
        if case .character(let dev) = node.kind {
          inode.device = dev
          inode.isDevice = true
        }
        if case .block(let dev) = node.kind {
          inode.device = dev
          inode.isDevice = true
        }
        inodeBlocks[ino] = inode
      }
      // Allocate xattr block if needed.
      if !node.xattrs.isEmpty {
        let block = try allocateBlocks(1)
        guard let b = block.first else { throw Ext4ImageError.writeFailed }
        let bytes = try buildXattrBlock(node)
        try writeData(bytes, at: UInt64(b.physical) * UInt64(Ext4ImageWriter.blockSize))
        if var inode = inodeBlocks[ino] {
          inode.xattrBlock = b.physical
          inode.extraBlockCount += 1
          inodeBlocks[ino] = inode
        }
      }
    }
  }

  private struct ExtentTriple {
    let logical: UInt32
    let length: UInt32
    let physical: UInt32
  }
  private struct InodeData {
    var mode: UInt16 = 0
    var uid: UInt32 = 0
    var gid: UInt32 = 0
    var mtime: UInt32 = 0
    var size: UInt64 = 0
    var links: UInt16 = 1
    var extents: [(logical: UInt32, length: UInt32, physical: UInt32)] = []
    var extentLeaves: [(firstLogical: UInt32, physical: UInt32)] = []
    var dataBlockCount: UInt64 = 0
    var extraBlockCount: UInt64 = 0
    var xattrBlock: UInt32 = 0
    var device: UInt32 = 0
    var isDevice: Bool = false
    var fastSymlinkData: Data?
  }

  /// Builds a depth-1 extent tree when a file has more than four extents:
  /// the inode root holds up to four index entries pointing at leaf blocks,
  /// each leaf holding up to 340 extents. Leaf blocks are allocated and
  /// written immediately so the inode writer only has to encode the root.
  private func buildExtentTreeIfNeeded(_ inode: inout InodeData) throws {
    guard inode.extents.count > 4 else { return }
    let maxPerLeaf = (Ext4ImageWriter.blockSize - 12) / 12
    var leaves: [(firstLogical: UInt32, physical: UInt32)] = []
    var cursor = 0
    while cursor < inode.extents.count {
      let end = min(cursor + maxPerLeaf, inode.extents.count)
      let chunk = Array(inode.extents[cursor..<end])
      let allocation = try allocateBlocks(1)
      guard let block = allocation.first, block.length >= 1 else {
        throw Ext4ImageError.noSpace
      }
      var bytes = [UInt8](repeating: 0, count: Ext4ImageWriter.blockSize)
      let header = makeExtentHeader(entries: UInt16(chunk.count), max: UInt16(maxPerLeaf), depth: 0)
      for i in 0..<header.count { bytes[i] = header[i] }
      for (index, extent) in chunk.enumerated() {
        let offset = 12 + index * 12
        putLE32(&bytes, offset, extent.logical)
        putLE16(&bytes, offset + 4, UInt16(extent.length))
        putLE16(&bytes, offset + 6, UInt16((extent.physical >> 32) & 0xFFFF))
        putLE32(&bytes, offset + 8, extent.physical)
      }
      try writeData(Data(bytes), at: UInt64(block.physical) * UInt64(Ext4ImageWriter.blockSize))
      leaves.append((firstLogical: chunk[0].logical, physical: block.physical))
      cursor = end
    }
    guard leaves.count <= 4 else {
      throw Ext4ImageError.fileTooLarge("extent tree too fragmented (more than 1360 extents)")
    }
    inode.extentLeaves = leaves
    inode.dataBlockCount += UInt64(leaves.count)
  }

  private func makeExtentInodeBase(ino: UInt32, node: Ext4Node) -> InodeData {
    var inode = InodeData()
    inode.mode = modeFor(node)
    inode.uid = node.uid
    inode.gid = node.gid
    inode.mtime = node.mtime
    inode.links = 1
    return inode
  }

  private func modeFor(_ node: Ext4Node) -> UInt16 {
    let perms = node.permissions & 0o7777
    switch node.kind {
    case .directory: return 0o040000 | perms
    case .regular: return 0o100000 | perms
    case .symlink: return 0o120000 | perms
    case .character: return 0o020000 | perms
    case .block: return 0o060000 | perms
    case .fifo: return 0o010000 | perms
    case .socket: return 0o140000 | perms
    }
  }

  private func directoryLinkCount(_ node: Ext4Node) -> UInt16 {
    var count = 2
    for name in node.childOrder {
      if node.children[name]?.kind == .directory { count += 1 }
    }
    return UInt16(min(count, 65000))
  }

  private func fileType(_ node: Ext4Node) -> UInt8 {
    switch node.kind {
    case .directory: return 2
    case .regular: return 1
    case .symlink: return 7
    case .character: return 3
    case .block: return 4
    case .fifo: return 5
    case .socket: return 6
    }
  }

  private func buildDirectoryBlocks(_ node: Ext4Node) throws -> [Data] {
    struct Entry {
      let inode: UInt32
      let type: UInt8
      let name: Data
      let size: Int
    }
    var entries: [Entry] = []
    let selfIno = inodeForNode[ObjectIdentifier(node)] ?? 2
    let parentNode: Ext4Node
    if let pid = nodeParent[ObjectIdentifier(node)] {
      if let p = nodesByInode.values.first(where: { ObjectIdentifier($0) == pid }) {
        parentNode = p
      } else {
        parentNode = node
      }
    } else {
      parentNode = node
    }
    let parentIno = inodeForNode[ObjectIdentifier(parentNode)] ?? 2
    entries.append(
      Entry(
        inode: selfIno, type: 2, name: Data(".".utf8),
        size: directoryEntrySize(name: ".", fileType: 2)))
    entries.append(
      Entry(
        inode: parentIno, type: 2, name: Data("..".utf8),
        size: directoryEntrySize(name: "..", fileType: 2)))
    for name in node.childOrder {
      guard let child = node.children[name], let ino = inodeForNode[ObjectIdentifier(child)] else {
        continue
      }
      let data = Data(name.utf8)
      entries.append(
        Entry(inode: ino, type: fileType(child), name: data, size: align4(8 + data.count)))
    }
    var blocks: [Data] = []
    var current = [UInt8](repeating: 0, count: Ext4ImageWriter.blockSize)
    var offset = 0
    var blockEntries: [(offset: Int, entry: Entry)] = []
    func flush() {
      if blockEntries.isEmpty { return }
      // extend last entry to fill block
      let last = blockEntries.removeLast()
      let recLen = Ext4ImageWriter.blockSize - last.offset
      putLE32(&current, last.offset, last.entry.inode)
      putLE16(&current, last.offset + 4, UInt16(recLen))
      current[last.offset + 6] = UInt8(last.entry.name.count)
      current[last.offset + 7] = last.entry.type
      for i in 0..<last.entry.name.count { current[last.offset + 8 + i] = last.entry.name[i] }
      blocks.append(Data(current))
      current = [UInt8](repeating: 0, count: Ext4ImageWriter.blockSize)
      offset = 0
      blockEntries.removeAll()
    }
    for entry in entries {
      if offset + entry.size > Ext4ImageWriter.blockSize {
        flush()
      }
      putLE32(&current, offset, entry.inode)
      putLE16(&current, offset + 4, UInt16(entry.size))
      current[offset + 6] = UInt8(entry.name.count)
      current[offset + 7] = entry.type
      for i in 0..<entry.name.count { current[offset + 8 + i] = entry.name[i] }
      blockEntries.append((offset, entry))
      offset += entry.size
    }
    if !blockEntries.isEmpty {
      let last = blockEntries[blockEntries.count - 1]
      _ = last
      let idx = blockEntries.removeLast()
      let recLen = Ext4ImageWriter.blockSize - idx.offset
      putLE32(&current, idx.offset, idx.entry.inode)
      putLE16(&current, idx.offset + 4, UInt16(recLen))
      current[idx.offset + 6] = UInt8(idx.entry.name.count)
      current[idx.offset + 7] = idx.entry.type
      for i in 0..<idx.entry.name.count { current[idx.offset + 8 + i] = idx.entry.name[i] }
      blocks.append(Data(current))
    }
    if blocks.isEmpty {
      // an empty directory still needs one block with . and ..
      blocks.append(Data([UInt8](repeating: 0, count: Ext4ImageWriter.blockSize)))
    }
    return blocks
  }

  private func buildXattrBlock(_ node: Ext4Node) throws -> Data {
    struct XEntry {
      let index: UInt8
      let name: [UInt8]
      let value: Data
    }
    var entries: [XEntry] = []
    for (key, value) in node.xattrs {
      let parts = key.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false)
      guard parts.count == 2 else { throw Ext4ImageError.xattrTooLarge(key) }
      let prefix = String(parts[0])
      var suffix = Array(String(parts[1]).utf8)
      let index: UInt8
      switch prefix {
      case "user": index = 1
      case "system":
        switch String(parts[1]) {
        case "posix_acl_access":
          index = 2
          suffix = []
        case "posix_acl_default":
          index = 3
          suffix = []
        default:
          throw Ext4ImageError.xattrTooLarge(key)
        }
      case "trusted": index = 4
      case "security": index = 6
      default: index = 7
      }
      entries.append(XEntry(index: index, name: suffix, value: value))
    }
    entries.sort { a, b in
      if a.index != b.index { return a.index < b.index }
      return a.name.lexicographicallyPrecedes(b.name)
    }
    var block = [UInt8](repeating: 0, count: Ext4ImageWriter.blockSize)
    putLE32(&block, 0, 0xEA02_0000)
    putLE32(&block, 4, 1)
    putLE32(&block, 8, 1)
    var entryOffset = 32
    var valueEnd = Ext4ImageWriter.blockSize
    for entry in entries {
      if entry.index == 2 && entry.name.isEmpty {
        // ACL name index 2 uses a fixed name; value starts at 0x20.
      }
      let nameSize = align4(entry.name.count)
      let entrySize = 16 + nameSize
      let valueSize = (entry.value.count + 3) & ~3
      if entryOffset + entrySize > valueEnd - valueSize || entry.value.count > 4096 {
        throw Ext4ImageError.xattrTooLarge("xattrs")
      }
      valueEnd -= valueSize
      putLE32(&block, entryOffset, 0)
      block[entryOffset] = UInt8(entry.name.count)
      block[entryOffset + 1] = entry.index
      putLE16(&block, entryOffset + 2, UInt16(valueEnd))
      putLE32(&block, entryOffset + 4, 0)
      putLE32(&block, entryOffset + 8, UInt32(entry.value.count))
      var hash: UInt32 = 0
      for byte in entry.name {
        hash = (hash << 5) ^ (hash >> 27) ^ UInt32(byte)
      }
      var padded = entry.value
      while padded.count % 4 != 0 { padded.append(0) }
      var vi = 0
      while vi < padded.count {
        let word =
          UInt32(padded[vi]) | UInt32(padded[vi + 1]) << 8 | UInt32(padded[vi + 2]) << 16 | UInt32(
            padded[vi + 3]) << 24
        hash = (hash << 16) ^ (hash >> 16) ^ word
        vi += 4
      }
      putLE32(&block, entryOffset + 12, hash)
      for i in 0..<entry.name.count { block[entryOffset + 16 + i] = entry.name[i] }
      for i in 0..<entry.value.count { block[valueEnd + i] = entry.value[i] }
      entryOffset += entrySize
    }
    if entryOffset > valueEnd { throw Ext4ImageError.xattrTooLarge("xattrs") }
    return Data(block)
  }

  private func writeFileSource(
    _ source: Ext4FileSource, extents: [(logical: UInt32, length: UInt32, physical: UInt32)]
  ) throws {
    guard let handle = try? FileHandle(forReadingFrom: source.url) else {
      throw Ext4ImageError.writeFailed
    }
    defer { try? handle.close() }
    try handle.seek(toOffset: source.offset)
    var written: UInt64 = 0
    for extent in extents {
      let extentBytes = UInt64(extent.length) * UInt64(Ext4ImageWriter.blockSize)
      var remaining = min(extentBytes, source.length > written ? source.length - written : 0)
      var offset = UInt64(extent.physical) * UInt64(Ext4ImageWriter.blockSize)
      while remaining > 0 {
        let chunk = min(remaining, 1 << 20)
        let data = try handle.read(upToCount: Int(chunk)) ?? Data()
        if data.isEmpty { break }
        try writeData(data, at: offset)
        offset += UInt64(data.count)
        remaining -= UInt64(data.count)
        written += UInt64(data.count)
      }
      if remaining > 0 {
        // pad rest of extent blocks with zeros already sparse
      }
    }
    // If source shorter than allocated extents (should not happen), leave zeros.
  }

  private func writeInlineData(
    _ data: Data, extents: [(logical: UInt32, length: UInt32, physical: UInt32)]
  ) throws {
    var offsetInData = 0
    for extent in extents {
      let capacity = Int(extent.length) * Ext4ImageWriter.blockSize
      let take = min(capacity, data.count - offsetInData)
      if take > 0 {
        let slice = data.subdata(in: offsetInData..<(offsetInData + take))
        try writeData(slice, at: UInt64(extent.physical) * UInt64(Ext4ImageWriter.blockSize))
        offsetInData += take
      }
      if take < capacity { break }
    }
  }

  private func writeInodes() throws {
    for g in 0..<totalGroups {
      let baseBlock = g * Ext4ImageWriter.blocksPerGroup + 3 + gdtBlocks
      var table = [UInt8](
        repeating: 0, count: Ext4ImageWriter.inodeTableBlocks * Ext4ImageWriter.blockSize)
      let firstIno = UInt32(g * Ext4ImageWriter.inodesPerGroup + 1)
      for idx in 0..<Ext4ImageWriter.inodesPerGroup {
        let ino = firstIno + UInt32(idx)
        guard let inode = inodeBlocks[ino] else { continue }
        let bytes = try encodeInode(ino: ino, inode)
        let offset = idx * Ext4ImageWriter.inodeSize
        for i in 0..<bytes.count { table[offset + i] = bytes[i] }
      }
      let byteOffset = UInt64(baseBlock) * UInt64(Ext4ImageWriter.blockSize)
      try writeData(Data(table), at: byteOffset)
    }
  }

  private func encodeInode(ino: UInt32, _ inode: InodeData) throws -> [UInt8] {
    var b = [UInt8](repeating: 0, count: Ext4ImageWriter.inodeSize)
    putLE16(&b, 0, inode.mode)
    putLE16(&b, 2, UInt16(truncatingIfNeeded: inode.uid))
    putLE32(&b, 4, UInt32(truncatingIfNeeded: inode.size & 0xFFFF_FFFF))
    putLE32(&b, 8, inode.mtime)
    putLE32(&b, 12, inode.mtime)
    putLE32(&b, 16, inode.mtime)
    putLE32(&b, 20, 0)
    putLE16(&b, 24, UInt16(truncatingIfNeeded: inode.gid))
    putLE16(&b, 26, inode.links)
    let blocks = inode.dataBlockCount + inode.extraBlockCount
    let sectors = blocks * 8
    putLE32(&b, 28, UInt32(truncatingIfNeeded: sectors & 0xFFFF_FFFF))
    if inode.isDevice {
      // `encodedDevice` already uses Linux new_encode_dev encoding.
      putLE32(&b, 40, inode.device)
      putLE32(&b, 44, 0)
    } else if let fast = inode.fastSymlinkData {
      for (i, byte) in fast.enumerated() { b[40 + i] = byte }
    } else {
      putLE32(&b, 32, 0x80000)  // EXT4_EXTENTS_FL
      let extents = inode.extents
      if inode.extentLeaves.isEmpty {
        let header = makeExtentHeader(entries: UInt16(extents.count), max: 4, depth: 0)
        for i in 0..<header.count { b[40 + i] = header[i] }
        for (i, e) in extents.enumerated() {
          let off = 40 + 12 + i * 12
          putLE32(&b, off, e.logical)
          putLE16(&b, off + 4, UInt16(e.length))
          putLE16(&b, off + 6, UInt16((e.physical >> 32) & 0xFFFF))
          putLE32(&b, off + 8, e.physical)
        }
      } else {
        guard inode.extentLeaves.count <= 4 else {
          throw Ext4ImageError.fileTooLarge("extent root has too many leaves")
        }
        let header = makeExtentHeader(
          entries: UInt16(inode.extentLeaves.count), max: 4, depth: 1)
        for i in 0..<header.count { b[40 + i] = header[i] }
        for (i, leaf) in inode.extentLeaves.enumerated() {
          let off = 40 + 12 + i * 12
          putLE32(&b, off, leaf.firstLogical)
          putLE32(&b, off + 4, leaf.physical)
          putLE16(&b, off + 8, UInt16((UInt64(leaf.physical) >> 32) & 0xFFFF))
          putLE16(&b, off + 10, 0)
        }
      }
    }
    putLE32(&b, 100, 0)
    putLE32(&b, 104, inode.xattrBlock)
    putLE32(&b, 108, UInt32(truncatingIfNeeded: inode.size >> 32))
    if inode.xattrBlock != 0 {
      putLE16(&b, 118, 0)
    }
    putLE16(&b, 120, UInt16((inode.uid >> 16) & 0xFFFF))
    putLE16(&b, 122, UInt16((inode.gid >> 16) & 0xFFFF))
    putLE16(&b, 128, 32)  // i_extra_isize
    putLE32(&b, 144, inode.mtime)  // crtime
    return b
  }

  private func makeExtentHeader(entries: UInt16, max: UInt16, depth: UInt16) -> [UInt8] {
    var h = [UInt8](repeating: 0, count: 12)
    putLE16(&h, 0, Ext4ImageWriter.extentMagic)
    putLE16(&h, 2, entries)
    putLE16(&h, 4, max)
    putLE16(&h, 6, depth)
    putLE32(&h, 8, 0)
    return h
  }

  private func writeXattrs() throws {
    // xattr blocks were written during allocateAndWriteData.
  }

  // MARK: - Utilities

  private func writeData(_ data: Data, at offset: UInt64) throws {
    do {
      try file.seek(toOffset: offset)
      try file.write(contentsOf: data)
    } catch {
      throw Ext4ImageError.writeFailed
    }
  }

  private func align4(_ value: Int) -> Int { (value + 3) & ~3 }
}

@inline(__always) private func putLE16(_ buffer: inout [UInt8], _ offset: Int, _ value: UInt16) {
  buffer[offset] = UInt8(value & 0xFF)
  buffer[offset + 1] = UInt8((value >> 8) & 0xFF)
}

@inline(__always) private func putLE32(_ buffer: inout [UInt8], _ offset: Int, _ value: UInt32) {
  buffer[offset] = UInt8(value & 0xFF)
  buffer[offset + 1] = UInt8((value >> 8) & 0xFF)
  buffer[offset + 2] = UInt8((value >> 16) & 0xFF)
  buffer[offset + 3] = UInt8((value >> 24) & 0xFF)
}
