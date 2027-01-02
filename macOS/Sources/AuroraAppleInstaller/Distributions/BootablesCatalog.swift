import Foundation

/// Models and helpers for consuming the public Bootables catalog
/// (`https://bootables.org/v1/catalog.json`) and generating `bootc`
/// first-boot deployment plans that preserve Aurora Silicon's ESP and `vendorfw/`.
public struct BootablesCatalog: Codable, Sendable, Equatable {
  public static let defaultURL = URL(string: "https://bootables.org/v1/catalog.json")!
  public static let supportedSchemaVersion = 1
  public static let maximumBytes = 8 * 1024 * 1024

  public let schemaVersion: Int
  public let generatedAt: String?
  public let entries: [BootablesEntry]

  public init(schemaVersion: Int, generatedAt: String? = nil, entries: [BootablesEntry]) {
    self.schemaVersion = schemaVersion
    self.generatedAt = generatedAt
    self.entries = entries
  }

  /// Decodes a `bootables.org/v1/catalog.json` payload.
  public static func decode(from data: Data) throws -> BootablesCatalog {
    guard !data.isEmpty else {
      throw BootablesError.invalidCatalog
    }
    guard data.count <= maximumBytes else {
      throw BootablesError.oversizedCatalog(data.count)
    }
    let decoded: BootablesCatalog
    do {
      decoded = try JSONDecoder().decode(BootablesCatalog.self, from: data)
    } catch {
      throw BootablesError.invalidCatalog
    }
    guard decoded.schemaVersion == supportedSchemaVersion else {
      throw BootablesError.unsupportedSchemaVersion(decoded.schemaVersion)
    }
    return decoded
  }

  /// Fetches and decodes the live Bootables catalog over HTTPS only.
  public static func fetch(
    from url: URL = defaultURL,
    session: URLSession = .shared
  ) async throws -> BootablesCatalog {
    guard Self.isAllowedCatalogURL(url) else {
      throw BootablesError.invalidCatalogURL
    }
    var request = URLRequest(url: url)
    request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
    request.timeoutInterval = 30
    let (bytes, response) = try await session.bytes(for: request)
    guard let http = response as? HTTPURLResponse else {
      throw BootablesError.invalidCatalogURL
    }
    guard http.statusCode == 200 else {
      throw BootablesError.httpStatus(http.statusCode)
    }
    guard let finalURL = http.url, Self.isAllowedCatalogURL(finalURL) else {
      throw BootablesError.invalidCatalogURL
    }
    let expected = http.expectedContentLength
    guard expected <= Int64(maximumBytes) else {
      throw BootablesError.oversizedCatalog(maximumBytes)
    }
    var data = Data()
    if expected > 0 {
      data.reserveCapacity(Int(expected))
    }
    for try await byte in bytes {
      guard data.count < maximumBytes else {
        throw BootablesError.oversizedCatalog(maximumBytes + 1)
      }
      data.append(byte)
    }
    return try decode(from: data)
  }

  private static func isAllowedCatalogURL(_ url: URL) -> Bool {
    url.scheme == "https" && url.host?.isEmpty == false && url.user == nil
      && url.password == nil && url.fragment == nil
  }

  /// Filters catalog entries matching an architecture (`arm64`, `aarch64`, `amd64`).
  /// Note: Bootables listings use `arm64`, while OCI registries may report `aarch64`.
  /// Generic `arm64` images cannot boot on Apple Silicon Macs without Asahi/Aurora
  /// kernel, Mesa, firmware handoff, and Stage 2 boot-chain support; pass
  /// `requireAppleSilicon: true` to keep only entries that declare Asahi/Aurora support.
  public func entries(
    forArchitecture arch: String = "arm64",
    includeHidden: Bool = false,
    requirePassingCheck: Bool = false,
    requireAppleSilicon: Bool = false
  ) -> [BootablesEntry] {
    let wanted = Self.normalizedArchitectures(for: arch)
    return entries.filter { entry in
      if !includeHidden && entry.hidden == true { return false }
      if requirePassingCheck && entry.check?.ok != true { return false }
      let archs = entry.architectures ?? []
      guard archs.contains(where: { wanted.contains($0.lowercased()) }) else { return false }
      if requireAppleSilicon && entry.appleSiliconSupport == .none { return false }
      return true
    }
  }

  /// Finds a catalog entry by its `id` (for example `ohio` or `bonito-gnome`).
  public func entry(id: String) -> BootablesEntry? {
    entries.first { $0.id == id }
  }

