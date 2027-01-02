import Darwin
import Foundation

/// Errors raised while parsing or authenticating per-Mac vendor firmware
/// provenance records, baseline commitments, or extraction receipts.
public enum VendorFirmwareProvenanceError: Error, LocalizedError, Equatable, Sendable {
  case malformedJSON(String)
  case duplicateKey(String)
  case invalidSchema(String)
  case missingFirmwareEntry(String)
  case duplicateFirmwareEntry(String)
  case invalidDigestOrSize(String)
  case legacyOrUntrustedProvenance(String)
  case tamperedExternalManifest(String)
  case targetMismatch(String)
  case symlinkOrUnsafePath(String)
  case archiveContentMismatch(String)
  case missingBaseline(String)
  case ownerAuthenticationFailed(String)

  public var errorDescription: String? {
    switch self {
    case .malformedJSON(let detail),
      .duplicateKey(let detail),
      .invalidSchema(let detail),
      .missingFirmwareEntry(let detail),
      .duplicateFirmwareEntry(let detail),
      .invalidDigestOrSize(let detail),
      .legacyOrUntrustedProvenance(let detail),
      .tamperedExternalManifest(let detail),
      .targetMismatch(let detail),
      .symlinkOrUnsafePath(let detail),
      .archiveContentMismatch(let detail),
      .missingBaseline(let detail),
      .ownerAuthenticationFailed(let detail):
      return detail
    }
  }
}

/// Identity of the installation a vendor firmware record must belong to.
public struct VendorFirmwareTargetBinding: Codable, Equatable, Sendable {
  public let systemUUID: String
  public let groupUUID: String
  public let prebootUUID: String
  public let espUUID: String
  public let planDigest: String?
  public let sourceBinding: String?

  public init(
    systemUUID: String,
    groupUUID: String,
    prebootUUID: String,
    espUUID: String,
    planDigest: String? = nil,
    sourceBinding: String? = nil
  ) {
    self.systemUUID = systemUUID
    self.groupUUID = groupUUID
    self.prebootUUID = prebootUUID
    self.espUUID = espUUID
    self.planDigest = planDigest
    self.sourceBinding = sourceBinding
  }
}

/// Provenance embedded inside `AuraPayloads/manifest.json` (`schema: 2`) when
/// the archive was extracted directly from verified macOS/restore inputs
/// (`NativeVendorFirmware`), never copied from the mutable ESP.
public struct VendorFirmwareProvenanceRecord: Codable, Equatable, Sendable {
  public let schema: Int
  public let origin: String
  public let planDigest: String
  public let sourceBinding: String
  public let systemUUID: String
  public let groupUUID: String
  public let prebootUUID: String
  public let espUUID: String
  public let archivePath: String
  public let archiveSHA256: String
  public let archiveBytes: Int

  public init(
    schema: Int = VendorFirmwareProvenance.provenanceSchema,
    origin: String = VendorFirmwareProvenance.trustedOrigin,
    planDigest: String,
    sourceBinding: String,
    systemUUID: String,
    groupUUID: String,
    prebootUUID: String,
    espUUID: String,
    archivePath: String = VendorFirmwareProvenance.archivePath,
    archiveSHA256: String,
    archiveBytes: Int
  ) {
    self.schema = schema
    self.origin = origin
    self.planDigest = planDigest
    self.sourceBinding = sourceBinding
    self.systemUUID = systemUUID
    self.groupUUID = groupUUID
    self.prebootUUID = prebootUUID
    self.espUUID = espUUID
    self.archivePath = archivePath
    self.archiveSHA256 = archiveSHA256
    self.archiveBytes = archiveBytes
  }

  public func jsonDictionary() -> [String: Any] {
    [
      "schema": schema,
      "origin": origin,
      "planDigest": planDigest,
      "sourceBinding": sourceBinding,
      "systemUUID": systemUUID,
      "groupUUID": groupUUID,
      "prebootUUID": prebootUUID,
      "espUUID": espUUID,
      "archivePath": archivePath,
      "archiveSHA256": archiveSHA256,
      "archiveBytes": archiveBytes,
    ]
  }
}

/// Commitment binding `install-config.json` (and, after 1TR enrollment,
/// `Aurora/Recovery/State/installation.json`) to the exact bytes of
/// `AuraPayloads/manifest.json` and the extracted `vendorfw/firmware.cpio`.
/// Hand-editing `AuraPayloads/manifest.json` breaks `manifestSHA256` and is
/// refused.
public struct VendorFirmwareCommitment: Codable, Equatable, Sendable {
  public let schema: Int
  public let origin: String
  public let planDigest: String
  public let sourceBinding: String
  public let archiveSHA256: String
  public let archiveBytes: Int
  public let manifestSHA256: String

  public init(
    schema: Int = VendorFirmwareProvenance.provenanceSchema,
    origin: String = VendorFirmwareProvenance.trustedOrigin,
    planDigest: String,
    sourceBinding: String,
    archiveSHA256: String,
    archiveBytes: Int,
    manifestSHA256: String
  ) {
    self.schema = schema
    self.origin = origin
    self.planDigest = planDigest
    self.sourceBinding = sourceBinding
    self.archiveSHA256 = archiveSHA256
    self.archiveBytes = archiveBytes
    self.manifestSHA256 = manifestSHA256
  }

  public func jsonDictionary() -> [String: Any] {
    [
      "schema": schema,
      "origin": origin,
      "planDigest": planDigest,
      "sourceBinding": sourceBinding,
      "archiveSHA256": archiveSHA256,
      "archiveBytes": archiveBytes,
      "manifestSHA256": manifestSHA256,
    ]
  }

  /// Fields persisted into `Aurora/Recovery/State/installation.json` during
  /// authorized 1TR enrollment when the staged baseline passes provenance
  /// verification.
  public func receiptFields() -> [String: Any] {
    [
      "vendorFirmwareCommitmentSchema": schema,
      "vendorFirmwareOrigin": origin,
      "vendorFirmwarePlanDigest": planDigest,
      "vendorFirmwareSourceBinding": sourceBinding,
      "vendorFirmwareSHA256": archiveSHA256,
      "vendorFirmwareBytes": archiveBytes,
      "vendorFirmwareManifestSHA256": manifestSHA256,
    ]
  }
}

