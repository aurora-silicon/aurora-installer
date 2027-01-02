#if os(macOS)
  import AuroraFirmware
  import CryptoKit
  import Darwin
  import Foundation

  protocol NativePayloadImagesExecuting: Sendable {
    func prepare(
      journal: URL, authorization: MachineOwnerAuthorization,
      sourceBootstrap: NativeSourceBootstrap) async throws
  }
  protocol NativePayloadImagesPreparing: Sendable {
    func preflight(_ package: ImportedEngineHandoffPackage) async throws
      -> any NativePayloadImagesExecuting
  }

  /// Mounts an opt-in APFS root volume at a private `nobrowse` mountpoint so
  /// `root.img` can be staged sparsely into `.aurora-stage/root.img`, then
  /// unmounts it cleanly.
  struct NativeAPFSStagePlatform: Sendable {
    var mountVolume:
      @Sendable (RemovalVolume, Bool, MachineOwnerAuthorization) throws -> (
        mountPoint: URL, unmount: @Sendable () throws -> Void
      )

    static var live: Self {
      Self(mountVolume: { volume, encrypted, authorization in
        let rootDir = FileManager.default.temporaryDirectory.appendingPathComponent(
          "aurora-apfs-stage-\(UUID().uuidString.lowercased())", isDirectory: true)
        try FileManager.default.createDirectory(
          at: rootDir, withIntermediateDirectories: true,
          attributes: [.posixPermissions: 0o700])
        @Sendable func runDiskutil(_ args: [String], stdin: Data? = nil) throws {
          let process = Process()
          process.executableURL = URL(fileURLWithPath: "/usr/sbin/diskutil")
          process.arguments = args
          process.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LC_ALL": "C"]
          let inPipe: Pipe?
          if let stdin {
            let p = Pipe()
            try p.fileHandleForWriting.write(contentsOf: stdin)
            try p.fileHandleForWriting.close()
            process.standardInput = p.fileHandleForReading
            inPipe = p
          } else {
            process.standardInput = FileHandle.nullDevice
            inPipe = nil
          }
          defer { try? inPipe?.fileHandleForReading.close() }
          let outPipe = Pipe()
          let errPipe = Pipe()
          process.standardOutput = outPipe
          process.standardError = errPipe
          let output = BoundedStandardErrorCollector(limit: 4_096)
          let errors = BoundedStandardErrorCollector(limit: 16_384)
          try output.start(reading: outPipe.fileHandleForReading)
          defer { output.cancel() }
          try errors.start(reading: errPipe.fileHandleForReading)
          defer { errors.cancel() }
          let exited = DispatchSemaphore(value: 0)
          process.terminationHandler = { _ in exited.signal() }
          try Task.checkCancellation()
          let change = DiskLayoutCache.shared.starting("/usr/sbin/diskutil", args)
          defer { change?.finish() }
          let log = InstallerProcessLog.begin(
            "/usr/sbin/diskutil", args, secrets: [authorization.password])
          do { try process.run() } catch {
            log?.failed("Couldn't start")
            throw error
          }
          let deadline = DispatchTime.now() + .seconds(300)
          while exited.wait(timeout: .now() + .milliseconds(50)) == .timedOut {
            if Task.isCancelled || DispatchTime.now() >= deadline {
              if process.isRunning { process.terminate() }
              if exited.wait(timeout: .now() + .seconds(5)) == .timedOut, process.isRunning {
                kill(process.processIdentifier, SIGKILL)
                _ = exited.wait(timeout: .now() + .seconds(2))
              }
              log?.failed(Task.isCancelled ? "Stopped when the task was cancelled" : "Stopped")
              try Task.checkCancellation()
              throw NativeRawImageError.writeFailed
            }
          }
          let failed = process.terminationReason != .exit || process.terminationStatus != 0
          let captured = failed ? errors.finish() : (data: Data(), truncated: false)
          log?.end(process, standardError: captured.data, truncated: captured.truncated)
          guard !failed else { throw NativeRawImageError.writeFailed }
        }
        do {
          do {
            try runDiskutil(["mount", "nobrowse", "-mountPoint", rootDir.path, volume.identifier])
          } catch {
            guard encrypted else { throw error }
            var pass = authorization.password
            pass.append(0x0A)
            try runDiskutil(
              ["apfs", "unlockVolume", volume.identifier, "-stdinpassphrase", "-nomount"],
              stdin: pass)
            try runDiskutil(["mount", "nobrowse", "-mountPoint", rootDir.path, volume.identifier])
          }
        } catch {
          _ = Darwin.rmdir(rootDir.path)
          throw error
        }
        return (
          mountPoint: rootDir,
          unmount: {
            try runDiskutil(["unmount", volume.identifier])
            _ = Darwin.rmdir(rootDir.path)
          }
        )
      })
    }
  }

  /// Streams `root.img` sparsely into `<mountPoint>/.aurora-stage/root.img`
  /// while computing the full SHA-256 of the uncompressed image.
  enum NativeAPFSStageWriter {
    static let verificationMethod = "apfs-staged-sha256-v1"
    static let stageDirName = ".aurora-stage"
    static let stageFileName = "root.img"
    static let markerFileName = ".aurora-apfs-root"
    private static let sparseQuantum = 65_536

    private static func isAllZero(_ slice: UnsafeRawBufferPointer) -> Bool {
      let wordCount = slice.count / MemoryLayout<UInt64>.size
      let words = slice.bindMemory(to: UInt64.self)
      for i in 0..<wordCount {
        if words[i] != 0 { return false }
      }
      for i in (wordCount * MemoryLayout<UInt64>.size)..<slice.count {
        if slice[i] != 0 { return false }
      }
      return true
    }

    private static func writeSparse(_ fd: Int32, _ data: Data, at baseOffset: UInt64) throws {
      try data.withUnsafeBytes { raw in
        var cursor = 0
        while cursor < raw.count {
          let end = min(cursor + sparseQuantum, raw.count)
          let sub = UnsafeRawBufferPointer(rebasing: raw[cursor..<end])
          if !isAllZero(sub) {
            var written = 0
            while written < sub.count {
              try Task.checkCancellation()
              let n = pwrite(
                fd, sub.baseAddress!.advanced(by: written), sub.count - written,
                off_t(baseOffset) + off_t(cursor) + off_t(written))
              if n < 0 && errno == EINTR { continue }
              guard n > 0, n <= sub.count - written else {
                throw NativeRawImageError.writeFailed
              }
              written += n
            }
          }
          cursor = end
        }
      }
    }

    static func write(
      archive: IPSWArchive, member: IPSWArchiveMember,
      partition: RemovalPartition, mountPoint: URL,
      verify: @Sendable (RemovalPartition) throws -> Void
    ) async throws -> NativeRawImageReceipt {
      guard member.name == "root.img", !member.isDirectory,
        member.sizeBytes > 0, member.sizeBytes % 4096 == 0,
        UInt64(member.sizeBytes) <= partition.size
      else { throw NativeRawImageError.invalidImage }
      try Task.checkCancellation()
      try verify(partition)
      let stageDir = mountPoint.appendingPathComponent(stageDirName, isDirectory: true)
      try FileManager.default.createDirectory(
        at: stageDir, withIntermediateDirectories: true,
        attributes: [.posixPermissions: 0o700])
      let finalURL = stageDir.appendingPathComponent(stageFileName)
      let tmpURL = stageDir.appendingPathComponent(stageFileName + ".tmp")
      _ = Darwin.unlink(tmpURL.path)
      let fd = Darwin.open(
        tmpURL.path, O_CREAT | O_EXCL | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
      guard fd >= 0 else { throw NativeRawImageError.writeFailed }
      var removeTmp = true
      defer {
        Darwin.close(fd)
        if removeTmp { _ = Darwin.unlink(tmpURL.path) }
      }
      guard ftruncate(fd, off_t(member.sizeBytes)) == 0 else {
        throw NativeRawImageError.writeFailed
      }
      final class StageSink: @unchecked Sendable {
        var offset: UInt64 = 0
        let expected: UInt64
        let fd: Int32
        init(expected: UInt64, fd: Int32) {
          self.expected = expected
          self.fd = fd
        }
        func append(_ chunk: Data) throws {
          guard !chunk.isEmpty, UInt64(chunk.count) <= expected - offset else {
            throw NativeRawImageError.invalidImage
          }
          try NativeAPFSStageWriter.writeSparse(fd, chunk, at: offset)
          offset += UInt64(chunk.count)
        }
      }
      let sink = StageSink(expected: UInt64(member.sizeBytes), fd: fd)
      let digest = try await archive.streamPipelined(
        member, maximumBytes: member.sizeBytes,
        maximumCompressedBytes: member.compressedSize
      ) { chunk in
        try sink.append(chunk)
      }
      guard sink.offset == UInt64(member.sizeBytes) else {
        throw NativeRawImageError.invalidImage
      }
      if fcntl(fd, F_FULLFSYNC) != 0 && fsync(fd) != 0 {
        throw NativeRawImageError.flushFailed
      }
      guard Darwin.rename(tmpURL.path, finalURL.path) == 0 else {
        throw NativeRawImageError.writeFailed
      }
      removeTmp = false
      let markerURL = mountPoint.appendingPathComponent(markerFileName)
      try Data("aurora-apfs-v1\n".utf8).write(to: markerURL, options: .atomic)
      try verify(partition)
      return NativeRawImageReceipt(
        partitionIdentifier: partition.identifier,
        partitionUUID: partition.uuid.lowercased(),
        partitionSizeBytes: partition.size,
        installedBytes: UInt64(member.sizeBytes),
        contentSHA256: digest,
        verification: verificationMethod)
    }

    static func digestStaged(at mountPoint: URL, expectedBytes: UInt64) throws -> String {
      let fileURL =
        mountPoint
        .appendingPathComponent(stageDirName, isDirectory: true)
        .appendingPathComponent(stageFileName)
      let fd = Darwin.open(fileURL.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
      guard fd >= 0 else { throw NativeHandoffValidationError.changedContent }
      defer { Darwin.close(fd) }
      var info = stat()
      guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
        UInt64(info.st_size) == expectedBytes
      else { throw NativeHandoffValidationError.changedContent }
      var hasher = SHA256()
      var buffer = [UInt8](repeating: 0, count: 1 << 20)
      var remaining = expectedBytes
      while remaining > 0 {
        let want = Int(min(UInt64(buffer.count), remaining))
        let n = Darwin.read(fd, &buffer, want)
        if n < 0 && errno == EINTR { continue }
        guard n > 0 else { throw NativeHandoffValidationError.changedContent }
        hasher.update(data: buffer[0..<n])
        remaining -= UInt64(n)
      }
      return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
  }

  struct NativePayloadImagePlatform: Sendable {
    var disks: NativeAPFSPlatform = .live
    var writer: NativeRawImagePlatform = .live
    var digest: @Sendable (String, UInt64) throws -> String = NativeHandoffRawReader.digest
    var apfsStage: NativeAPFSStagePlatform = .live
  }

  struct NativePayloadImagesPreparer: NativePayloadImagesPreparing {
    var owner: uid_t = 0
    var platform = NativePayloadImagePlatform()
    func preflight(_ package: ImportedEngineHandoffPackage) async throws
      -> any NativePayloadImagesExecuting
    {
      let approved = try EngineHandoffPackageImporter().executionPlan(package, owner: owner)
      let archive = try await IPSWArchive.open(
        NativePayloadRangeReader(package.payloadURL, owner: owner))
      let names = ["boot.img", "root.img"]
      let members = try names.map { name in
        let found = archive.members.filter { $0.name == name && !$0.isDirectory }
        guard found.count == 1, found[0].sizeBytes > 0, found[0].sizeBytes % 4096 == 0 else {
          throw NativeRawImageError.invalidImage
        }
        return found[0]
      }
      return NativePayloadImagesExecution(
        package: package, approved: approved,
        archive: archive, members: members, owner: owner, platform: platform)
    }
  }

  struct NativePayloadImagesExecution: NativePayloadImagesExecuting {
    let package: ImportedEngineHandoffPackage
    let approved: ValidatedEnginePlan
    let archive: IPSWArchive
    let members: [IPSWArchiveMember]
    let owner: uid_t
    let platform: NativePayloadImagePlatform

    func prepare(
      journal: URL, authorization: MachineOwnerAuthorization,
      sourceBootstrap: NativeSourceBootstrap
    ) async throws {
      let file = try NativeInstallJournalFile(url: journal, package: package, owner: owner)
      let transcript = try AppleInstallerTrustCore().validateEngineTranscript(file.readJournal())
      guard transcript.plan == approved else { throw NativeOSPartitionError.changedLayout }
      if transcript.checkpoints.contains(where: { $0.identifier == "stub-and-esp-installed" }) {
        return
      }
      guard transcript.checkpoints.map(\.identifier) == ["apfs-target-prepared"],
        try file.diskPreparationCanResume(),
        members.map(\.name) == ["boot.img", "root.img"]
      else { throw NativeOSPartitionError.changedLayout }
      let receipt = try JSONDecoder().decode(
        NativeOSPartitionsExecution.Receipt.self,
        from: file.readEvidence("native-os-partitions"))
      let baseline = try platform.disks.snapshot()
      _ = try NativeDiskInventory.extents(baseline)
      var recordedLayout = try JSONDecoder().decode(
        RemovalSnapshot.self,
        from: file.readEvidence("native-os-partition-baseline"))
      recordedLayout.partitions.append(contentsOf: receipt.partitions)
      recordedLayout.partitions.sort { $0.offset < $1.offset }
      if let apfsContainer = receipt.apfsRootContainer {
        recordedLayout.containers.append(apfsContainer)
      }
      guard receipt.plan == approved.planDigest, receipt.partitions.count == 3,
        receipt.layout.parts.count == 3,
        NativeESPLabelAdmission.matches(
          baseline, recorded: recordedLayout,
          espUUID: receipt.partitions[0].uuid, label: receipt.layout.parts[0].fatLabel,
          stubStoreUUID: receipt.stubUUID)
      else { throw NativeOSPartitionError.changedLayout }
      let end = try NativeInspectionMath.add(approved.offsetBytes, approved.lengthBytes)
      guard baseline.disk == approved.storeIdentifier,
        let stub = baseline.partitions.first(where: { $0.uuid == receipt.stubUUID }),
        stub.type == "Apple_APFS", stub.offset == approved.offsetBytes
      else { throw NativeOSPartitionError.changedLayout }
      var offset = stub.end
      var liveParts = [RemovalPartition]()
      for (index, saved) in receipt.partitions.enumerated() {
        let expectedType =
          index == 0
          ? "EFI"
          : (index == 2 && receipt.apfsRoot != nil ? "Apple_APFS" : "Linux Filesystem")
        guard let live = baseline.partitions.first(where: { $0.uuid == saved.uuid }),
          NativeESPLabelAdmission.matches(
            live, saved: saved, label: receipt.layout.parts[index].fatLabel),
          live.offset == offset, live.size == receipt.layout.parts[index].bytes,
          live.type == expectedType, live.end <= end
        else { throw NativeOSPartitionError.changedLayout }
        liveParts.append(live)
        offset = live.end
      }
      guard offset == end else { throw NativeOSPartitionError.changedLayout }
      // The owner is resolved from the baseline, which `verify` reads again
      // before each image is checked or written.
      try platform.disks.verifySourceOwner(package, authorization, sourceBootstrap, baseline)
      let verify: @Sendable (RemovalPartition) throws -> Void = { partition in
        // Read from diskutil: an image is written to the partition next.
        guard
          NativeUpdateVolumeAdmission.matches(
            try DiskLayoutCache.fresh { try self.platform.disks.snapshot() },
            recorded: baseline, stubStoreUUID: receipt.stubUUID)
        else {
          throw NativeOSPartitionError.changedLayout
        }
        try self.platform.disks.verifyPartition(partition, baseline.disk)
      }
      for (member, partition) in zip(members, liveParts.dropFirst()) {
        let name = "native-image-" + String(member.name.dropLast(4))
        let isAPFSRootStage = member.name == "root.img" && receipt.apfsRoot != nil
        let identity: NativeRawImageReceipt
        if isAPFSRootStage, let apfsRoot = receipt.apfsRoot {
          guard
            let rootContainer = baseline.containers.first(where: {
              $0.storeUUID == partition.uuid && $0.uuid == apfsRoot.containerUUID
            }),
            let rootVolume = rootContainer.volumes.first(where: {
              $0.uuid.lowercased() == apfsRoot.volumeUUID.lowercased()
            })
          else { throw NativeOSPartitionError.changedLayout }
          let mounted = try platform.apfsStage.mountVolume(
            rootVolume, apfsRoot.encrypted, authorization)
          var unmounted = false
          defer {
            if !unmounted { try? mounted.unmount() }
          }
          if try file.containsEvidence(name) {
            identity = try JSONDecoder().decode(
              NativeRawImageReceipt.self, from: file.readEvidence(name))
            guard identity.partitionUUID == partition.uuid.lowercased(),
              identity.partitionSizeBytes == partition.size,
              identity.installedBytes == UInt64(member.sizeBytes),
              identity.verification == NativeAPFSStageWriter.verificationMethod
            else { throw NativeRawImageError.invalidTarget }
            try verify(partition)
            guard
              try NativeAPFSStageWriter.digestStaged(
                at: mounted.mountPoint, expectedBytes: identity.installedBytes)
                == identity.contentSHA256
            else {
              throw NativeHandoffValidationError.changedContent
            }
            try verify(partition)
          } else {
            identity = try await InstallerPerformance.measuring(
              "payload_image_write", bytes: UInt64(member.sizeBytes)
            ) {
              try await NativeAPFSStageWriter.write(
                archive: archive, member: member,
                partition: partition, mountPoint: mounted.mountPoint, verify: verify)
            }
            try file.publishEvidence(encode(identity), identifier: name)
          }
          try mounted.unmount()
          unmounted = true
        } else if try file.containsEvidence(name) {
          identity = try JSONDecoder().decode(
            NativeRawImageReceipt.self, from: file.readEvidence(name))
          guard identity.partitionUUID == partition.uuid.lowercased(),
            identity.partitionSizeBytes == partition.size,
            identity.installedBytes == UInt64(member.sizeBytes),
            identity.verification == "source-sha256-write-flushed-v1"
          else { throw NativeRawImageError.invalidTarget }
          try verify(partition)
          guard
            try platform.digest(partition.identifier, identity.installedBytes)
              == identity.contentSHA256
          else {
            throw NativeHandoffValidationError.changedContent
          }
          try verify(partition)
        } else {
          identity = try await InstallerPerformance.measuring(
            "payload_image_write", bytes: UInt64(member.sizeBytes)
          ) {
            try await NativeRawImageWriter.write(
              archive: archive, member: member,
              partition: partition, platform: platform.writer, verify: verify)
          }
          try file.publishEvidence(encode(identity), identifier: name)
        }
      }
    }

    private func encode<T: Encodable>(_ value: T) throws -> Data {
      let encoder = JSONEncoder()
      encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
      return try encoder.encode(value)
    }
  }
#endif