  private static func normalizedArchitectures(for arch: String) -> Set<String> {
    switch arch.lowercased() {
    case "arm64", "aarch64":
      return ["arm64", "aarch64"]
    case "amd64", "x86_64":
      return ["amd64", "x86_64"]
    default:
      return [arch.lowercased()]
    }
  }
}

/// One bootc OCI image entry from `bootables.org/v1/catalog.json`.
public struct BootablesEntry: Codable, Sendable, Equatable, Identifiable {
  public let id: String
  public let name: String
  public let summary: String?
  public let image: String
  public let tag: String?
  public let ref: String?
  public let source: String?
  public let desktop: String?
  public let desktopName: String?
  public let base: String?
  public let backend: String?
  public let architectures: [String]?
  public let hardware: [String]?
  public let keywords: [String]?
  public let homepage: String?
  public let experimental: Bool?
  public let hidden: Bool?
  public let stale: Bool?
  public let signature: BootablesSignature?
  public let check: BootablesCheck?
  public let escapeHatch: BootablesEscapeHatch?

  /// The canonical pull reference (`image:tag` or `ref`).
  public var imageRef: String {
    if let ref, !ref.isEmpty { return ref }
    if let tag, !tag.isEmpty { return "\(image):\(tag)" }
    return image
  }

  /// Whether this entry targets a supported `bootc` backend (`composefs` or `ostree`).
  public var isBootcBackend: Bool {
    guard let backend else { return false }
    return backend == "composefs" || backend == "ostree"
  }

  /// Classifies Apple Silicon driver/boot-chain support declared by the entry
  /// (and optional `imageRefOverride`). Explicit `aurora`/`asahi` hardware
  /// categories from bootables.org are authoritative. Generic `arm64` alone
  /// returns `.none` because Apple Silicon Macs require the Aurora or Asahi
  /// kernel, GPU drivers, vendor firmware loader, and Stage 2 boot chain.
  public func appleSiliconSupport(imageRefOverride: String? = nil) -> AppleSiliconSupport {
    if let imageRefOverride, Self.appleSiliconSupport(declaredInRef: imageRefOverride) != .none {
      return Self.appleSiliconSupport(declaredInRef: imageRefOverride)
    }
    if let hardware {
      let categories = Set(hardware.map { $0.lowercased() })
      if categories.contains("aurora") { return .aurora }
      if categories.contains("asahi") { return .asahi }
      return .none
    }
    if imageRefOverride != nil { return .none }
    let keywords = Set((keywords ?? []).map { $0.lowercased() })
    if keywords.contains("aurora-silicon") { return .aurora }
    if keywords.contains("asahi") { return .asahi }
    return Self.appleSiliconSupport(declaredInRef: imageRef)
  }

  public var appleSiliconSupport: AppleSiliconSupport {
    appleSiliconSupport(imageRefOverride: nil)
  }

  static func appleSiliconSupport(declaredInRef ref: String) -> AppleSiliconSupport {
    let lower = ref.lowercased()
    let withoutDigest =
      lower.split(separator: "@", maxSplits: 1, omittingEmptySubsequences: false).first.map(
        String.init) ?? lower
    let lastSlash = withoutDigest.lastIndex(of: "/") ?? withoutDigest.startIndex
    let path = withoutDigest[lastSlash...]
    var tag = ""
    if let colon = path.lastIndex(of: ":") {
      tag = String(path[path.index(after: colon)...])
    }
    let tagTokens = Self.tokens(in: tag)
    if withoutDigest.contains("aurora-silicon") || tagTokens.contains("aurora") {
      return .aurora
    }
    if Self.tokens(in: withoutDigest).contains("asahi") || tagTokens.contains("asahi") {
      return .asahi
    }
    return .none
  }

  private static func tokens(in value: String) -> Set<String> {
    Set(
      value.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map {
        String($0)
      })
  }
}

/// Apple Silicon hardware support stack declared by a Bootables entry or image ref.
public enum AppleSiliconSupport: String, Codable, Sendable, Equatable {
  /// Aurora Silicon stack (kernel, Mesa AGX/Borealis, `vendorfw`, `update-aura`).
  case aurora
  /// Asahi Linux stack (kernel, Mesa, `asahi-fwextract`, `m1n1`/U-Boot).
  case asahi
  /// Generic `arm64` or non-ARM image without Apple Silicon drivers/boot chain.
  case none
}

