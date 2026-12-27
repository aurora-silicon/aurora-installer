#if os(macOS)
  import AuroraFirmware
  import AuroraWindowsMedia
  import Foundation

  /// Runs the Windows part of an installation against files instead of a
  /// disk: the same payload checks, the same disc image check and the same
  /// partition, written to an ordinary file. Development only; see
  /// tools/windows-payload/test-e2e.sh.
  package enum WindowsSetupCheck {
    private final class FileOutput: WindowsMediaOutput {
      let handle: FileHandle
      init(_ handle: FileHandle) { self.handle = handle }
      func write(_ data: Data, at offset: UInt64) throws {
        guard offset % 4096 == 0, data.count % 4096 == 0 else {
          // A raw disk would refuse it.
          throw NativeRawImageError.invalidImage
        }
        try handle.seek(toOffset: offset)
        try handle.write(contentsOf: data)
      }
    }

    package struct Request {
      package var payload: URL
      package var metadata: URL
      package var image: URL
      package var edition: Int
      package var output: URL
      package var offset: UInt64
      package var setupPartition: String
      package var windowsPartition: String
      package var espPartition: String?

      package init(
        payload: URL, metadata: URL, image: URL, edition: Int, output: URL, offset: UInt64,
        setupPartition: String, windowsPartition: String, espPartition: String? = nil
      ) {
        self.payload = payload
        self.metadata = metadata
        self.image = image
        self.edition = edition
        self.output = output
        self.offset = offset
        self.setupPartition = setupPartition
        self.windowsPartition = windowsPartition
        self.espPartition = espPartition
      }
    }

    /// The setup partition's size in the metadata.
    package static func setupBytes(metadata: URL) throws -> UInt64 {
      let template = try NativePayloadPreflight.target(Data(contentsOf: metadata))
      guard let rows = template["partitions"] as? [[String: Any]], rows.count == 3,
        let size = rows[1]["size"] as? String
      else { throw NativePayloadPreflightError.invalidPartitions }
      return try NativeInspectionMath.alignUp(NativeInstallationMetadata.bytes(size))
    }

    package static func run(_ request: Request) async throws {
      let metadata = try Data(contentsOf: request.metadata)
      let archive = try await IPSWArchive.open(
        NativePayloadRangeReader(request.payload, owner: geteuid()))
      try await NativePayloadPreflight.validate(
        metadata: metadata, payloadName: request.payload.lastPathComponent, archive: archive)
      guard let contract = try WindowsSetupContract(metadata: metadata) else {
        throw WindowsSetupContractError.invalidMetadata
      }
      try WindowsDiscImage.verify(request.image, contract: contract)
      let media = try await WindowsSetupMedia(
        contract: contract, edition: request.edition, archive: archive)
      let bytes = try setupBytes(metadata: request.metadata)
      guard FileManager.default.createFile(atPath: request.output.path, contents: nil) else {
        throw CocoaError(.fileWriteUnknown)
      }
      let handle = try FileHandle(forWritingTo: request.output)
      defer { try? handle.close() }
      try handle.truncate(atOffset: bytes)
      // Beside the output, so a read-only download folder works.
      let link = request.output.deletingLastPathComponent()
        .appendingPathComponent(".windows-check-" + UUID().uuidString + ".iso")
      try FileManager.default.createSymbolicLink(at: link, withDestinationURL: request.image)
      defer { try? FileManager.default.removeItem(at: link) }
      try WindowsDiscImage.withContents(link) { disc in
        try media.volume(
          disc: disc, bytes: bytes, offset: request.offset,
          setupPartition: request.setupPartition, windowsPartition: request.windowsPartition,
          espPartition: request.espPartition
        ).write(to: FileOutput(handle))
      }
    }
  }
#endif
