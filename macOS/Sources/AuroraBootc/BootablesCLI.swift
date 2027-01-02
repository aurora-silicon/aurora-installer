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
      let directory = url.deletingLastPathComponent()
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      let temporary = directory.appendingPathComponent(
        ".\(url.lastPathComponent).\(UUID().uuidString).tmp")
      let fd = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, mode)
      guard fd >= 0 else {
        throw ExecutionError("cannot create \(temporary.path)")
      }
      let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
      do {
        try handle.write(contentsOf: data)
        guard fchmod(fd, mode) == 0 else {
          throw ExecutionError("fchmod failed for \(url.path)")
        }
        try handle.close()
        guard rename(temporary.path, url.path) == 0 else {
          throw ExecutionError("cannot rename \(url.path)")
        }
      } catch {
        try? handle.close()
        try? FileManager.default.removeItem(at: temporary)
        throw error
      }
    }

    static func isSafeRelativePath(_ name: String) -> Bool {
      guard !name.isEmpty, name.utf8.count <= 512, !name.hasPrefix("/"),
        !name.contains("\\"), !name.utf8.contains(0)
      else { return false }
      return name.split(separator: "/", omittingEmptySubsequences: false).allSatisfy {
        !$0.isEmpty && $0 != "." && $0 != ".."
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

    public static let usageText = """
      usage: AuroraInstallerCLI bootables [options]

      Remote catalogs require --catalog-sha256 HEX. Image preparation verifies
      the plan's cosign keyless or pinned-public-key signature before pulling
      layers; only plans without a cosign policy require --allow-unverified-image 1.
      --native-payload also requires --stage1-qualification FILE bound to the
      exact Stage 1 binary digests. --selinux defaults to enforcing; pass
      --selinux disabled explicitly for unlabeled images.
      """

    public static func run(arguments args: [String]) async throws -> Data {
      if args.isEmpty || args.first == "--help" || args.first == "-h" {
        return Data((usageText + "\n").utf8)
      }
      let options = try parseOptions(
        args,
        allowed: [
          "catalog", "catalog-sha256", "arch", "apple-silicon", "id", "plan", "filesystem",
          "image-ref", "oci-uri", "support", "backend", "allow-unpinned-oci",
          "allow-unverified-image", "stage1-qualification", "selinux", "prepare",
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
      let qualificationPath = try nonEmptyOption(options, "stage1-qualification")
      if (diskImagePath != nil || nativePayloadPath != nil) && prepareDirOption == nil {
        throw UsageError("--disk-image and --native-payload require an explicit --prepare DIR")
      }
      let prepareDir = prepareDirOption
      _ = try nonEmptyOption(options, "filesystem")
      _ = try nonEmptyOption(options, "backend")
      let allowUnpinned = try boolOption(options, "allow-unpinned-oci", default: false)
      let allowUnverifiedImage = try boolOption(options, "allow-unverified-image", default: false)
      let selinuxMode: BootcSELinuxMode
      if let value = try nonEmptyOption(options, "selinux") {
        guard let parsed = BootcSELinuxMode(rawValue: value.lowercased()) else {
          throw UsageError("--selinux expects enforcing or disabled")
        }
        selinuxMode = parsed
      } else {
        selinuxMode = .enforcing
      }
      if nativePayloadPath != nil && qualificationPath == nil {
        throw UsageError(
          "--native-payload requires --stage1-qualification FILE binding board enrollment to the exact Stage 1 digests"
        )
      }
      if nativePayloadPath == nil && qualificationPath != nil {
        throw UsageError("--stage1-qualification requires --native-payload")
      }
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
        if ociURI != nil && (catalogSource != nil || catalogDigest != nil) {
          throw UsageError("--catalog and --catalog-sha256 cannot be combined with --oci-uri")
        }
        if ociURI != nil && options["allow-unpinned-oci"] != nil && !allowUnpinned {
          // boolean false is still valid but only allowed alongside --oci-uri
        }
      } else if options["filesystem"] != nil || imageRef != nil
        || ociURI != nil || selectedSupport != nil || options["backend"] != nil
        || options["allow-unpinned-oci"] != nil || options["allow-unverified-image"] != nil
        || options["stage1-qualification"] != nil || options["selinux"] != nil
        || prepareDirOption != nil || diskImagePath != nil || nativePayloadPath != nil
      {
        throw UsageError(
          "--filesystem, --image-ref, --oci-uri, --support, --backend, --allow-unpinned-oci, --allow-unverified-image, --stage1-qualification, --selinux, --prepare, --disk-image and --native-payload require --plan 1"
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
        try requirePreparationPolicy(
          plan: plan, allowUnverifiedImage: allowUnverifiedImage, prepareDir: prepareDir)
        if let prepareDir {
          try await prepareBootcImages(
            plan: plan, directory: URL(fileURLWithPath: prepareDir),
            diskImageURL: diskImagePath.map { URL(fileURLWithPath: $0) },
            nativePayloadURL: nativePayloadPath.map { URL(fileURLWithPath: $0) },
            qualificationURL: qualificationPath.map { URL(fileURLWithPath: $0) },
            selinuxMode: selinuxMode)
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
          guard let url = URL(string: source), BootablesCatalog.isAllowedCatalogURL(url) else {
            throw UsageError(
              "--catalog URL must be https://bootables.org/... without credentials, fragments or non-443 ports"
            )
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
          try requirePreparationPolicy(
            plan: plan, allowUnverifiedImage: allowUnverifiedImage, prepareDir: prepareDir)
          if let prepareDir {
            try await prepareBootcImages(
              plan: plan, directory: URL(fileURLWithPath: prepareDir),
              diskImageURL: diskImagePath.map { URL(fileURLWithPath: $0) },
              nativePayloadURL: nativePayloadPath.map { URL(fileURLWithPath: $0) },
              qualificationURL: qualificationPath.map { URL(fileURLWithPath: $0) },
              selinuxMode: selinuxMode)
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

    static func requirePreparationPolicy(
      plan: BootcInstallPlan, allowUnverifiedImage: Bool, prepareDir: String?
    ) throws {
      guard prepareDir != nil else { return }
      if SigstoreCosignPolicy.from(plan: plan) != nil { return }
      guard allowUnverifiedImage else {
        throw UsageError(
          "--prepare/--disk-image/--native-payload require --allow-unverified-image 1 because this plan has no cosign signature policy to verify"
        )
      }
    }

    static func prepareBootcImages(
      plan: BootcInstallPlan, directory: URL, diskImageURL: URL? = nil,
      nativePayloadURL: URL? = nil, qualificationURL: URL? = nil,
      selinuxMode: BootcSELinuxMode = .enforcing
    ) async throws {
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      var fetchReference = plan.targetImageRef
      if let digest = plan.targetDigest, let parsed = BootcImageReference(fetchReference),
        parsed.digest == nil
      {
        fetchReference += "@" + digest
      }
      let allowedRegistries: Set<String>? = BootcImageReference(plan.targetImageRef).map {
        [$0.registry]
      }
      let cosignPolicy = SigstoreCosignPolicy.from(plan: plan)
      let client = BootcOCIClient(
        verifyDigests: true, allowUnverifiedImage: cosignPolicy == nil,
        allowedRegistries: allowedRegistries)
      let rootfs = try await client.fetchRootfs(
        reference: fetchReference,
        expectedDigest: plan.targetDigest,
        cosignPolicy: cosignPolicy,
        workingDirectory: directory)
      defer { rootfs.cleanup() }
      let builder = BootcImageBuilder()
      let images = try builder.prepare(
        plan: plan, rootfs: rootfs, outputDirectory: directory, selinuxMode: selinuxMode,
        allowUnverifiedImage: true,
        log: { message in FileHandle.standardError.write(Data("[bootc] \(message)\n".utf8)) })
      let espDirectory = directory.appendingPathComponent("esp", isDirectory: true)
      for (name, data) in images.espFiles {
        guard isSafeRelativePath(name) else {
          throw ExecutionError("invalid ESP member name '\(name)'")
        }
        let destination = espDirectory.appendingPathComponent(name)
        try writeFile(data, to: destination)
      }
      let encoder = JSONEncoder()
      encoder.outputFormatting = [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]
      let metadata = try encoder.encode(images)
      try writeFile(metadata, to: directory.appendingPathComponent("images.json"))
      let planData = try encoder.encode(plan)
      try writeFile(planData, to: directory.appendingPathComponent("plan.json"))
      if let diskImageURL {
        let log: @Sendable (String) -> Void = { message in
          FileHandle.standardError.write(Data("[bootc] \(message)\n".utf8))
        }
        let disk = try BootcDiskImageBuilder().build(
          images: images, outputURL: diskImageURL, log: log)
        let diskData = try encoder.encode(disk)
        try writeFile(diskData, to: directory.appendingPathComponent("disk.json"))
      }
      if let nativePayloadURL {
        let log: @Sendable (String) -> Void = { message in
          FileHandle.standardError.write(Data("[bootc] \(message)\n".utf8))
        }
        guard let qualificationURL else {
          throw ExecutionError("--native-payload requires --stage1-qualification FILE")
        }
        let qualificationData = try readBoundedRegularFile(
          path: qualificationURL.path, maximum: 1 << 20)
        let qualification: BootcStage1Qualification
        do {
          qualification = try JSONDecoder().decode(
            BootcStage1Qualification.self, from: qualificationData)
        } catch {
          throw ExecutionError("invalid --stage1-qualification file")
        }
        let payload = try BootcNativePayloadBuilder().build(
          plan: plan, images: images, outputDirectory: nativePayloadURL,
          qualification: try BootcStage1Qualification(
            schemaVersion: qualification.schemaVersion,
            stage1Sha256: qualification.stage1Sha256,
            machoBootSha256: qualification.machoBootSha256,
            secureMachoSha256: qualification.secureMachoSha256,
            qualifiedMachines: qualification.qualifiedMachines),
          allowUnverifiedImage: true, log: log)
        let payloadData = try encoder.encode(payload)
        try writeFile(payloadData, to: directory.appendingPathComponent("native-payload.json"))
      }
    }

  }
#endif