public struct BootablesSignature: Codable, Sendable, Equatable {
  public let key: String?
  public let keyless: BootablesKeylessSignature?
}

public struct BootablesKeylessSignature: Codable, Sendable, Equatable {
  public let issuer: String?
  public let identityRegexp: String?
}

public struct BootablesCheck: Codable, Sendable, Equatable {
  public let ok: Bool?
  public let digest: String?
  public let signer: String?
  public let architecturesFound: [String]?
}

public struct BootablesEscapeHatch: Codable, Sendable, Equatable {
  public let available: Bool?
  public let imageRef: String?
  public let migrateLink: String?
  public let migratePlatforms: [String]?
}

/// A validated OCI image reference for a custom bootc target, for example
/// `ghcr.io/tuna-os/bonito:gnome-asahi` or
/// `oci://ghcr.io/tuna-os/bonito@sha256:...`.
public struct BootcImageReference: Codable, Sendable, Equatable, CustomStringConvertible {
  public let registry: String
  public let repository: String
  public let tag: String?
  public let digest: String?

  public var canonical: String {
    var result = "\(registry)/\(repository)"
    if let tag { result += ":\(tag)" }
    if let digest { result += "@\(digest)" }
    return result
  }

  public var description: String { canonical }

  public var appleSiliconSupport: AppleSiliconSupport {
    BootablesEntry.appleSiliconSupport(declaredInRef: canonical)
  }

  public init?(_ input: String) {
    var raw = input
    for prefix in ["oci://", "docker://"] where raw.hasPrefix(prefix) {
      raw = String(raw.dropFirst(prefix.count))
      break
    }
    guard !raw.isEmpty, raw.count <= 512, !raw.hasPrefix("-"), !raw.contains("://") else {
      return nil
    }
    let atParts = raw.split(separator: "@", maxSplits: 1, omittingEmptySubsequences: false)
    guard atParts.count <= 2 else { return nil }
    let locator = String(atParts[0])
    var digestValue: String?
    if atParts.count == 2 {
      let candidate = String(atParts[1])
      guard SHA256Digest(rawValue: candidate) != nil else { return nil }
      digestValue = candidate
    }
    guard let slash = locator.lastIndex(of: "/") else { return nil }
    var repoLocator = locator
    var tagValue: String?
    if let colon = locator.lastIndex(of: ":"), colon > slash {
      let candidate = String(locator[locator.index(after: colon)...])
      guard Self.isValidTag(candidate) else { return nil }
      tagValue = candidate
      repoLocator = String(locator[..<colon])
    }
    guard tagValue != nil || digestValue != nil,
      let registrySlash = repoLocator.firstIndex(of: "/")
    else { return nil }
    let registry = String(repoLocator[..<registrySlash]).lowercased()
    let repository = String(repoLocator[repoLocator.index(after: registrySlash)...])
    guard Self.isValidRegistry(registry), Self.isValidRepository(repository) else { return nil }
    self.registry = registry
    self.repository = repository
    self.tag = tagValue
    self.digest = digestValue
  }

  private static func isValidRegistry(_ value: String) -> Bool {
    guard !value.isEmpty, value.count <= 253 else { return false }
    let allowed = Set("abcdefghijklmnopqrstuvwxyz0123456789.-:".utf8)
    guard value.utf8.allSatisfy({ allowed.contains($0) }) else { return false }
    guard value.contains(".") || value.contains(":") || value == "localhost" else { return false }
    return !value.hasPrefix(".") && !value.hasSuffix(".") && !value.contains("..")
  }

  private static func isValidRepository(_ value: String) -> Bool {
    guard !value.isEmpty, value.count <= 255, !value.hasPrefix("/"), !value.hasSuffix("/")
    else { return false }
    let allowed = Set("abcdefghijklmnopqrstuvwxyz0123456789._-/".utf8)
    guard value.utf8.allSatisfy({ allowed.contains($0) }) else { return false }
    let components = value.split(separator: "/", omittingEmptySubsequences: false)
    return components.allSatisfy { component in
      !component.isEmpty && component != "." && component != ".."
    }
  }

  private static func isValidTag(_ value: String) -> Bool {
    guard !value.isEmpty, value.count <= 128 else { return false }
    let bytes = Array(value.utf8)
    let allowed = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_.-".utf8)
    guard let first = bytes.first,
      (first >= 48 && first <= 57) || (first >= 65 && first <= 90) || (first >= 97 && first <= 122)
        || first == 95
    else { return false }
    return bytes.allSatisfy { allowed.contains($0) }
  }
}

