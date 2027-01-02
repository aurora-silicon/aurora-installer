import Foundation

public struct BootcNativePayload: Codable, Sendable, Equatable {
  public let metadataURL: URL
  public let payloadURL: URL
  public let metadataBytes: Int
  public let payloadBytes: UInt64
  public let qualifiedMachineCount: Int
}

public enum BootcNativePayloadError: Error, CustomStringConvertible, Equatable, Sendable {
  case missingAuroraStage1
  case missingStage2
  case invalidName(String)
  case tooLarge(String)
  case writeFailed(String)

  public var description: String {
    switch self {
    case .missingAuroraStage1:
      return
        "native Aurora install requires esp/aurora/stage1.bin and esp/aurora/stage1.macho in the bootc image"
    case .missingStage2:
      return "native Aurora install requires esp/m1n1/boot.bin in the bootc image"
    case .invalidName(let name): return "invalid native payload name '\(name)'"
    case .tooLarge(let what): return "native payload input is too large: \(what)"
    case .writeFailed(let reason): return "native payload write failed: \(reason)"
    }
  }
}

/// Packages prepared bootc images into the native Aurora installer payload
/// format: a stored ZIP with boot.img, root.img, the ESP tree and a volume
/// icon, plus `installer_data.json` metadata carrying the Aurora Stage 1
/// qualification and Mach-O boot declaration.
public final class BootcNativePayloadBuilder {
  public static let defaultPayloadName = "payload.zip"
  public static let defaultMetadataName = "installer_data.json"
  public static let iconMemberName = "omarchy-volume.icns"
  public static let efiPartitionBytes: UInt64 = 512 << 20
  private static let maximumESPMemberBytes = 64 << 20
  private static let maximumControlBytes = 65_536

  // A small valid 128x128 ICNS used as the volume icon until an image provides
  // its own. The native payload contract requires an icon member.
  private static let defaultIconBase64 = """
    aWNucwAAASdpYzA3iVBORw0KGgoAAAANSUhEUgAAAIAAAACACAYAAAAAAADySURBVHja7dIxDQAACMAwHCEVB1gFGyT0mIGlkV2jv4UJABgBgAAQAAJAAAgAASAABIAAEAACQAAIAAEgAASAABAAAkAACAABIAAEgAAQAAJAAAgAASAABIAAEAACQAAIAAEgAASAABAAAkAACAABIAAEgAAQAAJAAAgAASAABIAAEAACQAAIAAEgAASAABAAAkAACAABIAAEgAAQAAJAAAgAASAABIAAEAACAAATADACAAEgAASAABAAAkAACAABIAAEgAAQAAJAAAgAASAABIAAEAACQAAIAAEgAASAABAAAkAACAABIAAEgAAQAAJAN1rzv8jLAAAAAElFTkQ=
    """

  public init() {}