/// Verified, owner-displayable summary of this Mac's `vendorfw/firmware.cpio`
/// digest. The digest is ALWAYS kept in full 64-hex lowercase form and is never
/// shortened.
public struct VendorFirmwareDigestSummary: Codable, Equatable, Sendable {
  public let archivePath: String
  public let sha256: String
  public let bytes: Int
  public let origin: String
  public let planDigest: String
  public let sourceBinding: String

  public init(
    archivePath: String = VendorFirmwareProvenance.archivePath,
    sha256: String,
    bytes: Int,
    origin: String = VendorFirmwareProvenance.trustedOrigin,
    planDigest: String,
    sourceBinding: String
  ) {
    self.archivePath = archivePath
    self.sha256 = sha256
    self.bytes = bytes
    self.origin = origin
    self.planDigest = planDigest
    self.sourceBinding = sourceBinding
  }

  public var prefixedDigest: String { "sha256:\(sha256)" }

  public var originDescription: String {
    switch origin {
    case VendorFirmwareProvenance.trustedOrigin:
      return "Verified initial extraction before ESP write (\(origin))"
    default:
      return origin
    }
  }

  public var formattedOwnerReport: String {
    let lines = [
      "SHA-256: sha256:\(sha256)",
      "Exact bytes: \(bytes)",
      "Use this digest and byte length to check this Mac's firmware files.",
    ]
    return lines.joined(separator: "\n")
  }
}

/// Strict RFC 8259 UTF-8 JSON value representation that keeps `Bool` and `Int`
/// distinct and rejects duplicate object keys at every nesting level.
public enum StrictJSONValue: Equatable, Sendable {
  case object([String: StrictJSONValue])
  case array([StrictJSONValue])
  case string(String)
  case int(Int)
  case double(Double)
  case bool(Bool)
  case null

  public var objectValue: [String: StrictJSONValue]? {
    if case .object(let dict) = self { return dict }
    return nil
  }

  public var arrayValue: [StrictJSONValue]? {
    if case .array(let items) = self { return items }
    return nil
  }

  public var stringValue: String? {
    if case .string(let s) = self { return s }
    return nil
  }

  public var intValue: Int? {
    if case .int(let n) = self { return n }
    return nil
  }
}

/// Byte-level RFC 8259 JSON parser that rejects duplicate object keys,
/// truncated documents, trailing garbage, non-UTF-8 sequences, invalid escapes,
/// and excessive nesting depth.
public enum StrictJSONScanner {
  private static let maxDepth = 16

  public static func parse(_ data: Data, maximumBytes: Int) throws -> StrictJSONValue {
    guard !data.isEmpty else {
      throw VendorFirmwareProvenanceError.malformedJSON("JSON document is empty.")
    }
    guard data.count <= maximumBytes else {
      throw VendorFirmwareProvenanceError.malformedJSON(
        "JSON document exceeds \(maximumBytes) bytes.")
    }
    var parser = Parser(bytes: Array(data))
    let value = try parser.parseValue(depth: 0)
    parser.skipWhitespace()
    guard parser.index == parser.bytes.count else {
      throw VendorFirmwareProvenanceError.malformedJSON("JSON document has trailing bytes.")
    }
    return value
  }

  private struct Parser {
    let bytes: [UInt8]
    var index: Int = 0

    mutating func skipWhitespace() {
      while index < bytes.count {
        switch bytes[index] {
        case 0x20, 0x09, 0x0A, 0x0D:
          index += 1
        default:
          return
        }
      }
    }

    mutating func parseValue(depth: Int) throws -> StrictJSONValue {
      guard depth <= StrictJSONScanner.maxDepth else {
        throw VendorFirmwareProvenanceError.malformedJSON("JSON nesting depth limit exceeded.")
      }
      skipWhitespace()
      guard index < bytes.count else {
        throw VendorFirmwareProvenanceError.malformedJSON("Unexpected end of JSON input.")
      }
      switch bytes[index] {
      case 0x7B:  // {
        return try parseObject(depth: depth + 1)
      case 0x5B:  // [
        return try parseArray(depth: depth + 1)
      case 0x22:  // "
        return .string(try parseString())
      case 0x74:  // t
        try expectLiteral([0x74, 0x72, 0x75, 0x65])
        return .bool(true)
      case 0x66:  // f
        try expectLiteral([0x66, 0x61, 0x6C, 0x73, 0x65])
        return .bool(false)
      case 0x6E:  // n
        try expectLiteral([0x6E, 0x75, 0x6C, 0x6C])
        return .null
      case 0x2D, 0x30...0x39:
        return try parseNumber()
      default:
        throw VendorFirmwareProvenanceError.malformedJSON("Unexpected JSON token.")
      }
    }

    mutating func expectLiteral(_ literal: [UInt8]) throws {
      guard index + literal.count <= bytes.count else {
        throw VendorFirmwareProvenanceError.malformedJSON("Truncated JSON literal.")
      }
      for (offset, byte) in literal.enumerated() {
        guard bytes[index + offset] == byte else {
          throw VendorFirmwareProvenanceError.malformedJSON("Invalid JSON literal.")
        }
      }
      index += literal.count
    }

