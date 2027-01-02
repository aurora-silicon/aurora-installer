import CryptoKit
import Foundation

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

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
    session: URLSession = .shared,
    expectedDigest: String? = nil
  ) async throws -> BootablesCatalog {
    guard Self.isAllowedCatalogURL(url), let host = url.host?.lowercased() else {
      throw BootablesError.invalidCatalogURL
    }
    guard let expectedDigest else {
      throw BootablesError.catalogPinRequired
    }
    do {
      try validatePublicHost(host)
    } catch {
      throw BootablesError.invalidCatalogURL
    }
    var request = URLRequest(url: url)
    request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
    request.timeoutInterval = 30
    let delegate = CatalogRedirectDelegate(allowedHost: host)
    let (bytes, response) = try await session.bytes(for: request, delegate: delegate)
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
    try verify(data, expectedDigest: expectedDigest)
    return try decode(from: data)
  }

  /// Returns the canonical `sha256:<64 lowercase hex>` form for a digest
  /// supplied either bare or with the `sha256:` prefix.
  public static func normalizedDigest(_ value: String) -> String? {
    let canonical = value.hasPrefix("sha256:") ? value : "sha256:" + value
    let bytes = Array(canonical.utf8)
    guard bytes.count == 71, bytes.starts(with: Array("sha256:".utf8)),
      bytes.dropFirst(7).allSatisfy({ byte in
        (byte >= 48 && byte <= 57) || (byte >= 97 && byte <= 102)
      })
    else { return nil }
    return canonical
  }

  static func isValidDigest(_ value: String) -> Bool {
    value.hasPrefix("sha256:") && normalizedDigest(value) == value
  }

  public static func digest(of data: Data) -> String {
    "sha256:" + SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
  }

  /// Verifies a catalog payload against an explicitly pinned SHA-256 digest
  /// before decoding it. A pin lets a caller or maintainer bind the catalog
  /// to an exact reviewed revision.
  public static func verify(_ data: Data, expectedDigest: String) throws {
    guard let expected = normalizedDigest(expectedDigest) else {
      throw BootablesError.invalidDigest(expectedDigest)
    }
    guard digest(of: data) == expected else {
      throw BootablesError.catalogDigestMismatch(expected)
    }
  }

  static func isAllowedCatalogURL(_ url: URL) -> Bool {
    guard url.scheme == "https", let rawHost = url.host,
      url.user == nil, url.password == nil, url.fragment == nil,
      url.port == nil || url.port == 443
    else { return false }
    let host = rawHost.lowercased()
    guard Self.isValidHost(host),
      host == "bootables.org" || host.hasSuffix(".bootables.org")
    else { return false }
    return true
  }

  static func isValidHost(_ raw: String) -> Bool {
    var host = raw.lowercased()
    guard !host.isEmpty, host.count <= 253 else { return false }
    if let colon = host.lastIndex(of: ":") {
      guard host.firstIndex(of: ":") == colon else { return false }
      let portText = host[host.index(after: colon)...]
      guard !portText.isEmpty, portText.allSatisfy({ $0.isASCII && $0.isNumber }),
        let port = Int(portText), (1...65535).contains(port)
      else { return false }
      host = String(host[..<colon])
    }
    guard host.contains(".") else { return false }
    let labels = host.split(separator: ".", omittingEmptySubsequences: false)
    guard labels.count >= 2 else { return false }
    for label in labels {
      guard !label.isEmpty, label.count <= 63, !label.hasPrefix("-"), !label.hasSuffix("-") else {
        return false
      }
      guard
        label.allSatisfy({ ch in
          (ch >= "a" && ch <= "z") || (ch >= "0" && ch <= "9") || ch == "-"
        })
      else { return false }
    }
    guard let tld = labels.last, !tld.allSatisfy({ $0.isNumber }) else { return false }
    return true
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

private final class CatalogRedirectDelegate: NSObject, URLSessionTaskDelegate,
  @unchecked Sendable
{
  let allowedHost: String
  init(allowedHost: String) { self.allowedHost = allowedHost }

  func urlSession(
    _ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
    completionHandler: @escaping (URLRequest?) -> Void
  ) {
    guard let url = request.url, BootablesCatalog.isAllowedCatalogURL(url),
      let host = url.host?.lowercased(), host == allowedHost,
      (try? validatePublicHost(host)) != nil
    else {
      completionHandler(nil)
      return
    }
    completionHandler(request)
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
    if let imageRefOverride {
      let entrySupport = appleSiliconSupport()
      guard entrySupport != .none else { return .none }
      let declared = Self.appleSiliconSupport(declaredInRef: imageRefOverride)
      return declared == entrySupport ? declared : .none
    }
    if let hardware {
      let categories = Set(hardware.map { $0.lowercased() })
      if categories.contains("aurora") { return .aurora }
      if categories.contains("asahi") { return .asahi }
      return .none
    }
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
    let slashParts = withoutDigest.split(separator: "/", omittingEmptySubsequences: false)
    guard let registry = slashParts.first, slashParts.count >= 2 else { return .none }
    _ = registry
    let lastSegment = String(slashParts.last ?? "")
    let lastColon = lastSegment.lastIndex(of: ":")
    let tag: String
    let repoName: String
    if let lastColon {
      tag = String(lastSegment[lastSegment.index(after: lastColon)...])
      repoName = String(lastSegment[..<lastColon])
    } else {
      tag = ""
      repoName = lastSegment
    }
    let tagTokens = Self.tokens(in: tag)
    let repoNameLower = repoName.lowercased()
    if tag == "aurora" || tag == "aurora-silicon" || tag.hasPrefix("aurora-silicon-")
      || repoNameLower == "aurora-silicon" || repoNameLower.hasSuffix("-aurora-silicon")
    {
      return .aurora
    }
    if tag == "asahi" || tag.hasPrefix("asahi-") || tag.hasSuffix("-asahi")
      || tagTokens.contains("asahi") || repoNameLower == "asahi"
    {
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
      guard candidate.hasPrefix("sha256:"), BootablesCatalog.isValidDigest(candidate) else {
        return nil
      }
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
    // Only the default HTTPS registry port (443) is supported; an explicit
    // host:port would be silently dropped from registry URLs otherwise.
    !value.contains(":") && BootablesCatalog.isValidHost(value)
  }

  private static func isValidRepository(_ value: String) -> Bool {
    guard !value.isEmpty, value.count <= 255, !value.hasPrefix("/"), !value.hasSuffix("/")
    else { return false }
    let allowed = Set("abcdefghijklmnopqrstuvwxyz0123456789._-/".utf8)
    guard value.utf8.allSatisfy({ allowed.contains($0) }) else { return false }
    let components = value.split(separator: "/", omittingEmptySubsequences: false)
    return components.allSatisfy { component in
      guard !component.isEmpty else { return false }
      let chars = Array(component)
      guard let first = chars.first, let last = chars.last,
        first.isLetter || first.isNumber, last.isLetter || last.isNumber
      else { return false }
      for (index, ch) in chars.enumerated() {
        if ch == "." || ch == "_" || ch == "-" {
          guard index > 0, index + 1 < chars.count else { return false }
          let next = chars[index + 1]
          guard next != ".", next != "_", next != "-" else { return false }
        }
      }
      return true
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
  public let sourceRepository: String?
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
    sourceRepository: String? = nil,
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
    guard schemaVersion == 1 else {
      throw BootablesError.unsupportedSchemaVersion(schemaVersion)
    }
    guard Self.supportedAppleSiliconFilesystems.contains(rootFilesystem) else {
      throw BootablesError.unsupportedFilesystem(rootFilesystem)
    }
    guard backend == "composefs" || backend == "ostree" else {
      throw BootablesError.unsupportedBackend(backend)
    }
    guard appleSiliconSupport != .none else {
      throw BootablesError.missingAppleSiliconSupport(entryId)
    }
    guard preserveAuroraESP, preserveVendorFirmware, updateBootBinOnBoot else {
      throw BootablesError.invalidPlan(
        "bootc plans must preserve the ESP, vendor firmware and boot.bin")
    }
    guard Self.isValidImageReference(targetImageRef),
      let parsedRef = BootcImageReference(targetImageRef)
    else {
      throw BootablesError.invalidImageReference(targetImageRef)
    }
    if let targetDigest {
      guard BootablesCatalog.isValidDigest(targetDigest) else {
        throw BootablesError.invalidDigest(targetImageRef)
      }
      if let embedded = parsedRef.digest, embedded != targetDigest {
        throw BootablesError.invalidDigest(targetImageRef)
      }
    } else if !experimental {
      throw BootablesError.invalidDigest(targetImageRef)
    }
    if let sourceRepository {
      guard Self.isValidSourceRepository(sourceRepository) else {
        throw BootablesError.invalidCosignMetadata(entryId)
      }
    }
    if let issuer = cosignIssuer {
      guard issuer == "https://token.actions.githubusercontent.com",
        let identity = cosignIdentityRegexp, let sourceRepository,
        Self.isValidCosignIdentity(identity, source: sourceRepository)
      else { throw BootablesError.invalidCosignMetadata(entryId) }
    } else if cosignIdentityRegexp != nil {
      throw BootablesError.invalidCosignMetadata(entryId)
    }
    if let key = cosignPublicKey {
      guard cosignIssuer == nil, cosignIdentityRegexp == nil, let sourceRepository,
        Self.isValidCosignPublicKey(key, source: sourceRepository)
      else { throw BootablesError.invalidCosignMetadata(entryId) }
    }
    if !experimental && cosignIssuer == nil && cosignIdentityRegexp == nil && cosignPublicKey == nil
    {
      throw BootablesError.missingCosignMetadata(entryId)
    }
    self.schemaVersion = schemaVersion
    self.entryId = entryId
    self.sourceRepository = sourceRepository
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

  enum CodingKeys: String, CodingKey {
    case schemaVersion, entryId, sourceRepository, targetImageRef, targetDigest, backend,
      appleSiliconSupport
    case rootFilesystem, preserveAuroraESP, preserveVendorFirmware, updateBootBinOnBoot
    case cosignIssuer, cosignIdentityRegexp, cosignPublicKey, experimental
  }

  public init(from decoder: any Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    try self.init(
      schemaVersion: try c.decode(Int.self, forKey: .schemaVersion),
      entryId: try c.decode(String.self, forKey: .entryId),
      sourceRepository: try c.decodeIfPresent(String.self, forKey: .sourceRepository),
      targetImageRef: try c.decode(String.self, forKey: .targetImageRef),
      targetDigest: try c.decodeIfPresent(String.self, forKey: .targetDigest),
      backend: try c.decode(String.self, forKey: .backend),
      appleSiliconSupport: try c.decode(AppleSiliconSupport.self, forKey: .appleSiliconSupport),
      rootFilesystem: try c.decodeIfPresent(String.self, forKey: .rootFilesystem) ?? "ext4",
      preserveAuroraESP: try c.decodeIfPresent(Bool.self, forKey: .preserveAuroraESP) ?? true,
      preserveVendorFirmware: try c.decodeIfPresent(Bool.self, forKey: .preserveVendorFirmware)
        ?? true,
      updateBootBinOnBoot: try c.decodeIfPresent(Bool.self, forKey: .updateBootBinOnBoot) ?? true,
      cosignIssuer: try c.decodeIfPresent(String.self, forKey: .cosignIssuer),
      cosignIdentityRegexp: try c.decodeIfPresent(String.self, forKey: .cosignIdentityRegexp),
      cosignPublicKey: try c.decodeIfPresent(String.self, forKey: .cosignPublicKey),
      experimental: try c.decodeIfPresent(Bool.self, forKey: .experimental) ?? false)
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
      BootablesCatalog.isValidDigest(catalogDigest)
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
    guard supportsARM64 else {
      throw BootablesError.unsupportedArchitecture(entry.id)
    }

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
      guard let pinned = try Self.embeddedDigest(in: imageRefOverride) else {
        throw BootablesError.unpinnedReference(imageRefOverride)
      }
      support = entry.appleSiliconSupport(imageRefOverride: imageRefOverride)
      guard support != .none else {
        throw BootablesError.missingAppleSiliconSupport(entry.id)
      }
      chosenRef = imageRefOverride
      targetDigest = pinned
    } else {
      let escapeRef: String?
      if let escape = entry.escapeHatch, escape.available == true {
        escapeRef = escape.imageRef
      } else {
        escapeRef = nil
      }
      let chosen = escapeRef ?? entry.imageRef
      guard Self.isValidImageReference(chosen) else {
        throw BootablesError.invalidImageReference(chosen)
      }
      guard Self.repository(of: chosen) == entryRepository else {
        throw BootablesError.imageReferenceMismatch(entry.id)
      }
      chosenRef = chosen
      if escapeRef != nil {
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
    // An `--image-ref` to a different digest is not the artifact the catalog
    // checked: it is pinned by the caller but has no inherited cosign trust.
    let overriddenDigest = imageRefOverride != nil && targetDigest != catalogDigest
    let cosign =
      overriddenDigest
      ? (issuer: nil, identityRegexp: nil, publicKey: nil)
      : try Self.cosignMetadata(for: entry)
    let sourceRepository: String?
    if cosign.issuer != nil || cosign.publicKey != nil {
      guard let source = entry.source, Self.isValidSourceRepository(source) else {
        throw BootablesError.invalidCosignMetadata(entry.id)
      }
      sourceRepository = source
    } else {
      sourceRepository = nil
    }
    return try BootcInstallPlan(
      entryId: entry.id,
      sourceRepository: sourceRepository,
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
      experimental: overriddenDigest || (entry.experimental ?? false)
    )
  }

  /// Builds a plan for a user-supplied OCI image reference that is not in a
  /// catalog. The caller must still verify the image digest/signature before
  /// installing it; catalog metadata is absent for custom references.
  public static func from(
    ociReference: String,
    rootFilesystem: String = "ext4",
    backend: String = "composefs",
    appleSiliconSupport: AppleSiliconSupport? = nil,
    allowUnpinnedOCI: Bool = false
  ) throws -> BootcInstallPlan {
    guard let parsed = BootcImageReference(ociReference) else {
      throw BootablesError.invalidImageReference(ociReference)
    }
    if parsed.digest == nil, !allowUnpinnedOCI {
      throw BootablesError.unpinnedReference(parsed.canonical)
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
      experimental: true
    )
  }

  static func isValidImageReference(_ ref: String) -> Bool {
    guard let parsed = BootcImageReference(ref) else { return false }
    return parsed.canonical == ref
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
    guard BootablesCatalog.isValidDigest(value) else {
      throw BootablesError.invalidDigest(reference)
    }
    return value
  }

  static func isValidSourceRepository(_ source: String) -> Bool {
    let parts = source.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
    guard parts.count == 2 else { return false }
    return isSafeGitHubOwner(parts[0]) && isSafeRepoName(parts[1])
  }

  /// Validates a cosign keyless identityRegexp. The regexp must name one literal
  /// GitHub owner/repo (case-insensitively bound to `source`), one literal or
  /// `[^@]+` workflow path under `.github/workflows/`, and one literal branch
  /// under `@refs/heads/`. Alternation, groups, wildcards in owner/repo and
  /// unescaped `.` in literals are rejected so the pattern cannot be widened to
  /// another repository or workflow beyond the one declared by the catalog.
  static func isValidCosignIdentity(_ identity: String, source: String?) -> Bool {
    guard let source, isValidSourceRepository(source),
      !identity.isEmpty, identity.count <= 1024,
      identity.hasPrefix("^https://github\\.com/"), identity.hasSuffix("$"),
      !identity.contains("(?"),
      identity.unicodeScalars.allSatisfy({ $0.value >= 0x20 && $0.value != 0x7f })
    else { return false }
    let prefix = "^https://github\\.com/"
    let anchoredBody = String(identity.dropLast())
    var rest = String(anchoredBody.dropFirst(prefix.count))
    guard let firstSlash = rest.firstIndex(of: "/") else { return false }
    let ownerPattern = String(rest[..<firstSlash])
    rest = String(rest[rest.index(after: firstSlash)...])
    guard let repoSlash = rest.firstIndex(of: "/") else { return false }
    let repoPattern = String(rest[..<repoSlash])
    rest = String(rest[rest.index(after: repoSlash)...])
    let parts = source.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
    guard let owner = Self.literalRegexpText(ownerPattern),
      let repo = Self.literalRegexpText(repoPattern),
      parts.count == 2,
      owner.lowercased() == parts[0].lowercased(),
      repo.lowercased() == parts[1].lowercased(),
      Self.isSafeGitHubOwner(owner), Self.isSafeRepoName(repo)
    else { return false }
    let workflowPrefix = "\\.github/workflows/"
    guard rest.hasPrefix(workflowPrefix) else { return false }
    let tail = String(rest.dropFirst(workflowPrefix.count))
    guard let marker = tail.range(of: "@refs/heads/") else { return false }
    let workflow = String(tail[..<marker.lowerBound])
    let branch = String(tail[marker.upperBound...])
    guard Self.isSafeWorkflowPattern(workflow), Self.isSafeBranchPattern(branch) else {
      return false
    }
    return true
  }

  /// Converts a regexp fragment that must be a literal name: alphanumerics,
  /// `_`, `-`, and escaped `\.` for dots. Regex metacharacters are rejected.
  private static func literalRegexpText(_ pattern: String) -> String? {
    guard !pattern.isEmpty else { return nil }
    var result = ""
    var escaped = false
    for ch in pattern {
      if escaped {
        guard ch == "." else { return nil }
        result.append(".")
        escaped = false
        continue
      }
      if ch == "\\" {
        escaped = true
        continue
      }
      guard
        (ch >= "a" && ch <= "z") || (ch >= "A" && ch <= "Z")
          || (ch >= "0" && ch <= "9") || ch == "_" || ch == "-"
      else { return nil }
      result.append(ch)
    }
    guard !escaped else { return nil }
    return result
  }

  private static func isSafeGitHubOwner(_ value: String) -> Bool {
    guard !value.isEmpty, value.count <= 39, value.first != "-", value.last != "-" else {
      return false
    }
    return value.allSatisfy { ch in
      (ch >= "a" && ch <= "z") || (ch >= "A" && ch <= "Z") || (ch >= "0" && ch <= "9")
        || ch == "-"
    }
  }

  private static func isSafeRepoName(_ value: String) -> Bool {
    guard !value.isEmpty, value.count <= 100 else { return false }
    return value.allSatisfy { ch in
      (ch >= "a" && ch <= "z") || (ch >= "A" && ch <= "Z") || (ch >= "0" && ch <= "9")
        || ch == "." || ch == "_" || ch == "-"
    }
  }

  private static func isSafeWorkflowPattern(_ value: String) -> Bool {
    guard !value.isEmpty, value.count <= 128 else { return false }
    if value == "[^@]+" { return true }
    // Literal workflow path: alphanumerics, `_`, `-`, `/`, and escaped `\.`.
    var escaped = false
    for ch in value {
      if escaped {
        guard ch == "." else { return false }
        escaped = false
        continue
      }
      if ch == "\\" {
        escaped = true
        continue
      }
      guard
        (ch >= "a" && ch <= "z") || (ch >= "A" && ch <= "Z")
          || (ch >= "0" && ch <= "9") || ch == "_" || ch == "-" || ch == "/"
      else { return false }
    }
    return !escaped
  }

  private static func isSafeBranchPattern(_ value: String) -> Bool {
    guard !value.isEmpty, value.count <= 128 else { return false }
    // Branch names are literal: alphanumerics, `_`, `-`, `/`, escaped `\.`.
    var escaped = false
    for ch in value {
      if escaped {
        guard ch == "." else { return false }
        escaped = false
        continue
      }
      if ch == "\\" {
        escaped = true
        continue
      }
      guard
        (ch >= "a" && ch <= "z") || (ch >= "A" && ch <= "Z")
          || (ch >= "0" && ch <= "9") || ch == "_" || ch == "-" || ch == "/"
      else { return false }
    }
    return !escaped
  }

  static func isValidCosignPublicKey(_ key: String, source: String?) -> Bool {
    guard !key.contains(where: { $0.isWhitespace || $0.isNewline }),
      let url = URL(string: key), url.scheme == "https", url.host == "raw.githubusercontent.com",
      url.port == nil, url.user == nil, url.password == nil, url.query == nil,
      url.fragment == nil, url.path.hasPrefix("/"), !url.path.contains("//"),
      !url.path.contains("%")
    else { return false }
    let components = url.path.dropFirst().split(separator: "/", omittingEmptySubsequences: false)
      .map(String.init)
    guard components.count == 4, components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }),
      components.last?.hasSuffix(".pub") == true,
      components[3] == "cosign.pub",
      components[2].count == 40,
      components[2].allSatisfy({ ($0 >= "0" && $0 <= "9") || ($0 >= "a" && $0 <= "f") })
    else { return false }
    guard let source else { return false }
    let parts = source.lowercased().split(separator: "/", omittingEmptySubsequences: false).map(
      String.init)
    guard parts.count == 2, components[0] == parts[0], components[1] == parts[1] else {
      return false
    }
    return true
  }

  private static func cosignMetadata(
    for entry: BootablesEntry
  ) throws -> (issuer: String?, identityRegexp: String?, publicKey: String?) {
    guard let signature = entry.signature else {
      throw BootablesError.missingCosignMetadata(entry.id)
    }
    guard let source = entry.source, Self.isValidSourceRepository(source) else {
      throw BootablesError.invalidCosignMetadata(entry.id)
    }
    guard (signature.keyless != nil) != (signature.key != nil) else {
      throw BootablesError.invalidCosignMetadata(entry.id)
    }
    if let keyless = signature.keyless {
      let issuer = keyless.issuer ?? ""
      guard issuer == "https://token.actions.githubusercontent.com" else {
        throw BootablesError.invalidCosignMetadata(entry.id)
      }
      guard let identity = keyless.identityRegexp,
        Self.isValidCosignIdentity(identity, source: source)
      else {
        throw BootablesError.invalidCosignMetadata(entry.id)
      }
      return (issuer, identity, nil)
    }
    if let key = signature.key {
      guard Self.isValidCosignPublicKey(key, source: source) else {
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
  case unpinnedReference(String)
  case invalidPlan(String)
  case unsupportedFilesystem(String)
  case unsupportedBackend(String)
  case missingAppleSiliconSupport(String)
  case missingCosignMetadata(String)
  case invalidCosignMetadata(String)
  case catalogDigestMismatch(String)
  case catalogPinRequired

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
    case .unpinnedReference(let ref):
      return "OCI image reference must be pinned with @sha256: \(ref)"
    case .invalidPlan(let reason):
      return "invalid bootc plan: \(reason)"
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
    case .catalogDigestMismatch(let expected):
      return "bootables catalog does not match pinned digest \(expected)"
    case .catalogPinRequired:
      return
        "remote bootables catalogs require --catalog-sha256 <64-hex> pinning the reviewed catalog bytes"
    }
  }
}