  public func build(
    plan: BootcInstallPlan,
    images: BootcPreparedImages,
    outputDirectory: URL,
    qualifiedMachines: [String: [String]],
    payloadName: String = BootcNativePayloadBuilder.defaultPayloadName,
    metadataName: String = BootcNativePayloadBuilder.defaultMetadataName,
    displayName: String = "Aurora Bootc",
    forceZIP64: Bool = false,
    log: @Sendable (String) -> Void = { _ in }
  ) throws -> BootcNativePayload {
    guard Self.isSafeControlName(payloadName) else {
      throw BootcNativePayloadError.invalidName(payloadName)
    }
    guard Self.isSafeControlName(metadataName), metadataName != payloadName else {
      throw BootcNativePayloadError.invalidName(metadataName)
    }
    guard !displayName.isEmpty, displayName.utf8.count <= 80 else {
      throw BootcNativePayloadError.invalidName(displayName)
    }
    guard let stage1 = images.espFiles["aurora/stage1.bin"], !stage1.isEmpty,
      stage1.count <= Self.maximumESPMemberBytes,
      let macho = images.espFiles["aurora/stage1.macho"], !macho.isEmpty,
      macho.count <= Self.maximumESPMemberBytes,
      plan.appleSiliconSupport == .aurora
    else {
      throw BootcNativePayloadError.missingAuroraStage1
    }
    guard let stage2 = images.espFiles["m1n1/boot.bin"], !stage2.isEmpty,
      stage2.count <= Self.maximumESPMemberBytes
    else {
      throw BootcNativePayloadError.missingStage2
    }
    guard !qualifiedMachines.isEmpty,
      qualifiedMachines.values.allSatisfy({ !$0.isEmpty })
    else {
      throw BootcNativePayloadError.writeFailed("Stage 1 qualification is empty")
    }
    guard let iconData = Data(base64Encoded: Self.defaultIconBase64) else {
      throw BootcNativePayloadError.writeFailed("default volume icon is invalid")
    }
    let rootBytes = try fileSize(images.rootImageURL)
    let bootBytes = try fileSize(images.bootImageURL)
    guard rootBytes > 0, bootBytes > 0 else {
      throw BootcNativePayloadError.writeFailed("root.img and boot.img must not be empty")
    }
    let espTotal = images.espFiles.values.reduce(0) { $0 + $1.count }
    guard espTotal < Int(Self.efiPartitionBytes) else {
      throw BootcNativePayloadError.tooLarge("ESP files")
    }
    for (name, data) in images.espFiles where data.count > Self.maximumESPMemberBytes {
      throw BootcNativePayloadError.tooLarge("esp/\(name)")
    }
    try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)

    let metadata = try metadataData(
      images: images, plan: plan, payloadName: payloadName, displayName: displayName,
      bootBytes: bootBytes, rootBytes: rootBytes, qualifiedMachines: qualifiedMachines)
    guard metadata.count <= Self.maximumControlBytes else {
      throw BootcNativePayloadError.tooLarge("installer_data.json")
    }

