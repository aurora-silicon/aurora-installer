#if os(macOS)
  import AuroraFirmware
  import Darwin
  import Foundation
  import RecoveryAccountCore
  import XCTest
  @testable import AuroraAppleInstallerTrustCore

  final class VendorFirmwareProvenanceTests: XCTestCase, @unchecked Sendable {
    static let systemUUID = "11111111-1111-4111-8111-111111111111"
    static let groupUUID = "22222222-2222-4222-8222-222222222222"
    static let prebootUUID = "33333333-3333-4333-8333-333333333333"
    static let espUUID = "44444444-4444-4444-8444-444444444444"
    static let planDigest = String(repeating: "a", count: 64)
    static let sourceBinding = String(repeating: "b", count: 64)

    static let target = VendorFirmwareTargetBinding(
      systemUUID: systemUUID,
      groupUUID: groupUUID,
      prebootUUID: prebootUUID,
      espUUID: espUUID,
      planDigest: planDigest,
      sourceBinding: sourceBinding)

    static func json(_ object: [String: Any]) throws -> Data {
      try JSONSerialization.data(
        withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
    }

    /// Creates a synthetic, fully verified `Aurora/Recovery/InstallData` tree
    /// and matching enrolled `installation.json` bytes under a temporary root.
    func makeSyntheticBaseline(
      in root: URL,
      includeProvenance: Bool = true,
      origin: String = VendorFirmwareProvenance.trustedOrigin
    ) throws -> (installData: URL, receipt: Data, archiveData: Data, archiveSHA256: String) {
      let fm = FileManager.default
      let installData = root.appendingPathComponent("InstallData", isDirectory: true)
      let payloads = installData.appendingPathComponent("AuraPayloads", isDirectory: true)
      let archiveData = Data("synthetic-per-mac-vendorfw-cpio-bytes".utf8)
      let files: [String: Data] = [
        "raw/aura-raw.bin": Data("stage1-raw".utf8),
        "raw/boot.bin": Data("stage2-boot".utf8),
        "macho/aura-boot.macho": Data("stage1-macho".utf8),
        "vendorfw/firmware.tar": Data("synthetic-tar".utf8),
        "vendorfw/firmware.cpio": archiveData,
        "vendorfw/manifest.txt": Data("manifest\n".utf8),
      ]
      for (name, bytes) in files {
        let dest = payloads.appendingPathComponent(name)
        try fm.createDirectory(
          at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
        try bytes.write(to: dest)
      }
      let archiveSHA256 = VendorFirmwareProvenance.sha256(archiveData)
      var manifest: [String: Any] = [
        "schema": 2,
        "defaultMode": "macho",
        "modes": ["macho": ["espPath": "m1n1/boot-ctxr.bin"]],
        "vendorFirmware": VendorFirmwareProvenance.requiredVendorPaths.sorted(),
        "files": files.mapValues {
          ["sha256": VendorFirmwareProvenance.sha256($0), "bytes": $0.count] as [String: Any]
        },
      ]
      if includeProvenance {
        let prov = VendorFirmwareProvenanceRecord(
          origin: origin,
          planDigest: Self.planDigest,
          sourceBinding: Self.sourceBinding,
          systemUUID: Self.systemUUID,
          groupUUID: Self.groupUUID,
          prebootUUID: Self.prebootUUID,
          espUUID: Self.espUUID,
          archiveSHA256: archiveSHA256,
          archiveBytes: archiveData.count)
        manifest["vendorFirmwareProvenance"] = prov.jsonDictionary()
      }
      let manifestData = try Self.json(manifest)
      try manifestData.write(to: payloads.appendingPathComponent("manifest.json"))

      var config: [String: Any] = [
        "schema": 2,
        "volumeName": "Aurora Test",
        "systemUUID": Self.systemUUID,
        "groupUUID": Self.groupUUID,
        "prebootUUID": Self.prebootUUID,
        "espUUID": Self.espUUID,
        "bootMode": "macho",
        "stage2Path": "m1n1/boot-ctxr.bin",
        "bootstrap": NSNull(),
      ]
      var receipt: [String: Any] = [
        "schema": 1,
        "status": "installed",
        "mode": "macho",
        "stage2Path": "m1n1/boot-ctxr.bin",
        "stage1SHA256": VendorFirmwareProvenance.sha256(files["macho/aura-boot.macho"]!),
        "stage2SHA256": VendorFirmwareProvenance.sha256(files["raw/boot.bin"]!),
        "recoveryAccountRequired": true,
      ]
      if includeProvenance {
        let commitment = VendorFirmwareCommitment(
          origin: origin,
          planDigest: Self.planDigest,
          sourceBinding: Self.sourceBinding,
          archiveSHA256: archiveSHA256,
          archiveBytes: archiveData.count,
          manifestSHA256: VendorFirmwareProvenance.sha256(manifestData))
        config["vendorFirmwareCommitment"] = commitment.jsonDictionary()
        for (k, v) in commitment.receiptFields() {
          receipt[k] = v
        }
      }
      try Self.json(config).write(to: installData.appendingPathComponent("install-config.json"))
      return (installData, try Self.json(receipt), archiveData, archiveSHA256)
    }

    func testPreESPExtractionAndESPSwapInvariance() async throws {
      let fixture = try await NativeInstallationFinishingTests.Fixture()
      let receipt = try await fixture.prepareVendor()
      let extracted = try XCTUnwrap(receipt.extractedFirmware)
      XCTAssertEqual(receipt.files[VendorFirmwareProvenance.archivePath], extracted)
      XCTAssertEqual(extracted.sha256.count, 64)
      XCTAssertGreaterThan(extracted.bytes, 0)

      let receiptBytes = try Data(contentsOf: fixture.vendorEvidence)
      let espCpio = fixture.esp.esp.appendingPathComponent(VendorFirmwareProvenance.archivePath)
      let originalBytes = try Data(contentsOf: espCpio)
      XCTAssertEqual(VendorFirmwareProvenance.sha256(originalBytes), extracted.sha256)
      XCTAssertEqual(originalBytes.count, extracted.bytes)

      // Simulate firmware.cpio changing on the mutable ESP after extraction.
      try Data("changed-esp-firmware-cpio".utf8).write(to: espCpio, options: .atomic)

      // 1. Exported approved digest MUST still be the pre-ESP digest D.
      let approved = try VendorFirmwareProvenance.approvedDigest(
        fromReceiptData: receiptBytes,
        expectedPlan: fixture.base.approved.planDigest,
        expectedGroupUUID: receipt.groupUUID,
        expectedESPUUID: receipt.espUUID,
        expectedSourceBinding: receipt.sourceBinding)
      XCTAssertEqual(approved.sha256, extracted.sha256)
      XCTAssertEqual(approved.bytes, extracted.bytes)
      XCTAssertEqual(approved.origin, VendorFirmwareProvenance.trustedOrigin)
      XCTAssertTrue(approved.formattedOwnerReport.contains("sha256:\(extracted.sha256)"))

      // 2. Recovery staging readback MUST refuse the modified ESP file.
      do {
        try await fixture.prepareRecovery()
        XCTFail("prepareRecovery accepted a tampered ESP firmware.cpio")
      } catch {
        XCTAssertEqual(error as? NativeHandoffValidationError, .changedContent)
      }
    }

    func testRecoveryStagingCommitsProvenanceAndRefusesHandEditedManifest() async throws {
      let fixture = try await NativeInstallationFinishingTests.Fixture()
      let receipt = try await fixture.prepareVendor()
      let extracted = try XCTUnwrap(receipt.extractedFirmware)
      try await fixture.prepareRecovery()

      let installData = fixture.system.appendingPathComponent("Aurora/Recovery/InstallData")
      let configData = try Data(
        contentsOf: installData.appendingPathComponent("install-config.json"))
      let config = try XCTUnwrap(
        JSONSerialization.jsonObject(with: configData) as? [String: Any])
      let binding = VendorFirmwareTargetBinding(
        systemUUID: try XCTUnwrap(config["systemUUID"] as? String),
        groupUUID: try XCTUnwrap(config["groupUUID"] as? String),
        prebootUUID: try XCTUnwrap(config["prebootUUID"] as? String),
        espUUID: try XCTUnwrap(config["espUUID"] as? String),
        planDigest: fixture.base.approved.planDigest,
        sourceBinding: receipt.sourceBinding)

      let verified = try VendorFirmwareProvenance.verifyBaseline(
        installDataRoot: installData, expectedTarget: binding)
      XCTAssertEqual(verified.sha256, extracted.sha256)
      XCTAssertEqual(verified.bytes, extracted.bytes)

      // Hand-editing AuraPayloads/manifest.json MUST be refused even if the
      // modified file keeps valid JSON schema and updates both files[] and provenance.
      let manifestURL = installData.appendingPathComponent("AuraPayloads/manifest.json")
      var manifest = try XCTUnwrap(
        JSONSerialization.jsonObject(with: Data(contentsOf: manifestURL)) as? [String: Any])
      let forgedArchive = Data("forged-firmware-cpio".utf8)
      let forgedSHA = VendorFirmwareProvenance.sha256(forgedArchive)
      try forgedArchive.write(
        to: installData.appendingPathComponent("AuraPayloads/vendorfw/firmware.cpio"))
      var files = try XCTUnwrap(manifest["files"] as? [String: [String: Any]])
      files["vendorfw/firmware.cpio"] = ["sha256": forgedSHA, "bytes": forgedArchive.count]
      manifest["files"] = files
      var prov = try XCTUnwrap(manifest["vendorFirmwareProvenance"] as? [String: Any])
      prov["archiveSHA256"] = forgedSHA
      prov["archiveBytes"] = forgedArchive.count
      manifest["vendorFirmwareProvenance"] = prov
      try Self.json(manifest).write(to: manifestURL)

      XCTAssertThrowsError(
        try VendorFirmwareProvenance.verifyBaseline(
          installDataRoot: installData, expectedTarget: binding)
      ) { error in
        if case .tamperedExternalManifest = error as? VendorFirmwareProvenanceError {
          return
        }
        XCTFail("Expected tamperedExternalManifest, got \(error)")
      }
    }

    func testRefusesWrongGroupESPPlanAndSourceBinding() throws {
      let root = FileManager.default.temporaryDirectory.appendingPathComponent(
        "vendorfw-target-" + UUID().uuidString)
      try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
      defer { try? FileManager.default.removeItem(at: root) }
      let built = try makeSyntheticBaseline(in: root)

      let verified = try VendorFirmwareProvenance.verifyBaseline(
        installDataRoot: built.installData,
        expectedTarget: Self.target,
        installationReceiptData: built.receipt,
        requireInstallationReceiptBinding: true)
      XCTAssertEqual(verified.sha256, built.archiveSHA256)
      XCTAssertEqual(verified.bytes, built.archiveData.count)

      let mismatchedTargets: [(String, VendorFirmwareTargetBinding)] = [
        (
          "wrong systemUUID",
          VendorFirmwareTargetBinding(
            systemUUID: "99999999-1111-4111-8111-111111111111", groupUUID: Self.groupUUID,
            prebootUUID: Self.prebootUUID, espUUID: Self.espUUID,
            planDigest: Self.planDigest, sourceBinding: Self.sourceBinding)
        ),
        (
          "wrong groupUUID",
          VendorFirmwareTargetBinding(
            systemUUID: Self.systemUUID, groupUUID: "99999999-2222-4222-8222-222222222222",
            prebootUUID: Self.prebootUUID, espUUID: Self.espUUID,
            planDigest: Self.planDigest, sourceBinding: Self.sourceBinding)
        ),
        (
          "wrong prebootUUID",
          VendorFirmwareTargetBinding(
            systemUUID: Self.systemUUID, groupUUID: Self.groupUUID,
            prebootUUID: "99999999-3333-4333-8333-333333333333", espUUID: Self.espUUID,
            planDigest: Self.planDigest, sourceBinding: Self.sourceBinding)
        ),
        (
          "wrong espUUID",
          VendorFirmwareTargetBinding(
            systemUUID: Self.systemUUID, groupUUID: Self.groupUUID,
            prebootUUID: Self.prebootUUID, espUUID: "99999999-4444-4444-8444-444444444444",
            planDigest: Self.planDigest, sourceBinding: Self.sourceBinding)
        ),
        (
          "wrong planDigest",
          VendorFirmwareTargetBinding(
            systemUUID: Self.systemUUID, groupUUID: Self.groupUUID,
            prebootUUID: Self.prebootUUID, espUUID: Self.espUUID,
            planDigest: String(repeating: "f", count: 64), sourceBinding: Self.sourceBinding)
        ),
        (
          "wrong sourceBinding",
          VendorFirmwareTargetBinding(
            systemUUID: Self.systemUUID, groupUUID: Self.groupUUID,
            prebootUUID: Self.prebootUUID, espUUID: Self.espUUID,
            planDigest: Self.planDigest, sourceBinding: String(repeating: "e", count: 64))
        ),
      ]
      for (label, wrong) in mismatchedTargets {
        XCTAssertThrowsError(
          try VendorFirmwareProvenance.verifyBaseline(
            installDataRoot: built.installData,
            expectedTarget: wrong,
            installationReceiptData: built.receipt,
            requireInstallationReceiptBinding: true),
          label
        ) { error in
          if case .targetMismatch = error as? VendorFirmwareProvenanceError {
            return
          }
          XCTFail("\(label): expected targetMismatch, got \(error)")
        }
      }
    }

    func testStrictParserRefusesDuplicateKeysMalformedTruncatedAndBadTypes() throws {
      let dupTop = Data(#"{"schema":2,"schema":2}"#.utf8)
      XCTAssertThrowsError(try StrictJSONScanner.parse(dupTop, maximumBytes: 4096)) { error in
        if case .duplicateKey = error as? VendorFirmwareProvenanceError { return }
        XCTFail("Expected duplicateKey, got \(error)")
      }

      let shaA = String(repeating: "a", count: 64)
      let shaB = String(repeating: "b", count: 64)
      let dupNested = Data(
        (#"{"schema":2,"files":{"vendorfw/firmware.cpio":{"sha256":"\#(shaA)","bytes":10},"#
          + #""vendorfw/firmware.cpio":{"sha256":"\#(shaB)","bytes":10}}}"#).utf8)
      XCTAssertThrowsError(
        try VendorFirmwareProvenance.parseManifestProvenance(manifestData: dupNested)
      ) { error in
        if case .duplicateKey = error as? VendorFirmwareProvenanceError { return }
        XCTFail("Expected duplicateKey, got \(error)")
      }

      for bad in [
        Data(),
        Data("{".utf8),
        Data(#"{"schema":2} trailing"#.utf8),
        Data([0x22, 0xFF, 0xFE, 0x22]),
      ] {
        XCTAssertThrowsError(try StrictJSONScanner.parse(bad, maximumBytes: 4096)) { error in
          if case .malformedJSON = error as? VendorFirmwareProvenanceError { return }
          XCTFail("Expected malformedJSON, got \(error)")
        }
      }

      // Duplicate entry in vendorFirmware array MUST be refused.
      let root = FileManager.default.temporaryDirectory.appendingPathComponent(
        "vendorfw-bad-manifest-" + UUID().uuidString)
      try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
      defer { try? FileManager.default.removeItem(at: root) }
      let built = try makeSyntheticBaseline(in: root)
      let manifestURL = built.installData.appendingPathComponent("AuraPayloads/manifest.json")
      let validManifest = try XCTUnwrap(
        JSONSerialization.jsonObject(with: Data(contentsOf: manifestURL)) as? [String: Any])

      var dupEntry = validManifest
      dupEntry["vendorFirmware"] =
        VendorFirmwareProvenance.requiredVendorPaths + [
          "vendorfw/firmware.cpio"
        ]
      XCTAssertThrowsError(
        try VendorFirmwareProvenance.parseManifestProvenance(manifestData: Self.json(dupEntry))
      ) { error in
        if case .duplicateFirmwareEntry = error as? VendorFirmwareProvenanceError { return }
        XCTFail("Expected duplicateFirmwareEntry, got \(error)")
      }

      var missingEntry = validManifest
      missingEntry["vendorFirmware"] = ["vendorfw/firmware.tar", "vendorfw/manifest.txt"]
      XCTAssertThrowsError(
        try VendorFirmwareProvenance.parseManifestProvenance(manifestData: Self.json(missingEntry))
      ) { error in
        if case .missingFirmwareEntry = error as? VendorFirmwareProvenanceError { return }
        XCTFail("Expected missingFirmwareEntry, got \(error)")
      }

      // Boolean instead of integer schema or zero byte length MUST be refused.
      var badSchema = validManifest
      badSchema["schema"] = true
      XCTAssertThrowsError(
        try VendorFirmwareProvenance.parseManifestProvenance(manifestData: Self.json(badSchema)))

      var zeroBytes = validManifest
      var prov = try XCTUnwrap(zeroBytes["vendorFirmwareProvenance"] as? [String: Any])
      prov["archiveBytes"] = 0
      zeroBytes["vendorFirmwareProvenance"] = prov
      XCTAssertThrowsError(
        try VendorFirmwareProvenance.parseManifestProvenance(manifestData: Self.json(zeroBytes)))
    }

    func testRefusesLegacyESPDerivedBaselineWhileLegacyStage1RecordsStillWork() throws {
      let root = FileManager.default.temporaryDirectory.appendingPathComponent(
        "vendorfw-legacy-" + UUID().uuidString)
      try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
      defer { try? FileManager.default.removeItem(at: root) }

      // 1. Legacy baseline with no provenance/commitment (as written by older
      // installers or aurora_recovery.stage from the mutable ESP).
      let legacy = try makeSyntheticBaseline(
        in: root.appendingPathComponent("no-prov"), includeProvenance: false)
      XCTAssertThrowsError(
        try VendorFirmwareProvenance.verifyBaseline(
          installDataRoot: legacy.installData, expectedTarget: Self.target)
      ) { error in
        if case .legacyOrUntrustedProvenance = error as? VendorFirmwareProvenanceError { return }
        XCTFail("Expected legacyOrUntrustedProvenance, got \(error)")
      }

      // 2. Explicit untrusted/ESP origin MUST also be refused.
      let espOrigin = try makeSyntheticBaseline(
        in: root.appendingPathComponent("esp-origin"),
        includeProvenance: true, origin: "esp-restage-v1")
      XCTAssertThrowsError(
        try VendorFirmwareProvenance.verifyBaseline(
          installDataRoot: espOrigin.installData, expectedTarget: Self.target)
      ) { error in
        if case .legacyOrUntrustedProvenance = error as? VendorFirmwareProvenanceError { return }
        XCTFail("Expected legacyOrUntrustedProvenance, got \(error)")
      }

      // 3. Existing legacy Stage 1 update recognition still works without error.
      let stage1Binding = NativeStage1UpdateBinding(
        systemUUID: Self.systemUUID, groupUUID: Self.groupUUID,
        prebootUUID: Self.prebootUUID, espUUID: Self.espUUID, executeWindow: true)
      let configData = try Data(
        contentsOf: legacy.installData.appendingPathComponent("install-config.json"))
      let manifestData = try Data(
        contentsOf: legacy.installData.appendingPathComponent("AuraPayloads/manifest.json"))
      let recognized = try NativeStage1Update.records(
        configuration: configData, manifest: manifestData,
        receipt: legacy.receipt, pending: false, binding: stage1Binding)
      XCTAssertNil(recognized.configuration["vendorFirmwareCommitment"])
    }

    func testRefusesSymlinkedBaselineRootConfigManifestAndArchive() throws {
      let fm = FileManager.default
      let root = fm.temporaryDirectory.appendingPathComponent(
        "vendorfw-symlink-" + UUID().uuidString)
      try fm.createDirectory(at: root, withIntermediateDirectories: true)
      defer { try? fm.removeItem(at: root) }
      let built = try makeSyntheticBaseline(in: root)

      // Symlinked root
      let rootLink = root.appendingPathComponent("InstallDataLink")
      try fm.createSymbolicLink(at: rootLink, withDestinationURL: built.installData)
      XCTAssertThrowsError(
        try VendorFirmwareProvenance.verifyBaseline(
          installDataRoot: rootLink, expectedTarget: Self.target)
      ) { error in
        if case .symlinkOrUnsafePath = error as? VendorFirmwareProvenanceError { return }
        XCTFail("Expected symlinkOrUnsafePath for root link, got \(error)")
      }

      // Symlinked archive
      let archiveURL = built.installData.appendingPathComponent(
        "AuraPayloads/vendorfw/firmware.cpio")
      let relocated = root.appendingPathComponent("relocated.cpio")
      try built.archiveData.write(to: relocated)
      try fm.removeItem(at: archiveURL)
      try fm.createSymbolicLink(at: archiveURL, withDestinationURL: relocated)
      XCTAssertThrowsError(
        try VendorFirmwareProvenance.verifyBaseline(
          installDataRoot: built.installData, expectedTarget: Self.target)
      ) { error in
        if case .symlinkOrUnsafePath = error as? VendorFirmwareProvenanceError { return }
        XCTFail("Expected symlinkOrUnsafePath for archive link, got \(error)")
      }
    }

    func testStage1UpdateRebindsCommitmentAndStartupSlotStripsClonedCommitment() async throws {
      let root = FileManager.default.temporaryDirectory.appendingPathComponent(
        "vendorfw-stage1-" + UUID().uuidString)
      try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
      defer { try? FileManager.default.removeItem(at: root) }
      let built = try makeSyntheticBaseline(in: root)

      let systemRoot = root.appendingPathComponent("System", isDirectory: true)
      let recoveryDir = systemRoot.appendingPathComponent("Aurora/Recovery", isDirectory: true)
      try FileManager.default.createDirectory(at: recoveryDir, withIntermediateDirectories: true)
      try FileManager.default.moveItem(
        at: built.installData, to: recoveryDir.appendingPathComponent("InstallData"))
      let stateDir = recoveryDir.appendingPathComponent("State", isDirectory: true)
      try FileManager.default.createDirectory(at: stateDir, withIntermediateDirectories: true)
      try built.receipt.write(to: stateDir.appendingPathComponent("installation.json"))

      let binding = NativeStage1UpdateBinding(
        systemUUID: Self.systemUUID, groupUUID: Self.groupUUID,
        prebootUUID: Self.prebootUUID, espUUID: Self.espUUID, executeWindow: true)
      let staging = NativeStage1UpdateStaging(
        system: try NativeHandoffFileTree(systemRoot, protected: true, owner: getuid()),
        systemRoot: systemRoot, owner: getuid())
      let records = try staging.records(binding: binding)
      let candidate = try await NativeStage1UpdateTests.candidate()
      try await staging.stage(
        candidate, records: records, stage2Baseline: Data("updated-stage2".utf8))

      // Re-verifying the staged baseline after Stage 1 update MUST succeed with
      // the exact same pre-ESP archive digest D and updated manifestSHA256.
      let updatedInstallData = recoveryDir.appendingPathComponent("InstallData")
      let verified = try VendorFirmwareProvenance.verifyBaseline(
        installDataRoot: updatedInstallData, expectedTarget: Self.target)
      XCTAssertEqual(verified.sha256, built.archiveSHA256)
      XCTAssertEqual(verified.bytes, built.archiveData.count)

      // Cloning into a startup firmware slot accepts the provenanced input and
      // strips vendorFirmwareCommitment from the cloned slot's config.
      let cfgData = try Data(
        contentsOf: updatedInstallData.appendingPathComponent("install-config.json"))
      let mfData = try Data(
        contentsOf: updatedInstallData.appendingPathComponent("AuraPayloads/manifest.json"))
      let slotInstall = NativeStartupFirmwareSlot.Installation(
        title: "Aurora Test", espUUID: Self.espUUID, stubBytes: 2_500_000_000,
        endOffset: 300 << 30, build: "22G74", version: "13.5")
      let slotTarget = NativeFirmwareSelection(
        version: "27.2",
        sourceURL: URL(string: "https://example.test/UniversalMac_27.2_26B123_Restore.ipsw")!,
        stubBytes: 6_000_000_000,
        pin: NativeFirmwarePin(
          build: "26B123", sourceBytes: 25_000_000_000,
          manifestSHA256: "sha256:" + String(repeating: "0", count: 64)))
      let slotDecision = try NativeStartupFirmwareSlot.decide(
        installation: slotInstall, slots: [], target: slotTarget,
        space: NativeStartupFirmwareSlot.Space(
          free: [.init(offset: 300 << 30, size: 20 << 30)],
          macOSShrinkableBytes: 100 << 30))
      guard case .create(let slotPlan) = slotDecision else {
        XCTFail("Expected startup firmware slot plan")
        return
      }
      let slotInputs = try NativeStartupFirmwareSlot.recoveryInputs(
        configuration: cfgData,
        manifest: mfData,
        installation: slotInstall,
        slot: NativeStartupFirmwareSlot.SlotVolumes(
          title: slotPlan.title,
          systemUUID: "AAAAAAAA-1111-4111-8111-111111111111",
          groupUUID: "BBBBBBBB-2222-4222-8222-222222222222",
          prebootUUID: "CCCCCCCC-3333-4333-8333-333333333333"),
        plan: slotPlan)
      let clonedConfig = try XCTUnwrap(
        JSONSerialization.jsonObject(with: slotInputs.configuration) as? [String: Any])
      XCTAssertNil(clonedConfig["vendorFirmwareCommitment"])
    }

    func testFormattedOwnerReportShowsFullUnshortenedSHA256AndByteLength() {
      let digest = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
      let summary = VendorFirmwareDigestSummary(
        sha256: digest,
        bytes: 4_194_304,
        planDigest: Self.planDigest,
        sourceBinding: Self.sourceBinding)
      let report = summary.formattedOwnerReport
      XCTAssertTrue(report.contains("sha256:\(digest)"))
      XCTAssertTrue(report.contains("Exact bytes: 4194304"))
      XCTAssertTrue(report.contains("check this Mac's firmware files"))
      XCTAssertFalse(report.contains("vendorfw-sha256"))
      XCTAssertFalse(report.contains("aurora-secboot"))
      XCTAssertFalse(report.contains("<kver>"))
    }

    func testRecoveryHandoffJournalExportIsImmuneToESPSwap() throws {
      let fm = FileManager.default
      let root = fm.temporaryDirectory.appendingPathComponent(
        "vendorfw-handoff-journal-" + UUID().uuidString)
      try fm.createDirectory(at: root, withIntermediateDirectories: true)
      defer { try? fm.removeItem(at: root) }

      let journalFile = root.appendingPathComponent(String(repeating: "f", count: 64) + ".jsonl")
      let rows: [[String: Any]] = [
        ["schema_version": 1, "sequence": 1, "type": "inspection", "payload": [:]],
        ["schema_version": 1, "sequence": 2, "type": "inventory", "payload": [:]],
        [
          "schema_version": 1, "sequence": 3, "type": "plan",
          "payload": ["plan_digest": Self.planDigest],
        ],
      ]
      var transcript = Data()
      for row in rows {
        transcript.append(try Self.json(row))
        transcript.append(10)
      }
      let bindingBytes = Data("verified-restore-ipsw-binding".utf8)
      let sourceBinding = VendorFirmwareProvenance.sha256(bindingBytes)
      let preESPCpio = Data("pre-esp-archive-bytes".utf8)
      let preESPSHA = VendorFirmwareProvenance.sha256(preESPCpio)
      let receipt = NativeVendorFirmware.Receipt(
        plan: Self.planDigest,
        groupUUID: Self.groupUUID,
        espUUID: Self.espUUID,
        sourceBinding: sourceBinding,
        files: [
          "vendorfw/firmware.cpio": NativeStubFileIdentity(
            bytes: preESPCpio.count, sha256: preESPSHA)
        ],
        installerData: [:],
        extractedFirmware: NativeStubFileIdentity(bytes: preESPCpio.count, sha256: preESPSHA))
      try bindingBytes.write(
        to: URL(fileURLWithPath: journalFile.path + ".native-stub-file-binding.evidence"))
      try JSONEncoder().encode(receipt).write(
        to: URL(fileURLWithPath: journalFile.path + ".native-vendor-firmware.evidence"))

      let summary = try XCTUnwrap(
        RecoveryAccountHandoff.verifiedVendorFirmwareFromJournal(
          journalFile: journalFile,
          transcript: transcript,
          groupUUID: Self.groupUUID,
          espUUID: Self.espUUID,
          read: { url, _ in try Data(contentsOf: url) }))
      XCTAssertEqual(summary.sha256, preESPSHA)
      XCTAssertEqual(summary.bytes, preESPCpio.count)

      // Wrong ESP UUID returns nil (refused).
      XCTAssertNil(
        RecoveryAccountHandoff.verifiedVendorFirmwareFromJournal(
          journalFile: journalFile,
          transcript: transcript,
          groupUUID: Self.groupUUID,
          espUUID: "99999999-4444-4444-8444-444444444444",
          read: { url, _ in try Data(contentsOf: url) }))
    }
  }
#endif
