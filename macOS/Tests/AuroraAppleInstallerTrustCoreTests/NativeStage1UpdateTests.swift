#if os(macOS)
  import AuroraFirmware
  import Darwin
  import Foundation
  import RecoveryAccountCore
  import XCTest
  @testable import AuroraAppleInstallerTrustCore

  final class NativeStage1UpdateTests: XCTestCase, @unchecked Sendable {
    static let espUUID = "3CE364B1-1DE6-4418-A00D-5B2D95884AD7"
    static let binding = NativeStage1UpdateBinding(
      systemUUID: "11111111-1111-4111-8111-111111111111",
      groupUUID: "22222222-2222-4222-8222-222222222222",
      prebootUUID: "33333333-3333-4333-8333-333333333333", espUUID: espUUID, executeWindow: true)

    /// This release's Stage 1 for the fixture ESP, as a fresh installation would
    /// make it: padded for the execute window, or unpadded on M1 to M3.
    static func candidate(executeWindow: Bool = true) async throws -> NativeStage1UpdateCandidate {
      let plan = try await NativeESPFileTests.plan()
      let raw = NativeMachOStage1Tests.loadable(plan.stage1)
      return try NativeStage1UpdateCandidate(
        stage1: raw, machO: NativeMachOStage1Tests.object(wrapping: raw),
        executeWindow: executeWindow, windowMilliseconds: 0, legacy: false, espUUID: espUUID)
    }

    static func json(_ value: [String: Any]) throws -> Data {
      try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])
    }

    static func configuration(
      _ binding: NativeStage1UpdateBinding = binding, mode: String = "macho",
      stage2Path: String = "m1n1/boot.bin", extra: [String: Any] = [:]
    ) throws -> Data {
      var value: [String: Any] = [
        "schema": 2, "volumeName": "Aurora Alarm", "systemUUID": binding.systemUUID,
        "groupUUID": binding.groupUUID, "prebootUUID": binding.prebootUUID,
        "espUUID": binding.espUUID, "bootMode": mode, "stage2Path": stage2Path,
        "bootstrap": NSNull(),
      ]
      value.merge(extra) { $1 }
      return try json(value)
    }

    static func identity(_ bytes: Data) -> [String: Any] {
      ["sha256": NativeStubFileStore.hash(bytes), "bytes": bytes.count]
    }

    /// An Alpha 17 Mach-O installation: an unpadded Stage 1 loading m1n1/boot.bin.
    static let earlierRaw = Data("earlier raw stage 1".utf8)
    static let earlierObject = Data("earlier unpadded Mach-O stage 1".utf8)
    static let stage2 = Data("standard stage 2".utf8)
    static let vendor: [String: Data] = [
      "vendorfw/firmware.tar": Data("tar".utf8), "vendorfw/firmware.cpio": Data("cpio".utf8),
      "vendorfw/manifest.txt": Data("manifest".utf8),
    ]

    static func payloadFiles() -> [String: Data] {
      vendor.merging([
        "raw/aura-raw.bin": earlierRaw, "raw/boot.bin": stage2,
        "macho/aura-boot.macho": earlierObject,
      ]) { $1 }
    }

    static func manifest(files: [String: Data] = payloadFiles(), mode: String = "macho")
      throws -> Data
    {
      try json([
        "schema": 2, "defaultMode": mode, "modes": [mode: ["espPath": "m1n1/boot.bin"]],
        "vendorFirmware": vendor.keys.sorted(), "files": files.mapValues(identity),
      ])
    }

    static func receipt(
      stage1: Data = earlierObject, stage2Path: String = "m1n1/boot.bin",
      executeWindowSize: UInt64? = nil
    ) throws -> Data {
      var fields: [String: Any] = [
        "schema": 1, "status": "installed", "mode": "macho", "stage2Path": stage2Path,
        "stage1SHA256": NativeStubFileStore.hash(stage1),
        "stage2SHA256": NativeStubFileStore.hash(stage2), "recoveryAccountRequired": true,
      ]
      if let executeWindowSize { fields["executeWindowSize"] = executeWindowSize }
      return try json(fields)
    }

    static func records(
      configuration: Data? = nil, manifest: Data? = nil, receipt: Data? = nil
    ) throws -> NativeStage1UpdateRecords {
      try NativeStage1Update.records(
        configuration: configuration ?? Self.configuration(), manifest: manifest ?? Self.manifest(),
        receipt: receipt ?? Self.receipt(), pending: false, binding: binding)
    }

    // MARK: The new Stage 1

    func testTheCandidateIsWhatAFreshInstallationEnrollsForThisESP() async throws {
      let candidate = try await Self.candidate()
      XCTAssertEqual(candidate.mode, .macho)
      XCTAssertEqual(candidate.stage2Path, AuraStage1Format.confinedStage2Path)
      let configuration = try Stage1Configuration.read(candidate.raw)
      XCTAssertEqual(configuration.espUUID, Self.espUUID.lowercased())
      XCTAssertEqual(configuration.stage2Path, "m1n1/boot-ctxr.bin")
      let object = candidate.machO
      try MachOBootObject.check(object)
      XCTAssertEqual(try Stage1Configuration.read(object).stage2Path, "m1n1/boot-ctxr.bin")
      XCTAssertEqual(candidate.enrolled, object)
      XCTAssertEqual(
        candidate.expandedBytes, try MachOBootObject.expandExecuteWindow(object).size)

      // M1 to M3 enroll the same object unpadded, loading the standard Stage 2.
      let standard = try await Self.candidate(executeWindow: false)
      XCTAssertEqual(standard.mode, .standard)
      XCTAssertEqual(standard.stage2Path, AuraStage1Format.standardStage2Path)
      XCTAssertNil(standard.expandedBytes)
      XCTAssertEqual(standard.enrolled, standard.machO)
      XCTAssertNotEqual(standard.enrolled, standard.raw)
      try MachOBootObject.check(standard.machO)
      XCTAssertEqual(try Stage1Configuration.read(standard.machO).stage2Path, "m1n1/boot.bin")
    }

    func testAnObjectThatIsTooLargeOrALegacyStage1IsRefused() async throws {
      let plan = try await NativeESPFileTests.plan()
      let huge = Data(count: NativeStage1UpdateCandidate.maximumBytes + 1)
      XCTAssertThrowsError(
        try NativeStage1UpdateCandidate(
          stage1: plan.stage1, machO: huge, executeWindow: true, windowMilliseconds: 0,
          legacy: false, espUUID: Self.espUUID)
      ) {
        XCTAssertEqual(
          $0 as? NativeStage1UpdateError, .stage1TooLarge(bytes: UInt64(huge.count)))
      }
      XCTAssertThrowsError(
        try NativeStage1UpdateCandidate(
          stage1: plan.stage1, machO: nil, executeWindow: false, windowMilliseconds: 0,
          legacy: true, espUUID: Self.espUUID)
      ) { XCTAssertEqual($0 as? NativeStage1UpdateError, .unsupportedStage1) }
      // Without the boot object there is nothing Recovery would enroll: never the raw image.
      for executeWindow in [false, true] {
        XCTAssertThrowsError(
          try NativeStage1UpdateCandidate(
            stage1: plan.stage1, machO: nil, executeWindow: executeWindow, windowMilliseconds: 0,
            legacy: false, espUUID: Self.espUUID)
        ) { XCTAssertEqual($0 as? NativeBootChainError, .missingMachOStage1) }
      }
      // An object that doesn't carry this Stage 1 fails the fresh-install check.
      XCTAssertThrowsError(
        try NativeStage1UpdateCandidate(
          stage1: NativeMachOStage1Tests.loadable(plan.stage1),
          machO: NativeMachOStage1Tests.object(wrapping: Data(repeating: 7, count: 0x1000)),
          executeWindow: true, windowMilliseconds: 0, legacy: false, espUUID: Self.espUUID)
      ) { XCTAssertEqual($0 as? NativeBootChainError, .invalidStage1) }
    }

    func testTheStartupVolumeMustHoldWhatRecoveryReads() async throws {
      let candidate = try await Self.candidate()
      let expanded = try XCTUnwrap(candidate.expandedBytes)
      let required =
        expanded + UInt64(candidate.raw.count + candidate.machO.count)
        + NativeStage1Update.reserveBytes
      try NativeStage1Update.requireSpace(candidate, freeBytes: required)
      XCTAssertThrowsError(try NativeStage1Update.requireSpace(candidate, freeBytes: required - 1))
      {
        XCTAssertEqual(
          $0 as? NativeStage1UpdateError,
          .notEnoughSpace(requiredBytes: required, availableBytes: required - 1))
      }
      XCTAssertTrue(
        NativeStage1UpdateError.notEnoughSpace(requiredBytes: 160 << 20, availableBytes: 1 << 20)
          .summary.contains("needs 168 MB"))
    }

    func testTheESPMustAlreadyHoldTheStage2ItLoads() throws {
      let confined = AuraStage1Format.confinedStage2Path
      try NativeStage1Update.requireStage2(bytes: 1 << 20, path: confined)
      for bytes in [nil, 0, Int(ExecuteWindow.auraSlot) + 1] as [Int?] {
        XCTAssertThrowsError(try NativeStage1Update.requireStage2(bytes: bytes, path: confined)) {
          XCTAssertEqual($0 as? NativeStage1UpdateError, .missingStage2(path: confined))
        }
      }
      try NativeStage1Update.requireStage2(bytes: 20 << 20, path: "m1n1/boot.bin")
      XCTAssertTrue(
        NativeStage1UpdateError.missingStage2(path: confined).summary.contains(
          "install its updates"))
    }

    // MARK: Recognition

    func testARecognizedInstallationIsAcceptedIncludingAnEarlierMachOOne() throws {
      let records = try Self.records()
      XCTAssertEqual(records.stage2Path, "m1n1/boot.bin")
      XCTAssertEqual(records.volumeName, "Aurora Alarm")
      // The padded layout, a raw Mac, and the ESP UUID in either case are accepted too.
      _ = try Self.records(configuration: Self.configuration(stage2Path: "m1n1/boot-ctxr.bin"))
      let raw = NativeStage1UpdateBinding(
        systemUUID: Self.binding.systemUUID, groupUUID: Self.binding.groupUUID,
        prebootUUID: Self.binding.prebootUUID, espUUID: Self.espUUID.lowercased(),
        executeWindow: false)
      var receipt =
        try JSONSerialization.jsonObject(with: Self.receipt()) as! [String: Any]
      receipt["mode"] = "raw"
      _ = try NativeStage1Update.records(
        configuration: Self.configuration(mode: "raw"), manifest: Self.manifest(mode: "raw"),
        receipt: Self.json(receipt), pending: false, binding: raw)
    }

    func testAChangedOrMismatchedInstallationIsNeverTouched() throws {
      let other = NativeStage1UpdateBinding(
        systemUUID: "44444444-4444-4444-8444-444444444444", groupUUID: Self.binding.groupUUID,
        prebootUUID: Self.binding.prebootUUID, espUUID: Self.espUUID, executeWindow: true)
      let cases: [(Data, NativeStage1UpdateError, String)] = [
        (try Self.configuration(other), .changedInstallation, "another System volume"),
        (
          try Self.configuration(extra: ["espUUID": "55555555-5555-4555-8555-555555555555"]),
          .changedInstallation, "another ESP"
        ),
        (try Self.configuration(mode: "raw"), .wrongBootMode, "a raw installation on Mach-O"),
        (
          try Self.configuration(stage2Path: "m1n1/other.bin"), .changedInstallation,
          "an unknown Stage 2"
        ),
        (try Self.configuration(extra: ["unexpected": true]), .changedInstallation, "unknown key"),
        (Data("{".utf8), .changedInstallation, "unreadable"),
      ]
      for (configuration, expected, why) in cases {
        XCTAssertThrowsError(try Self.records(configuration: configuration), why) {
          XCTAssertEqual($0 as? NativeStage1UpdateError, expected, why)
        }
      }
      // A manifest without the Recovery baseline isn't an installation this made.
      XCTAssertThrowsError(try Self.records(manifest: Self.json(["schema": 2, "files": [:]]))) {
        XCTAssertEqual($0 as? NativeStage1UpdateError, .changedInstallation)
      }
      // Setup that Recovery hasn't finished is finished there first.
      for (receipt, pending) in [(nil, false), (try Self.receipt(), true)] as [(Data?, Bool)] {
        XCTAssertThrowsError(
          try NativeStage1Update.records(
            configuration: Self.configuration(), manifest: Self.manifest(), receipt: receipt,
            pending: pending, binding: Self.binding)
        ) { XCTAssertEqual($0 as? NativeStage1UpdateError, .setupUnfinished) }
      }
    }

    func testTheInstallationsVolumesComeFromItsOwnContainer() throws {
      func partition(_ id: String, _ uuid: String, _ type: String, _ offset: UInt64)
        -> RemovalPartition
      {
        RemovalPartition(
          identifier: id, uuid: uuid, type: type, offset: offset, size: 1 << 30, name: "")
      }
      let stub = partition("disk0s3", "AAAAAAAA-0000-4000-8000-000000000001", "Apple_APFS", 0)
      let target = NativePreservedInstallTarget(
        disk: "disk0", title: "Aurora Alarm", group: Self.binding.groupUUID, stub: stub,
        esp: partition("disk0s4", Self.espUUID, "EFI", 1 << 30),
        boot: partition(
          "disk0s5", "AAAAAAAA-0000-4000-8000-000000000003", "Linux Filesystem", 2 << 30),
        root: partition(
          "disk0s6", "AAAAAAAA-0000-4000-8000-000000000004", "Linux Filesystem", 3 << 30),
        identityDigest: "")
      func snapshot(_ volumes: [RemovalVolume]) -> RemovalSnapshot {
        RemovalSnapshot(
          disk: "disk0", devicePath: "/dev/disk0", diskSize: 1 << 40, macOSStoreUUID: "",
          macOSContainerUUID: "", partitions: [stub],
          containers: [RemovalContainer(uuid: "C", storeUUID: stub.uuid, volumes: volumes)])
      }
      let group = Self.binding.groupUUID
      let volumes = [
        RemovalVolume(
          uuid: Self.binding.systemUUID, name: "Aurora Alarm", roles: ["System"], group: group,
          identifier: "disk4s1"),
        RemovalVolume(
          uuid: "D", name: "Data", roles: ["Data"], group: group, identifier: "disk4s2"),
        RemovalVolume(
          uuid: Self.binding.prebootUUID, name: "Preboot", roles: ["Preboot"], identifier: "disk4s3"
        ),
      ]
      let found = try NativeStage1Update.volumes(target, snapshot: snapshot(volumes))
      XCTAssertEqual(found.system.identifier, "disk4s1")
      XCTAssertEqual(found.preboot.uuid, Self.binding.prebootUUID)
      // A renamed System volume or a second Data volume is not this installation.
      var renamed = volumes
      renamed[0] = RemovalVolume(
        uuid: Self.binding.systemUUID, name: "Other", roles: ["System"], group: group,
        identifier: "disk4s1")
      for changed in [renamed, volumes + [volumes[1]]] {
        XCTAssertThrowsError(try NativeStage1Update.volumes(target, snapshot: snapshot(changed))) {
          XCTAssertEqual($0 as? NativeStage1UpdateError, .changedInstallation)
        }
      }
    }

    // MARK: What to do

    func testAnUnchangedStage1IsANoOpAndAnEarlierOneIsUpdated() async throws {
      let candidate = try await Self.candidate()
      // Alpha 17: an unpadded object loading m1n1/boot.bin is enrolled.
      XCTAssertEqual(NativeStage1Update.decide(candidate, records: try Self.records()), .update)
      // Already enrolled and already Recovery's copy: nothing to do.
      var files = Self.payloadFiles()
      files["raw/aura-raw.bin"] = candidate.raw
      files["macho/aura-boot.macho"] = candidate.machO
      var manifest =
        try JSONSerialization.jsonObject(with: Self.manifest(files: files)) as! [String: Any]
      manifest["modes"] = ["macho": ["espPath": "m1n1/boot-ctxr.bin"]]
      func records(manifest: Data? = nil, window: UInt64? = ExecuteWindow.size) throws
        -> NativeStage1UpdateRecords
      {
        try Self.records(
          configuration: Self.configuration(stage2Path: "m1n1/boot-ctxr.bin"),
          manifest: manifest,
          receipt: Self.receipt(
            stage1: candidate.enrolled, stage2Path: "m1n1/boot-ctxr.bin",
            executeWindowSize: window))
      }
      let current = try records(manifest: Self.json(manifest))
      XCTAssertEqual(NativeStage1Update.decide(candidate, records: current), .unchanged)
      var pending = current.receipt
      pending["stage1CleanupPending"] = true
      let interrupted = NativeStage1UpdateRecords(
        configuration: current.configuration, manifest: current.manifest, receipt: pending,
        stage2Path: current.stage2Path)
      XCTAssertEqual(NativeStage1Update.decide(candidate, records: interrupted), .update)
      // The same object recorded without the whole window was enrolled unpadded,
      // so a Reset refuses it: enroll it again, padded.
      for window: UInt64? in [nil, 4 << 20] {
        let unpadded = try records(manifest: Self.json(manifest), window: window)
        XCTAssertEqual(NativeStage1Update.decide(candidate, records: unpadded), .update)
      }
      // Enrolled, but an unfinished update left another object for Recovery.
      let leftover = try records()
      XCTAssertEqual(NativeStage1Update.decide(candidate, records: leftover), .restage)
    }

    private func identity(for digest: SHA256Digest) throws -> NativeStage1Identity {
      let metadata = try Self.json([
        "os_list": [
          [
            "omarchy_target": "apple-silicon-full-os",
            "aurora_macho_boot": [
              "kind": "padded-ctxr-v1", "stage1_member": "esp/aurora/stage1.macho",
              "confined_members": ["esp/m1n1/boot-ctxr.bin"],
            ],
            "aurora_stage1_identity": ["kind": "macho-cfg01-v1", "sha256": digest.hexadecimal],
          ]
        ]
      ])
      return try XCTUnwrap(NativeStage1Identity(metadata: metadata))
    }

    func testLocalCheckMatchesTheReleaseBeforeAndAfterPersonalization() throws {
      let raw = NativeMachOStage1Tests.customRaw()
      let original = NativeMachOStage1Tests.object(wrapping: raw)
      let expected = SHA256Digest(hashing: original)
      let candidate = try NativeStage1UpdateCandidate(
        stage1: raw, machO: original, executeWindow: false,
        windowMilliseconds: 0, legacy: false, espUUID: Self.espUUID)
      XCTAssertNotEqual(candidate.machO, original)
      XCTAssertEqual(NativeStage1Identity.normalizedDigest(candidate.machO), expected)
      var changed = original
      changed[0] ^= 1
      XCTAssertNotEqual(NativeStage1Identity.normalizedDigest(changed), expected)
      XCTAssertNil(NativeStage1Identity.normalizedDigest(NativeMachOStage1Tests.configurationMagic))
      XCTAssertNil(NativeStage1Identity.normalizedDigest(original + original))
      XCTAssertNil(
        NativeStage1Identity.normalizedDigest(
          NativeMachOStage1Tests.configurationBlock(version: 2)))
      XCTAssertNil(
        NativeStage1Identity(
          metadata: try Self.json([
            "os_list": [
              [
                "omarchy_target": "apple-silicon-full-os"
              ]
            ]
          ])))
    }

    func testLocalCheckRequiresTheCurrentFilesReceiptWindowAndESP() async throws {
      let candidate = try await Self.candidate()
      let digest = try XCTUnwrap(NativeStage1Identity.normalizedDigest(candidate.machO))
      let identity = try identity(for: digest)
      let root = try stub()
      let staging = try staging(root)
      let old = try staging.records(binding: Self.binding)
      XCTAssertFalse(identity.unchanged(staging: staging, records: old, binding: Self.binding))
      try await staging.stage(candidate, records: old, stage2Baseline: Self.stage2)
      let pending = try staging.records(binding: Self.binding)
      XCTAssertFalse(identity.unchanged(staging: staging, records: pending, binding: Self.binding))
      let receipt = root.appendingPathComponent(NativeStage1Update.receiptPath)
      for window: UInt64? in [nil, ExecuteWindow.size] {
        try Self.receipt(
          stage1: candidate.enrolled, stage2Path: candidate.stage2Path, executeWindowSize: window
        ).write(to: receipt)
        let records = try staging.records(binding: Self.binding)
        XCTAssertEqual(
          identity.unchanged(staging: staging, records: records, binding: Self.binding),
          window != nil)
      }
      let current = try staging.records(binding: Self.binding)
      let other = NativeStage1UpdateBinding(
        systemUUID: Self.binding.systemUUID, groupUUID: Self.binding.groupUUID,
        prebootUUID: Self.binding.prebootUUID, espUUID: "55555555-5555-4555-8555-555555555555",
        executeWindow: true)
      XCTAssertFalse(identity.unchanged(staging: staging, records: current, binding: other))
      let newer = try self.identity(for: SHA256Digest(hashing: Data("new release".utf8)))
      XCTAssertFalse(newer.unchanged(staging: staging, records: current, binding: Self.binding))
      let payloads = root.appendingPathComponent(NativeStage1Update.installData + "/AuraPayloads")
      try FileManager.default.removeItem(at: payloads.appendingPathComponent("raw/aura-raw.bin"))
      XCTAssertFalse(identity.unchanged(staging: staging, records: current, binding: Self.binding))
    }

    func testTheResultIsAValidTranscriptForTheApprovedPlan() async throws {
      let (base, plan) = try NativePreservedInstallJournalTests.transcript()
      let candidate = try await Self.candidate()
      let staged = try AppleInstallerTrustCore().validateEngineTranscript(
        NativeStage1Update.transcript(base, planDigest: plan.planDigest, staged: candidate))
      XCTAssertEqual(staged.plan, plan)
      XCTAssertEqual(staged.completion, .awaitingRecovery)
      XCTAssertEqual(staged.checkpoints.map(\.identifier), [NativeStage1Update.checkpoint])
      let unchanged = try AppleInstallerTrustCore().validateEngineTranscript(
        NativeStage1Update.transcript(base, planDigest: plan.planDigest, staged: nil))
      XCTAssertEqual(unchanged.completion, .installed)
      XCTAssertTrue(unchanged.checkpoints.isEmpty)
    }

    // MARK: Staging

    /// A stub System volume with Recovery's inputs, owned by this test.
    func stub(files: [String: Data] = payloadFiles()) throws -> URL {
      let root = FileManager.default.temporaryDirectory.appendingPathComponent(
        "stage1-update-" + UUID().uuidString)
      let data = root.appendingPathComponent(NativeStage1Update.installData)
      for (name, bytes) in files {
        let url = data.appendingPathComponent("AuraPayloads/" + name)
        try FileManager.default.createDirectory(
          at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try bytes.write(to: url)
      }
      try Self.configuration().write(to: data.appendingPathComponent("install-config.json"))
      try Self.manifest().write(to: data.appendingPathComponent("AuraPayloads/manifest.json"))
      let state = root.appendingPathComponent("Aurora/Recovery/State")
      try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
      try Self.receipt().write(to: state.appendingPathComponent("installation.json"))
      addTeardownBlock { try? FileManager.default.removeItem(at: root) }
      return root
    }

    func staging(_ root: URL) throws -> NativeStage1UpdateStaging {
      NativeStage1UpdateStaging(
        system: try NativeHandoffFileTree(root, protected: true, owner: getuid()),
        systemRoot: root, owner: getuid())
    }

    func testStagingReplacesOnlyRecoverysStage1AndItsRecords() async throws {
      let root = try stub()
      let staging = try staging(root)
      let records = try staging.records(binding: Self.binding)
      let candidate = try await Self.candidate()
      let confined = Data("confined stage 2".utf8)
      try await staging.stage(candidate, records: records, stage2Baseline: confined)

      let data = root.appendingPathComponent(NativeStage1Update.installData)
      let payloads = data.appendingPathComponent("AuraPayloads")
      XCTAssertEqual(
        try Data(contentsOf: payloads.appendingPathComponent("raw/aura-raw.bin")), candidate.raw)
      XCTAssertEqual(
        try Data(contentsOf: payloads.appendingPathComponent("macho/aura-boot.macho")),
        candidate.machO)
      XCTAssertEqual(
        try Data(contentsOf: payloads.appendingPathComponent("raw/boot.bin")), confined)
      for (name, bytes) in Self.vendor {
        XCTAssertEqual(try Data(contentsOf: payloads.appendingPathComponent(name)), bytes, name)
      }
      let config =
        try JSONSerialization.jsonObject(
          with: Data(contentsOf: data.appendingPathComponent("install-config.json")))
        as! [String: Any]
      XCTAssertEqual(config["stage2Path"] as? String, "m1n1/boot-ctxr.bin")
      XCTAssertEqual(config["systemUUID"] as? String, Self.binding.systemUUID)
      let manifest =
        try JSONSerialization.jsonObject(
          with: Data(contentsOf: payloads.appendingPathComponent("manifest.json")))
        as! [String: Any]
      XCTAssertEqual(manifest["defaultMode"] as? String, "macho")
      XCTAssertEqual(
        (manifest["modes"] as? [String: [String: String]])?["macho"]?["espPath"],
        "m1n1/boot-ctxr.bin")
      let files = try XCTUnwrap(manifest["files"] as? [String: [String: Any]])
      XCTAssertEqual(files["macho/aura-boot.macho"]?["sha256"] as? String, candidate.enrolledSHA256)
      XCTAssertEqual(manifest["vendorFirmware"] as? [String], Self.vendor.keys.sorted())
      // The receipt is Recovery's: it changes only once the new Stage 1 is enrolled.
      XCTAssertEqual(
        try Data(contentsOf: root.appendingPathComponent(NativeStage1Update.receiptPath)),
        try Self.receipt())
      // Recovery now sees the staged Stage 1 as an update, and nothing is left beside it.
      let restaged = try staging.records(binding: Self.binding)
      XCTAssertEqual(NativeStage1Update.decide(candidate, records: restaged), .update)
      let siblings = try FileManager.default.contentsOfDirectory(
        atPath: root.appendingPathComponent("Aurora/Recovery").path)
      XCTAssertEqual(Set(siblings), ["InstallData", "State"])
    }

    func testStagingStopsWithoutChangesWhenRecoverysCopyWasAltered() async throws {
      let root = try stub()
      let staging = try staging(root)
      let records = try staging.records(binding: Self.binding)
      let tar = root.appendingPathComponent(
        NativeStage1Update.installData + "/AuraPayloads/vendorfw/firmware.tar")
      try Data("altered".utf8).write(to: tar)
      let before = try Data(
        contentsOf: root.appendingPathComponent(
          NativeStage1Update.installData + "/install-config.json"))
      do {
        try await staging.stage(try await Self.candidate(), records: records, stage2Baseline: nil)
        XCTFail("staged over an altered Recovery copy")
      } catch {
        XCTAssertEqual(error as? NativeStage1UpdateError, .changedInstallation)
      }
      XCTAssertEqual(
        try Data(
          contentsOf: root.appendingPathComponent(
            NativeStage1Update.installData + "/install-config.json")), before)
      let siblings = try FileManager.default.contentsOfDirectory(
        atPath: root.appendingPathComponent("Aurora/Recovery").path)
      XCTAssertEqual(Set(siblings), ["InstallData", "State"])
    }

    // MARK: Authorization and failures

    final class Rejecting: MachineOwnerCredentialValidating {
      func validate(_ authorization: MachineOwnerAuthorization) throws {
        throw MachineOwnerCredentialValidationError.rejected
      }
    }

    final class Recording: ImportedEngineHandoffExecuting, @unchecked Sendable {
      var calls = 0
      func execute(
        _ package: ImportedEngineHandoffPackage, authorization: MachineOwnerAuthorization,
        operation: EngineHandoffOperation
      ) async throws -> Data {
        calls += 1
        return Data()
      }
    }

    func testARejectedPasswordStopsTheUpdateBeforeAnyPackageIsRead() async throws {
      let root = FileManager.default.temporaryDirectory.appendingPathComponent(
        "stage1-update-helper-" + UUID().uuidString)
      try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
      defer { try? FileManager.default.removeItem(at: root) }
      let executor = Recording()
      let server = ClosedEngineHelperServer(
        workingDirectory: root, executor: executor, credentialValidator: Rejecting())
      let descriptor = open(root.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
      XCTAssertGreaterThanOrEqual(descriptor, 0)
      let directory = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
      do {
        _ = try await server.submit(
          packageDirectory: directory,
          authorization: MachineOwnerAuthorization(username: "owner", password: Data("pw".utf8)),
          operation: .updateStage1)
        XCTFail("a rejected password reached the update")
      } catch {
        XCTAssertEqual(error as? ClosedEngineHelperError, .invalidMachineOwnerCredentials)
      }
      XCTAssertEqual(executor.calls, 0)
      XCTAssertEqual(EngineHandoffOperation(rawValue: "update-stage1"), .updateStage1)
      // An update writes no install.conf.
      XCTAssertFalse(
        InstallConfRecordPolicy.shouldRecord(operation: .updateStage1, nextAction: .enterRecovery))
    }

    struct UpdateDidNotFail: Error {}

    struct FakeUpdate: NativeStage1UpdateExecuting {
      let result: Result<Data, NativeStage1UpdateFailure>
      func execute(
        _ package: ImportedEngineHandoffPackage, authorization: MachineOwnerAuthorization
      ) async throws -> Data { try result.get() }
    }

    static func package(_ intent: ImportedInstallationIntent = .reinstall)
      -> ImportedEngineHandoffPackage
    {
      let root = URL(fileURLWithPath: "/nonexistent/aurora-stage1-update")
      return ImportedEngineHandoffPackage(
        packageURL: root, manifestURL: root.appendingPathComponent("manifest.json"),
        requestURL: root.appendingPathComponent("request.json"),
        identityURL: root.appendingPathComponent("identity.json"),
        metadataURL: root.appendingPathComponent("metadata.json"),
        payloadURL: root.appendingPathComponent("payload.zip"),
        bindingDigest: "sha256:" + String(repeating: "a", count: 64),
        planDigest: String(repeating: "b", count: 64), deviceIdentifier: "apple,j700",
        storeIdentifier: "disk0", installationIntent: intent)
    }

    func notice(_ failure: NativeStage1UpdateFailure) async throws -> EngineFailureNotice {
      let executor = NativeInstallerExecutor(
        effectiveUserID: { 0 }, stage1Update: FakeUpdate(result: .failure(failure)))
      do {
        _ = try await executor.execute(
          Self.package(),
          authorization: MachineOwnerAuthorization(
            username: "owner", password: Data("secret".utf8)),
          operation: .updateStage1, installConf: nil)
      } catch NativeInstallerExecutionError.engineFailed(let report) {
        XCTAssertFalse(report.redactedStandardErrorTail.contains("secret"))
        return report.notice
      }
      XCTFail("the update did not fail")
      throw UpdateDidNotFail()
    }

    func testTheExecutorRunsOnlyTheUpdateAndSaysWhyItStopped() async throws {
      let executor = NativeInstallerExecutor(
        effectiveUserID: { 0 }, stage1Update: FakeUpdate(result: .success(Data("done".utf8))))
      let authorization = try MachineOwnerAuthorization(
        username: "owner", password: Data("pw".utf8))
      let result = try await executor.execute(
        Self.package(), authorization: authorization, operation: .updateStage1, installConf: nil)
      XCTAssertEqual(result, Data("done".utf8))
      // Only a Reset package can be used to update Stage 1.
      do {
        _ = try await executor.execute(
          Self.package(.fresh), authorization: authorization, operation: .updateStage1,
          installConf: nil)
        XCTFail("a fresh installation's package updated Stage 1")
      } catch {
        XCTAssertEqual(error as? NativeInstallerExecutionError, .nativeReinstallUnavailable)
      }

      let before = try await notice(
        NativeStage1UpdateFailure(
          underlying: NativeStage1UpdateError.missingStage2(path: "m1n1/boot-ctxr.bin"),
          diskChanged: false))
      XCTAssertEqual(before.reason, .bootLoaderUpdateRefused)
      XCTAssertTrue(before.diskUnchanged)
      XCTAssertEqual(
        before.summary, NativeStage1UpdateError.missingStage2(path: "m1n1/boot-ctxr.bin").summary)
      let authorizationFailed = try await notice(
        NativeStage1UpdateFailure(
          underlying: NativeHandoffValidationError.authorizationFailed, diskChanged: true))
      XCTAssertFalse(authorizationFailed.diskUnchanged)
      XCTAssertTrue(authorizationFailed.summary.contains("password"), authorizationFailed.summary)
      let changed = try await notice(
        NativeStage1UpdateFailure(
          underlying: NativePreservedInstallError.changedLayout, diskChanged: false))
      XCTAssertEqual(changed.summary, NativeStage1UpdateError.changedInstallation.summary)
      for error in [
        NativeStage1UpdateError.setupUnfinished, .changedInstallation, .wrongBootMode,
        .unsupportedStage1, .stage1TooLarge(bytes: 70 << 20),
        .notEnoughSpace(requiredBytes: 200 << 20, availableBytes: 1),
        .missingStage2(path: "m1n1/boot-ctxr.bin"),
      ] {
        XCTAssertLessThanOrEqual(
          error.summary.count, EngineFailureNotice.maximumSummaryCharacters, "\(error)")
      }
    }

    // MARK: Fallback download progress & bounded pre-write cancel

    private final class RecordedEvents: @unchecked Sendable {
      private let lock = NSLock()
      private var stepsStorage: [String] = []
      private var detailsStorage: [String?] = []
      private var commandsStorage: [(String, [String])] = []

      func recordStep(_ step: String) { lock.withLock { stepsStorage.append(step) } }
      func recordDetail(_ detail: String?) { lock.withLock { detailsStorage.append(detail) } }
      func recordCommand(_ tool: String, _ args: [String]) {
        lock.withLock { commandsStorage.append((tool, args)) }
      }

      var steps: [String] { lock.withLock { stepsStorage } }
      var details: [String?] { lock.withLock { detailsStorage } }
      var commands: [(String, [String])] { lock.withLock { commandsStorage } }
    }

    private final class CoordinatorTestStager: NativeDeferredPayloadStaging, @unchecked Sendable {
      private let lock = NSLock()
      private var callCountStorage = 0
      private let handler:
        @Sendable (
          PinnedInstallerArtifact, ImportedEngineHandoffPackage, uid_t,
          (@Sendable (ArtifactStagingProgress) -> Void)?
        ) async throws -> Void

      init(
        _ handler:
          @escaping @Sendable (
            PinnedInstallerArtifact, ImportedEngineHandoffPackage, uid_t,
            (@Sendable (ArtifactStagingProgress) -> Void)?
          ) async throws -> Void
      ) {
        self.handler = handler
      }

      var callCount: Int { lock.withLock { callCountStorage } }

      func stage(
        _ artifact: PinnedInstallerArtifact,
        in package: ImportedEngineHandoffPackage,
        owner: uid_t,
        onProgress: (@Sendable (ArtifactStagingProgress) -> Void)?
      ) async throws {
        lock.withLock { callCountStorage += 1 }
        try await handler(artifact, package, owner, onProgress)
      }
    }

    private final class TestSignal: @unchecked Sendable {
      private let lock = NSLock()
      private var signaled = false
      private var waiters: [CheckedContinuation<Void, Never>] = []

      func signal() {
        let pending = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
          signaled = true
          let current = waiters
          waiters.removeAll()
          return current
        }
        for waiter in pending { waiter.resume() }
      }

      func wait() async {
        await withCheckedContinuation { continuation in
          let already = lock.withLock { () -> Bool in
            if signaled { return true }
            waiters.append(continuation)
            return false
          }
          if already { continuation.resume() }
        }
      }
    }

    private final class WriteRecorder: @unchecked Sendable {
      private let lock = NSLock()
      private var recoveryUpdatesStorage = 0
      private var blessCallsStorage = 0
      private var cancelAcceptedStorage: Bool?
      private var lockedOutStorage = false

      func recordRecoveryUpdate(cancelAccepted: Bool? = nil, lockedOut: Bool = false) {
        lock.withLock {
          recoveryUpdatesStorage += 1
          cancelAcceptedStorage = cancelAccepted
          lockedOutStorage = lockedOut
        }
      }

      func recordBless() { lock.withLock { blessCallsStorage += 1 } }

      var recoveryUpdates: Int { lock.withLock { recoveryUpdatesStorage } }
      var blessCalls: Int { lock.withLock { blessCallsStorage } }
      var cancelAcceptedDuringWrite: Bool? { lock.withLock { cancelAcceptedStorage } }
      var lockedOutDuringWrite: Bool { lock.withLock { lockedOutStorage } }
    }

    private struct CoordinatorFixture: Sendable {
      let root: URL
      let systemURL: URL
      let espURL: URL
      let package: ImportedEngineHandoffPackage
      let payloadBytes: Data
      let disks: NativeAPFSPlatform
      let environment: NativeHandoffEnvironment
      let events: RecordedEvents
    }

    private func makeCoordinatorFixture(
      localMatch: Bool
    ) async throws -> CoordinatorFixture {
      let root = FileManager.default.temporaryDirectory.appendingPathComponent(
        "stage1-coord-\(UUID().uuidString.lowercased())", isDirectory: true)
      try FileManager.default.createDirectory(
        at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
      addTeardownBlock { try? FileManager.default.removeItem(at: root) }

      let (rawMetadata, payloadZip, stage1Object) = try await NativeMachOStage1Tests.payload {
        NativeMachOStage1Tests.object(wrapping: $0)
      }
      let matchingDigest = try XCTUnwrap(
        NativeStage1Identity.normalizedDigest(stage1Object)
      ).hexadecimal
      let advertisedDigest =
        localMatch ? matchingDigest : String(repeating: "0", count: 64)
      var metadataObject =
        try JSONSerialization.jsonObject(with: rawMetadata) as! [String: Any]
      var templates = metadataObject["os_list"] as! [[String: Any]]
      templates[0]["aurora_macho_boot"] = [
        "kind": "padded-ctxr-v1",
        "stage1_member": "esp/aurora/stage1.macho",
        "confined_members": ["esp/m1n1/boot-ctxr.bin"],
      ]
      templates[0]["aurora_stage1_identity"] = [
        "kind": "macho-cfg01-v1",
        "sha256": advertisedDigest,
      ]
      metadataObject["os_list"] = templates
      let metadata = try JSONSerialization.data(
        withJSONObject: metadataObject, options: [.sortedKeys, .withoutEscapingSlashes])

      let systemURL = try stub()
      let coreServices = systemURL.appendingPathComponent(
        "System/Library/CoreServices", isDirectory: true)
      try FileManager.default.createDirectory(at: coreServices, withIntermediateDirectories: true)
      try Data("plist".utf8).write(to: coreServices.appendingPathComponent("SystemVersion.plist"))
      try Data("media".utf8).write(
        to: systemURL.appendingPathComponent("IAPhysicalMedia-disabled.plist"))

      if localMatch {
        let archive = try await IPSWArchive.open(
          NativeRawImageWriterTests.Source(bytes: payloadZip))
        let plan = try XCTUnwrap(
          try await NativeESPPayloadPlan.make(
            metadata: metadata, archive: archive, device: "apple,j700", firmware: "26.6.2",
            executeWindow: true))
        let candidate = try NativeStage1UpdateCandidate(plan: plan, espUUID: Self.espUUID)
        let staging = try self.staging(systemURL)
        let oldRecords = try staging.records(binding: Self.binding)
        try await staging.stage(candidate, records: oldRecords, stage2Baseline: Self.stage2)
        try Self.receipt(
          stage1: candidate.enrolled, stage2Path: candidate.stage2Path,
          executeWindowSize: ExecuteWindow.size
        ).write(to: systemURL.appendingPathComponent(NativeStage1Update.receiptPath))
      }

      let espURL = root.appendingPathComponent("esp", isDirectory: true)
      try FileManager.default.createDirectory(
        at: espURL.appendingPathComponent("m1n1", isDirectory: true),
        withIntermediateDirectories: true)
      try Data(repeating: 0xAB, count: 4096).write(
        to: espURL.appendingPathComponent("m1n1/boot-ctxr.bin"))

      let macOSStoreUUID = "AAAAAAAA-0000-4000-8000-000000000001"
      let macOSContainerUUID = "AAAAAAAA-0000-4000-8000-000000000002"
      let macOSGroupUUID = "AAAAAAAA-0000-4000-8000-000000000003"
      let stubStoreUUID = "AAAAAAAA-0000-4000-8000-000000000500"
      let stubContainerUUID = "AAAAAAAA-0000-4000-8000-000000000580"
      let dataVolumeUUID = "44444444-4444-4444-8444-444444444444"
      let recoveryVolumeUUID = "55555555-5555-4555-8555-555555555555"

      let sector: UInt64 = 4096
      let macOSOffset: UInt64 = 314_572_800
      let macOSSize: UInt64 = 200_000_000_000
      let stubOffset = macOSOffset + macOSSize
      let stubSize: UInt64 = 2_499_805_184
      let espOffset = stubOffset + stubSize
      let espSize: UInt64 = 524_288_000
      let bootOffset = espOffset + espSize
      let bootSize: UInt64 = 1 << 30
      let rootOffset = bootOffset + bootSize
      let rootSize: UInt64 = 4 << 30
      let recoveryOffset = rootOffset + rootSize
      let recoverySize: UInt64 = 5_368_709_120
      let diskSize = recoveryOffset + recoverySize + 100 * sector

      let snapshot = RemovalSnapshot(
        disk: "disk0", devicePath: "/dev/disk0", diskSize: diskSize,
        macOSStoreUUID: macOSStoreUUID, macOSContainerUUID: macOSContainerUUID,
        partitions: [
          RemovalPartition(
            identifier: "disk0s1", uuid: "AAAAAAAA-0000-4000-8000-000000000010",
            type: "Apple_APFS_ISC", offset: 24_576, size: macOSOffset - 24_576, name: ""),
          RemovalPartition(
            identifier: "disk0s2", uuid: macOSStoreUUID, type: "Apple_APFS",
            offset: macOSOffset, size: macOSSize, name: ""),
          RemovalPartition(
            identifier: "disk0s4", uuid: stubStoreUUID, type: "Apple_APFS",
            offset: stubOffset, size: stubSize, name: ""),
          RemovalPartition(
            identifier: "disk0s5", uuid: Self.espUUID, type: "EFI",
            offset: espOffset, size: espSize, name: "EFI - AUROR"),
          RemovalPartition(
            identifier: "disk0s6", uuid: "AAAAAAAA-0000-4000-8000-000000000520",
            type: "Linux Filesystem", offset: bootOffset, size: bootSize, name: ""),
          RemovalPartition(
            identifier: "disk0s7", uuid: "AAAAAAAA-0000-4000-8000-000000000530",
            type: "Linux Filesystem", offset: rootOffset, size: rootSize, name: ""),
          RemovalPartition(
            identifier: "disk0s3", uuid: "AAAAAAAA-0000-4000-8000-000000000099",
            type: "Apple_APFS_Recovery", offset: recoveryOffset, size: recoverySize, name: ""),
        ],
        containers: [
          RemovalContainer(
            uuid: macOSContainerUUID, storeUUID: macOSStoreUUID,
            volumes: [
              RemovalVolume(
                uuid: "AAAAAAAA-0000-4000-8000-000000000011", name: "Macintosh HD",
                roles: ["System"], group: macOSGroupUUID, identifier: "disk3s1"),
              RemovalVolume(
                uuid: "AAAAAAAA-0000-4000-8000-000000000012", name: "Data",
                roles: ["Data"], group: macOSGroupUUID, identifier: "disk3s5"),
            ]),
          RemovalContainer(
            uuid: stubContainerUUID, storeUUID: stubStoreUUID,
            volumes: [
              RemovalVolume(
                uuid: Self.binding.systemUUID, name: "Aurora Alarm", roles: ["System"],
                group: Self.binding.groupUUID, identifier: "disk5s1"),
              RemovalVolume(
                uuid: dataVolumeUUID, name: "Aurora Alarm - Data", roles: ["Data"],
                group: Self.binding.groupUUID, identifier: "disk5s2"),
              RemovalVolume(
                uuid: Self.binding.prebootUUID, name: "Preboot", roles: ["Preboot"],
                identifier: "disk5s3"),
              RemovalVolume(
                uuid: recoveryVolumeUUID, name: "Recovery", roles: ["Recovery"],
                identifier: "disk5s4"),
            ]),
        ])
      let containers = [
        NativeContainerFacts(
          storeUUID: macOSStoreUUID, capacity: macOSSize, free: 100_000_000_000,
          preferredMinimum: 50_000_000_000,
          systems: [
            NativeSystemVolumeFacts(
              group: macOSGroupUUID, label: "Macintosh HD", stub: false, version: "26.6.2")
          ]),
        NativeContainerFacts(
          storeUUID: stubStoreUUID, capacity: stubSize, free: 500_000_000,
          preferredMinimum: 0,
          systems: [
            NativeSystemVolumeFacts(
              group: Self.binding.groupUUID, label: "Aurora Alarm", stub: true, version: "26.6.2")
          ]),
      ]
      let collectedDisk = NativeCollectedDisk(snapshot: snapshot, containers: containers)
      let hardware = NativeInspectionHardware(
        chipID: 0x8140, bootVersion: "mBoot-18000.161.10", macOSVersion: "26.6.2",
        recoveryVersion: "25.7.83.0.0,0")
      let firmware = try NativeFirmwareSelection.chooseForPreservedInstall(
        deviceIdentifier: "apple,j700",
        facts: .init(deviceIdentifier: "apple,j700", hardware: hardware),
        metadata: NativeInstallationMetadata(data: metadata),
        policy: NativeInspectionPolicy.sealed())
      let inspection = try AppleInstallerTrustCore().validateEngineTranscript(
        NativeDiskInventory.transcript(
          device: "apple,j700", snapshot: snapshot, containers: containers,
          metadata: NativeInstallationMetadata(data: metadata), stubBytes: firmware.stubBytes))
      let inventory = try XCTUnwrap(inspection.inventory)
      let reinstallCandidate = try XCTUnwrap(
        inventory.candidates.first { $0.kind == "reinstall" && $0.sourceIdentifier == "disk0s4" })
      let metadataDigest = SHA256Digest(hashing: metadata).rawValue
      let payloadDigest = SHA256Digest(hashing: payloadZip).rawValue
      let planRequest = try NativePlanRequest(
        inventory: inventory, candidate: reinstallCandidate,
        requestedLengthBytes: reinstallCandidate.lengthBytes)
      let planIdentity = try NativePlanIdentity(
        engineVersion: NativeExecutionIdentity.version,
        engineDigest: NativeExecutionIdentity.digest,
        metadataDigest: metadataDigest, payloadDigest: payloadDigest)
      let plannedTranscript = try NativeInstallerPlanner.transcript(
        inspection: inspection, request: planRequest, identity: planIdentity)
      let approved = try XCTUnwrap(
        try AppleInstallerTrustCore().validateEngineTranscript(plannedTranscript).plan)

      let packageDir = root.appendingPathComponent("package", isDirectory: true)
      try FileManager.default.createDirectory(
        at: packageDir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
      func writePrivate(_ data: Data, named name: String) throws -> URL {
        let url = packageDir.appendingPathComponent(name)
        try data.write(to: url, options: .withoutOverwriting)
        try FileManager.default.setAttributes([.posixPermissions: 0o400], ofItemAtPath: url.path)
        return url
      }
      let metadataURL = try writePrivate(metadata, named: "installer-data.json")
      let decoderBytes = Data("decoder".utf8)
      let restoreImageURL = try writePrivate(decoderBytes, named: RestoreImageHelper.fileName)
      let templateBytes = Data("recovery-template".utf8)
      let recoveryTemplateURL = try writePrivate(
        templateBytes, named: NativeRecoveryTemplate.archiveFileName)
      let bindingDigest = SHA256Digest(hashing: Data("stage1-binding".utf8)).rawValue

      let deferredPayload = try PinnedInstallerArtifact(
        role: "payload",
        sourceURL: URL(string: "https://example.invalid/aurora-payload.zip")!,
        fileName: "aurora-payload.zip",
        expectedDigest: payloadDigest,
        expectedSizeBytes: UInt64(payloadZip.count))
      let manifestJSON = try Self.json([
        "format": 2,
        "binding_digest": bindingDigest,
        "request_file": "request.json",
        "identity_file": "identity.json",
        "metadata": [
          "file_name": "installer-data.json", "digest": metadataDigest,
          "size_bytes": metadata.count,
        ],
        "payload": [
          "file_name": deferredPayload.fileName, "digest": payloadDigest,
          "size_bytes": payloadZip.count,
        ],
        "restore_image": [
          "file_name": RestoreImageHelper.fileName,
          "digest": SHA256Digest(hashing: decoderBytes).rawValue,
          "size_bytes": decoderBytes.count,
        ],
        "recovery_template": [
          "file_name": NativeRecoveryTemplate.archiveFileName,
          "digest": SHA256Digest(hashing: templateBytes).rawValue,
          "size_bytes": templateBytes.count,
        ],
      ])
      let requestJSON = try Self.json([
        "format": 1,
        "operation": ImportedInstallationIntent.reinstallOperation,
        "plan_digest": approved.planDigest,
        "device_identifier": approved.deviceIdentifier,
        "store_identifier": approved.storeIdentifier,
        "layout_digest": approved.layoutDigest,
        "candidate_kind": approved.candidateKind,
        "source_identifier": approved.sourceIdentifier,
        "offset_bytes": approved.offsetBytes,
        "length_bytes": approved.lengthBytes,
        "engine_version": approved.engineVersion,
        "required_human_steps": approved.requiredHumanSteps,
      ])
      let identityJSON = try Self.json([
        "format": 1,
        "binding_digest": bindingDigest,
        "trust_root_fingerprint": SHA256Digest(hashing: Data("root".utf8)).rawValue,
        "catalog_sequence": 42,
        "catalog_payload_digest": SHA256Digest(hashing: Data("catalog".utf8)).rawValue,
        "plan_digest": approved.planDigest,
        "engine_digest": approved.engineDigest,
        "metadata_digest": approved.metadataDigest,
        "payload_digest": approved.payloadDigest,
      ])
      let manifestURL = try writePrivate(manifestJSON, named: "manifest.json")
      let requestURL = try writePrivate(requestJSON, named: "request.json")
      let identityURL = try writePrivate(identityJSON, named: "identity.json")
      let package = ImportedEngineHandoffPackage(
        packageURL: packageDir, manifestURL: manifestURL, requestURL: requestURL,
        identityURL: identityURL, metadataURL: metadataURL,
        payloadURL: packageDir.appendingPathComponent(deferredPayload.fileName),
        restoreImageURL: restoreImageURL, recoveryTemplateURL: recoveryTemplateURL,
        deferredPayload: deferredPayload, bindingDigest: bindingDigest,
        planDigest: approved.planDigest, deviceIdentifier: approved.deviceIdentifier,
        storeIdentifier: approved.storeIdentifier, installationIntent: .reinstall)

      let facts = NativeAPFSFacts(
        deviceIdentifier: "apple,j700", hardware: hardware, disk: collectedDisk)
      let disks = NativeAPFSPlatform(
        collect: { facts },
        snapshot: { snapshot },
        verifyPartition: { _, _ in },
        verifySourceOwner: { _, _, _, _ in },
        command: { _ in },
        containerReference: { _, _ in "disk5" })

      let events = RecordedEvents()
      let systemPath = systemURL.path
      let espPath = espURL.path
      let systemUUID = Self.binding.systemUUID
      let groupUUID = Self.binding.groupUUID
      let espUUID = Self.espUUID
      let environment = NativeHandoffEnvironment(
        snapshot: { snapshot },
        device: { "apple,j700" },
        command: { tool, args in
          events.recordCommand(tool, args)
          if tool == "/usr/sbin/diskutil", args == ["info", "-plist", "disk5s1"] {
            return try PropertyListSerialization.data(
              fromPropertyList: [
                "VolumeUUID": systemUUID, "MountPoint": systemPath,
                "APFSVolumeGroupID": groupUUID,
              ], format: .xml, options: 0)
          }
          if tool == "/usr/sbin/diskutil", args == ["info", "-plist", "disk0s5"] {
            return try PropertyListSerialization.data(
              fromPropertyList: ["DiskUUID": espUUID, "MountPoint": espPath],
              format: .xml, options: 0)
          }
          if tool == "/usr/sbin/bless", args == ["--getBoot", "--plist"] {
            return try PropertyListSerialization.data(
              fromPropertyList: ["Boot Volume": "disk5s1"], format: .xml, options: 0)
          }
          return Data()
        },
        ownerUUID: { _ in "66666666-6666-4666-8666-666666666666" },
        rawDigest: { _, _ in String(repeating: "0", count: 64) },
        verifyRecovery: { _, _ in },
        owner: getuid(),
        mountRoot: root,
        sourcePrebootMount: root,
        verifyMount: { _, _, _ in })

      return CoordinatorFixture(
        root: root, systemURL: systemURL, espURL: espURL, package: package,
        payloadBytes: payloadZip, disks: disks, environment: environment, events: events)
    }

    func testFallbackDownloadForwardsStatusDetailAndCancelsCleanlyBeforeDiskWrite() async throws {
      let fixture = try await makeCoordinatorFixture(localMatch: false)
      let configBefore = try Data(
        contentsOf: fixture.systemURL.appendingPathComponent(
          NativeStage1Update.installData + "/install-config.json"))
      let enteredDownload = TestSignal()
      let stager = CoordinatorTestStager { artifact, _, _, onProgress in
        onProgress?(
          ArtifactStagingProgress(
            role: artifact.role, fileName: artifact.fileName, phase: .downloading,
            bytesCompleted: 512 << 20, totalBytes: 2 << 30))
        enteredDownload.signal()
        try await Task.sleep(for: .seconds(10))
      }
      let writes = WriteRecorder()
      let rootURL = fixture.root
      let coordinator = NativeStage1UpdateCoordinator(
        owner: getuid(),
        disks: fixture.disks,
        environment: fixture.environment,
        payloadStager: stager,
        validateMetadata: { _, _ in },
        validatePayload: { _ in },
        validateSourceOwner: { _, _ in },
        prepareRecoveryTemplate: { _ in
          let dir = rootURL.appendingPathComponent("rec-\(UUID().uuidString)")
          try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
          return PreparedNativeRecoveryTemplate(
            directory: dir, app: dir, manifest: dir, requirement: "")
        },
        updateRecoveryApp: { _ in writes.recordRecoveryUpdate() },
        bless: { _, _, _ in writes.recordBless() })

      let boundary = HelperCancellationBoundary()
      let authorization = try MachineOwnerAuthorization(
        username: "owner", password: Data("pw".utf8))
      let events = fixture.events

      let caughtCancellation = TestSignal()
      let running = Task {
        defer { boundary.detach() }
        do {
          _ = try await HelperCancellationBoundary.$current.withValue(boundary) {
            try await InstallerTimingRecorder.attempt(
              EngineHandoffOperation.updateStage1.rawValue,
              observe: { events.recordStep($0) },
              observeDetail: { events.recordDetail($0) }
            ) {
              try await coordinator.execute(fixture.package, authorization: authorization)
            }
          }
          XCTFail("Expected fallback download cancellation")
        } catch is CancellationError {
          caughtCancellation.signal()
        } catch {
          XCTFail("Expected CancellationError, got \(error)")
        }
      }
      boundary.attach(running)

      await enteredDownload.wait()
      XCTAssertTrue(
        events.details.contains { $0?.contains("Downloading OS image") == true },
        "\(events.details)")
      XCTAssertTrue(boundary.cancelIfSafe())
      await running.value
      await caughtCancellation.wait()

      XCTAssertEqual(stager.callCount, 1)
      XCTAssertNil(events.details.last ?? "non-nil", "statusDetail must clear after cancel")
      XCTAssertFalse(events.steps.contains(NativeStage1UpdatePhase.diskMutationStep))
      XCTAssertFalse(
        events.commands.contains { $0.0 == "/sbin/mount" && $0.1.contains("-w") },
        "cancel before disk write must never remount read-write")
      XCTAssertEqual(writes.recoveryUpdates, 0)
      XCTAssertEqual(writes.blessCalls, 0)
      XCTAssertEqual(
        try Data(
          contentsOf: fixture.systemURL.appendingPathComponent(
            NativeStage1Update.installData + "/install-config.json")),
        configBefore)

      // NativeInstallerExecutor propagates pre-write CancellationError without
      // turning it into an engineFailed failure report.
      struct CancellingUpdate: NativeStage1UpdateExecuting {
        func execute(
          _: ImportedEngineHandoffPackage, authorization _: MachineOwnerAuthorization
        ) async throws -> Data {
          throw CancellationError()
        }
      }
      let executor = NativeInstallerExecutor(
        effectiveUserID: { 0 }, stage1Update: CancellingUpdate())
      do {
        _ = try await executor.execute(
          Self.package(), authorization: authorization, operation: .updateStage1, installConf: nil)
        XCTFail("Expected CancellationError")
      } catch is CancellationError {
      } catch {
        XCTFail("Expected CancellationError, got \(error)")
      }
    }

    func testDiskMutationEmitsWriteStepAndLocksOutCancel() async throws {
      let fixture = try await makeCoordinatorFixture(localMatch: false)
      let payloadBytes = fixture.payloadBytes
      let stager = CoordinatorTestStager { artifact, package, _, onProgress in
        onProgress?(
          ArtifactStagingProgress(
            role: artifact.role, fileName: artifact.fileName, phase: .downloading,
            bytesCompleted: UInt64(payloadBytes.count), totalBytes: UInt64(payloadBytes.count)))
        try payloadBytes.write(to: package.payloadURL, options: .withoutOverwriting)
        try FileManager.default.setAttributes(
          [.posixPermissions: 0o400], ofItemAtPath: package.payloadURL.path)
      }
      let boundary = HelperCancellationBoundary()
      let events = fixture.events
      let writes = WriteRecorder()
      let rootURL = fixture.root
      let coordinator = NativeStage1UpdateCoordinator(
        owner: getuid(),
        disks: fixture.disks,
        environment: fixture.environment,
        payloadStager: stager,
        validateMetadata: { _, _ in },
        validatePayload: { _ in },
        validateSourceOwner: { _, _ in },
        prepareRecoveryTemplate: { _ in
          let dir = rootURL.appendingPathComponent("rec-\(UUID().uuidString)")
          try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
          return PreparedNativeRecoveryTemplate(
            directory: dir, app: dir, manifest: dir, requirement: "")
        },
        updateRecoveryApp: { _ in
          let accepted = boundary.cancelIfSafe()
          let locked = boundary.isCancellationLockedOut
          writes.recordRecoveryUpdate(cancelAccepted: accepted, lockedOut: locked)
        },
        bless: { _, _, _ in writes.recordBless() })

      let authorization = try MachineOwnerAuthorization(
        username: "owner", password: Data("pw".utf8))
      let transcript = try await HelperCancellationBoundary.$current.withValue(boundary) {
        try await InstallerTimingRecorder.attempt(
          EngineHandoffOperation.updateStage1.rawValue,
          observe: { events.recordStep($0) },
          observeDetail: { events.recordDetail($0) }
        ) {
          try await coordinator.execute(fixture.package, authorization: authorization)
        }
      }

      let validated = try AppleInstallerTrustCore().validateEngineTranscript(transcript)
      XCTAssertEqual(validated.completion, .awaitingRecovery)
      XCTAssertEqual(stager.callCount, 1)
      XCTAssertTrue(
        events.details.contains { $0?.contains("Downloading OS image") == true },
        "\(events.details)")
      XCTAssertTrue(events.steps.contains(NativeStage1UpdatePhase.diskMutationStep))
      XCTAssertEqual(writes.cancelAcceptedDuringWrite, false)
      XCTAssertTrue(writes.lockedOutDuringWrite)
      XCTAssertEqual(writes.blessCalls, 1)
    }

    func testLocalMatchFastPathSkipsFallbackDownloadAndEmitsNoDownloadDetail() async throws {
      let fixture = try await makeCoordinatorFixture(localMatch: true)
      let stager = CoordinatorTestStager { _, _, _, _ in
        XCTFail("Local Stage 1 match must not download the OS image")
      }
      let events = fixture.events
      let coordinator = NativeStage1UpdateCoordinator(
        owner: getuid(),
        disks: fixture.disks,
        environment: fixture.environment,
        payloadStager: stager,
        validateMetadata: { _, _ in },
        validatePayload: { _ in XCTFail("Local Stage 1 match must not validate payload") },
        validateSourceOwner: { _, _ in },
        prepareRecoveryTemplate: { _ in
          XCTFail("Local Stage 1 match must not prepare recovery template")
          throw NativeStage1UpdateError.changedInstallation
        },
        updateRecoveryApp: { _ in XCTFail("Local Stage 1 match must not touch Recovery") },
        bless: { _, _, _ in XCTFail("Local Stage 1 match must not bless") })

      let authorization = try MachineOwnerAuthorization(
        username: "owner", password: Data("pw".utf8))
      let transcript = try await InstallerTimingRecorder.attempt(
        EngineHandoffOperation.updateStage1.rawValue,
        observe: { events.recordStep($0) },
        observeDetail: { events.recordDetail($0) }
      ) {
        try await coordinator.execute(fixture.package, authorization: authorization)
      }

      let validated = try AppleInstallerTrustCore().validateEngineTranscript(transcript)
      XCTAssertEqual(validated.completion, .installed)
      XCTAssertEqual(stager.callCount, 0)
      XCTAssertTrue(events.details.isEmpty)
      XCTAssertFalse(events.steps.contains(NativeStage1UpdatePhase.diskMutationStep))
      XCTAssertFalse(events.commands.contains { $0.0 == "/sbin/mount" && $0.1.contains("-w") })
    }
  }
#endif