    let payloadURL = outputDirectory.appendingPathComponent(payloadName)
    let metadataURL = outputDirectory.appendingPathComponent(metadataName)
    let temporaryPayload = outputDirectory.appendingPathComponent(
      ".\(payloadName).\(UUID().uuidString).tmp")
    try? FileManager.default.removeItem(at: temporaryPayload)
    guard FileManager.default.createFile(atPath: temporaryPayload.path, contents: nil) else {
      throw BootcNativePayloadError.writeFailed("cannot create \(temporaryPayload.path)")
    }
    guard let handle = try? FileHandle(forWritingTo: temporaryPayload) else {
      throw BootcNativePayloadError.writeFailed("cannot open \(temporaryPayload.path)")
    }
    do {
      var entries: [ZIPEntry] = []
      entries.append(
        ZIPEntry(
          name: "boot.img", data: nil, fileURL: images.bootImageURL, size: bootBytes,
          crc: 0))
      for (name, data) in images.espFiles.sorted(by: { $0.key < $1.key }) {
        entries.append(
          ZIPEntry(name: "esp/" + name, data: data, fileURL: nil, size: UInt64(data.count), crc: 0))
      }
      entries.append(
        ZIPEntry(
          name: Self.iconMemberName, data: iconData, fileURL: nil, size: UInt64(iconData.count),
          crc: 0))
      entries.append(
        ZIPEntry(
          name: "root.img", data: nil, fileURL: images.rootImageURL, size: rootBytes, crc: 0))
      log("writing native payload \(payloadName) with \(entries.count) members")
      try writeZIP(entries: entries, to: handle, forceZIP64: forceZIP64)
      try handle.synchronize()
      try handle.close()
      try? FileManager.default.removeItem(at: payloadURL)
      try FileManager.default.moveItem(at: temporaryPayload, to: payloadURL)
    } catch {
      try? handle.close()
      try? FileManager.default.removeItem(at: temporaryPayload)
      throw error
    }
    let metadataTemporary = outputDirectory.appendingPathComponent(
      ".\(metadataName).\(UUID().uuidString).tmp")
    do {
      try metadata.write(to: metadataTemporary, options: .atomic)
      try? FileManager.default.removeItem(at: metadataURL)
      try FileManager.default.moveItem(at: metadataTemporary, to: metadataURL)
    } catch {
      try? FileManager.default.removeItem(at: metadataTemporary)
      throw BootcNativePayloadError.writeFailed("cannot write \(metadataName)")
    }
    let payloadBytes = try fileSize(payloadURL)
    return BootcNativePayload(
      metadataURL: metadataURL, payloadURL: payloadURL, metadataBytes: metadata.count,
      payloadBytes: payloadBytes, qualifiedMachineCount: qualifiedMachines.count)
  }

  private func metadataData(
    images: BootcPreparedImages, plan: BootcInstallPlan, payloadName: String, displayName: String,
    bootBytes: UInt64, rootBytes: UInt64, qualifiedMachines: [String: [String]]
  ) throws -> Data {
    let volumeID = try efiVolumeID(images.espUUID)
    let template: [String: Any] = [
      "omarchy_target": "apple-silicon-full-os",
      "name": displayName,
      "default_os_name": displayName,
      "boot_object": "m1n1.bin",
      "next_object": "m1n1/boot.bin",
      "package": payloadName,
      "icon": Self.iconMemberName,
      "partitions": [
        [
          "name": "EFI", "type": "EFI", "size": "\(Self.efiPartitionBytes)B",
          "format": "fat", "copy_firmware": true, "copy_installer_data": true,
          "source": "esp", "volume_id": volumeID,
        ] as [String: Any],
        [
          "name": "Boot", "type": "Linux", "size": "\(bootBytes)B", "image": "boot.img",
        ] as [String: Any],
        [
          "name": "Root", "type": "Linux", "size": "\(rootBytes)B", "image": "root.img",
          "expand": true,
        ] as [String: Any],
      ],
      "aurora_stage1": [
        "kind": "common-raw-v1", "qualified_machines": qualifiedMachines,
      ] as [String: Any],
      "aurora_macho_boot": [
        "kind": "padded-ctxr-v1", "stage1_member": "esp/aurora/stage1.macho",
        "confined_members": [String](),
      ] as [String: Any],
    ]
    let document: [String: Any] = ["os_list": [template]]
    return try JSONSerialization.data(
      withJSONObject: document, options: [.sortedKeys, .withoutEscapingSlashes])
      + Data("\n".utf8)
  }

  private func efiVolumeID(_ espUUID: String) throws -> String {
    let cleaned = espUUID.replacingOccurrences(of: "-", with: "").uppercased()
    guard cleaned.count == 8, UInt32(cleaned, radix: 16) != nil else {
      throw BootcNativePayloadError.writeFailed("invalid ESP UUID \(espUUID)")
    }
    return "0x" + cleaned
  }

  private func fileSize(_ url: URL) throws -> UInt64 {
    guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
      values.isRegularFile == true, let size = values.fileSize, size > 0
    else {
      throw BootcNativePayloadError.writeFailed(
        "\(url.lastPathComponent) is missing or empty")
    }
    return UInt64(size)
  }

  private static func isSafeControlName(_ name: String) -> Bool {
    !name.isEmpty && name.utf8.count <= 128 && name != "." && name != ".."
      && !name.contains("/") && !name.contains("\\") && !name.utf8.contains(0)
  }

  // MARK: - Stored ZIP writer (ZIP64 when needed)

  private struct ZIPEntry {
    let name: String
    let data: Data?
    let fileURL: URL?
    let size: UInt64
    var crc: UInt32
  }

  private struct CentralRecord {
    let entry: ZIPEntry
    let localOffset: UInt64
  }

  private func writeZIP(entries: [ZIPEntry], to handle: FileHandle, forceZIP64: Bool) throws {
    var records = [CentralRecord]()
    try handle.seek(toOffset: 0)
    for entry in entries {
      let name = Array(entry.name.utf8)
      guard !name.isEmpty, name.count <= 4096 else {
        throw BootcNativePayloadError.writeFailed("invalid ZIP member name")
      }
      let localOffset = handle.offsetInFile
      let needsZip64 = forceZIP64 || entry.size >= 0xFFFF_FFFF
      let extra = zip64Extra(size: entry.size, compressed: entry.size)
      var header = [UInt8]()
      appendLE32(&header, 0x0403_4B50)
      appendLE16(&header, needsZip64 ? 45 : 20)
      appendLE16(&header, 0)  // flags
      appendLE16(&header, 0)  // stored
      appendLE16(&header, 0)  // mod time
      appendLE16(&header, 24098)  // 2027-01-02
      appendLE32(&header, 0)  // CRC patched after body
      appendLE32(&header, needsZip64 ? 0xFFFF_FFFF : UInt32(entry.size))
      appendLE32(&header, needsZip64 ? 0xFFFF_FFFF : UInt32(entry.size))
      appendLE16(&header, UInt16(name.count))
      appendLE16(&header, UInt16(needsZip64 ? extra.count : 0))
      header.append(contentsOf: name)
      if needsZip64 { header.append(contentsOf: extra) }
      let crcOffset = localOffset + 14
      try handle.write(contentsOf: Data(header))
      var crc = ZipCRC32()
      if let data = entry.data {
        try handle.write(contentsOf: data)
        crc.update(data)
      } else if let url = entry.fileURL {
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        var remaining = entry.size
        while remaining > 0 {
          guard let chunk = try input.read(upToCount: Int(min(remaining, 4 << 20))),
            !chunk.isEmpty
          else {
            throw BootcNativePayloadError.writeFailed("short read from \(url.lastPathComponent)")
          }
          try handle.write(contentsOf: chunk)
          crc.update(chunk)
          remaining -= UInt64(chunk.count)
        }
      } else {
        throw BootcNativePayloadError.writeFailed("ZIP entry has no body")
      }
      let crcValue = crc.finish()
      let end = handle.offsetInFile
      guard end == localOffset + UInt64(header.count) + entry.size else {
        throw BootcNativePayloadError.writeFailed("ZIP entry size changed while writing")
      }
      try handle.seek(toOffset: crcOffset)
      var crcBytes = [UInt8]()
      appendLE32(&crcBytes, crcValue)
      try handle.write(contentsOf: Data(crcBytes))
      try handle.seek(toOffset: end)
      var updated = entry
      updated.crc = crcValue
      records.append(CentralRecord(entry: updated, localOffset: localOffset))
    }

    let centralOffset = handle.offsetInFile
    var central = [UInt8]()
    for record in records {
      let name = Array(record.entry.name.utf8)
      let size = record.entry.size
      let offset = record.localOffset
      let sizeSentinel = forceZIP64 || size >= 0xFFFF_FFFF
      let offsetSentinel = forceZIP64 || offset >= 0xFFFF_FFFF
      var extra = [UInt8]()
      if sizeSentinel || offsetSentinel {
        var payload = [UInt8]()
        if sizeSentinel {
          appendLE64(&payload, size)
          appendLE64(&payload, size)
        }
        if offsetSentinel {
          appendLE64(&payload, offset)
        }
        appendLE16(&extra, 0x0001)
        appendLE16(&extra, UInt16(payload.count))
        extra.append(contentsOf: payload)
      }
      appendLE32(&central, 0x0201_4B50)
      appendLE16(&central, (3 << 8) | 45)
      appendLE16(&central, 45)
      appendLE16(&central, 0)
      appendLE16(&central, 0)
      appendLE16(&central, 0)
      appendLE16(&central, 24098)
      appendLE32(&central, record.entry.crc)
      appendLE32(&central, sizeSentinel ? 0xFFFF_FFFF : UInt32(size))
      appendLE32(&central, sizeSentinel ? 0xFFFF_FFFF : UInt32(size))
      appendLE16(&central, UInt16(name.count))
      appendLE16(&central, UInt16(extra.count))
      appendLE16(&central, 0)
      appendLE16(&central, 0)
      appendLE16(&central, 0)
      appendLE32(&central, 0o100644 << 16)
      appendLE32(&central, offsetSentinel ? 0xFFFF_FFFF : UInt32(offset))
      central.append(contentsOf: name)
      central.append(contentsOf: extra)
    }
    try handle.write(contentsOf: Data(central))
    let centralSize = UInt64(central.count)
    let zip64 =
      forceZIP64 || records.count >= 0xFFFF || centralSize >= 0xFFFF_FFFF
      || centralOffset >= 0xFFFF_FFFF
    if zip64 {
      let zip64Offset = handle.offsetInFile
      var record = [UInt8]()
      appendLE32(&record, 0x0606_4B50)
      appendLE64(&record, 44)
      appendLE16(&record, (3 << 8) | 45)
      appendLE16(&record, 45)
      appendLE32(&record, 0)
      appendLE32(&record, 0)
      appendLE64(&record, UInt64(records.count))
      appendLE64(&record, UInt64(records.count))
      appendLE64(&record, centralSize)
      appendLE64(&record, centralOffset)
      try handle.write(contentsOf: Data(record))
      var locator = [UInt8]()
      appendLE32(&locator, 0x0706_4B50)
      appendLE32(&locator, 0)
      appendLE64(&locator, zip64Offset)
      appendLE32(&locator, 1)
      try handle.write(contentsOf: Data(locator))
    }
    var eocd = [UInt8]()
    appendLE32(&eocd, 0x0605_4B50)
    appendLE16(&eocd, 0)
    appendLE16(&eocd, 0)
    appendLE16(&eocd, zip64 ? 0xFFFF : UInt16(records.count))
    appendLE16(&eocd, zip64 ? 0xFFFF : UInt16(records.count))
    appendLE32(&eocd, zip64 ? 0xFFFF_FFFF : UInt32(centralSize))
    appendLE32(&eocd, zip64 ? 0xFFFF_FFFF : UInt32(centralOffset))
    appendLE16(&eocd, 0)
    try handle.write(contentsOf: Data(eocd))
  }

  private func zip64Extra(size: UInt64, compressed: UInt64) -> [UInt8] {
    var extra = [UInt8]()
    appendLE16(&extra, 0x0001)
    appendLE16(&extra, 16)
    appendLE64(&extra, size)
    appendLE64(&extra, compressed)
    return extra
  }
}

// MARK: - ZIP helpers

private struct ZipCRC32 {
  private static let table: [UInt32] = (0..<256).map { value in
    var crc = UInt32(value)
    for _ in 0..<8 {
      crc = (crc & 1) == 1 ? (crc >> 1) ^ 0xEDB8_8320 : crc >> 1
    }
    return crc
  }
  private var crc: UInt32 = 0xFFFF_FFFF

  mutating func update(_ data: Data) {
    data.withUnsafeBytes { raw in
      for byte in raw {
        crc = Self.table[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8)
      }
    }
  }

  func finish() -> UInt32 { ~crc }
}

private func appendLE16(_ bytes: inout [UInt8], _ value: UInt16) {
  bytes.append(UInt8(value & 0xFF))
  bytes.append(UInt8((value >> 8) & 0xFF))
}

private func appendLE32(_ bytes: inout [UInt8], _ value: UInt32) {
  for index in 0..<4 { bytes.append(UInt8((value >> (8 * index)) & 0xFF)) }
}

private func appendLE64(_ bytes: inout [UInt8], _ value: UInt64) {
  for index in 0..<8 { bytes.append(UInt8((value >> (8 * index)) & 0xFF)) }
}
