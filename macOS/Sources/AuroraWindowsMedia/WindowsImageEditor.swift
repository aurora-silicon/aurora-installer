import CryptoKit
import Foundation

extension WindowsImage {
  /// A copy of this image file being put together: resources in order, then
  /// the table that lists them.
  private struct Assembly {
    var file = WindowsMediaFile()

    var position: UInt64 { UInt64(WindowsImage.headerBytes) + file.bytes }

    mutating func copy(_ resource: Resource, from source: ReadOnlyFile) -> Resource {
      var moved = resource
      moved.offset = position
      file.append(source, offset: resource.offset, bytes: resource.storedBytes)
      return moved
    }

    mutating func append(_ data: Data, flags: UInt8) -> Resource {
      let resource = Resource(
        storedBytes: UInt64(data.count), flags: flags, offset: position,
        originalBytes: UInt64(data.count))
      file.append(data)
      return resource
    }

    mutating func finish(
      header: Data, entries: [Entry], xml: Data, part: UInt16, of parts: UInt16,
      boot: (index: UInt32, metadata: Resource)?
    ) -> WindowsMediaFile {
      let table = append(
        entries.reduce(into: Data()) { $0.append($1.encoded) }, flags: Resource.metadata)
      let list = append(xml, flags: 0)
      var header = header
      if parts > 1 {
        // Spanned: this file is one part of a set.
        let flags = UInt32(header[header.startIndex + 16]) | 0x8
        header[header.startIndex + 16] = UInt8(truncatingIfNeeded: flags)
      }
      header.put(part, at: 40)
      header.put(parts, at: 42)
      header.replaceSubrange(48..<72, with: table.encoded)
      header.replaceSubrange(72..<96, with: list.encoded)
      header.replaceSubrange(96..<120, with: boot?.metadata.encoded ?? Data(count: 24))
      header.put(boot?.index ?? 0, at: 120)
      // A whole-file check table would no longer apply.
      header.replaceSubrange(124..<148, with: Data(count: 24))
      var result = file
      result.prepend(header)
      return result
    }
  }

  private func xmlData() throws -> Data {
    try file.read(at: xml.offset, count: Int(xml.storedBytes))
  }

  /// This image file with `files` added to image `index` (from 1), which
  /// becomes the one that boots. Everything else stays as Microsoft made it.
  public func adding(_ files: [String: Data], toImage index: Int) throws -> WindowsMediaFile {
    let indexes = metadataIndexes
    guard indexes.indices.contains(index - 1) else {
      throw WindowsImageError.missingItem("image \(index)")
    }
    var entries = entries
    let target = indexes[index - 1]
    var tree = try WindowsImageTree(try content(entries[target], maximum: 256 << 20))
    var assembly = Assembly()
    let order = entries.indices.filter { $0 != target }.sorted {
      entries[$0].resource.offset < entries[$1].resource.offset
    }
    for entry in order {
      entries[entry].resource = assembly.copy(entries[entry].resource, from: file)
    }
    var known = Dictionary(
      entries.indices.map { (entries[$0].sha1, $0) }, uniquingKeysWith: { first, _ in first })
    for (path, content) in files.sorted(by: { $0.key < $1.key }) {
      let digest = content.isEmpty ? Data(count: 20) : Data(Insecure.SHA1.hash(data: content))
      try tree.add(path: path, sha1: digest)
      if content.isEmpty { continue }
      if let existing = known[digest] {
        entries[existing].references += 1
      } else {
        known[digest] = entries.count
        entries.append(
          Entry(
            resource: assembly.append(content, flags: 0), part: 1, references: 1, sha1: digest))
      }
    }
    entries[target].resource = assembly.append(tree.data, flags: Resource.metadata)
    entries[target].sha1 = Data(Insecure.SHA1.hash(data: tree.data))
    return assembly.finish(
      header: header, entries: entries, xml: try xmlData(), part: 1, of: 1,
      boot: (UInt32(index), entries[target].resource))
  }

  /// This image file as parts no larger than `maximumBytes`, for FAT32, which
  /// holds no file of 4 GiB or more. Windows reads them back as one image.
  public func split(maximumBytes: UInt64) throws -> [WindowsMediaFile] {
    let xml = try xmlData()
    let metadata = metadataIndexes
    let isMetadata = Set(metadata)
    // The first part has every file tree; content follows in stored order.
    let order =
      metadata
      + entries.indices.filter { !isMetadata.contains($0) }.sorted {
        entries[$0].resource.offset < entries[$1].resource.offset
      }
    let fixed = UInt64(Self.headerBytes + xml.count)
    var groups = [[Int]]()
    var current = [Int]()
    var size = fixed
    for entry in order {
      let bytes = entries[entry].resource.storedBytes + UInt64(Self.entryBytes)
      guard fixed + bytes <= maximumBytes else { throw WindowsImageError.itemTooLarge }
      if size + bytes > maximumBytes {
        groups.append(current)
        current = []
        size = fixed
      }
      current.append(entry)
      size += bytes
    }
    groups.append(current)
    guard groups.count <= Int(UInt16.max), groups.first?.starts(with: metadata) == true else {
      throw WindowsImageError.itemTooLarge
    }
    return groups.enumerated().map { number, group in
      var assembly = Assembly()
      let moved = group.map { index in
        var entry = entries[index]
        entry.resource = assembly.copy(entry.resource, from: file)
        entry.part = UInt16(number + 1)
        return entry
      }
      return assembly.finish(
        header: header, entries: moved, xml: xml, part: UInt16(number + 1),
        of: UInt16(groups.count), boot: nil)
    }
  }
}
