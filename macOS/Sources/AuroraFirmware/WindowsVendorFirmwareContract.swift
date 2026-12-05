// SPDX-License-Identifier: MIT
import Foundation

/// Verification and staging contract for Windows 11 (`windows11-arm64`)
/// consumption of Aurora's ESP vendor-firmware interchange bundle
/// (`vendorfw/firmware.tar` and `vendorfw/manifest.txt`).
///
/// Windows drivers load per-machine and per-model Apple firmware from
/// `C:\Windows\System32\drivers\aurora-firmware\` mirroring the exact relative
/// paths packaged by `FirmwarePackageBuilder`. This verifier enforces NTFS path
/// safety, case-insensitive uniqueness, strict manifest/archive parity, and
/// SHA-256 authentication before staging.
public enum WindowsVendorFirmwareContract {
  public static let windowsStagingRoot = #"C:\Windows\System32\drivers\aurora-firmware"#
  public static let ntStagingRoot = #"\SystemRoot\System32\drivers\aurora-firmware"#
  public static let espDirectory = "vendorfw"
  public static let espArchivePath = "vendorfw/firmware.tar"
  public static let espManifestPath = "vendorfw/manifest.txt"

  public static let maxManifestBytes = 4 * 1024 * 1024
  public static let maxEntries = 4096
  public static let maxTotalBytes = 256 * 1024 * 1024