    mutating func parseObject(depth: Int) throws -> StrictJSONValue {
      index += 1  // skip '{'
      skipWhitespace()
      var result: [String: StrictJSONValue] = [:]
      if index < bytes.count, bytes[index] == 0x7D {
        index += 1
        return .object(result)
      }
      while true {
        skipWhitespace()
        guard index < bytes.count, bytes[index] == 0x22 else {
          throw VendorFirmwareProvenanceError.malformedJSON("Expected JSON object key string.")
        }
        let key = try parseString()
        if result[key] != nil {
          throw VendorFirmwareProvenanceError.duplicateKey("Duplicate JSON key: \(key)")
        }
        skipWhitespace()
        guard index < bytes.count, bytes[index] == 0x3A else {
          throw VendorFirmwareProvenanceError.malformedJSON("Expected ':' after JSON key.")
        }
        index += 1
        result[key] = try parseValue(depth: depth)
        skipWhitespace()
        guard index < bytes.count else {
          throw VendorFirmwareProvenanceError.malformedJSON("Unterminated JSON object.")
        }
        if bytes[index] == 0x7D {
          index += 1
          return .object(result)
        }
        guard bytes[index] == 0x2C else {
          throw VendorFirmwareProvenanceError.malformedJSON("Expected ',' or '}' in JSON object.")
        }
        index += 1
      }
    }

    mutating func parseArray(depth: Int) throws -> StrictJSONValue {
      index += 1  // skip '['
      skipWhitespace()
      var result: [StrictJSONValue] = []
      if index < bytes.count, bytes[index] == 0x5D {
        index += 1
        return .array(result)
      }
      while true {
        result.append(try parseValue(depth: depth))
        skipWhitespace()
        guard index < bytes.count else {
          throw VendorFirmwareProvenanceError.malformedJSON("Unterminated JSON array.")
        }
        if bytes[index] == 0x5D {
          index += 1
          return .array(result)
        }
        guard bytes[index] == 0x2C else {
          throw VendorFirmwareProvenanceError.malformedJSON("Expected ',' or ']' in JSON array.")
        }
        index += 1
      }
    }

    mutating func parseString() throws -> String {
      index += 1  // skip '"'
      var utf8: [UInt8] = []
      while index < bytes.count {
        let byte = bytes[index]
        index += 1
        if byte == 0x22 {
          guard let decoded = String(bytes: utf8, encoding: .utf8) else {
            throw VendorFirmwareProvenanceError.malformedJSON("Invalid UTF-8 in JSON string.")
          }
          return decoded
        }
        if byte < 0x20 {
          throw VendorFirmwareProvenanceError.malformedJSON(
            "Unescaped control character in JSON string.")
        }
        if byte == 0x5C {  // '\'
          guard index < bytes.count else {
            throw VendorFirmwareProvenanceError.malformedJSON("Truncated JSON escape.")
          }
          let esc = bytes[index]
          index += 1
          switch esc {
          case 0x22: utf8.append(0x22)
          case 0x5C: utf8.append(0x5C)
          case 0x2F: utf8.append(0x2F)
          case 0x62: utf8.append(0x08)
          case 0x66: utf8.append(0x0C)
          case 0x6E: utf8.append(0x0A)
          case 0x72: utf8.append(0x0D)
          case 0x74: utf8.append(0x09)
          case 0x75:
            let scalar = try parseUnicodeEscape()
            utf8.append(contentsOf: String(scalar).utf8)
          default:
            throw VendorFirmwareProvenanceError.malformedJSON("Invalid JSON escape sequence.")
          }
        } else {
          utf8.append(byte)
        }
      }
      throw VendorFirmwareProvenanceError.malformedJSON("Unterminated JSON string.")
    }

    mutating func parseHex4() throws -> UInt16 {
      guard index + 4 <= bytes.count else {
        throw VendorFirmwareProvenanceError.malformedJSON("Truncated \\u escape in JSON string.")
      }
      var value: UInt16 = 0
      for _ in 0..<4 {
        let b = bytes[index]
        index += 1
        let digit: UInt16
        switch b {
        case 0x30...0x39: digit = UInt16(b - 0x30)
        case 0x41...0x46: digit = UInt16(b - 0x41 + 10)
        case 0x61...0x66: digit = UInt16(b - 0x61 + 10)
        default:
          throw VendorFirmwareProvenanceError.malformedJSON("Invalid hex digit in \\u escape.")
        }
        value = (value << 4) | digit
      }
      return value
    }

    mutating func parseUnicodeEscape() throws -> UnicodeScalar {
      let first = try parseHex4()
      if (0xD800...0xDBFF).contains(first) {
        guard index + 2 <= bytes.count, bytes[index] == 0x5C, bytes[index + 1] == 0x75 else {
          throw VendorFirmwareProvenanceError.malformedJSON("Unpaired UTF-16 high surrogate.")
        }
        index += 2
        let second = try parseHex4()
        guard (0xDC00...0xDFFF).contains(second) else {
          throw VendorFirmwareProvenanceError.malformedJSON("Invalid UTF-16 low surrogate.")
        }
        let combined = 0x10000 + (UInt32(first - 0xD800) << 10) + UInt32(second - 0xDC00)
        guard let scalar = UnicodeScalar(combined) else {
          throw VendorFirmwareProvenanceError.malformedJSON("Invalid Unicode scalar.")
        }
        return scalar
      }
      if (0xDC00...0xDFFF).contains(first) {
        throw VendorFirmwareProvenanceError.malformedJSON("Unpaired UTF-16 low surrogate.")
      }
      guard let scalar = UnicodeScalar(first) else {
        throw VendorFirmwareProvenanceError.malformedJSON("Invalid Unicode scalar.")
      }
      return scalar
    }

