#if os(macOS)
  import AuroraFirmware
  import AuroraWindowsMedia
  import CryptoKit
  import Foundation
  import RecoveryAccountCore

  public enum WindowsSetupError: Error, Equatable, Sendable {
    /// Not the file the release names: another version, or an unfinished download.
    case differentImage
    case unreadableImage
    case invalidPayload
    case missingEdition
  }

  /// Microsoft's disc image as the person downloaded it.
  public enum WindowsDiscImage {
    /// Checks the file against the signed release. Reads all of it.
    public static func verify(
      _ url: URL, contract: WindowsSetupContract, progress: ((Double) -> Void)? = nil
    ) throws {
      let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
      guard values?.isRegularFile == true,
        values?.fileSize.map(UInt64.init) == contract.imageBytes
      else { throw WindowsSetupError.differentImage }
      let handle = try FileHandle(forReadingFrom: url)
      defer { try? handle.close() }
      var digest = SHA256()
      var done: UInt64 = 0
      while true {
        let more = try autoreleasepool {
          guard let chunk = try handle.read(upToCount: 8 << 20), !chunk.isEmpty else {
            return false
          }
          digest.update(data: chunk)
          done += UInt64(chunk.count)
          return true
        }
        guard more else { break }
        try Task.checkCancellation()
        progress?(Double(done) / Double(contract.imageBytes))
      }
      let value = digest.finalize().map { String(format: "%02x", $0) }.joined()
      guard SHA256Digest(hexadecimal: value) == contract.imageDigest else {
        throw WindowsSetupError.differentImage
      }
    }

    /// Opens the disc image read-only, for nobody else to see, and closes it
    /// when `body` is done.
    static func withContents<T>(_ image: URL, _ body: (URL) throws -> T) throws -> T {
      let folder = try mountFolder()
      defer { rmdir(folder.path) }
      let tool = "/usr/bin/hdiutil"
      do {
        _ = try MacRemovalDiskOperator.systemRun(
          tool,
          [
            "attach", "-readonly", "-nobrowse", "-noautoopen", "-noverify", "-mountpoint",
            folder.path, image.path,
          ], timeout: 300)
      } catch {
        throw WindowsSetupError.unreadableImage
      }
      defer {
        if (try? MacRemovalDiskOperator.systemRun(tool, ["detach", folder.path], timeout: 120))
          == nil
        {
          _ = try? MacRemovalDiskOperator.systemRun(
            tool, ["detach", "-force", folder.path], timeout: 120)
        }
      }
      return try body(folder)
    }

    /// A new private folder to mount the disc on, in the temporary folder.
    /// Never beside the image: in the helper that is the install package,
    /// which must hold only its own files when an install resumes, and a
    /// crash or a failed detach would leave the folder behind.
    static func mountFolder(
      in parent: URL = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
    ) throws -> URL {
      var template = Array(
        parent.appendingPathComponent("aurora-windows-disc.XXXXXX").path.utf8CString)
      guard let made = template.withUnsafeMutableBufferPointer({ mkdtemp($0.baseAddress!) })
      else { throw WindowsSetupError.unreadableImage }
      return URL(fileURLWithPath: String(cString: made), isDirectory: true)
    }
  }

  /// The partition Windows is installed from, and starts from afterwards:
  /// Microsoft's setup image with Aurora's start files in it, Windows itself,
  /// and the drivers. Everything from Microsoft comes from the disc image.
  struct WindowsSetupMedia {
    static let label = "WINSETUP"
    /// FAT32 holds no file of 4 GiB.
    private static let partBytes: UInt64 = 4_000_000_000
    private static let maximumFileBytes = 128 << 20
    private static let maximumFilesBytes = 1 << 30
    /// The startup choices setup runs with. Windows writes its own later.
    static let startChoices = "windows/BCD"
    private static let storageFolder = "storage/"
    private static let halextFolder = "halext/"
    private static let pepFolder = "pep/"
    private static let requiredStartFiles = [
      "start.cmd", "install.cmd", "driver.cmd", "certificate.reg", "winpeshl.ini",
    ]
    private static let requiredSetupFiles = ["unattend.xml", "drivers.cmd", "SetupComplete.cmd"]

    let contract: WindowsSetupContract
    let edition: Int
    private let start: [String: Data]
    private let setup: [String: Data]
    private let choices: Data

    /// Reads Aurora's own files from the authenticated payload.
    init(contract: WindowsSetupContract, edition: Int, archive: IPSWArchive) async throws {
      guard contract.editions.contains(where: { $0.index == edition }) else {
        throw WindowsSetupError.missingEdition
      }
      var start = [String: Data]()
      var setup = [String: Data]()
      var choices: Data?
      var seenNames = Set<String>()
      var total = 0
      for member in archive.members where !member.isDirectory && member.name.hasPrefix("windows/") {
        guard NativeESPPayloadPlan.safeFATPath(member.name),
          member.sizeBytes <= Self.maximumFileBytes
        else { throw WindowsSetupError.invalidPayload }
        let canonical = member.name.precomposedStringWithCanonicalMapping.lowercased()
        guard !seenNames.contains(canonical),
          !seenNames.contains(where: {
            canonical.hasPrefix($0 + "/") || $0.hasPrefix(canonical + "/")
          })
        else { throw WindowsSetupError.invalidPayload }
        seenNames.insert(canonical)
        total += member.sizeBytes
        guard total <= Self.maximumFilesBytes else { throw WindowsSetupError.invalidPayload }
        // Graphics drivers are larger than the archive reads in one piece.
        var content = Data(capacity: member.sizeBytes)
        try await archive.stream(
          member, maximumBytes: Self.maximumFileBytes,
          maximumCompressedBytes: Self.maximumFileBytes + 65536
        ) { content.append($0) }
        if member.name == Self.startChoices {
          choices = content
        } else if member.name.hasPrefix(WindowsSetupContract.startFolder) {
          start[String(member.name.dropFirst(WindowsSetupContract.startFolder.count))] = content
        } else if member.name.hasPrefix(WindowsSetupContract.setupFolder) {
          setup[String(member.name.dropFirst(WindowsSetupContract.setupFolder.count))] = content
        } else {
          throw WindowsSetupError.invalidPayload
        }
      }
      let halextKeys = start.keys.filter { $0.hasPrefix(Self.halextFolder) }
      let pepKeys = start.keys.filter { $0.hasPrefix(Self.pepFolder) }
      guard let choices, !choices.isEmpty,
        Self.requiredStartFiles.allSatisfy({ start[$0]?.isEmpty == false }),
        Self.requiredSetupFiles.allSatisfy({ setup[$0]?.isEmpty == false }),
        start.keys.contains(where: {
          $0.hasPrefix(Self.storageFolder) && $0.lowercased().hasSuffix(".inf")
        }),
        halextKeys.isEmpty
          || halextKeys.contains(where: {
            let lower = $0.lowercased()
            return lower.hasSuffix(".inf") || lower.hasSuffix(".dll")
          }),
        pepKeys.isEmpty
          || (pepKeys.contains(where: { $0.lowercased().hasSuffix(".inf") })
            && pepKeys.contains(where: { $0.lowercased().hasSuffix(".sys") }))
      else { throw WindowsSetupError.invalidPayload }
      self.contract = contract
      self.edition = edition
      self.start = start
      self.setup = setup
      self.choices = choices
    }

    /// Files injected into Microsoft's `boot.wim` setup image: `X:\aurora\...`
    /// (including required `storage/` and optional `halext/` and `pep/` driver
    /// files) plus `X:\Windows\System32\winpeshl.ini`.
    func bootImageAdditions() -> [String: Data] {
      var additions = [String: Data]()
      for (path, content) in start where path != "winpeshl.ini" {
        additions["aurora/" + path] = content
      }
      additions["Windows/System32/winpeshl.ini"] = start["winpeshl.ini"]!
      return additions
    }

    /// The partition's files, on a volume of exactly `bytes`. Setup writes to
    /// the Windows partition named here and to no other.
    func volume(
      disc: URL, bytes: UInt64, offset: UInt64, setupPartition: String, windowsPartition: String,
      espPartition: String? = nil
    ) throws -> FAT32Volume {
      if let espPartition, UUID(uuidString: espPartition) == nil {
        throw NativeRawImageError.invalidTarget
      }
      let image: WindowsImage
      let installer: WindowsImage
      do {
        image = try WindowsImage(url: disc.appendingPathComponent("sources/install.wim"))
        installer = try WindowsImage(url: disc.appendingPathComponent("sources/boot.wim"))
      } catch {
        throw WindowsSetupError.unreadableImage
      }
      guard edition <= image.imageCount else { throw WindowsSetupError.missingEdition }
      let additions = bootImageAdditions()
      func file(_ path: String) throws -> WindowsMediaFile {
        do { return try WindowsMediaFile(contentsOf: disc.appendingPathComponent(path)) } catch {
          throw WindowsSetupError.unreadableImage
        }
      }
      let manager = try file("efi/boot/bootaa64.efi")
      var files = [
        FAT32Volume.File(path: "EFI/BOOT/BOOTAA64.EFI", content: manager),
        .init(path: "EFI/Microsoft/Boot/bootmgfw.efi", content: manager),
        .init(path: "EFI/Microsoft/Boot/BCD", content: .init(choices)),
        .init(path: "boot/boot.sdi", content: try file("boot/boot.sdi")),
        .init(
          path: "sources/boot.wim",
          content: try installer.adding(additions, toImage: contract.setupImageIndex)),
        .init(
          path: "aurora/target.cmd",
          content: .init(
            Self.target(
              setupPartition: setupPartition, windowsPartition: windowsPartition,
              edition: edition, espPartition: espPartition))),
      ]
      for (index, part) in try image.split(maximumBytes: Self.partBytes).enumerated() {
        files.append(
          .init(path: "sources/install\(index == 0 ? "" : String(index + 1)).swm", content: part))
      }
      for (path, content) in setup.sorted(by: { $0.key < $1.key }) {
        files.append(.init(path: "aurora/windows/" + path, content: .init(content)))
      }
      guard offset / 4096 <= UInt64(UInt32.max) else { throw FAT32VolumeError.invalidSize }
      return try FAT32Volume(
        files: files, label: Self.label,
        volumeID: UInt32(setupPartition.prefix(8), radix: 16) ?? 0, volumeBytes: bytes,
        hiddenSectors: UInt32(offset / 4096))
    }

    /// Windows names a volume by its partition's ID.
    static func target(
      setupPartition: String, windowsPartition: String, edition: Int,
      espPartition: String? = nil
    ) -> Data {
      func volume(_ partition: String) -> String {
        #"\\?\Volume{"# + partition.lowercased() + #"}\"#
      }
      var lines = [
        "set AURORA_SETUP_VOLUME=" + volume(setupPartition),
        "set AURORA_WINDOWS_VOLUME=" + volume(windowsPartition),
        "set AURORA_WINDOWS_INDEX=\(edition)",
      ]
      if let espPartition, UUID(uuidString: espPartition) != nil {
        lines.append("set AURORA_ESP_VOLUME=" + volume(espPartition))
      }
      lines.append("")
      return Data(lines.joined(separator: "\r\n").utf8)
    }
  }

  /// Setup's partition as the helper writes it.
  struct NativeWindowsSetup {
    /// Placeholders for the check made before any partition exists.
    private static let unassigned = "00000000-0000-0000-0000-000000000000"

    let media: WindowsSetupMedia
    let image: URL

    /// Nil for a release that doesn't install Windows.
    static func prepare(
      package: ImportedEngineHandoffPackage, metadata: Data, archive: IPSWArchive, owner: uid_t
    ) async throws -> Self? {
      guard let contract = try WindowsSetupContract(metadata: metadata) else {
        guard package.windowsImageURL == nil, package.windowsEdition == nil else {
          throw WindowsSetupError.invalidPayload
        }
        return nil
      }
      // The package importer hashed the file against this digest.
      guard let image = package.windowsImageURL, let edition = package.windowsEdition,
        try EngineHandoffPackageImporter().windowsImageDigest(package, owner: owner)
          == contract.imageDigest
      else { throw WindowsSetupError.differentImage }
      return Self(
        media: try await WindowsSetupMedia(contract: contract, edition: edition, archive: archive),
        image: image)
    }

    /// Lays out the whole partition without writing it, so a file that
    /// doesn't fit or can't be read stops the installation while the disk is
    /// as it was.
    func check(partitionBytes: UInt64) throws {
      try WindowsDiscImage.withContents(image) { disc in
        _ = try media.volume(
          disc: disc, bytes: partitionBytes, offset: 0, setupPartition: Self.unassigned,
          windowsPartition: Self.unassigned, espPartition: Self.unassigned)
      }
    }

    private final class Output: WindowsMediaOutput {
      let descriptor: Int32
      let platform: NativeRawImagePlatform
      init(descriptor: Int32, platform: NativeRawImagePlatform) {
        self.descriptor = descriptor
        self.platform = platform
      }
      func write(_ data: Data, at offset: UInt64) throws {
        try Task.checkCancellation()
        try platform.writeChunk(descriptor, data, offset)
      }
    }

    /// Writes the partition and reads it back.
    func write(
      to partition: RemovalPartition, windows: RemovalPartition,
      esp: RemovalPartition? = nil,
      platform: NativePayloadImagePlatform, verify: (RemovalPartition) throws -> Void
    ) throws -> NativeRawImageReceipt {
      guard partition.type == NativePartitionType.efi.reportedName,
        windows.type == NativePartitionType.windows.reportedName,
        partition.uuid.lowercased() != windows.uuid.lowercased()
      else { throw NativeRawImageError.invalidTarget }
      if let esp {
        guard esp.type == NativePartitionType.efi.reportedName,
          UUID(uuidString: esp.uuid) != nil,
          esp.uuid.lowercased() != partition.uuid.lowercased(),
          esp.uuid.lowercased() != windows.uuid.lowercased()
        else { throw NativeRawImageError.invalidTarget }
      }
      let written = try WindowsDiscImage.withContents(image) { disc in
        let volume = try media.volume(
          disc: disc, bytes: partition.size, offset: partition.offset,
          setupPartition: partition.uuid, windowsPartition: windows.uuid,
          espPartition: esp?.uuid)
        try verify(partition)
        let descriptor = try platform.writer.openTarget(partition)
        defer { close(descriptor) }
        try verify(partition)
        try volume.write(to: Output(descriptor: descriptor, platform: platform.writer))
        try platform.writer.flush(descriptor)
        return volume.writtenBytes
      }
      try verify(partition)
      let digest = try platform.digest(partition.identifier, written)
      try verify(partition)
      return NativeRawImageReceipt(
        partitionIdentifier: partition.identifier, partitionUUID: partition.uuid.lowercased(),
        partitionSizeBytes: partition.size, installedBytes: written, contentSHA256: digest,
        verification: "source-sha256-write-flushed-v1")
    }
  }

  extension WindowsSetupContract {
    /// Headroom reserved in `ExecuteWindow.auraSlot` for the appended `winmu=...`
    /// Stage 2 configuration line. Matches `NativeESPFilesExecution.checkMember`.
    static let stage2ConfigurationHeadroom: UInt64 = 256

    /// What the startup partition holds for a payload's file: Stage 2 also
    /// says where Windows' firmware is, on this very partition.
    static func startupContent(
      _ bytes: Data, at path: String, espUUID: String, contract: WindowsSetupContract?
    ) throws -> Data {
      guard contract != nil,
        [AuraStage1Format.standardStage2Path, AuraStage1Format.confinedStage2Path].contains(path)
      else { return bytes }
      // Stage 2 ends with this marker when nothing has been added to it.
      guard bytes.suffix(8) == Data("STACKBOT".utf8), UUID(uuidString: espUUID) != nil else {
        throw NativeBootChainError.missingStage2
      }
      let configured = bytes + startLine(espUUID: espUUID)
      if path == AuraStage1Format.confinedStage2Path,
        UInt64(configured.count) > ExecuteWindow.auraSlot
      {
        throw NativeBootChainError.confinedStage2TooLarge
      }
      return configured
    }
  }
#endif