/// First-boot `bootc` deployment plan designed to run after Aurora Silicon's
/// Stage 1 ESP (`vendorfw/` + `m1n1`/`aura`) and Linux partition are provisioned.
public struct BootcInstallPlan: Codable, Sendable, Equatable {
  public static let supportedAppleSiliconFilesystems: Set<String> = ["ext4", "btrfs"]

  public let schemaVersion: Int
  public let entryId: String
  public let targetImageRef: String
  public let targetDigest: String?
  public let backend: String
  public let appleSiliconSupport: AppleSiliconSupport
  public let rootFilesystem: String
  public let preserveAuroraESP: Bool
  public let preserveVendorFirmware: Bool
  public let updateBootBinOnBoot: Bool
  public let cosignIssuer: String?
  public let cosignIdentityRegexp: String?
  public let cosignPublicKey: String?
  public let experimental: Bool

  public init(
    schemaVersion: Int = 1,
    entryId: String,
    targetImageRef: String,
    targetDigest: String? = nil,
    backend: String,
    appleSiliconSupport: AppleSiliconSupport,
    rootFilesystem: String = "ext4",
    preserveAuroraESP: Bool = true,
    preserveVendorFirmware: Bool = true,
    updateBootBinOnBoot: Bool = true,
    cosignIssuer: String? = nil,
    cosignIdentityRegexp: String? = nil,
    cosignPublicKey: String? = nil,
    experimental: Bool = false
  ) throws {
    guard Self.supportedAppleSiliconFilesystems.contains(rootFilesystem) else {
      throw BootablesError.unsupportedFilesystem(rootFilesystem)
    }
    guard backend == "composefs" || backend == "ostree" else {
      throw BootablesError.unsupportedBackend(backend)
    }
    guard appleSiliconSupport != .none else {
      throw BootablesError.missingAppleSiliconSupport(entryId)
    }
    guard Self.isValidImageReference(targetImageRef) else {
      throw BootablesError.invalidImageReference(targetImageRef)
    }
    if let targetDigest, SHA256Digest(rawValue: targetDigest) == nil {
      throw BootablesError.invalidDigest(targetImageRef)
    }
    self.schemaVersion = schemaVersion
    self.entryId = entryId
    self.targetImageRef = targetImageRef
    self.targetDigest = targetDigest
    self.backend = backend
    self.appleSiliconSupport = appleSiliconSupport
    self.rootFilesystem = rootFilesystem
    self.preserveAuroraESP = preserveAuroraESP
    self.preserveVendorFirmware = preserveVendorFirmware
    self.updateBootBinOnBoot = updateBootBinOnBoot
    self.cosignIssuer = cosignIssuer
    self.cosignIdentityRegexp = cosignIdentityRegexp
    self.cosignPublicKey = cosignPublicKey
    self.experimental = experimental
  }