    mutating func parseNumber() throws -> StrictJSONValue {
      let start = index
      if bytes[index] == 0x2D {
        index += 1
        guard index < bytes.count else {
          throw VendorFirmwareProvenanceError.malformedJSON("Truncated JSON number.")
        }
      }
      if bytes[index] == 0x30 {
        index += 1
        if index < bytes.count, (0x30...0x39).contains(bytes[index]) {
          throw VendorFirmwareProvenanceError.malformedJSON("Leading zero in JSON number.")
        }
      } else if (0x31...0x39).contains(bytes[index]) {
        while index < bytes.count, (0x30...0x39).contains(bytes[index]) {
          index += 1
        }
      } else {
        throw VendorFirmwareProvenanceError.malformedJSON("Invalid JSON number.")
      }
      var isFloat = false
      if index < bytes.count, bytes[index] == 0x2E {
        isFloat = true
        index += 1
        guard index < bytes.count, (0x30...0x39).contains(bytes[index]) else {
          throw VendorFirmwareProvenanceError.malformedJSON("Invalid fractional JSON number.")
        }
        while index < bytes.count, (0x30...0x39).contains(bytes[index]) {
          index += 1
        }
      }
      if index < bytes.count, bytes[index] == 0x65 || bytes[index] == 0x45 {
        isFloat = true
        index += 1
        if index < bytes.count, bytes[index] == 0x2B || bytes[index] == 0x2D {
          index += 1
        }
        guard index < bytes.count, (0x30...0x39).contains(bytes[index]) else {
          throw VendorFirmwareProvenanceError.malformedJSON("Invalid exponent in JSON number.")
        }
        while index < bytes.count, (0x30...0x39).contains(bytes[index]) {
          index += 1
        }
      }
      let token = String(decoding: bytes[start..<index], as: UTF8.self)
      if isFloat {
        guard let d = Double(token), d.isFinite else {
          throw VendorFirmwareProvenanceError.malformedJSON("Invalid floating-point JSON number.")
        }
        return .double(d)
      }
      guard let n = Int(token) else {
        throw VendorFirmwareProvenanceError.malformedJSON("JSON integer out of range.")
      }
      return .int(n)
    }
  }
}

/// Core provenance verification shared by the macOS installer helper,
/// Recovery app, and TrustCore. Contains zero UI code.
public enum VendorFirmwareProvenance {
  public static let archivePath = "vendorfw/firmware.cpio"
  public static let requiredVendorPaths = [
    "vendorfw/firmware.tar",
    "vendorfw/firmware.cpio",
    "vendorfw/manifest.txt",
  ]
  public static let optionalVendorPath = "vendorfw/u-boot/asmedia/asm2214a-apple.bin"
  public static let manifestSchema = 2
  public static let provenanceSchema = 1
  public static let trustedOrigin = "native-vendor-firmware-v1"
  public static let maxArchiveBytes = 256 << 20
  public static let maxManifestBytes = 1 << 20
  public static let maxConfigBytes = 65_536

  public static func sha256(_ data: Data) -> String {
    RecoveryDigest.sha256(data)
  }

  public static func isLowercaseSHA256(_ value: String) -> Bool {
    value.count == 64
      && value.utf8.allSatisfy { byte in
        (byte >= 0x30 && byte <= 0x39) || (byte >= 0x61 && byte <= 0x66)
      }
  }

  public static func isPrefixedSHA256(_ value: String) -> Bool {
    value.hasPrefix("sha256:") && isLowercaseSHA256(String(value.dropFirst(7)))
  }

  /// Accepts both raw 64-hex lowercase digests (as carried by
  /// `ValidatedEnginePlan.planDigest` and `NativeVendorFirmware.Receipt.plan`)
  /// and `sha256:`-prefixed lowercase digests.
  public static func isPlanDigest(_ value: String) -> Bool {
    isLowercaseSHA256(value) || isPrefixedSHA256(value)
  }

  public static func isCanonicalUUID(_ value: String) -> Bool {
    guard let parsed = UUID(uuidString: value), parsed.uuidString == value else { return false }
    return value != "00000000-0000-0000-0000-000000000000"
  }

  /// Strict validation of a `vendorFirmwareCommitment` JSON object inside
  /// `install-config.json`. Returns `nil` ONLY when the key is absent (legacy
  /// installations predating provenance commitments).
  public static func parseCommitment(fromConfigData data: Data) throws -> VendorFirmwareCommitment?
  {
    let root = try StrictJSONScanner.parse(data, maximumBytes: maxConfigBytes)
    guard let object = root.objectValue else {
      throw VendorFirmwareProvenanceError.invalidSchema(
        "install-config.json must be a JSON object.")
    }
    guard let raw = object["vendorFirmwareCommitment"] else { return nil }
    return try decodeCommitmentObject(raw, context: "install-config.json")
  }

  /// Strict validation of vendor firmware commitment fields inside
  /// `Aurora/Recovery/State/installation.json`. Returns `nil` ONLY when all
  /// commitment keys are absent (pre-provenance installations). If any key is
  /// present, every required key must be present and valid.
  public static func parseReceiptCommitment(fromInstallationData data: Data) throws
    -> VendorFirmwareCommitment?
  {
    let root = try StrictJSONScanner.parse(data, maximumBytes: maxConfigBytes)
    guard let object = root.objectValue else {
      throw VendorFirmwareProvenanceError.invalidSchema("installation.json must be a JSON object.")
    }
    let keys = [
      "vendorFirmwareCommitmentSchema",
      "vendorFirmwareOrigin",
      "vendorFirmwarePlanDigest",
      "vendorFirmwareSourceBinding",
      "vendorFirmwareSHA256",
      "vendorFirmwareBytes",
      "vendorFirmwareManifestSHA256",
    ]
    let present = keys.filter { object[$0] != nil }
    if present.isEmpty { return nil }
    guard let schema = object["vendorFirmwareCommitmentSchema"]?.intValue,
      schema == provenanceSchema
    else {
      throw VendorFirmwareProvenanceError.invalidSchema(
        "installation.json has an invalid vendorFirmwareCommitmentSchema.")
    }
    guard let origin = object["vendorFirmwareOrigin"]?.stringValue else {
      throw VendorFirmwareProvenanceError.invalidSchema(
        "installation.json is missing vendorFirmwareOrigin.")
    }
    guard origin == trustedOrigin else {
      throw VendorFirmwareProvenanceError.legacyOrUntrustedProvenance(
        "installation.json records untrusted vendor firmware origin '\(origin)'.")
    }
    guard let planDigest = object["vendorFirmwarePlanDigest"]?.stringValue,
      isPlanDigest(planDigest),
      let sourceBinding = object["vendorFirmwareSourceBinding"]?.stringValue,
      isLowercaseSHA256(sourceBinding),
      let archiveSHA256 = object["vendorFirmwareSHA256"]?.stringValue,
      isLowercaseSHA256(archiveSHA256),
      let archiveBytes = object["vendorFirmwareBytes"]?.intValue,
      archiveBytes > 0, archiveBytes <= maxArchiveBytes,
      let manifestSHA256 = object["vendorFirmwareManifestSHA256"]?.stringValue,
      isLowercaseSHA256(manifestSHA256)
    else {
      throw VendorFirmwareProvenanceError.invalidDigestOrSize(
        "installation.json has invalid vendor firmware commitment fields.")
    }
    return VendorFirmwareCommitment(
      schema: schema,
      origin: origin,
      planDigest: planDigest,
      sourceBinding: sourceBinding,
      archiveSHA256: archiveSHA256,
      archiveBytes: archiveBytes,
      manifestSHA256: manifestSHA256)
  }

