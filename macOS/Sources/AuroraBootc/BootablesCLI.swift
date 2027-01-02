#if os(macOS)
  import AuroraAppleInstallerTrustCore
  import Darwin
  import Foundation

  /// Headless CLI entrypoints for Bootables catalog and bootc image preparation.
  public enum BootablesCLI {
    public struct UsageError: Error, CustomStringConvertible, Equatable, Sendable {
      public let description: String
      public init(_ description: String) { self.description = description }
    }

    public struct ExecutionError: Error, CustomStringConvertible, Equatable, Sendable {
      public let description: String
      public init(_ description: String) { self.description = description }
    }
    static func parseOptions(_ args: [String], allowed: Set<String>) throws -> [String: String] {
      var options = [String: String]()
      var index = 0
      while index < args.count {
        let token = args[index]
        guard token.hasPrefix("--"), index + 1 < args.count else {
          throw UsageError("invalid option '\(token)'")
        }
        let name = String(token.dropFirst(2))
        guard allowed.contains(name) else {
          throw UsageError("unknown option '--\(name)'")
        }
        guard options[name] == nil else {
          throw UsageError("duplicate option '--\(name)'")
        }
        options[name] = args[index + 1]
        index += 2
      }
      return options
    }

    static func writeFile(_ data: Data, to url: URL, mode: mode_t = 0o644) throws {
      try FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      try data.write(to: url, options: .atomic)
      guard chmod(url.path, mode) == 0 else {
        throw ExecutionError("chmod failed for \(url.path)")
      }
    }

    // MARK: - bootables

    static func readBoundedRegularFile(path: String, maximum: Int) throws -> Data {
      var st = stat()
      guard lstat(path, &st) == 0, st.st_mode & S_IFMT == S_IFREG else {
        throw ExecutionError("catalog file must be a regular non-symlink file")
      }
      guard st.st_size >= 0, st.st_size <= off_t(maximum) else {
        throw ExecutionError("catalog file exceeds \(maximum) bytes")
      }
      let fd = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
      guard fd >= 0 else { throw ExecutionError("cannot open catalog file") }
      defer { close(fd) }
      var fst = stat()
      guard fstat(fd, &fst) == 0, fst.st_mode & S_IFMT == S_IFREG,
        fst.st_size >= 0, fst.st_size <= off_t(maximum)
      else { throw ExecutionError("catalog file changed while opening") }
      var data = Data()
      var buffer = [UInt8](repeating: 0, count: 65_536)
      while true {
        let count = buffer.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
        if count < 0 {
          if errno == EINTR { continue }
          throw ExecutionError("cannot read catalog file")
        }
        if count == 0 { break }
        data.append(contentsOf: buffer[0..<count])
        guard data.count <= maximum else {
          throw ExecutionError("catalog file exceeds \(maximum) bytes")
        }
      }
      return data
    }

    static func nonEmptyOption(_ options: [String: String], _ name: String) throws
      -> String?
    {
      guard let value = options[name] else { return nil }
      guard !value.isEmpty else { throw UsageError("--\(name) cannot be empty") }
      return value
    }

    static func boolOption(
      _ options: [String: String], _ name: String, default defaultValue: Bool
    ) throws -> Bool {
      guard let value = options[name] else { return defaultValue }
      switch value {
      case "1", "true": return true
      case "0", "false": return false
      default: throw UsageError("--\(name) expects 0 or 1")
      }
    }

    public static func run(arguments args: [String]) async throws -> Data {
      let options = try parseOptions(
        args,
        allowed: [
          "catalog", "catalog-sha256", "arch", "apple-silicon", "id", "plan", "filesystem",
          "image-ref", "oci-uri", "support", "backend", "allow-unpinned-oci", "prepare",
          "disk-image", "native-payload", "out",
        ]
      )
      let planValue = options["plan"] ?? "0"
      guard ["0", "1", "false", "true"].contains(planValue) else {
        throw UsageError("--plan expects 0 or 1")
      }
      let wantPlan = planValue == "1" || planValue == "true"
      let appleSiliconValue = options["apple-silicon"] ?? "1"
      guard ["0", "1", "false", "true"].contains(appleSiliconValue) else {
        throw UsageError("--apple-silicon expects 0 or 1")
      }
      let requireAppleSilicon = appleSiliconValue == "1" || appleSiliconValue == "true"
      let catalogSource = try nonEmptyOption(options, "catalog")
      let catalogDigest: String?
      if let raw = try nonEmptyOption(options, "catalog-sha256") {
        guard let parsed = BootablesCatalog.normalizedDigest(raw) else {
          throw UsageError("--catalog-sha256 expects 64 lowercase hex characters")
        }
        catalogDigest = parsed
      } else {
        catalogDigest = nil
      }
      let ociURI = try nonEmptyOption(options, "oci-uri")
      let idValue = try nonEmptyOption(options, "id")
      let imageRef = try nonEmptyOption(options, "image-ref")
      let outPath = try nonEmptyOption(options, "out")
      let prepareDirOption = try nonEmptyOption(options, "prepare")
      let diskImagePath = try nonEmptyOption(options, "disk-image")
      let nativePayloadPath = try nonEmptyOption(options, "native-payload")
      let prepareDir =
        prepareDirOption
        ?? diskImagePath.map { URL(fileURLWithPath: $0).deletingLastPathComponent().path }
        ?? nativePayloadPath.map { URL(fileURLWithPath: $0).path }
      _ = try nonEmptyOption(options, "filesystem")
      _ = try nonEmptyOption(options, "backend")
      let allowUnpinned = try boolOption(options, "allow-unpinned-oci", default: false)
      let selectedSupport: AppleSiliconSupport?
      if let supportValue = try nonEmptyOption(options, "support") {
        switch supportValue.lowercased() {
        case "aurora": selectedSupport = .aurora
        case "asahi": selectedSupport = .asahi
        default: throw UsageError("--support expects aurora or asahi")
        }
      } else {
        selectedSupport = nil
      }
      let hasCatalogID = idValue != nil
      if wantPlan {
        if hasCatalogID && ociURI != nil {
          throw UsageError("use either --id or --oci-uri, not both")
        }
        if !hasCatalogID && ociURI == nil {
          throw UsageError("--plan 1 requires --id or --oci-uri")
        }
        if ociURI != nil && imageRef != nil {
          throw UsageError("--image-ref requires --id")
        }
        if ociURI == nil
          && (selectedSupport != nil || options["backend"] != nil
            || options["allow-unpinned-oci"] != nil)
        {
          throw UsageError("--support, --backend and --allow-unpinned-oci require --oci-uri")
        }
        if ociURI != nil && catalogSource != nil {
          throw UsageError("--catalog cannot be combined with --oci-uri")
        }
        if ociURI != nil && options["allow-unpinned-oci"] != nil && !allowUnpinned {
          // boolean false is still valid but only allowed alongside --oci-uri
        }
      } else if options["filesystem"] != nil || imageRef != nil
        || ociURI != nil || selectedSupport != nil || options["backend"] != nil
        || options["allow-unpinned-oci"] != nil || prepareDirOption != nil
        || diskImagePath != nil || nativePayloadPath != nil
      {
        throw UsageError(
          "--filesystem, --image-ref, --oci-uri, --support, --backend, --allow-unpinned-oci, --prepare, --disk-image and --native-payload require --plan 1"
        )
      }
      if hasCatalogID && (options["arch"] != nil || options["apple-silicon"] != nil) {
        throw UsageError("--arch and --apple-silicon cannot be combined with --id")
      }
      if ociURI != nil && (options["arch"] != nil || options["apple-silicon"] != nil) {
        throw UsageError("--arch and --apple-silicon cannot be combined with --oci-uri")
      }

      let encoder = JSONEncoder()
      encoder.outputFormatting = [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]
      if let ociURI, wantPlan {
        let plan = try BootcInstallPlan.from(
          ociReference: ociURI,
          rootFilesystem: options["filesystem"] ?? "ext4",
          backend: options["backend"] ?? "composefs",
          appleSiliconSupport: selectedSupport,
          allowUnpinnedOCI: allowUnpinned)
        if let prepareDir {
          try await prepareBootcImages(
            plan: plan, directory: URL(fileURLWithPath: prepareDir),
            diskImageURL: diskImagePath.map { URL(fileURLWithPath: $0) },
            nativePayloadURL: nativePayloadPath.map { URL(fileURLWithPath: $0) })
        }
        let outputData = try encoder.encode(plan) + Data("\n".utf8)
        if let outPath {
          try writeFile(outputData, to: URL(fileURLWithPath: outPath))
        }
        return outputData
      }

      let catalog: BootablesCatalog
      if let source = catalogSource {
        if source.hasPrefix("http://") || source.hasPrefix("https://") {
          guard let url = URL(string: source) else {
            throw UsageError("invalid --catalog URL '\(source)'")
          }
          guard url.scheme == "https" else {
            throw UsageError("--catalog URL must use https")
          }
          catalog = try await BootablesCatalog.fetch(
            from: url, expectedDigest: catalogDigest)
        } else if source.contains("://") {
          throw UsageError("--catalog URL must use https")
        } else {
          let data = try readBoundedRegularFile(
            path: source, maximum: BootablesCatalog.maximumBytes)
          if let catalogDigest {
            try BootablesCatalog.verify(data, expectedDigest: catalogDigest)
          }
          catalog = try BootablesCatalog.decode(from: data)
        }
      } else {
        catalog = try await BootablesCatalog.fetch(expectedDigest: catalogDigest)
      }

      let outputData: Data
      if let id = idValue {
        guard let entry = catalog.entry(id: id) else {
          throw ExecutionError(BootablesError.entryNotFound(id).description)
        }
        if wantPlan {
          let fs = options["filesystem"] ?? "ext4"
          let plan = try BootcInstallPlan.from(
            entry: entry, rootFilesystem: fs, imageRefOverride: imageRef)
          if let prepareDir {
            try await prepareBootcImages(
              plan: plan, directory: URL(fileURLWithPath: prepareDir),
              diskImageURL: diskImagePath.map { URL(fileURLWithPath: $0) },
              nativePayloadURL: nativePayloadPath.map { URL(fileURLWithPath: $0) })
          }
          outputData = try encoder.encode(plan) + Data("\n".utf8)
        } else {
          outputData = try encoder.encode(entry) + Data("\n".utf8)
        }
      } else {
        let arch = options["arch"] ?? "arm64"
        let filtered = catalog.entries(
          forArchitecture: arch, requireAppleSilicon: requireAppleSilicon)
        outputData = try encoder.encode(filtered) + Data("\n".utf8)
      }

      if let outPath {
        try writeFile(outputData, to: URL(fileURLWithPath: outPath))
      }
      return outputData
    }

    static func prepareBootcImages(
      plan: BootcInstallPlan, directory: URL, diskImageURL: URL? = nil,
      nativePayloadURL: URL? = nil
    ) async throws {
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      let client = BootcOCIClient(verifyDigests: true)
      let rootfs = try await client.fetchRootfs(
        reference: plan.targetImageRef,
        workingDirectory: directory)
      defer { rootfs.cleanup() }
      let builder = BootcImageBuilder()
      let images = try builder.prepare(
        plan: plan, rootfs: rootfs, outputDirectory: directory,
        log: { message in FileHandle.standardError.write(Data("[bootc] \(message)\n".utf8)) })
      let espDirectory = directory.appendingPathComponent("esp", isDirectory: true)
      for (name, data) in images.espFiles {
        let destination = espDirectory.appendingPathComponent(name)
        try FileManager.default.createDirectory(
          at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: destination, options: .atomic)
      }
      let encoder = JSONEncoder()
      encoder.outputFormatting = [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]
      let metadata = try encoder.encode(images)
      try metadata.write(to: directory.appendingPathComponent("images.json"), options: .atomic)
      let planData = try encoder.encode(plan)
      try planData.write(to: directory.appendingPathComponent("plan.json"), options: .atomic)
      if let diskImageURL {
        let log: @Sendable (String) -> Void = { message in
          FileHandle.standardError.write(Data("[bootc] \(message)\n".utf8))
        }
        let disk = try BootcDiskImageBuilder().build(
          images: images, outputURL: diskImageURL, log: log)
        let diskData = try encoder.encode(disk)
        try diskData.write(
          to: directory.appendingPathComponent("disk.json"), options: .atomic)
      }
      if let nativePayloadURL {
        let log: @Sendable (String) -> Void = { message in
          FileHandle.standardError.write(Data("[bootc] \(message)\n".utf8))
        }
        let payload = try BootcNativePayloadBuilder().build(
          plan: plan, images: images, outputDirectory: nativePayloadURL,
          qualifiedMachines: try nativeQualifiedMachines(), log: log)
        let payloadData = try encoder.encode(payload)
        try payloadData.write(
          to: directory.appendingPathComponent("native-payload.json"), options: .atomic)
      }
    }

    static func nativeQualifiedMachines() throws -> [String: [String]] {
      try NativeBootcQualification.qualifiedMachines()
    }
  }
#endif