  /// Builds a `BootcInstallPlan` from a Bootables catalog entry.
  /// Prefers the pinned digest from `escapeHatch.imageRef` or `check.digest`
  /// when available, while preserving Aurora's ESP and `vendorfw/`.
  public static func from(
    entry: BootablesEntry,
    rootFilesystem: String = "ext4",
    imageRefOverride: String? = nil
  ) throws -> BootcInstallPlan {
    guard entry.hidden != true, entry.stale != true else {
      throw BootablesError.entryUnavailable(entry.id)
    }
    guard entry.check?.ok == true else {
      throw BootablesError.failedCheck(entry.id)
    }
    guard let catalogDigest = entry.check?.digest,
      SHA256Digest(rawValue: catalogDigest) != nil
    else {
      throw BootablesError.invalidDigest(entry.id)
    }
    guard let backend = entry.backend,
      backend == "composefs" || backend == "ostree"
    else {
      throw BootablesError.unsupportedBackend(entry.backend ?? "")
    }
    let architectures = Set((entry.architectures ?? []).map { $0.lowercased() })
    let supportsARM64 = architectures.contains("arm64") || architectures.contains("aarch64")
    let entryRepository = entry.image.lowercased()

    let chosenRef: String
    let targetDigest: String?
    let support: AppleSiliconSupport
    if let imageRefOverride {
      guard Self.isValidImageReference(imageRefOverride) else {
        throw BootablesError.invalidImageReference(imageRefOverride)
      }
      guard Self.repository(of: imageRefOverride) == entryRepository else {
        throw BootablesError.imageReferenceMismatch(entry.id)
      }
      support = entry.appleSiliconSupport(imageRefOverride: imageRefOverride)
      guard support != .none else {
        throw BootablesError.missingAppleSiliconSupport(entry.id)
      }
      chosenRef = imageRefOverride
      targetDigest = try Self.embeddedDigest(in: imageRefOverride)
    } else {
      guard supportsARM64 else {
        throw BootablesError.unsupportedArchitecture(entry.id)
      }
      let chosen = entry.escapeHatch?.imageRef ?? entry.imageRef
      guard Self.isValidImageReference(chosen) else {
        throw BootablesError.invalidImageReference(chosen)
      }
      guard Self.repository(of: chosen) == entryRepository else {
        throw BootablesError.imageReferenceMismatch(entry.id)
      }
      chosenRef = chosen
      if entry.escapeHatch?.imageRef != nil {
        guard let pinned = try Self.embeddedDigest(in: chosen), pinned == catalogDigest else {
          throw BootablesError.invalidDigest(entry.id)
        }
        targetDigest = pinned
      } else {
        if let refDigest = try Self.embeddedDigest(in: chosen), refDigest != catalogDigest {
          throw BootablesError.invalidDigest(entry.id)
        }
        targetDigest = catalogDigest
      }
      support = entry.appleSiliconSupport()
      guard support != .none else {
        throw BootablesError.missingAppleSiliconSupport(entry.id)
      }
    }
    let cosign = try Self.cosignMetadata(for: entry)
    return try BootcInstallPlan(
      entryId: entry.id,
      targetImageRef: chosenRef,
      targetDigest: targetDigest,
      backend: backend,
      appleSiliconSupport: support,
      rootFilesystem: rootFilesystem,
      preserveAuroraESP: true,
      preserveVendorFirmware: true,
      updateBootBinOnBoot: true,
      cosignIssuer: cosign.issuer,
      cosignIdentityRegexp: cosign.identityRegexp,
      cosignPublicKey: cosign.publicKey,
      experimental: entry.experimental ?? false
    )
  }

  /// Builds a plan for a user-supplied OCI image reference that is not in a
  /// catalog. The caller must still verify the image digest/signature before
  /// installing it; catalog metadata is absent for custom references.
  public static func from(
    ociReference: String,
    rootFilesystem: String = "ext4",
    backend: String = "composefs",
    appleSiliconSupport: AppleSiliconSupport? = nil
  ) throws -> BootcInstallPlan {
    guard let parsed = BootcImageReference(ociReference) else {
      throw BootablesError.invalidImageReference(ociReference)
    }
    let support = appleSiliconSupport ?? parsed.appleSiliconSupport
    guard support != .none else {
      throw BootablesError.missingAppleSiliconSupport(parsed.canonical)
    }
    return try BootcInstallPlan(
      entryId: "custom",
      targetImageRef: parsed.canonical,
      targetDigest: parsed.digest,
      backend: backend,
      appleSiliconSupport: support,
      rootFilesystem: rootFilesystem,
      preserveAuroraESP: true,
      preserveVendorFirmware: true,
      updateBootBinOnBoot: true,
      experimental: false
    )
  }

  static func isValidImageReference(_ ref: String) -> Bool {
    let bytes = Array(ref.utf8)
    guard !bytes.isEmpty, bytes.count <= 512, bytes[0] != 45 else { return false }
    let punctuation = Set("._-:/@+".utf8)
    func isAlphanumeric(_ byte: UInt8) -> Bool {
      (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte)
    }
    guard isAlphanumeric(bytes[0]) else { return false }
    guard bytes.allSatisfy({ isAlphanumeric($0) || punctuation.contains($0) }) else {
      return false
    }
    return ref.contains("/")
  }

  private static func repository(of reference: String) -> String {
    var ref = reference.lowercased()
    if let at = ref.firstIndex(of: "@") {
      ref = String(ref[..<at])
    }
    let lastSlash = ref.lastIndex(of: "/")
    if let colon = ref.lastIndex(of: ":"), lastSlash.map({ colon > $0 }) ?? true {
      ref = String(ref[..<colon])
    }
    return ref
  }