  public struct ManifestEntry: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
      case file(sha256: String)
      case link(target: String)
    }

    public let name: String
    public let kind: Kind
    public let source: String?

    public init(name: String, kind: Kind, source: String? = nil) {
      self.name = name
      self.kind = kind
      self.source = source
    }
  }

  public struct StagedFile: Equatable, Sendable {
    public let relativePath: String
    public let windowsRelativePath: String
    public let ntPath: String
    public let sha256: String
    public let byteCount: Int
    public let materializedFromLink: String?
    public let source: String?

    public init(
      relativePath: String, sha256: String, byteCount: Int,
      materializedFromLink: String? = nil, source: String? = nil
    ) {
      self.relativePath = relativePath
      let winRel = relativePath.replacingOccurrences(of: "/", with: "\\")
      self.windowsRelativePath = winRel
      self.ntPath = WindowsVendorFirmwareContract.ntStagingRoot + "\\" + winRel
      self.sha256 = sha256
      self.byteCount = byteCount
      self.materializedFromLink = materializedFromLink
      self.source = source
    }
  }

  public struct Plan: Equatable, Sendable {
    public let entries: [ManifestEntry]
    public let files: [StagedFile]

    public func file(at relativePath: String) -> StagedFile? {
      files.first { $0.relativePath == relativePath }
    }

    public var ispSetfiles: [StagedFile] {
      files.filter {
        $0.relativePath.hasPrefix("apple/isp_") && $0.relativePath.hasSuffix(".dat")
      }
    }

    public var alsCalibration: StagedFile? {
      file(at: "apple/aop-als-cal.bin") ?? file(at: "apple/j700-aop-als-cal.bin")
    }

    public var centauriFirmware: [StagedFile] {
      files.filter {
        $0.relativePath.hasPrefix("apple/centauri/") && $0.relativePath.hasSuffix("-ftab.bin")
      }
    }

    public var broadcomFirmware: [StagedFile] {
      files.filter { $0.relativePath.hasPrefix("brcm/") }
    }

    public var bluetoothCalibration: StagedFile? {
      file(at: "apple/bluetooth-taurus-calibration-bf.bin")
    }

    public var multitouchFirmware: [StagedFile] {
      files.filter {
        $0.relativePath.hasPrefix("apple/tpmtfw-") && $0.relativePath.hasSuffix(".bin")
      }
    }
  }

  private static let forbiddenWindowsBytes: Set<UInt8> = Set("<>:\"|?*".utf8)
  private static let reservedDeviceNames: Set<String> = [
    "CON", "PRN", "AUX", "NUL",
    "COM1", "COM2", "COM3", "COM4", "COM5", "COM6", "COM7", "COM8", "COM9",
    "LPT1", "LPT2", "LPT3", "LPT4", "LPT5", "LPT6", "LPT7", "LPT8", "LPT9",
  ]

  /// True only when `name` is a relative POSIX firmware path that can be
  /// materialized safely on Windows NTFS without traversal, reserved DOS device
  /// names, or illegal path characters.
  public static func isWindowsSafeRelative(_ name: String) -> Bool {
    guard safeRelative(name),
      name != ".vendorfw.manifest",
      !name.hasPrefix(".vendorfw.manifest/"),
      name.utf8.count <= 255,
      name.utf8.allSatisfy({ (33...126).contains($0) && !forbiddenWindowsBytes.contains($0) })
    else { return false }
    for component in name.split(separator: "/", omittingEmptySubsequences: false) {
      guard !component.isEmpty, component.last != ".", component.last != " " else { return false }
      let stem = component.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false)[0]
      if reservedDeviceNames.contains(stem.uppercased()) { return false }
    }
    return true
  }

  /// Parse and validate `vendorfw/manifest.txt` (`FILE` and `LINK` records,
  /// with optional `SOURCE <provenance>`). Enforces NTFS case-insensitive path
  /// uniqueness and acyclic regular-file hardlink targets.
  public static func parseManifest(_ data: Data) throws -> [ManifestEntry] {
    try require(
      !data.isEmpty && data.count <= maxManifestBytes,
      "Windows vendor firmware manifest is empty or exceeds its budget.")
    guard let text = String(data: data, encoding: .utf8) else {
      throw RestoreFailure("Windows vendor firmware manifest is not valid UTF-8.")
    }
    try require(!text.utf8.contains(UInt8(ascii: "\r")), "Unsupported CR in firmware manifest.")
    var rawLines = text.split(separator: "\n", omittingEmptySubsequences: false)
    if rawLines.last == "" { rawLines.removeLast() }
    try require(
      !rawLines.isEmpty && rawLines.count <= maxEntries,
      "Invalid Windows vendor firmware manifest entry count.")

    var entries = [ManifestEntry]()
    entries.reserveCapacity(rawLines.count)
    var regularFiles = Set<String>()
    var foldedNames = Set<String>()
    var foldedDirs = Set<String>()

    for rawLine in rawLines {
      let line = String(rawLine)
      try require(!line.isEmpty, "Empty line in firmware manifest.")
      let parts = line.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
      let name: String
      let kind: ManifestEntry.Kind
      let source: String?

      switch parts[0] {
      case "FILE":
        try require(
          (parts.count == 4 || (parts.count == 6 && parts[4] == "SOURCE"))
            && parts[2] == "SHA256" && validHash(parts[3]),
          "Malformed FILE record in firmware manifest.")
        name = parts[1]
        kind = .file(sha256: parts[3])
        source = parts.count == 6 ? parts[5] : nil
      case "LINK":
        try require(
          parts.count == 3 || (parts.count == 5 && parts[3] == "SOURCE"),
          "Malformed LINK record in firmware manifest.")
        name = parts[1]
        let target = parts[2]
        try require(
          isWindowsSafeRelative(target) && target != name && regularFiles.contains(target),
          "Firmware manifest LINK target is missing or invalid.")
        kind = .link(target: target)
        source = parts.count == 5 ? parts[4] : nil
      default:
        throw RestoreFailure("Unknown record verb in firmware manifest.")
      }

      if let source {
        try require(
          !source.isEmpty && source.utf8.count <= 128
            && source.utf8.allSatisfy { (33...126).contains($0) },
          "Invalid SOURCE provenance in firmware manifest.")
      }
      try require(isWindowsSafeRelative(name), "Unsafe Windows firmware path in manifest.")
      let folded = name.lowercased()
      try require(
        !foldedNames.contains(folded) && !foldedDirs.contains(folded),
        "Conflicting or case-colliding Windows firmware path in manifest.")
      var parent = ""
      for part in folded.split(separator: "/").dropLast() {
        parent += (parent.isEmpty ? "" : "/") + part
        try require(
          !foldedNames.contains(parent),
          "Windows firmware path conflicts with an existing file.")
        foldedDirs.insert(parent)
      }
      foldedNames.insert(folded)
      if case .file = kind { regularFiles.insert(name) }
      entries.append(ManifestEntry(name: name, kind: kind, source: source))
    }
    return entries
  }

  /// Verify a `vendorfw/firmware.tar` + `vendorfw/manifest.txt` pair and return
  /// the deterministic Windows staging plan.
  public static func verify(tar: Data, manifest: Data) throws -> Plan {
    let entries = try parseManifest(manifest)
    let archive = try readTar(tar)
    try require(
      archive.count == entries.count,
      "Firmware archive entry count disagrees with manifest.")

    var fileMeta = [String: (sha256: String, byteCount: Int)]()
    var staged = [StagedFile]()
    staged.reserveCapacity(entries.count)

    for entry in entries {
      guard let member = archive[entry.name] else {
        throw RestoreFailure("Firmware manifest entry missing from archive.")
      }
      switch (entry.kind, member) {
      case (.file(let expectedDigest), .file(let actualDigest, let byteCount)):
        try require(
          actualDigest == expectedDigest,
          "Firmware archive SHA-256 mismatch against manifest.")
        fileMeta[entry.name] = (actualDigest, byteCount)
        staged.append(
          StagedFile(
            relativePath: entry.name, sha256: actualDigest, byteCount: byteCount,
            materializedFromLink: nil, source: entry.source))
      case (.link(let expectedTarget), .link(let actualTarget)):
        try require(
          actualTarget == expectedTarget,
          "Firmware archive hardlink target disagrees with manifest.")
        guard let targetMeta = fileMeta[expectedTarget] else {
          throw RestoreFailure("Firmware hardlink target was not verified.")
        }
        staged.append(
          StagedFile(
            relativePath: entry.name, sha256: targetMeta.sha256, byteCount: targetMeta.byteCount,
            materializedFromLink: expectedTarget, source: entry.source))
      default:
        throw RestoreFailure("Firmware archive member kind disagrees with manifest.")
      }
    }
    return Plan(entries: entries, files: staged)
  }

  private enum TarMember {
    case file(sha256: String, byteCount: Int)
    case link(target: String)
  }

  private static func readTar(_ tar: Data) throws -> [String: TarMember] {
    try require(
      tar.count >= 1024 && tar.count % 512 == 0,
      "Firmware tar archive is truncated or unaligned.")
    var members = [String: TarMember]()
    var offset = 0
    var totalPayloadBytes = 0
    var sawEndOfArchive = false

    while offset < tar.count {
      let header = try tar.part(offset, 512)
      if header.allSatisfy({ $0 == 0 }) {
        try require(offset + 1024 <= tar.count, "Truncated firmware tar end-of-archive marker.")
        let remainder = try tar.part(offset + 512, tar.count - (offset + 512))
        try require(
          remainder.allSatisfy { $0 == 0 },
          "Unexpected trailing data after firmware tar end-of-archive.")
        sawEndOfArchive = true
        break
      }
      try require(
        try header.part(257, 6) == Data("ustar\0".utf8),
        "Firmware tar entry is not standard USTAR.")
      let storedChecksum = try parseOctal(header.part(148, 8))
      var computed = 0
      for index in 0..<512 {
        computed += (148..<156).contains(index) ? 32 : Int(header[index])
      }
      try require(computed == storedChecksum, "Firmware tar header checksum mismatch.")

      let baseName = try parseNullTerminatedASCII(header.part(0, 100))
      let prefix = try parseNullTerminatedASCII(header.part(345, 155))
      let fullName = prefix.isEmpty ? baseName : prefix + "/" + baseName
      try require(
        isWindowsSafeRelative(fullName) && members[fullName] == nil,
        "Unsafe or duplicate firmware tar entry path.")

      let size = try parseOctal(header.part(124, 12))
      try require(size >= 0 && size <= maxFileBytes, "Firmware tar entry exceeds size budget.")
      let typeflag = header[156]
      offset += 512

      switch typeflag {
      case 0, UInt8(ascii: "0"):
        let padded = (size + 511) & ~511
        try require(
          size <= maxTotalBytes - totalPayloadBytes && padded <= tar.count - offset,
          "Firmware tar entry exceeds archive bounds or total budget.")
        totalPayloadBytes += size
        let payload = try tar.part(offset, size)
        if padded > size {
          let padBytes = try tar.part(offset + size, padded - size)
          try require(padBytes.allSatisfy { $0 == 0 }, "Non-zero padding in firmware tar.")
        }
        members[fullName] = .file(sha256: payload.sha256, byteCount: size)
        offset += padded
      case UInt8(ascii: "1"):
        try require(size == 0, "Firmware tar hardlink must have zero payload size.")
        let target = try parseNullTerminatedASCII(header.part(157, 100))
        try require(isWindowsSafeRelative(target), "Unsafe firmware tar hardlink target.")
        members[fullName] = .link(target: target)
      default:
        throw RestoreFailure("Unsupported firmware tar entry type.")
      }
      try require(members.count <= maxEntries, "Firmware tar exceeds entry limit.")
    }

    try require(
      sawEndOfArchive && !members.isEmpty, "Firmware tar missing end-of-archive or empty.")
    return members
  }

  private static func parseNullTerminatedASCII(_ field: Data) throws -> String {
    let slice = field.firstIndex(of: 0).map { field.prefix(upTo: $0) } ?? field[...]
    try require(slice.allSatisfy { (32...126).contains($0) }, "Non-ASCII tar header field.")
    return String(decoding: slice, as: UTF8.self)
  }

  private static func parseOctal(_ field: Data) throws -> Int {
    var text = try parseNullTerminatedASCII(field)
    text = text.trimmingCharacters(in: CharacterSet(charactersIn: " "))
    guard !text.isEmpty else { return 0 }
    var value = 0
    for byte in text.utf8 {
      guard (UInt8(ascii: "0")...UInt8(ascii: "7")).contains(byte) else {
        throw RestoreFailure("Invalid octal field in firmware tar.")
      }
      let (shifted, overflow) = value.multipliedReportingOverflow(by: 8)
      try require(!overflow, "Octal field overflow in firmware tar.")
      let (next, addOverflow) = shifted.addingReportingOverflow(Int(byte - UInt8(ascii: "0")))
      try require(!addOverflow, "Octal field overflow in firmware tar.")
      value = next
    }
    return value
  }
}