  /// Parses `AuraPayloads/manifest.json` strictly (rejecting duplicate keys,
  /// bad schema, missing/duplicate firmware entries, invalid digests/sizes, and
  /// legacy baselines without `native-vendor-firmware-v1` provenance).
  public static func parseManifestProvenance(manifestData: Data) throws
    -> VendorFirmwareProvenanceRecord
  {
    let root = try StrictJSONScanner.parse(manifestData, maximumBytes: maxManifestBytes)
    guard let object = root.objectValue else {
      throw VendorFirmwareProvenanceError.invalidSchema("manifest.json must be a JSON object.")
    }
    guard let schema = object["schema"]?.intValue, schema == manifestSchema else {
      throw VendorFirmwareProvenanceError.invalidSchema(
        "manifest.json must declare integer schema \(manifestSchema).")
    }
    guard let vendorEntries = object["vendorFirmware"]?.arrayValue else {
      throw VendorFirmwareProvenanceError.missingFirmwareEntry(
        "manifest.json is missing its vendorFirmware inventory.")
    }
    var vendorPaths: [String] = []
    var seenPaths = Set<String>()
    for item in vendorEntries {
      guard let path = item.stringValue else {
        throw VendorFirmwareProvenanceError.invalidSchema(
          "manifest.json vendorFirmware entries must be strings.")
      }
      if !seenPaths.insert(path).inserted {
        throw VendorFirmwareProvenanceError.duplicateFirmwareEntry(
          "manifest.json lists duplicate vendorFirmware entry '\(path)'.")
      }
      vendorPaths.append(path)
    }
    let allowed = Set(requiredVendorPaths + [optionalVendorPath])
    guard Set(requiredVendorPaths).isSubset(of: seenPaths) else {
      throw VendorFirmwareProvenanceError.missingFirmwareEntry(
        "manifest.json is missing required vendorFirmware entries.")
    }
    guard seenPaths.isSubset(of: allowed) else {
      throw VendorFirmwareProvenanceError.invalidSchema(
        "manifest.json lists an unrecognized vendorFirmware entry.")
    }
    guard let files = object["files"]?.objectValue else {
      throw VendorFirmwareProvenanceError.missingFirmwareEntry(
        "manifest.json is missing its files map.")
    }
    for requiredPath in vendorPaths {
      guard let entry = files[requiredPath]?.objectValue,
        let sha = entry["sha256"]?.stringValue, isLowercaseSHA256(sha),
        let size = entry["bytes"]?.intValue, size > 0, size <= maxArchiveBytes
      else {
        throw VendorFirmwareProvenanceError.missingFirmwareEntry(
          "manifest.json entry for '\(requiredPath)' is missing or invalid.")
      }
    }
    guard let cpioEntry = files[archivePath]?.objectValue,
      let fileSHA256 = cpioEntry["sha256"]?.stringValue,
      let fileBytes = cpioEntry["bytes"]?.intValue
    else {
      throw VendorFirmwareProvenanceError.missingFirmwareEntry(
        "manifest.json is missing \(archivePath).")
    }
    guard let rawProvenance = object["vendorFirmwareProvenance"] else {
      throw VendorFirmwareProvenanceError.legacyOrUntrustedProvenance(
        "This recovery baseline has no vendorFirmwareProvenance record (for example, it was "
          + "staged from the mutable ESP by an earlier installer or re-stager). Refusing to "
          + "export it as a trusted pin source; regenerate from verified sources through the "
          + "approved macOS installer helper.")
    }
    guard let prov = rawProvenance.objectValue else {
      throw VendorFirmwareProvenanceError.invalidSchema(
        "vendorFirmwareProvenance must be a JSON object.")
    }
    let requiredProvKeys: Set<String> = [
      "schema", "origin", "planDigest", "sourceBinding",
      "systemUUID", "groupUUID", "prebootUUID", "espUUID",
      "archivePath", "archiveSHA256", "archiveBytes",
    ]
    guard Set(prov.keys) == requiredProvKeys else {
      throw VendorFirmwareProvenanceError.invalidSchema(
        "vendorFirmwareProvenance has missing or unexpected keys.")
    }
    guard let provSchema = prov["schema"]?.intValue, provSchema == provenanceSchema else {
      throw VendorFirmwareProvenanceError.invalidSchema(
        "vendorFirmwareProvenance must declare integer schema \(provenanceSchema).")
    }
    guard let origin = prov["origin"]?.stringValue else {
      throw VendorFirmwareProvenanceError.invalidSchema(
        "vendorFirmwareProvenance is missing origin.")
    }
    guard origin == trustedOrigin else {
      throw VendorFirmwareProvenanceError.legacyOrUntrustedProvenance(
        "Recovery baseline origin '\(origin)' is not independently extracted ('\(trustedOrigin)'); "
          + "refusing to export an ESP-derived or legacy baseline.")
    }
    guard let planDigest = prov["planDigest"]?.stringValue, isPlanDigest(planDigest),
      let sourceBinding = prov["sourceBinding"]?.stringValue, isLowercaseSHA256(sourceBinding),
      let systemUUID = prov["systemUUID"]?.stringValue, isCanonicalUUID(systemUUID),
      let groupUUID = prov["groupUUID"]?.stringValue, isCanonicalUUID(groupUUID),
      let prebootUUID = prov["prebootUUID"]?.stringValue, isCanonicalUUID(prebootUUID),
      let espUUID = prov["espUUID"]?.stringValue, isCanonicalUUID(espUUID),
      let provPath = prov["archivePath"]?.stringValue, provPath == archivePath,
      let provSHA = prov["archiveSHA256"]?.stringValue, isLowercaseSHA256(provSHA),
      let provBytes = prov["archiveBytes"]?.intValue,
      provBytes > 0, provBytes <= maxArchiveBytes
    else {
      throw VendorFirmwareProvenanceError.invalidDigestOrSize(
        "vendorFirmwareProvenance contains invalid identity, digest, or byte length fields.")
    }
    guard provSHA == fileSHA256, provBytes == fileBytes else {
      throw VendorFirmwareProvenanceError.tamperedExternalManifest(
        "manifest.json files[\(archivePath)] disagrees with vendorFirmwareProvenance.")
    }
    return VendorFirmwareProvenanceRecord(
      schema: provSchema,
      origin: origin,
      planDigest: planDigest,
      sourceBinding: sourceBinding,
      systemUUID: systemUUID,
      groupUUID: groupUUID,
      prebootUUID: prebootUUID,
      espUUID: espUUID,
      archivePath: provPath,
      archiveSHA256: provSHA,
      archiveBytes: provBytes)
  }