  private static func embeddedDigest(in reference: String) throws -> String? {
    guard let at = reference.firstIndex(of: "@") else { return nil }
    let value = String(reference[reference.index(after: at)...])
    guard SHA256Digest(rawValue: value) != nil else {
      throw BootablesError.invalidDigest(reference)
    }
    return value
  }

  private static func cosignMetadata(
    for entry: BootablesEntry
  ) throws -> (issuer: String?, identityRegexp: String?, publicKey: String?) {
    guard let signature = entry.signature else {
      throw BootablesError.missingCosignMetadata(entry.id)
    }
    if let keyless = signature.keyless {
      let issuer = keyless.issuer ?? ""
      guard issuer == "https://token.actions.githubusercontent.com" else {
        throw BootablesError.invalidCosignMetadata(entry.id)
      }
      guard let identity = keyless.identityRegexp,
        !identity.isEmpty,
        identity.count <= 1024,
        identity.hasPrefix("^https://github\\.com/"),
        identity.hasSuffix("$"),
        identity.unicodeScalars.allSatisfy({ scalar in
          scalar.value >= 0x20 && scalar.value != 0x7f
        })
      else {
        throw BootablesError.invalidCosignMetadata(entry.id)
      }
      return (issuer, identity, nil)
    }
    if let key = signature.key {
      guard let url = URL(string: key),
        url.scheme == "https",
        url.host == "raw.githubusercontent.com",
        url.user == nil,
        url.password == nil,
        url.fragment == nil,
        url.query == nil,
        url.path.hasSuffix(".pub"),
        !key.contains(where: { $0.isWhitespace || $0.isNewline })
      else {
        throw BootablesError.invalidCosignMetadata(entry.id)
      }
      return (nil, nil, key)
    }
    throw BootablesError.missingCosignMetadata(entry.id)
  }
}

public enum BootablesError: Error, CustomStringConvertible, Equatable, Sendable {
  case httpStatus(Int)
  case invalidCatalog
  case invalidCatalogURL
  case unsupportedSchemaVersion(Int)
  case oversizedCatalog(Int)
  case entryNotFound(String)
  case entryUnavailable(String)
  case failedCheck(String)
  case unsupportedArchitecture(String)
  case invalidDigest(String)
  case invalidImageReference(String)
  case imageReferenceMismatch(String)
  case unsupportedFilesystem(String)
  case unsupportedBackend(String)
  case missingAppleSiliconSupport(String)
  case missingCosignMetadata(String)
  case invalidCosignMetadata(String)

  public var description: String {
    switch self {
    case .httpStatus(let code):
      return "bootables catalog request failed with HTTP \(code)"
    case .invalidCatalog:
      return "bootables catalog is not valid JSON in the expected schema"
    case .invalidCatalogURL:
      return "bootables catalog URL must be an https URL without credentials or a fragment"
    case .unsupportedSchemaVersion(let version):
      return "unsupported bootables catalog schemaVersion \(version) (expected 1)"
    case .oversizedCatalog(let bytes):
      return "bootables catalog is too large (\(bytes) bytes)"
    case .entryNotFound(let id):
      return "bootables catalog entry '\(id)' not found"
    case .entryUnavailable(let id):
      return "bootables catalog entry '\(id)' is hidden or stale"
    case .failedCheck(let id):
      return "bootables catalog entry '\(id)' has not passed its signature check"
    case .unsupportedArchitecture(let id):
      return "bootables catalog entry '\(id)' does not list an arm64 build"
    case .invalidDigest(let subject):
      return "invalid or missing sha256 digest for '\(subject)'"
    case .invalidImageReference(let ref):
      return "invalid OCI image reference '\(ref)'"
    case .imageReferenceMismatch(let id):
      return "image reference does not match the repository for bootables entry '\(id)'"
    case .unsupportedFilesystem(let fs):
      return "unsupported root filesystem '\(fs)' for Apple Silicon bootc (use ext4 or btrfs)"
    case .unsupportedBackend(let backend):
      return "unsupported bootc backend '\(backend)' (expected composefs or ostree)"
    case .missingAppleSiliconSupport(let id):
      return
        "bootables entry '\(id)' is generic arm64 and does not declare Asahi or Aurora Silicon driver/boot-chain support"
    case .missingCosignMetadata(let id):
      return "bootables entry '\(id)' has no cosign signature metadata"
    case .invalidCosignMetadata(let id):
      return "bootables entry '\(id)' has invalid cosign signature metadata"
    }
  }
}
