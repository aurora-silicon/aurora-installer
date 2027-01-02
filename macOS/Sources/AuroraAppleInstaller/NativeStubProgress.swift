#if os(macOS)
  import Foundation

  /// A single-use boundary between verified APFS commands. It never substitutes
  /// for apfs-target-prepared, including for removal or writing startup files.
  struct NativeStubProgress: Codable {
    enum Step: String, Codable {
      case assignData, renameData, addSystem, addAuxiliary
    }

    // Set only by the registered retry after validating the ticket, credentials
    // and retained package. A new submission cannot opt in with an operation name.
    @TaskLocal static var retryJob: InstallerJobPlanIdentity?

    static let identifier = "native-stub-progress"
    let step: Step
    let label: String
    let dataUUID: String
    let bindingDigest: String
    let journalDigest: String
    let ownerDigest: String
    let layoutDigest: String

    private static func encode(_ value: some Encodable) throws -> Data {
      let encoder = JSONEncoder()
      encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
      return try encoder.encode(value)
    }

    // Include the stage and volume identity in the live comparison. Synthesized
    // volume numbers can change on reboot. Always use the fresh ones for diskutil.
    private struct Layout: Encodable {
      let step: Step
      let label: String
      let dataUUID: String
      let snapshot: RemovalSnapshot
    }

    static func boundary(
      step: Step, label: String, dataUUID: String, snapshot: RemovalSnapshot,
      binding: String, file: NativeInstallJournalFile
    ) throws -> Data {
      var stable = snapshot
      stable.containers = snapshot.containers.map { container in
        RemovalContainer(
          uuid: container.uuid, storeUUID: container.storeUUID,
          volumes: container.volumes.map {
            RemovalVolume(uuid: $0.uuid, name: $0.name, roles: $0.roles, group: $0.group)
          }.sorted { $0.uuid < $1.uuid })
      }.sorted { $0.uuid < $1.uuid }
      let layout = Layout(step: step, label: label, dataUUID: dataUUID, snapshot: stable)
      return try encode(
        Self(
          step: step, label: label, dataUUID: dataUUID, bindingDigest: binding,
          journalDigest: SHA256Digest(hashing: file.readJournal()).rawValue,
          ownerDigest: SHA256Digest(hashing: file.readEvidence("native-source-owner")).rawValue,
          layoutDigest: SHA256Digest(hashing: encode(layout)).rawValue))
    }

    static func read(file: NativeInstallJournalFile, identity: InstallerJobPlanIdentity) throws
      -> Self
    {
      let bytes = try file.readEvidence(identifier)
      try file.requireOnlyVolumeBoundary()
      let progress = try JSONDecoder().decode(Self.self, from: bytes)
      let journal = try file.readJournal()
      let records = try EngineTranscriptDecoder().decode(journal)
      let validated = try AppleInstallerTrustCore().validateEngineTranscript(journal)
      let source = try file.readEvidence("native-source-owner")
      guard try encode(progress) == bytes, progress.bindingDigest == identity.bindingDigest,
        progress.journalDigest == SHA256Digest(hashing: journal).rawValue,
        progress.ownerDigest == SHA256Digest(hashing: source).rawValue,
        SHA256Digest(rawValue: progress.layoutDigest) != nil,
        let owner = try JSONSerialization.jsonObject(with: source) as? [String: Any],
        owner["plan_digest"] as? String == identity.planDigest,
        let bootstrap = owner["bootstrap"] as? [String: Any],
        records.count == 4, journal.last == 10, validated.support == .supported,
        validated.deviceIdentifier == identity.deviceIdentifier,
        validated.inventory?.systemStoreIdentifier == identity.storeIdentifier,
        let plan = validated.plan, plan.planDigest == identity.planDigest,
        plan.deviceIdentifier == identity.deviceIdentifier,
        plan.storeIdentifier == identity.storeIdentifier,
        ["free", "resize"].contains(plan.candidateKind),
        case .event(let event) = records[3].message, event.name == "apfs_preparation_started"
      else { throw NativeAPFSError.ambiguousMutation }
      _ = try NativeSourceBootstrap(bootstrap)
      return progress
    }

    func checkNextStep(in container: RemovalContainer) throws {
      let volumes = container.volumes
      guard Set(volumes.map(\.uuid)).count == volumes.count,
        Set(volumes.map(\.roles)).count == volumes.count,
        let data = volumes.first(where: { $0.uuid == dataUUID }),
        volumes.allSatisfy({ item in
          if item.uuid == dataUUID { return true }
          if item.roles == ["System"] { return step == .addAuxiliary && item.name == label }
          return item.group == nil
            && [["VM"], ["Update"], ["Preboot"], ["Recovery"]].contains(item.roles)
        })
      else { throw NativeStubVolumeError.changedVolumes }
      let expectedName = step == .assignData || step == .renameData ? label : label + " - Data"
      guard data.name == expectedName, data.roles == (step == .assignData ? [] : ["Data"]) else {
        throw NativeStubVolumeError.changedVolumes
      }
      if step == .addAuxiliary {
        guard let group = data.group, UUID(uuidString: group)?.uuidString == group,
          group != "00000000-0000-0000-0000-000000000000",
          volumes.first(where: { $0.roles == ["System"] })?.group == group
        else { throw NativeStubVolumeError.changedVolumes }
      } else if data.group != nil {
        throw NativeStubVolumeError.changedVolumes
      }
    }

    func verify(
      file: NativeInstallJournalFile, snapshot: RemovalSnapshot, binding: String
    ) throws {
      guard
        try Self.boundary(
          step: step, label: label, dataUUID: dataUUID, snapshot: snapshot,
          binding: binding, file: file) == file.readEvidence(Self.identifier)
      else { throw NativeAPFSError.changedLayout }
    }
  }
#endif
