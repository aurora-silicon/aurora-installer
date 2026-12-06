#if os(macOS)
  import AuroraFirmware
  import CoreFoundation
  import Darwin
  import Foundation

  enum NativeAPFSError: Error, Equatable {
    case invalidPlan, changedLayout, changedTarget, ambiguousMutation, invalidLabel
  }

  /// Parses `diskutil apfs resizeContainer` standard output lines into short,
  /// plain-language status updates and drops consecutive duplicates.
  public struct APFSResizeProgressParser: Sendable {
    private enum Phase: Sendable {
      case idle
      case verifying
      case shrinking
      case updatingPartitionMap
      case finished
    }

    private var phase: Phase = .idle
    private var lastStatus: String?
    private var highestShrinkPercent: Int?

    public init() {}

    /// Consumes one output line (or a `\r`-delimited progress rewrite) and
    /// returns the new human-readable status string when it changes.
    public mutating func parse(_ line: String) -> String? {
      var latest: String?
      for segment in line.split(whereSeparator: { $0 == "\r" || $0 == "\n" }) {
        let trimmed = segment.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, let status = parseLine(trimmed) else { continue }
        if status != lastStatus {
          lastStatus = status
          latest = status
        }
      }
      return latest
    }

    private mutating func parseLine(_ line: String) -> String? {
      if let percent = Self.progressBarPercent(line) {
        if phase == .verifying {
          return percent > 0
            ? "Checking macOS container (\(percent)%)…" : "Checking macOS container…"
        }
        phase = .shrinking
        if let highest = highestShrinkPercent, percent < highest {
          return nil
        }
        if percent > 0 {
          highestShrinkPercent = percent
          return "Shrinking macOS container (\(percent)%)…"
        }
        return highestShrinkPercent == nil ? "Shrinking macOS container…" : nil
      }

      if line.hasPrefix("Started APFS operation") {
        return "Preparing to resize macOS container…"
      }
      if line.hasPrefix("Aligning shrink delta") || line.hasPrefix("Determined the minimum size") {
        return "Aligning container size…"
      }
      if line.hasPrefix("Verifying the startup volume")
        || line.hasPrefix("Verifying storage system")
        || line.hasPrefix("Verifying allocated space")
        || line.hasPrefix("Performing fsck_apfs")
        || line.hasPrefix("Checking the ")
        || line.hasPrefix("Checking volume")
      {
        phase = .verifying
        return "Checking macOS container…"
      }
      if line.hasPrefix("Shrinking APFS Physical Store")
        || line.hasPrefix("Shrinking APFS data structures")
        || line.hasPrefix("Shrinking APFS Container")
      {
        phase = .shrinking
        return highestShrinkPercent == nil ? "Shrinking macOS container…" : nil
      }
      if line.hasPrefix("Modifying partition map") {
        phase = .updatingPartitionMap
        return "Updating partition map…"
      }
      if line.hasPrefix("Finished APFS operation") {
        phase = .finished
        return "Finished resizing macOS container"
      }
      return nil
    }

    private static func progressBarPercent(_ line: String) -> Int? {
      guard line.hasPrefix("["), line.hasSuffix("]"), line.contains("%") else { return nil }
      var highest: Int?
      var index = line.startIndex
      while index < line.endIndex {
        guard line[index].isASCII, line[index].isNumber else {
          index = line.index(after: index)
          continue
        }
        let start = index
        while index < line.endIndex, line[index].isASCII, line[index].isNumber {
          index = line.index(after: index)
        }
        if index < line.endIndex, line[index] == "%",
          let value = Int(line[start..<index]), (0...100).contains(value)
        {
          highest = max(highest ?? 0, value)
        }
      }
      return highest
    }
  }

  private final class LockedAPFSResizeProgressParser: @unchecked Sendable {
    private let lock = NSLock()
    private var parser = APFSResizeProgressParser()

    func parse(_ line: String) -> String? {
      lock.withLock { parser.parse(line) }
    }
  }

  /// Right before the resize, macOS can no longer give up the size the person
  /// approved. The layout is the approved one; macOS's own minimum grew.
  public struct ApprovedSpaceShortfall: Error, Equatable, Sendable {
    public let approvedBytes: UInt64
    /// What macOS can give up now.
    public let availableBytes: UInt64
    /// How far APFS's preferred minimum is above macOS's used space and the
    /// installer's reserve; see `NativeDiskInventory.preferredMinimumExcess`.
    public let snapshotHeldBytes: UInt64

    /// Above this, snapshots are named as the likely cause.
    public static let snapshotThresholdBytes: UInt64 = 16_000_000_000

    public init(approvedBytes: UInt64, availableBytes: UInt64, snapshotHeldBytes: UInt64) {
      self.approvedBytes = approvedBytes
      self.availableBytes = availableBytes
      self.snapshotHeldBytes = snapshotHeldBytes
    }

    static let summaryPrefix = "macOS can now give up "
    static let snapshotSentence =
      " APFS snapshots, such as local Time Machine snapshots, hold about "

    /// At most two printable-ASCII sentences, under the notice limit. What
    /// macOS can give up rounds down and the approved size up, so the figures
    /// never read as if the plan still fit.
    public var summary: String {
      var text =
        "\(Self.summaryPrefix)\(Self.gigabytes(availableBytes, roundingUp: false)), less than "
        + "the \(Self.gigabytes(approvedBytes, roundingUp: true)) you approved."
      if snapshotHeldBytes > Self.snapshotThresholdBytes {
        text +=
          "\(Self.snapshotSentence)\(Self.gigabytes(snapshotHeldBytes, roundingUp: false)) "
          + "of what macOS keeps."
      }
      return text
    }

    /// Whether a notice summary has the shape `summary` produces.
    public static func isSummary(_ text: String) -> Bool {
      text.hasPrefix(summaryPrefix) && text.contains(" you approved.")
    }

    /// Whether such a summary names snapshots as the cause.
    public static func namesSnapshots(_ text: String) -> Bool {
      isSummary(text) && text.contains(snapshotSentence)
    }

    private static func gigabytes(_ bytes: UInt64, roundingUp: Bool) -> String {
      let unit: UInt64 = 100_000_000
      let tenths = bytes / unit + (roundingUp && bytes % unit != 0 ? 1 : 0)
      return "\(tenths / 10).\(tenths % 10) GB"
    }
  }

  struct NativeAPFSFacts: Sendable {
    let deviceIdentifier: String
    let hardware: NativeInspectionHardware
    let disk: NativeCollectedDisk
  }

  struct NativeAPFSPlatform: Sendable {
    var collect: @Sendable () throws -> NativeAPFSFacts
    var snapshot: @Sendable () throws -> RemovalSnapshot
    var verifyPartition: @Sendable (RemovalPartition, String) throws -> Void
    /// The layout, when given, is one the caller read in the same pass and
    /// reads again before it changes the disk; see `NativeSourceOwnerAdmission`.
    var verifySourceOwner:
      @Sendable (
        ImportedEngineHandoffPackage, MachineOwnerAuthorization, NativeSourceBootstrap,
        RemovalSnapshot?
      ) throws -> Void
    var command: @Sendable ([String]) throws -> Void
    var containerReference: @Sendable (RemovalPartition, RemovalContainer) throws -> String
    var streamingCommand:
      (@Sendable ([String], @escaping @Sendable (String) -> Void) throws -> Void)? = nil

    static var live: Self {
      let disks = NativeDiskCollector().disks
      return Self(
        collect: {
          let host = try AppleSiliconHostInspector().inspect()
          return NativeAPFSFacts(
            deviceIdentifier: host.identity.deviceIdentifier,
            hardware: try NativeInspectionHardware.live(),
            disk: try NativeDiskCollector().collect(host: host))
        }, snapshot: { try disks.snapshot(maximumPartitions: 4096) },
        verifyPartition: { part, disk in
          guard
            let info = try PropertyListSerialization.propertyList(
              from: disks.commands(["info", "-plist", part.identifier]), format: nil)
              as? [String: Any],
            info["DeviceIdentifier"] as? String == part.identifier,
            (info["DiskUUID"] as? String).flatMap(UUID.init(uuidString:))?.uuidString == part.uuid,
            info["ParentWholeDisk"] as? String == disk, info["Content"] as? String == part.type,
            try number(info, "PartitionMapPartitionOffset") == part.offset,
            try number(info, "Size") == part.size
          else { throw NativeAPFSError.changedLayout }
        },
        verifySourceOwner: { package, authorization, expected, layout in
          guard
            try NativeSourceOwnerAdmission().check(
              package: package, authorization: authorization, layout: layout) == expected
          else {
            throw NativeHandoffValidationError.invalidOwner
          }
        },
        command: { arguments in
          _ = try MacRemovalDiskOperator.systemRun("/usr/sbin/diskutil", arguments)
        },
        containerReference: { part, container in
          guard
            let listing = try PropertyListSerialization.propertyList(
              from: disks.commands(["apfs", "list", "-plist"]), format: nil) as? [String: Any],
            let containers = listing["Containers"] as? [[String: Any]]
          else { throw NativeStubVolumeError.changedContainer }
          let matching = containers.filter {
            ($0["APFSContainerUUID"] as? String).flatMap(UUID.init(uuidString:))?.uuidString
              == container.uuid
          }
          guard matching.count == 1, let value = matching.first,
            let stores = value["PhysicalStores"] as? [[String: Any]], stores.count == 1,
            stores[0]["DeviceIdentifier"] as? String == part.identifier,
            let reference = value["ContainerReference"] as? String,
            reference.range(of: #"^disk[0-9]+$"#, options: .regularExpression) != nil
          else { throw NativeStubVolumeError.changedContainer }
          return reference
        },
        streamingCommand: { arguments, onLine in
          _ = try MacRemovalDiskOperator.systemRun(
            "/usr/sbin/diskutil", arguments, onOutputLine: onLine)
        })
    }

    private static func number(_ object: [String: Any], _ key: String) throws -> UInt64 {
      guard let number = object[key] as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
        ["Q", "q", "I", "i", "L", "l", "S", "s", "C", "c"].contains(
          String(cString: number.objCType)),
        !number.stringValue.hasPrefix("-")
      else { throw NativeAPFSError.changedLayout }
      return number.uint64Value
    }
  }

  protocol NativeAPFSExecuting: Sendable {
    func prepareTarget(
      journal: URL, authorization: MachineOwnerAuthorization, sourceBootstrap: NativeSourceBootstrap
    ) throws

    func prepareTarget(
      journal: URL, authorization: MachineOwnerAuthorization,
      sourceBootstrap: NativeSourceBootstrap, onProgress: (@Sendable (String) -> Void)?
    ) throws
  }

  extension NativeAPFSExecuting {
    func prepareTarget(
      journal: URL, authorization: MachineOwnerAuthorization,
      sourceBootstrap: NativeSourceBootstrap, onProgress _: (@Sendable (String) -> Void)?
    ) throws {
      try prepareTarget(
        journal: journal, authorization: authorization, sourceBootstrap: sourceBootstrap)
    }
  }

  protocol NativeAPFSPreparing: Sendable {
    func preflight(_ package: ImportedEngineHandoffPackage) async throws -> (
      any NativeAPFSExecuting
    )?
  }

  struct NativeAPFSPreparer: NativeAPFSPreparing {
    let owner: uid_t
    let platform: NativeAPFSPlatform
    let firmwareFacts: @Sendable () throws -> NativeFirmwareSelection.Facts
    let admitRestore: @Sendable (URL) async throws -> Void

    init(
      owner: uid_t = 0, platform: NativeAPFSPlatform = .live,
      firmwareFacts: @escaping @Sendable () throws -> NativeFirmwareSelection.Facts = {
        try NativeFirmwareSelection.Facts.live()
      },
      admitRestore: @escaping @Sendable (URL) async throws -> Void = { url in
        _ = try await IPSWArchive.open(FullInstallerArchive.stubSource(url))
      }
    ) {
      self.owner = owner
      self.platform = platform
      self.firmwareFacts = firmwareFacts
      self.admitRestore = admitRestore
    }

    func preflight(_ package: ImportedEngineHandoffPackage) async throws -> (
      any NativeAPFSExecuting
    )? {
      // Replacement and repair retain their existing execution contracts until
      // their separate native ports; never reinterpret either as fresh space.
      guard package.installationIntent == .fresh else { return nil }
      try Task.checkCancellation()
      let plan = try EngineHandoffPackageImporter().executionPlan(package, owner: owner)
      let tree = try NativeHandoffFileTree(package.packageURL, protected: true, owner: owner)
      let bytes = try tree.read(package.metadataURL.lastPathComponent, maximum: 65536)
      guard SHA256Digest(hashing: bytes).rawValue == plan.metadataDigest else {
        throw NativeAPFSError.invalidPlan
      }
      let metadata = try NativeInstallationMetadata(data: bytes)
      let selection = try NativeFirmwareSelection.choose(
        deviceIdentifier: package.deviceIdentifier,
        facts: firmwareFacts(), metadata: metadata, policy: NativeInspectionPolicy.sealed(),
        stubOverride: package.stubOverride)
      // Preserve the early archive-opening gate that preceded APFS work in the
      // backend. This is a bounded ZIP index read, never a whole restore fetch.
      try await admitRestore(selection.sourceURL)
      try Task.checkCancellation()
      return NativeAPFSExecution(
        package: package, owner: owner, approved: plan,
        metadata: metadata, firmware: selection, platform: platform)
    }
  }

  struct NativeAPFSTargetEvidence: Codable, Equatable, Sendable {
    let planDigest: String
    let partitionIdentifier: String
    let offsetBytes: UInt64
    let sizeBytes: UInt64
    let uuid: String
    enum CodingKeys: String, CodingKey {
      case planDigest = "plan_digest"
      case partitionIdentifier = "partition_identifier"
      case offsetBytes = "offset_bytes"
      case sizeBytes = "size_bytes"
      case uuid
    }
    var bytes: Data {
      get throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
      }
    }
    init(plan: String, partition: RemovalPartition) {
      planDigest = plan
      partitionIdentifier = partition.identifier
      offsetBytes = partition.offset
      sizeBytes = partition.size
      uuid = partition.uuid
    }
    static func read(_ bytes: Data) throws -> Self {
      let result = try JSONDecoder().decode(Self.self, from: bytes)
      guard try result.bytes == bytes else { throw NativeAPFSError.changedTarget }
      return result
    }
  }

  /// Only this object can cross from complete native preflight into APFS work.
  /// Its caller first admits the authenticated backend continuation capability.
  struct NativeAPFSExecution: NativeAPFSExecuting {
    let package: ImportedEngineHandoffPackage
    let owner: uid_t
    let approved: ValidatedEnginePlan
    let metadata: NativeInstallationMetadata
    let firmware: NativeFirmwareSelection
    let platform: NativeAPFSPlatform

    func prepareTarget(
      journal: URL, authorization: MachineOwnerAuthorization, sourceBootstrap: NativeSourceBootstrap
    ) throws {
      try prepareTarget(
        journal: journal, authorization: authorization, sourceBootstrap: sourceBootstrap,
        onProgress: nil)
    }

    func prepareTarget(
      journal: URL, authorization: MachineOwnerAuthorization,
      sourceBootstrap: NativeSourceBootstrap,
      onProgress: (@Sendable (String) -> Void)?
    ) throws {
      let file = try NativeInstallJournalFile(url: journal, package: package, owner: owner)
      try file.transaction {
        let saved = try file.readJournal()
        if let validated = try? AppleInstallerTrustCore().validateEngineTranscript(saved),
          validated.plan == approved, saved.split(separator: 10).count > 3
        {
          try requireSourceOwner(
            file: file, authorization: authorization, bootstrap: sourceBootstrap, existing: true,
            layout: nil)
          try resume(file: file, transcript: saved)
          return
        }
        let facts = try InstallerPerformance.measure("apfs_collect") { try platform.collect() }
        let currentPlan = try InstallerPerformance.measure("apfs_fresh_plan") {
          try freshPlan(facts)
        }
        let transcript: Data
        if let validated = try? AppleInstallerTrustCore().validateEngineTranscript(saved),
          validated.plan == approved, saved.split(separator: 10).count == 3
        {
          // Fresh bounds must still admit the allocation, but bounds are not
          // part of the layout/plan digest. Preserve the original header when
          // ordinary source-volume usage changes the minimum between attempts.
          transcript = saved
        } else {
          transcript = currentPlan
          try file.initialize(transcript)
        }
        // A changed or partially written disk intent cannot match this header.
        let before = facts.disk.snapshot
        let requestedLabel = try package.developerStubName ?? metadata.target().name
        guard (1...80).contains(requestedLabel.unicodeScalars.count),
          !requestedLabel.utf8.contains(UInt8(ascii: "/")),
          !requestedLabel.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 })
        else { throw NativeAPFSError.invalidLabel }
        let existingNames = Set(before.containers.flatMap { $0.volumes.map(\.name) })
        let label = Self.uniqueStubLabel(base: requestedLabel, existingNames: existingNames)
        var source: RemovalPartition?
        if approved.candidateKind == "resize" {
          let end = try NativeInspectionMath.add(approved.offsetBytes, approved.lengthBytes)
          let matching = before.partitions.filter { $0.identifier == approved.sourceIdentifier }
          guard matching.count == 1, let part = matching.first, part.type == "Apple_APFS",
            part.size > approved.lengthBytes,
            part.end == end
          else { throw NativeAPFSError.changedLayout }
          source = part
          try platform.verifyPartition(part, before.disk)
        } else {
          _ = try freeExtent(before)
        }
        try Task.checkCancellation()
        // The owner is resolved from the collected layout, which is read
        // again here before anything changes.
        try requireSourceOwner(
          file: file, authorization: authorization, bootstrap: sourceBootstrap, existing: false,
          layout: before)
        guard try platform.snapshot() == before else { throw NativeAPFSError.changedLayout }
        try file.append(
          type: "event",
          payload: [
            "plan_digest": approved.planDigest, "name": "apfs_preparation_started",
          ], before: transcript)
        var available = before
        if let source {
          try Task.checkCancellation()
          try platform.verifyPartition(source, before.disk)
          let size = source.size - approved.lengthBytes
          let arguments = ["apfs", "resizeContainer", source.identifier, String(size)]
          if let streamingCommand = platform.streamingCommand {
            let parser = LockedAPFSResizeProgressParser()
            // Capture the task-local log buffer before entering the pipe's GCD callback.
            let logBuffer = InstallerLog.current
            let logSecrets = InstallerLog.secrets
            try streamingCommand(arguments) { line in
              guard let status = parser.parse(line) else { return }
              if let logBuffer {
                logBuffer.append(.progress, source: "diskutil", status, secrets: logSecrets)
              } else {
                InstallerLog.progress(status, source: "diskutil")
              }
              onProgress?(status)
            }
          } else {
            try platform.command(arguments)
          }
          available = try platform.snapshot()
          var expected = before
          guard let index = expected.partitions.firstIndex(where: { $0.uuid == source.uuid }) else {
            throw NativeAPFSError.changedLayout
          }
          expected.partitions[index].size = size
          guard available == expected else { throw NativeAPFSError.changedLayout }
        }
        let free = try freeExtent(available)
        guard let predecessor = available.partitions.first(where: { $0.identifier == free.source })
        else {
          throw NativeAPFSError.changedLayout
        }
        try Task.checkCancellation()
        try platform.verifyPartition(predecessor, available.disk)
        try platform.command([
          "addPartition", predecessor.identifier, "apfs", label, String(firmware.stubBytes),
        ])
        let after = try platform.snapshot()
        let target = try createdTarget(before: available, after: after, label: label)
        try platform.verifyPartition(target, after.disk)
        let volumes = try NativeStubVolumes.prepare(
          plan: approved.planDigest, target: target, label: label, snapshot: after,
          platform: platform)
        try file.publishEvidence(volumes.bytes, identifier: NativeStubVolumes.evidenceIdentifier)
        let evidence = try NativeAPFSTargetEvidence(plan: approved.planDigest, partition: target)
          .bytes
        try file.publishEvidence(evidence, identifier: "apfs-target-prepared")
        try file.append(
          type: "checkpoint",
          payload: [
            "plan_digest": approved.planDigest, "identifier": "apfs-target-prepared",
            "phase": "apfs_preparation",
            "evidence_digest": SHA256Digest(hashing: evidence).rawValue,
          ], before: file.readJournal())
      }
    }

    private func requireSourceOwner(
      file: NativeInstallJournalFile, authorization: MachineOwnerAuthorization,
      bootstrap: NativeSourceBootstrap, existing: Bool, layout: RemovalSnapshot?
    ) throws {
      let bytes = try JSONSerialization.data(
        withJSONObject: [
          "plan_digest": approved.planDigest, "bootstrap": bootstrap.configuration,
        ], options: [.sortedKeys, .withoutEscapingSlashes])
      if existing {
        guard try file.readEvidence("native-source-owner") == bytes else {
          throw NativeHandoffValidationError.invalidOwner
        }
      }
      try platform.verifySourceOwner(package, authorization, bootstrap, layout)
      if !existing { try file.publishEvidence(bytes, identifier: "native-source-owner") }
    }

    private func freshPlan(_ facts: NativeAPFSFacts) throws -> Data {
      // Other installations may stay on the disk, next to the new one: the
      // approved extent must not reach any of them. The inventory's free and
      // resize candidates never do; this is checked again on the fresh layout.
      guard facts.deviceIdentifier == approved.deviceIdentifier,
        facts.disk.snapshot.disk == approved.storeIdentifier,
        try !NativeKnownInstallations.recognize(facts.disk).contains(where: {
          $0.overlaps(offsetBytes: approved.offsetBytes, lengthBytes: approved.lengthBytes)
        }),
        try NativeFirmwareSelection.choose(
          deviceIdentifier: approved.deviceIdentifier,
          facts: .init(deviceIdentifier: facts.deviceIdentifier, hardware: facts.hardware),
          metadata: metadata, policy: NativeInspectionPolicy.sealed(),
          stubOverride: package.stubOverride) == firmware
      else { throw NativeAPFSError.changedLayout }
      let inspection = try AppleInstallerTrustCore().validateEngineTranscript(
        NativeDiskInventory.transcript(
          device: facts.deviceIdentifier, snapshot: facts.disk.snapshot,
          containers: facts.disk.containers, metadata: metadata, stubBytes: firmware.stubBytes))
      guard let inventory = inspection.inventory,
        inventory.layoutDigest == approved.layoutDigest,
        let candidate = inventory.candidates.first(where: {
          $0.kind == approved.candidateKind && $0.sourceIdentifier == approved.sourceIdentifier
        })
      else { throw NativeAPFSError.changedLayout }
      let request: NativePlanRequest
      do {
        request = try NativePlanRequest(
          inventory: inventory, candidate: candidate,
          requestedLengthBytes: approved.lengthBytes)
      } catch NativePlanValidationError.invalidRequestedLength where candidate.kind == "resize" {
        if let shortfall = approvedSpaceShortfall(candidate, facts) { throw shortfall }
        throw NativePlanValidationError.invalidRequestedLength
      }
      let identity = try NativePlanIdentity(
        engineVersion: approved.engineVersion,
        engineDigest: approved.engineDigest, metadataDigest: approved.metadataDigest,
        payloadDigest: approved.payloadDigest)
      let transcript = try NativeInstallerPlanner.transcript(
        inspection: inspection, request: request, identity: identity)
      guard try AppleInstallerTrustCore().validateEngineTranscript(transcript).plan == approved
      else {
        throw NativeAPFSError.invalidPlan
      }
      return transcript
    }

    /// The numbers for a resize whose approved size macOS can no longer give
    /// up, or nil when that isn't why the request was refused.
    private func approvedSpaceShortfall(
      _ candidate: ValidatedEngineCandidate, _ facts: NativeAPFSFacts
    )
      -> ApprovedSpaceShortfall?
    {
      let available =
        candidate.lengthBytes - min(candidate.lengthBytes, candidate.minimumContainerBytes)
      guard approved.lengthBytes > available else { return nil }
      let source = facts.disk.snapshot.partitions.first {
        $0.identifier == approved.sourceIdentifier
      }
      let container = facts.disk.containers.first { $0.storeUUID == source?.uuid }
      return ApprovedSpaceShortfall(
        approvedBytes: approved.lengthBytes, availableBytes: available,
        snapshotHeldBytes: container.map(NativeDiskInventory.preferredMinimumExcess) ?? 0)
    }

    private func freeExtent(_ snapshot: RemovalSnapshot) throws -> NativeDiskInventory.Extent {
      let matching = try NativeDiskInventory.extents(snapshot).filter {
        $0.partition == nil && $0.offset == approved.offsetBytes
          && $0.length >= approved.lengthBytes
      }
      guard matching.count == 1, let extent = matching.first,
        firmware.stubBytes < approved.lengthBytes
      else { throw NativeAPFSError.changedLayout }
      return extent
    }

    private func createdTarget(before: RemovalSnapshot, after: RemovalSnapshot, label: String)
      throws -> RemovalPartition
    {
      let known = Set(before.partitions.map(\.uuid))
      let added = after.partitions.filter { !known.contains($0.uuid) }
      guard added.count == 1, let target = added.first, target.type == "Apple_APFS",
        target.offset == approved.offsetBytes, target.size == firmware.stubBytes,
        let container = after.containers.first(where: { $0.storeUUID == target.uuid }),
        !before.containers.contains(where: { $0.uuid == container.uuid }),
        container.volumes.filter({ $0.roles.isEmpty && $0.name == label }).count == 1,
        // macOS 27.2 can give the new container an Update volume.
        container.volumes.allSatisfy({
          $0.group == nil
            && [[], ["Preboot"], ["Recovery"], ["VM"], ["Update"]].contains($0.roles)
        })
      else { throw NativeAPFSError.changedTarget }
      var remainder = after
      remainder.partitions.removeAll { $0.uuid == target.uuid }
      remainder.containers.removeAll { $0.storeUUID == target.uuid }
      guard remainder == before else { throw NativeAPFSError.changedLayout }
      return target
    }

    private func resume(file: NativeInstallJournalFile, transcript: Data) throws {
      do {
        try NativeInstallAdmission.check(
          package: package, journal: transcript,
          collect: { throw NativeAPFSError.ambiguousMutation }, readEvidence: file.readEvidence)
      } catch { throw NativeAPFSError.ambiguousMutation }
      let evidence = try NativeAPFSTargetEvidence.read(file.readEvidence("apfs-target-prepared"))
      let snapshot = try platform.snapshot()
      let matching = snapshot.partitions.filter {
        $0.identifier == evidence.partitionIdentifier && $0.uuid == evidence.uuid
          && $0.type == "Apple_APFS" && $0.offset == approved.offsetBytes
          && $0.size == firmware.stubBytes
      }
      guard snapshot.disk == approved.storeIdentifier, evidence.planDigest == approved.planDigest,
        evidence.offsetBytes == approved.offsetBytes, evidence.sizeBytes == firmware.stubBytes,
        matching.count == 1
      else { throw NativeAPFSError.changedTarget }
      try platform.verifyPartition(matching[0], snapshot.disk)
      let volumes = try NativeStubVolumes.read(
        file.readEvidence(NativeStubVolumes.evidenceIdentifier))
      try volumes.validate(plan: approved.planDigest, target: matching[0], snapshot: snapshot)
    }

    /// Ensures a newly created stub volume never collides with an existing APFS
    /// volume name (case-insensitive), so Startup Options never shows twins.
    static func uniqueStubLabel(base: String, existingNames: Set<String>) -> String {
      let taken = Set(existingNames.map { $0.lowercased() })
      func isTaken(_ candidate: String) -> Bool {
        if taken.contains(candidate.lowercased()) { return true }
        return taken.contains("\(candidate) - Data".lowercased())
      }
      if !isTaken(base) {
        return base
      }
      var suffix = 2
      while true {
        let tail = " \(suffix)"
        let limit = max(1, 80 - tail.unicodeScalars.count)
        let prefix = String(base.unicodeScalars.prefix(limit))
          .trimmingCharacters(in: .whitespaces)
        let candidate = (prefix.isEmpty ? "Aurora" : prefix) + tail
        if !isTaken(candidate) {
          return candidate
        }
        suffix += 1
      }
    }
  }
#endif
