import Foundation

/// Models and helpers for consuming the public Bootables catalog
/// (`https://bootables.org/v1/catalog.json`) and generating `bootc`
/// first-boot deployment plans that preserve Aurora Silicon's ESP and `vendorfw/`.
public struct BootablesCatalog: Codable, Sendable, Equatable {
  public static let defaultURL = URL(string: "https://bootables.org/v1/catalog.json")!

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
    try JSONDecoder().decode(BootablesCatalog.self, from: data)
  }

  /// Fetches and decodes the live Bootables catalog.
  public static func fetch(
    from url: URL = defaultURL,
    session: URLSession = .shared
  ) async throws -> BootablesCatalog {
    let (data, response) = try await session.data(from: url)
    if let http = response as? HTTPURLResponse, http.statusCode != 200 {
      throw BootablesError.httpStatus(http.statusCode)
    }
    return try decode(from: data)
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
  /// (and optional `imageRefOverride`). Generic `arm64` alone returns `.none`
  /// because Apple Silicon Macs require the Aurora or Asahi kernel, GPU drivers,
  /// vendor firmware loader, and Stage 2 boot chain.
  public func appleSiliconSupport(imageRefOverride: String? = nil) -> AppleSiliconSupport {
    let ref = (imageRefOverride ?? imageRef).lowercased()
    let kw = Set((keywords ?? []).map { $0.lowercased() })
    let tagLower = (tag ?? "").lowercased()
    if ref.contains("aurora") || tagLower.contains("aurora") || kw.contains("aurora")
      || kw.contains("aurora-silicon")
    {
      return .aurora
    }
    if ref.contains("asahi") || tagLower.contains("asahi") || kw.contains("asahi")
      || kw.contains("apple-silicon")
    {
      return .asahi
    }
    return .none
  }

  public var appleSiliconSupport: AppleSiliconSupport {
    appleSiliconSupport(imageRefOverride: nil)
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
    self.experimental = experimental
  }

  /// Builds a `BootcInstallPlan` from a Bootables catalog entry.
  /// Preferring the pinned digest from `check.digest` or `escapeHatch.imageRef`
  /// when available, while preserving Aurora's ESP and `vendorfw/`.
  public static func from(
    entry: BootablesEntry,
    rootFilesystem: String = "ext4",
    imageRefOverride: String? = nil
  ) throws -> BootcInstallPlan {
    let backend = entry.backend ?? "composefs"
    let chosenRef = imageRefOverride ?? entry.escapeHatch?.imageRef ?? entry.imageRef
    let support = entry.appleSiliconSupport(imageRefOverride: imageRefOverride)
    guard support != .none else {
      throw BootablesError.missingAppleSiliconSupport(entry.id)
    }
    return try BootcInstallPlan(
      entryId: entry.id,
      targetImageRef: chosenRef,
      targetDigest: entry.check?.digest,
      backend: backend,
      appleSiliconSupport: support,
      rootFilesystem: rootFilesystem,
      preserveAuroraESP: true,
      preserveVendorFirmware: true,
      updateBootBinOnBoot: true,
      cosignIssuer: entry.signature?.keyless?.issuer,
      cosignIdentityRegexp: entry.signature?.keyless?.identityRegexp,
      experimental: entry.experimental ?? false
    )
  }
}

public enum BootablesError: Error, CustomStringConvertible, Equatable, Sendable {
  case httpStatus(Int)
  case entryNotFound(String)
  case unsupportedFilesystem(String)
  case unsupportedBackend(String)
  case missingAppleSiliconSupport(String)

  public var description: String {
    switch self {
    case .httpStatus(let code):
      return "bootables catalog request failed with HTTP \(code)"
    case .entryNotFound(let id):
      return "bootables catalog entry '\(id)' not found"
    case .unsupportedFilesystem(let fs):
      return "unsupported root filesystem '\(fs)' for Apple Silicon bootc (use ext4 or btrfs)"
    case .unsupportedBackend(let backend):
      return "unsupported bootc backend '\(backend)' (expected composefs or ostree)"
    case .missingAppleSiliconSupport(let id):
      return
        "bootables entry '\(id)' is generic arm64 and does not declare Asahi or Aurora Silicon driver/boot-chain support"
    }
  }
}
