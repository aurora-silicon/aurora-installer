#if os(macOS)
  import AuroraFirmware
  import CryptoKit
  import Darwin
  import Foundation

  /// Headless CLI entrypoints for the native installer engine: dry-run planning,
  /// `install.conf` generation/validation, Touch ID sensor calibration assembly,
  /// and vendor firmware package rebuilds.
  public enum NativeInstallerCLI {
    public struct UsageError: Error, CustomStringConvertible, Equatable, Sendable {
      public let description: String
      public init(_ description: String) { self.description = description }
    }

    public struct ExecutionError: Error, CustomStringConvertible, Equatable, Sendable {
      public let description: String
      public init(_ description: String) { self.description = description }
    }

    public static let usageText = """
      usage: AuroraInstallerCLI <subcommand> [options]

      subcommands:
        dry-run       --machine M.json --metadata META.json --payload-digest sha256:HEX
                      [--esp-archive ESP.zip]
        install-conf  --encrypt <0|1> --lane <stable|rc|testing|edge> [--out FILE]
                      or: install-conf --verify FILE
        sensor        (--records DIR | --calibration FILE --seal FILE --trust FILE) --out FILE
        vendorfw      --unit UNIT.json --base-cpio OLD.cpio --base-manifest OLD.txt
                      --machine MACHINE --board BOARD --stub-url URL --work DIR --out DIR
        bootables     [--catalog URL|FILE] [--catalog-sha256 HEX] [--arch arm64]
                      [--apple-silicon <0|1>]
                      [--id ID] [--plan <0|1>] [--filesystem <ext4|btrfs>]
                      [--image-ref REF] [--out FILE] [--prepare DIR]
                      [--disk-image FILE] [--native-payload DIR]
                      or: bootables --oci-uri REF --plan 1 [--support <aurora|asahi>]
                          [--filesystem <ext4|btrfs>] [--backend <composefs|ostree>]
                          [--allow-unpinned-oci <0|1>] [--prepare DIR]
                          [--disk-image FILE] [--native-payload DIR] [--out FILE]
      """

    public static func run(arguments: [String]) async throws -> Data {
      guard let subcommand = arguments.first else {
        throw UsageError(usageText)
      }
      let rest = Array(arguments.dropFirst())
      switch subcommand {
      case "help", "--help", "-h":
        return Data((usageText + "\n").utf8)
      case "dry-run":
        return try await runDryRun(rest)
      case "install-conf":
        return try runInstallConf(rest)
      case "sensor":
        return try runSensor(rest)
      case "vendorfw":
        return try await runVendorFW(rest)
      case "bootables":
        return try await runBootables(rest)
      default:
        throw UsageError("unknown subcommand '\(subcommand)'\n\n\(usageText)")
      }
    }

    static func parseOptions(_ args: [String], allowed: Set<String>) throws -> [String: String] {
      var options = [String: String]()
      var index = 0
      while index < args.count {
        let token = args[index]
        guard token.hasPrefix("--"), index + 1 < args.count else {
          throw UsageError("invalid option '\(token)'\n\n\(usageText)")
        }
        let name = String(token.dropFirst(2))
        guard allowed.contains(name) else {
          throw UsageError("unknown option '--\(name)'\n\n\(usageText)")
        }
        guard options[name] == nil else {
          throw UsageError("duplicate option '--\(name)'")
        }
        options[name] = args[index + 1]
        index += 2
      }
      return options
    }

    private static func requireOption(_ options: [String: String], _ name: String) throws -> String
    {
      guard let value = options[name], !value.isEmpty else {
        throw UsageError("missing required option '--\(name)'")
      }
      return value
    }

    private static func sha256Hex(_ data: Data) -> String {
      SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func jsonLine(_ object: [String: Any]) throws -> Data {
      try JSONSerialization.data(
        withJSONObject: object, options: [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes])
        + Data("\n".utf8)
    }

    private static func writeFile(_ data: Data, to url: URL, mode: mode_t = 0o644) throws {
      try FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      try data.write(to: url, options: .atomic)
      guard chmod(url.path, mode) == 0 else {
        throw ExecutionError("chmod failed for \(url.path)")
      }
    }

    // MARK: - dry-run

    private static func runDryRun(_ args: [String]) async throws -> Data {
      let options = try parseOptions(
        args, allowed: ["machine", "metadata", "payload-digest", "esp-archive"])
      let machine = try requireOption(options, "machine")
      let metadata = try requireOption(options, "metadata")
      let digest = try requireOption(options, "payload-digest")
      var archive: IPSWArchive?
      if let path = options["esp-archive"] {
        archive = try await IPSWArchive.open(LocalFileRangeReader(path: path))
      }
      let output = try await NativeInstallerDryRun.run(
        machine: Data(contentsOf: URL(fileURLWithPath: machine)),
        metadata: Data(contentsOf: URL(fileURLWithPath: metadata)),
        payloadDigest: digest, archive: archive)
      return output + Data("\n".utf8)
    }

    // MARK: - install-conf

    private static func runInstallConf(_ args: [String]) throws -> Data {
      let options = try parseOptions(args, allowed: ["encrypt", "lane", "out", "verify"])
      if let verifyPath = options["verify"] {
        guard options.count == 1 else {
          throw UsageError("--verify cannot be combined with other options")
        }
        let data = try Data(contentsOf: URL(fileURLWithPath: verifyPath))
        let parsed = try InstallConf.parse(data)
        return try jsonLine([
          "encrypt": parsed.encrypt,
          "lane": parsed.lane,
          "bytes": data.count,
          "sha256": sha256Hex(data),
        ])
      }
      let encryptRaw = try requireOption(options, "encrypt")
      let encrypt: Bool
      switch encryptRaw {
      case "1", "true": encrypt = true
      case "0", "false": encrypt = false
      default: throw UsageError("--encrypt must be 0 or 1")
      }
      let lane = try requireOption(options, "lane")
      let conf = try InstallConf(encrypt: encrypt, lane: lane)
      let bytes = conf.serializedData
      if let outPath = options["out"] {
        try writeFile(bytes, to: URL(fileURLWithPath: outPath), mode: 0o644)
      }
      return bytes
    }

    // MARK: - sensor

    private static func resolveRecordFile(in dir: URL, exact: [String], prefixes: [String]) throws
      -> URL
    {
      let fm = FileManager.default
      for name in exact {
        let candidate = dir.appendingPathComponent(name)
        if fm.fileExists(atPath: candidate.path) {
          return candidate
        }
      }
      let entries = try fm.contentsOfDirectory(atPath: dir.path).sorted()
      let matches = entries.filter { entry in
        entry != "trustobject-current" && prefixes.contains(where: { entry.hasPrefix($0) })
      }
      guard matches.count == 1, let chosen = matches.first else {
        throw ExecutionError(
          "expected exactly one record matching \(exact + prefixes) in \(dir.path)")
      }
      return dir.appendingPathComponent(chosen)
    }

    private static func runSensor(_ args: [String]) throws -> Data {
      let options = try parseOptions(
        args, allowed: ["records", "calibration", "seal", "trust", "out"])
      let outPath = try requireOption(options, "out")
      let calibrationURL: URL
      let sealURL: URL
      let trustURL: URL
      if let recordsPath = options["records"] {
        guard options["calibration"] == nil, options["seal"] == nil, options["trust"] == nil else {
          throw UsageError("--records cannot be combined with --calibration/--seal/--trust")
        }
        let dir = URL(fileURLWithPath: recordsPath, isDirectory: true)
        calibrationURL = try resolveRecordFile(
          in: dir, exact: ["fscl", "fsc2"], prefixes: ["FSCl-", "FSC2-"])
        sealURL = try resolveRecordFile(in: dir, exact: ["seal"], prefixes: ["seal-"])
        trustURL = try resolveRecordFile(
          in: dir, exact: ["trust-current", "trustobject-current"], prefixes: ["trustobject-"])
      } else {
        calibrationURL = URL(fileURLWithPath: try requireOption(options, "calibration"))
        sealURL = URL(fileURLWithPath: try requireOption(options, "seal"))
        trustURL = URL(fileURLWithPath: try requireOption(options, "trust"))
      }
      let rawCalibration = try Data(contentsOf: calibrationURL)
      let seal = try Data(contentsOf: sealURL)
      let trust = try Data(contentsOf: trustURL)
      let loadable: Data
      if let alreadyPrepared = try? SignedSensorInputs.preparedCalibration(rawCalibration) {
        loadable = alreadyPrepared
      } else {
        let found = try SignedSensorInputs.calibration(in: rawCalibration)
        guard found == rawCalibration else {
          throw ExecutionError("calibration input is not a complete signed calibration record")
        }
        loadable = try SignedSensorInputs.loadableCalibration(found, seal: seal, trust: trust)
      }
      try writeFile(loadable, to: URL(fileURLWithPath: outPath), mode: 0o600)
      return try jsonLine([
        "bytes": loadable.count,
        "sha256": sha256Hex(loadable),
        "unchanged": loadable == rawCalibration,
      ])
    }

    // MARK: - vendorfw

    /// Read a SVR4 `newc` CPIO archive (`070701`) into `path -> data` for regular files.
    static func readNewc(_ data: Data) throws -> [String: Data] {
      var out = [String: Data]()
      var offset = 0
      func hexField(_ fieldOffset: Int) throws -> Int {
        guard
          let text = String(
            data: data[(offset + fieldOffset)..<(offset + fieldOffset + 8)], encoding: .ascii),
          let value = Int(text, radix: 16)
        else { throw ExecutionError("malformed cpio header at offset \(offset)") }
        return value
      }
      while offset + 110 <= data.count {
        guard String(data: data[offset..<(offset + 6)], encoding: .ascii) == "070701" else {
          throw ExecutionError("bad cpio magic at offset \(offset)")
        }
        let mode = try hexField(14)
        let size = try hexField(54)
        let nameSize = try hexField(94)
        guard nameSize >= 1, offset + 110 + nameSize <= data.count else {
          throw ExecutionError("truncated cpio filename at offset \(offset)")
        }
        let nameStart = offset + 110
        let name = String(decoding: data[nameStart..<(nameStart + nameSize - 1)], as: UTF8.self)
        var dataStart = nameStart + nameSize
        dataStart = (dataStart + 3) & ~3
        if name == "TRAILER!!!" { break }
        guard dataStart + size <= data.count else {
          throw ExecutionError("truncated cpio entry '\(name)'")
        }
        if mode & 0o170000 == 0o100000 {
          out[name] = Data(data[dataStart..<(dataStart + size)])
        }
        offset = (dataStart + size + 3) & ~3
      }
      return out
    }

    /// Verify every `FILE` entry and resolve every `LINK` entry in a base `vendorfw`
    /// package (`firmware.cpio` + `manifest.txt`), accepting optional `SOURCE <src>` fields.
    static func parseBasePackage(cpioData: Data, manifestText: String) throws -> [String: Data] {
      let raw = try readNewc(cpioData)
      var result = [String: Data]()
      let lines = manifestText.split(separator: "\n", omittingEmptySubsequences: true)
      var pendingLinks = [(name: String, target: String)]()
      for line in lines {
        let fields = line.split(separator: " ").map(String.init)
        if fields.count >= 4, fields[0] == "FILE", fields[2] == "SHA256" {
          if fields.count != 4 && !(fields.count == 6 && fields[4] == "SOURCE") {
            throw ExecutionError("malformed FILE manifest line: \(line)")
          }
          guard let bytes = raw["vendorfw/" + fields[1]], sha256Hex(bytes) == fields[3] else {
            throw ExecutionError("base file '\(fields[1])' missing or digest mismatch")
          }
          result[fields[1]] = bytes
        } else if fields.count >= 3, fields[0] == "LINK" {
          if fields.count != 3 && !(fields.count == 5 && fields[3] == "SOURCE") {
            throw ExecutionError("malformed LINK manifest line: \(line)")
          }
          pendingLinks.append((name: fields[1], target: fields[2]))
        } else {
          throw ExecutionError("unknown base manifest line: \(line)")
        }
      }
      for link in pendingLinks {
        guard let bytes = result[link.target] else {
          throw ExecutionError("base link '\(link.name)' -> missing '\(link.target)'")
        }
        result[link.name] = bytes
      }
      return result
    }

    private static func runVendorFW(_ args: [String]) async throws -> Data {
      let options = try parseOptions(
        args,
        allowed: [
          "unit", "base-cpio", "base-manifest", "machine", "board", "stub-url", "work", "out",
        ])
      let unitPath = try requireOption(options, "unit")
      let baseCpioPath = try requireOption(options, "base-cpio")
      let baseManifestPath = try requireOption(options, "base-manifest")
      let machine = try requireOption(options, "machine")
      let wifiBoard = try requireOption(options, "board")
      let stubURLString = try requireOption(options, "stub-url")
      guard let stubURL = URL(string: stubURLString) else {
        throw UsageError("invalid --stub-url '\(stubURLString)'")
      }
      let work = URL(fileURLWithPath: try requireOption(options, "work"), isDirectory: true)
      let out = URL(fileURLWithPath: try requireOption(options, "out"), isDirectory: true)
      try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
      guard chmod(work.path, 0o700) == 0 else {
        throw ExecutionError("chmod failed for \(work.path)")
      }
      let owner = getuid()
      guard
        let unit = try JSONSerialization.jsonObject(
          with: Data(contentsOf: URL(fileURLWithPath: unitPath))) as? [String: Any],
        let acousticIDInt = unit["acousticID"] as? Int,
        let board = unit["board"] as? String
      else {
        throw ExecutionError("invalid --unit JSON (requires integer acousticID and string board)")
      }
      var report = [String: Any]()

      let base = try parseBasePackage(
        cpioData: Data(contentsOf: URL(fileURLWithPath: baseCpioPath)),
        manifestText: String(contentsOfFile: baseManifestPath, encoding: .utf8))
      report["base_entries"] = base.count

      guard
        let system = try await NativeSystemWiFiFirmware.stub(
          source: stubURL, machine: machine, board: wifiBoard, owner: owner, workingDirectory: work)
      else {
        throw ExecutionError("the stub image is not covered by a radio recipe")
      }
      let radioSource = try RadioFirmwareRestoreImages.source(
        stubSource: stubURL, machine: machine, board: wifiBoard)
      report["radio_recipe_sha256"] = radioSource.plan.recipeSHA256
      report["radio_build"] = system.build
      report["radio_raw_files"] = system.snapshot.files.count
      guard system.snapshot.unresolved.isEmpty else {
        throw ExecutionError("unresolved radio links: \(system.snapshot.unresolved)")
      }
      let systemSet = try BroadcomFirmware.wifi(
        system.snapshot.files, links: system.snapshot.links)
      guard BroadcomFirmware.carriesWiFi(systemSet, board: wifiBoard) else {
        throw ExecutionError("the System volume set carries no \(wifiBoard) firmware")
      }
      var outputs = try BroadcomFirmware.replacingWiFi(base, board: wifiBoard, with: systemSet)

      let acousticID = UInt32(acousticIDInt)
      let tuningSource = try SpeakerTuningRestoreImages.source(board: board, acousticID: acousticID)
      report["tuning_recipe_sha256"] = tuningSource.plan.recipeSHA256
      report["tuning_build"] = tuningSource.build
      let root = try await NativeFirmwarePreparer(expectedOwnerID: owner).extract(
        tuningSource.plan, in: work)
      let tree = try NativeHandoffFileTree(root, protected: true, owner: owner)
      let device = NativeAudioTuningInputs.Device(
        acousticID: acousticID,
        thieleSmall: (unit["thieleSmall"] as? String).flatMap { Data(base64Encoded: $0) },
        build: tuningSource.build,
        speakerID: (unit["speakerID"] as? Int).map { UInt32($0) },
        board: board, unitID: unit["unitID"] as? String)
      let snapshot = try NativeAudioTuningInputs.snapshot(
        root: root, tree: tree, owner: owner, device: device)
      guard let snapshot else {
        throw ExecutionError("no AID\(acousticID) folder in the tuning restore image")
      }
      let tuning = try NativeAudioTuningInputs.collect({ _ in snapshot }, owner: owner)
      guard !tuning.package.isEmpty else {
        throw ExecutionError("speaker tuning not collected")
      }
      report["tuning_files"] = tuning.package.count
      for (name, data) in tuning.package {
        guard outputs[name] == nil else {
          throw ExecutionError("firmware output conflict: \(name)")
        }
        outputs[name] = data
      }

      let archives = try FirmwarePackageBuilder.build(
        outputs.keys.sorted().map { FirmwarePackageInput(name: $0, bytes: outputs[$0]!) })
      try writeFile(archives.cpio, to: out.appendingPathComponent("vendorfw/firmware.cpio"))
      try writeFile(archives.manifest, to: out.appendingPathComponent("vendorfw/manifest.txt"))
      try writeFile(archives.tar, to: out.appendingPathComponent("vendorfw/firmware.tar"))
      if let asm = outputs["asmedia/asm2214a-apple.bin"] {
        try writeFile(
          asm, to: out.appendingPathComponent("vendorfw/u-boot/asmedia/asm2214a-apple.bin"))
      }
      for (name, data) in tuning.package {
        try writeFile(data, to: out.appendingPathComponent("lib-firmware-vendor/" + name))
      }
      report["package_entries"] = outputs.count
      report["firmware.cpio"] = ["bytes": archives.cpio.count, "sha256": sha256Hex(archives.cpio)]
      report["manifest.txt"] = [
        "bytes": archives.manifest.count, "sha256": sha256Hex(archives.manifest),
      ]
      report["firmware.tar"] = ["bytes": archives.tar.count, "sha256": sha256Hex(archives.tar)]
      if let tuningManifest = tuning.package["apple/audio-tuning/manifest.json"] {
        report["tuning_manifest.json_sha256"] = sha256Hex(tuningManifest)
      }
      let reportBytes = try jsonLine(report)
      try writeFile(reportBytes, to: out.appendingPathComponent("report.json"))
      return reportBytes
    }

    // MARK: - bootables

    private static func readBoundedRegularFile(path: String, maximum: Int) throws -> Data {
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

    private static func nonEmptyOption(_ options: [String: String], _ name: String) throws
      -> String?
    {
      guard let value = options[name] else { return nil }
      guard !value.isEmpty else { throw UsageError("--\(name) cannot be empty") }
      return value
    }

    private static func boolOption(
      _ options: [String: String], _ name: String, default defaultValue: Bool
    ) throws -> Bool {
      guard let value = options[name] else { return defaultValue }
      switch value {
      case "1", "true": return true
      case "0", "false": return false
      default: throw UsageError("--\(name) expects 0 or 1")
      }
    }

    private static func runBootables(_ args: [String]) async throws -> Data {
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
      let catalogDigest: SHA256Digest?
      if let raw = try nonEmptyOption(options, "catalog-sha256") {
        let text = raw.hasPrefix("sha256:") ? raw : "sha256:" + raw
        guard let parsed = SHA256Digest(rawValue: text) else {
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

    private static func prepareBootcImages(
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
      let policy = try NativeInspectionPolicy.sealed()
      let t6050Boards: Set<String> = [
        "j714c", "j714s", "j716c", "j716s", "j775c", "j775d", "j873s",
        "k114c", "k114s", "k116c", "k116s",
      ]
      let ordinary = ["13.5", "14.8.3", "26.6", "26.6.2", "27.0", "27.2"]
      var machines: [String: [String]] = [:]
      for model in policy.devices.keys.sorted() {
        machines[model + "ap"] = t6050Boards.contains(model) ? ["27.2"] : ordinary
      }
      return machines
    }
  }

  private struct LocalFileRangeReader: FirmwareRangeReading {
    let sizeBytes: Int
    let handle: FileHandle

    init(path: String) throws {
      handle = try FileHandle(forReadingFrom: URL(fileURLWithPath: path))
      sizeBytes = Int(try handle.seekToEnd())
    }

    func read(offset: Int, count: Int) async throws -> Data {
      guard offset >= 0, count >= 0, offset + count <= sizeBytes else {
        throw CocoaError(.fileReadCorruptFile)
      }
      try handle.seek(toOffset: UInt64(offset))
      guard let data = try handle.read(upToCount: count), data.count == count else {
        throw CocoaError(.fileReadCorruptFile)
      }
      return data
    }
  }
#endif