  /// Reads a regular file beneath `root` without following any symlink in
  /// `root` itself or any path component of `relativePath`, verifying `S_ISREG`
  /// and byte stability on the single open descriptor.
  public static func readRegularNoFollow(
    relativePath: String, beneath root: URL, maximum: Int
  ) throws -> Data {
    let bytes = Array(relativePath.utf8)
    let dot = UInt8(ascii: ".")
    let parts = bytes.split(separator: UInt8(ascii: "/"), omittingEmptySubsequences: false)
    guard !bytes.isEmpty, !bytes.contains(0),
      parts.count == relativePath.split(separator: "/", omittingEmptySubsequences: false).count,
      parts.allSatisfy({ !$0.isEmpty && $0 != [dot] && $0 != [dot, dot] })
    else {
      throw VendorFirmwareProvenanceError.symlinkOrUnsafePath(
        "Unsafe relative path: \(relativePath)")
    }
    let base = root.standardizedFileURL
    var rootStat = stat()
    guard lstat(base.path, &rootStat) == 0 else {
      if errno == ENOENT {
        throw VendorFirmwareProvenanceError.missingBaseline(
          "Recovery baseline directory is missing: \(base.path)")
      }
      throw VendorFirmwareProvenanceError.symlinkOrUnsafePath(
        "Cannot inspect baseline root: \(base.path)")
    }
    guard (rootStat.st_mode & S_IFMT) == S_IFDIR else {
      throw VendorFirmwareProvenanceError.symlinkOrUnsafePath(
        "Baseline root is a symlink or not a directory: \(base.path)")
    }

    let components = relativePath.split(separator: "/").map(String.init)
    var dirFD = open(base.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    guard dirFD >= 0 else {
      throw VendorFirmwareProvenanceError.symlinkOrUnsafePath(
        "Cannot open baseline directory without following symlinks.")
    }
    for component in components.dropLast() {
      let nextFD = openat(dirFD, component, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
      close(dirFD)
      guard nextFD >= 0 else {
        if errno == ENOENT {
          throw VendorFirmwareProvenanceError.missingBaseline(
            "Required baseline path is missing: \(relativePath)")
        }
        throw VendorFirmwareProvenanceError.symlinkOrUnsafePath(
          "Baseline directory component is a symlink or unsuitable: \(relativePath)")
      }
      dirFD = nextFD
    }
    let leaf = components[components.count - 1]
    let fd = openat(dirFD, leaf, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
    close(dirFD)
    guard fd >= 0 else {
      if errno == ENOENT {
        throw VendorFirmwareProvenanceError.missingBaseline(
          "Required baseline file is missing: \(relativePath)")
      }
      throw VendorFirmwareProvenanceError.symlinkOrUnsafePath(
        "Baseline file is a symlink or unreadable: \(relativePath)")
    }
    var fileStat = stat()
    guard fstat(fd, &fileStat) == 0,
      (fileStat.st_mode & S_IFMT) == S_IFREG,
      fileStat.st_size > 0,
      fileStat.st_size <= Int64(maximum)
    else {
      close(fd)
      throw VendorFirmwareProvenanceError.symlinkOrUnsafePath(
        "Baseline file is not a non-empty regular file within bounds: \(relativePath)")
    }
    let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    var content = Data()
    while let chunk = try handle.read(upToCount: min(1 << 20, maximum - content.count + 1)),
      !chunk.isEmpty
    {
      content.append(chunk)
      guard content.count <= maximum else {
        throw VendorFirmwareProvenanceError.invalidDigestOrSize(
          "Baseline file grew past its size limit: \(relativePath)")
      }
    }
    guard Int64(content.count) == fileStat.st_size else {
      throw VendorFirmwareProvenanceError.archiveContentMismatch(
        "Baseline file changed while being read: \(relativePath)")
    }
    return content
  }

  /// Reads an optional regular file at `url` using `lstat` first:
  /// - `lstat` failing with `ENOENT` returns `nil` (genuinely absent).
  /// - Any other `lstat` error (`EACCES`, `ENOTDIR`, lookup errors), any
  ///   symlink (including a dangling symlink), any non-regular file, or any
  ///   error raised by `read` (such as owner/mode checks or I/O failures)
  ///   throws instead of downgrading the file to absent.
  public static func readOptionalFile(
    at url: URL,
    maximum: Int = maxConfigBytes,
    read: (URL, Int) throws -> Data = { path, limit in
      try readRegularNoFollow(
        relativePath: path.lastPathComponent,
        beneath: path.deletingLastPathComponent(),
        maximum: limit)
    }
  ) throws -> Data? {
    var info = stat()
    if lstat(url.path, &info) != 0 {
      if errno == ENOENT { return nil }
      throw VendorFirmwareProvenanceError.symlinkOrUnsafePath(
        "Cannot inspect \(url.lastPathComponent) (errno \(errno)).")
    }
    guard (info.st_mode & S_IFMT) == S_IFREG else {
      throw VendorFirmwareProvenanceError.symlinkOrUnsafePath(
        "\(url.lastPathComponent) is a symlink or not a regular file.")
    }
    return try read(url, maximum)
  }

  /// End-to-end verification of a staged `Aurora/Recovery/InstallData`
  /// baseline. Never reads or trusts the ESP.
  public static func verifyBaseline(
    installDataRoot: URL,
    expectedTarget: VendorFirmwareTargetBinding,
    installationReceiptData: Data? = nil,
    requireInstallationReceiptBinding: Bool = false
  ) throws -> VendorFirmwareDigestSummary {
    let configData = try readRegularNoFollow(
      relativePath: "install-config.json", beneath: installDataRoot, maximum: maxConfigBytes)
    let configRoot = try StrictJSONScanner.parse(configData, maximumBytes: maxConfigBytes)
    guard let configObj = configRoot.objectValue,
      configObj["schema"]?.intValue == manifestSchema,
      let cfgSystem = configObj["systemUUID"]?.stringValue,
      let cfgGroup = configObj["groupUUID"]?.stringValue,
      let cfgPreboot = configObj["prebootUUID"]?.stringValue,
      let cfgESP = configObj["espUUID"]?.stringValue
    else {
      throw VendorFirmwareProvenanceError.invalidSchema(
        "install-config.json is missing required schema-2 identity fields.")
    }
    guard cfgSystem == expectedTarget.systemUUID,
      cfgGroup == expectedTarget.groupUUID,
      cfgPreboot == expectedTarget.prebootUUID,
      cfgESP.uppercased() == expectedTarget.espUUID.uppercased()
    else {
      throw VendorFirmwareProvenanceError.targetMismatch(
        "install-config.json belongs to a different installation target or ESP.")
    }
    guard let configCommitment = try parseCommitment(fromConfigData: configData) else {
      throw VendorFirmwareProvenanceError.legacyOrUntrustedProvenance(
        "install-config.json lacks a trusted vendorFirmwareCommitment (legacy or ESP-derived "
          + "baseline). Regenerate vendor firmware from verified sources through the approved "
          + "macOS helper.")
    }

    let manifestData = try readRegularNoFollow(
      relativePath: "AuraPayloads/manifest.json", beneath: installDataRoot,
      maximum: maxManifestBytes)
    let rawManifestSHA256 = sha256(manifestData)
    let provenance = try parseManifestProvenance(manifestData: manifestData)

    guard rawManifestSHA256 == configCommitment.manifestSHA256,
      provenance.origin == configCommitment.origin,
      provenance.planDigest == configCommitment.planDigest,
      provenance.sourceBinding == configCommitment.sourceBinding,
      provenance.archiveSHA256 == configCommitment.archiveSHA256,
      provenance.archiveBytes == configCommitment.archiveBytes
    else {
      throw VendorFirmwareProvenanceError.tamperedExternalManifest(
        "AuraPayloads/manifest.json does not match the committed manifest digest or provenance "
          + "in install-config.json; refusing hand-edited or unbound manifest.")
    }

    if let receiptData = installationReceiptData {
      let receiptCommitment = try parseReceiptCommitment(fromInstallationData: receiptData)
      if let receiptCommitment {
        guard receiptCommitment == configCommitment,
          receiptCommitment.manifestSHA256 == rawManifestSHA256
        else {
          throw VendorFirmwareProvenanceError.tamperedExternalManifest(
            "AuraPayloads/manifest.json or install-config.json disagrees with the enrolled "
              + "installation.json commitment; refusing modified baseline.")
        }
      } else if requireInstallationReceiptBinding {
        throw VendorFirmwareProvenanceError.legacyOrUntrustedProvenance(
          "Enrolled installation.json has no trusted vendor firmware commitment (legacy install). "
            + "Regenerate vendor firmware from verified sources through the approved macOS helper.")
      }
    } else if requireInstallationReceiptBinding {
      throw VendorFirmwareProvenanceError.missingBaseline(
        "Enrolled installation.json receipt is missing.")
    }

    guard provenance.systemUUID == expectedTarget.systemUUID,
      provenance.groupUUID == expectedTarget.groupUUID,
      provenance.prebootUUID == expectedTarget.prebootUUID,
      provenance.espUUID.uppercased() == expectedTarget.espUUID.uppercased()
    else {
      throw VendorFirmwareProvenanceError.targetMismatch(
        "vendorFirmwareProvenance target UUIDs do not match this installation or ESP.")
    }
    if let expectedPlan = expectedTarget.planDigest, provenance.planDigest != expectedPlan {
      throw VendorFirmwareProvenanceError.targetMismatch(
        "vendorFirmwareProvenance planDigest belongs to another installation plan.")
    }
    if let expectedSource = expectedTarget.sourceBinding,
      provenance.sourceBinding != expectedSource
    {
      throw VendorFirmwareProvenanceError.targetMismatch(
        "vendorFirmwareProvenance sourceBinding belongs to another firmware source.")
    }

    let archiveData = try readRegularNoFollow(
      relativePath: "AuraPayloads/" + archivePath, beneath: installDataRoot,
      maximum: maxArchiveBytes)
    guard archiveData.count == provenance.archiveBytes,
      sha256(archiveData) == provenance.archiveSHA256
    else {
      throw VendorFirmwareProvenanceError.archiveContentMismatch(
        "Protected baseline AuraPayloads/\(archivePath) does not match its committed digest "
          + "and byte length.")
    }

    return VendorFirmwareDigestSummary(
      archivePath: archivePath,
      sha256: provenance.archiveSHA256,
      bytes: provenance.archiveBytes,
      origin: provenance.origin,
      planDigest: provenance.planDigest,
      sourceBinding: provenance.sourceBinding)
  }

  /// Extracts the approved digest `D` and exact byte length strictly from a
  /// `native-vendor-firmware` journal receipt (computed from in-memory bytes
  /// before ESP write). Never reads or hashes the ESP, so a subsequent ESP swap
  /// cannot alter the exported approved digest.
  public static func approvedDigest(
    fromReceiptData receiptData: Data,
    expectedPlan: String,
    expectedGroupUUID: String,
    expectedESPUUID: String,
    expectedSourceBinding: String
  ) throws -> VendorFirmwareDigestSummary {
    let root = try StrictJSONScanner.parse(receiptData, maximumBytes: maxManifestBytes)
    guard let object = root.objectValue else {
      throw VendorFirmwareProvenanceError.invalidSchema(
        "native-vendor-firmware receipt must be a JSON object.")
    }
    guard let plan = object["plan"]?.stringValue, isPlanDigest(plan),
      let groupUUID = object["groupUUID"]?.stringValue,
      let espUUID = object["espUUID"]?.stringValue,
      let sourceBinding = object["sourceBinding"]?.stringValue, isLowercaseSHA256(sourceBinding)
    else {
      throw VendorFirmwareProvenanceError.invalidSchema(
        "native-vendor-firmware receipt is missing required binding fields.")
    }
    guard plan == expectedPlan,
      groupUUID.uppercased() == expectedGroupUUID.uppercased(),
      espUUID.uppercased() == expectedESPUUID.uppercased(),
      sourceBinding == expectedSourceBinding
    else {
      throw VendorFirmwareProvenanceError.targetMismatch(
        "native-vendor-firmware receipt belongs to another plan, group, ESP, or source.")
    }
    guard let files = object["files"]?.objectValue,
      let cpio = files[archivePath]?.objectValue,
      let sha = cpio["sha256"]?.stringValue, isLowercaseSHA256(sha),
      let size = cpio["bytes"]?.intValue, size > 0, size <= maxArchiveBytes
    else {
      throw VendorFirmwareProvenanceError.missingFirmwareEntry(
        "native-vendor-firmware receipt is missing a valid \(archivePath) identity.")
    }
    if let extracted = object["extractedFirmware"], extracted != .null {
      guard let extObj = extracted.objectValue,
        let extSHA = extObj["sha256"]?.stringValue,
        let extBytes = extObj["bytes"]?.intValue,
        extSHA == sha, extBytes == size
      else {
        throw VendorFirmwareProvenanceError.invalidDigestOrSize(
          "native-vendor-firmware receipt extractedFirmware disagrees with files[\(archivePath)].")
      }
    }
    return VendorFirmwareDigestSummary(
      archivePath: archivePath,
      sha256: sha,
      bytes: size,
      origin: trustedOrigin,
      planDigest: plan,
      sourceBinding: sourceBinding)
  }

  /// Validates an arbitrary `vendorFirmwareCommitment` dictionary parsed by
  /// `InstallConfiguration.decode` (strictly checks keys, types, digests, sizes
  /// and forbids duplicate keys via raw JSON bytes).
  public static func validateConfigCommitment(in rawConfigData: Data) throws {
    _ = try parseCommitment(fromConfigData: rawConfigData)
  }

  private static func decodeCommitmentObject(
    _ value: StrictJSONValue, context: String
  ) throws -> VendorFirmwareCommitment {
    guard let obj = value.objectValue else {
      throw VendorFirmwareProvenanceError.invalidSchema(
        "\(context): vendorFirmwareCommitment must be a JSON object.")
    }
    let required: Set<String> = [
      "schema", "origin", "planDigest", "sourceBinding",
      "archiveSHA256", "archiveBytes", "manifestSHA256",
    ]
    guard Set(obj.keys) == required else {
      throw VendorFirmwareProvenanceError.invalidSchema(
        "\(context): vendorFirmwareCommitment has missing or unexpected keys.")
    }
    guard let schema = obj["schema"]?.intValue, schema == provenanceSchema else {
      throw VendorFirmwareProvenanceError.invalidSchema(
        "\(context): vendorFirmwareCommitment must declare integer schema \(provenanceSchema).")
    }
    guard let origin = obj["origin"]?.stringValue else {
      throw VendorFirmwareProvenanceError.invalidSchema(
        "\(context): vendorFirmwareCommitment is missing origin.")
    }
    guard origin == trustedOrigin else {
      throw VendorFirmwareProvenanceError.legacyOrUntrustedProvenance(
        "\(context): vendorFirmwareCommitment records untrusted origin '\(origin)'.")
    }
    guard let planDigest = obj["planDigest"]?.stringValue, isPlanDigest(planDigest),
      let sourceBinding = obj["sourceBinding"]?.stringValue, isLowercaseSHA256(sourceBinding),
      let archiveSHA256 = obj["archiveSHA256"]?.stringValue, isLowercaseSHA256(archiveSHA256),
      let archiveBytes = obj["archiveBytes"]?.intValue,
      archiveBytes > 0, archiveBytes <= maxArchiveBytes,
      let manifestSHA256 = obj["manifestSHA256"]?.stringValue, isLowercaseSHA256(manifestSHA256)
    else {
      throw VendorFirmwareProvenanceError.invalidDigestOrSize(
        "\(context): vendorFirmwareCommitment has invalid digest or byte length fields.")
    }
    return VendorFirmwareCommitment(
      schema: schema,
      origin: origin,
      planDigest: planDigest,
      sourceBinding: sourceBinding,
      archiveSHA256: archiveSHA256,
      archiveBytes: archiveBytes,
      manifestSHA256: manifestSHA256)
  }
}
