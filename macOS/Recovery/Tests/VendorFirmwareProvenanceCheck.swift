import Foundation

@main struct VendorFirmwareProvenanceCheck {
  static func main() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(
      "vendorfw-provenance-check-" + UUID().uuidString)
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }

    func json(_ dict: [String: Any]) throws -> Data {
      try JSONSerialization.data(
        withJSONObject: dict, options: [.sortedKeys, .withoutEscapingSlashes])
    }

    // precondition() does not accept an expression that can throw.
    func check(
      line: UInt = #line, _ condition: @autoclosure () throws -> Bool
    ) rethrows {
      let passed = try condition()
      precondition(passed, line: line)
    }

    func refused(line: Int = #line, _ work: () throws -> Void) {
      do {
        try work()
        fatalError("Untrusted vendor firmware provenance accepted at line \(line)")
      } catch {}
    }

    let systemUUID = "11111111-1111-4111-8111-111111111111"
    let groupUUID = "22222222-2222-4222-8222-222222222222"
    let prebootUUID = "33333333-3333-4333-8333-333333333333"
    let espUUID = "44444444-4444-4444-8444-444444444444"
    let planDigest = String(repeating: "a", count: 64)
    let sourceBinding = String(repeating: "b", count: 64)

    let target = VendorFirmwareTargetBinding(
      systemUUID: systemUUID, groupUUID: groupUUID,
      prebootUUID: prebootUUID, espUUID: espUUID,
      planDigest: planDigest, sourceBinding: sourceBinding)

    func buildBaseline(
      in dir: URL, withProvenance: Bool,
      origin: String = VendorFirmwareProvenance.trustedOrigin
    )
      throws -> (installData: URL, manifestDict: [String: Any], receipt: Data, archive: Data)
    {
      let installData = dir.appendingPathComponent("InstallData", isDirectory: true)
      let payloads = installData.appendingPathComponent("AuraPayloads", isDirectory: true)
      let archive = Data("synthetic-recovery-vendorfw-cpio".utf8)
      let files: [String: Data] = [
        "vendorfw/firmware.tar": Data("tar-bytes".utf8),
        "vendorfw/firmware.cpio": archive,
        "vendorfw/manifest.txt": Data("manifest-bytes\n".utf8),
      ]
      for (name, data) in files {
        let out = payloads.appendingPathComponent(name)
        try fm.createDirectory(
          at: out.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: out)
      }
      let archiveSHA = VendorFirmwareProvenance.sha256(archive)
      var manifest: [String: Any] = [
        "schema": 2,
        "vendorFirmware": VendorFirmwareProvenance.requiredVendorPaths.sorted(),
        "files": files.mapValues {
          ["sha256": VendorFirmwareProvenance.sha256($0), "bytes": $0.count] as [String: Any]
        },
      ]
      if withProvenance {
        let prov = VendorFirmwareProvenanceRecord(
          origin: origin, planDigest: planDigest, sourceBinding: sourceBinding,
          systemUUID: systemUUID, groupUUID: groupUUID,
          prebootUUID: prebootUUID, espUUID: espUUID,
          archiveSHA256: archiveSHA, archiveBytes: archive.count)
        manifest["vendorFirmwareProvenance"] = prov.jsonDictionary()
      }
      let manifestData = try json(manifest)
      try manifestData.write(to: payloads.appendingPathComponent("manifest.json"))

      var config: [String: Any] = [
        "schema": 2, "volumeName": "Aurora Test",
        "systemUUID": systemUUID, "groupUUID": groupUUID,
        "prebootUUID": prebootUUID, "espUUID": espUUID,
        "bootMode": "macho", "stage2Path": "m1n1/boot-ctxr.bin",
        "bootstrap": NSNull(),
      ]
      var receipt: [String: Any] = ["schema": 1, "status": "installed"]
      if withProvenance {
        let commitment = VendorFirmwareCommitment(
          origin: origin, planDigest: planDigest, sourceBinding: sourceBinding,
          archiveSHA256: archiveSHA, archiveBytes: archive.count,
          manifestSHA256: VendorFirmwareProvenance.sha256(manifestData))
        config["vendorFirmwareCommitment"] = commitment.jsonDictionary()
        for (k, v) in commitment.receiptFields() { receipt[k] = v }
      }
      try json(config).write(to: installData.appendingPathComponent("install-config.json"))
      return (installData, manifest, try json(receipt), archive)
    }

    // 1. Verified provenanced baseline succeeds and returns full 64-hex digest.
    let valid = try buildBaseline(in: root.appendingPathComponent("valid"), withProvenance: true)
    let summary = try VendorFirmwareProvenance.verifyBaseline(
      installDataRoot: valid.installData,
      expectedTarget: target,
      installationReceiptData: valid.receipt,
      requireInstallationReceiptBinding: true)
    precondition(summary.sha256 == VendorFirmwareProvenance.sha256(valid.archive))
    precondition(summary.sha256.count == 64)
    precondition(summary.bytes == valid.archive.count)
    precondition(summary.formattedOwnerReport.contains("sha256:\(summary.sha256)"))

    // 2. Legacy baseline without provenance is refused as a pin source, while
    // RecoveryBaseline.firmware still works for `aura recover`.
    let legacy = try buildBaseline(in: root.appendingPathComponent("legacy"), withProvenance: false)
    refused {
      _ = try VendorFirmwareProvenance.verifyBaseline(
        installDataRoot: legacy.installData, expectedTarget: target)
    }
    let legacyRestored = try RecoveryBaseline.firmware(
      manifest: legacy.manifestDict,
      root: legacy.installData.appendingPathComponent("AuraPayloads"))
    precondition(legacyRestored["vendorfw/firmware.cpio"] == legacy.archive)

    // 3. Hand-edited external manifest.json is refused.
    let tamperedDir = root.appendingPathComponent("tampered")
    let tampered = try buildBaseline(in: tamperedDir, withProvenance: true)
    let manifestURL = tampered.installData.appendingPathComponent("AuraPayloads/manifest.json")
    var edited = tampered.manifestDict
    edited["extra"] = "hand-edit"
    try json(edited).write(to: manifestURL)
    refused {
      _ = try VendorFirmwareProvenance.verifyBaseline(
        installDataRoot: tampered.installData, expectedTarget: target)
    }

    // 4. Duplicate JSON keys, truncated JSON, bad schema/bytes are refused.
    refused {
      _ = try StrictJSONScanner.parse(Data(#"{"a":1,"a":2}"#.utf8), maximumBytes: 1024)
    }
    refused {
      _ = try StrictJSONScanner.parse(Data(#"{"a":1"#.utf8), maximumBytes: 1024)
    }
    refused {
      _ = try VendorFirmwareProvenance.parseCommitment(
        fromConfigData: Data(#"{"vendorFirmwareCommitment":{"schema":1,"schema":1}}"#.utf8))
    }

    // 5. Wrong target UUID / ESP / plan / source binding is refused.
    let wrongTarget = VendorFirmwareTargetBinding(
      systemUUID: systemUUID, groupUUID: groupUUID,
      prebootUUID: prebootUUID, espUUID: "99999999-4444-4444-8444-444444444444",
      planDigest: planDigest, sourceBinding: sourceBinding)
    refused {
      _ = try VendorFirmwareProvenance.verifyBaseline(
        installDataRoot: valid.installData, expectedTarget: wrongTarget)
    }
    let wrongPlan = VendorFirmwareTargetBinding(
      systemUUID: systemUUID, groupUUID: groupUUID,
      prebootUUID: prebootUUID, espUUID: espUUID,
      planDigest: String(repeating: "f", count: 64), sourceBinding: sourceBinding)
    refused {
      _ = try VendorFirmwareProvenance.verifyBaseline(
        installDataRoot: valid.installData, expectedTarget: wrongPlan)
    }

    // 6. Missing installation.json when required is refused.
    refused {
      _ = try VendorFirmwareProvenance.verifyBaseline(
        installDataRoot: valid.installData, expectedTarget: target,
        installationReceiptData: nil, requireInstallationReceiptBinding: true)
    }

    // 7. Symlinked archive is refused.
    let symDir = root.appendingPathComponent("symlink")
    let sym = try buildBaseline(in: symDir, withProvenance: true)
    let archiveURL = sym.installData.appendingPathComponent("AuraPayloads/vendorfw/firmware.cpio")
    let outside = symDir.appendingPathComponent("outside.cpio")
    try sym.archive.write(to: outside)
    try fm.removeItem(at: archiveURL)
    try fm.createSymbolicLink(at: archiveURL, withDestinationURL: outside)
    refused {
      _ = try VendorFirmwareProvenance.verifyBaseline(
        installDataRoot: sym.installData, expectedTarget: target)
    }

    // 8. Authenticated read-only Recovery export action (synthetic fakes only;
    // never enrolls or modifies boot state).
    let fakeOwner = RecoveryOwner(
      username: "synthetic-owner",
      uuid: UUID(uuidString: "77777777-7777-4777-8777-777777777777")!)
    var authCalls = 0

    // Empty password refused before reaching authenticateOwner.
    refused {
      _ = try RecoveryVendorFirmwareExport.export(
        installDataRoot: valid.installData,
        requireEnvironment: {},
        resolveTarget: { target },
        resolveOwner: { fakeOwner },
        readPassword: { _ in Data() },
        authenticateOwner: { _, _ in
          authCalls += 1
          return true
        },
        readInstallationReceipt: { valid.receipt })
    }
    precondition(authCalls == 0)

    // Wrong password rejected by fake authenticateOwner -> refused.
    refused {
      _ = try RecoveryVendorFirmwareExport.export(
        installDataRoot: valid.installData,
        requireEnvironment: {},
        resolveTarget: { target },
        resolveOwner: { fakeOwner },
        readPassword: { _ in Data("wrong-password".utf8) },
        authenticateOwner: { owner, password in
          authCalls += 1
          precondition(owner == fakeOwner)
          return password == Data("correct-password".utf8)
        },
        readInstallationReceipt: { valid.receipt })
    }
    precondition(authCalls == 1)

    // Valid password succeeds and exports exact unshortened digest + bytes.
    let exported = try RecoveryVendorFirmwareExport.export(
      installDataRoot: valid.installData,
      requireEnvironment: {},
      resolveTarget: { target },
      resolveOwner: { fakeOwner },
      readPassword: { _ in Data("correct-password".utf8) },
      authenticateOwner: { owner, password in
        authCalls += 1
        return owner == fakeOwner && password == Data("correct-password".utf8)
      },
      readInstallationReceipt: { valid.receipt })
    precondition(authCalls == 2)
    precondition(exported.sha256 == summary.sha256)
    precondition(exported.bytes == summary.bytes)
    precondition(exported.formattedOwnerReport.contains("sha256:\(summary.sha256)"))
    precondition(exported.formattedOwnerReport.contains("Exact bytes: \(summary.bytes)"))
    precondition(
      exported.formattedOwnerReport.contains("check this Mac's firmware files"))
    precondition(!exported.formattedOwnerReport.contains("vendorfw-sha256"))
    precondition(!exported.formattedOwnerReport.contains("aurora-secboot"))
    precondition(!exported.formattedOwnerReport.contains("<kver>"))

    // Valid password on legacy baseline or legacy receipt is still refused.
    refused {
      _ = try RecoveryVendorFirmwareExport.export(
        installDataRoot: legacy.installData,
        requireEnvironment: {},
        resolveTarget: { target },
        resolveOwner: { fakeOwner },
        readPassword: { _ in Data("correct-password".utf8) },
        authenticateOwner: { _, _ in true },
        readInstallationReceipt: { legacy.receipt })
    }

    // Valid password on hand-edited manifest is still refused.
    refused {
      _ = try RecoveryVendorFirmwareExport.export(
        installDataRoot: tampered.installData,
        requireEnvironment: {},
        resolveTarget: { target },
        resolveOwner: { fakeOwner },
        readPassword: { _ in Data("correct-password".utf8) },
        authenticateOwner: { _, _ in true },
        readInstallationReceipt: { tampered.receipt })
    }

    // Shared lstat optional-receipt helper: ENOENT -> nil; dangling symlink,
    // live symlink, and unreadable/mode-failing receipt all fail closed.
    let missingReceipt = root.appendingPathComponent("absent-installation.json")
    try check(VendorFirmwareProvenance.readOptionalFile(at: missingReceipt) == nil)
    let danglingReceipt = root.appendingPathComponent("dangling-installation.json")
    try fm.createSymbolicLink(
      atPath: danglingReceipt.path,
      withDestinationPath: root.appendingPathComponent("does-not-exist").path)
    refused {
      _ = try RecoveryVendorFirmwareExport.export(
        installDataRoot: valid.installData,
        requireEnvironment: {},
        resolveTarget: { target },
        resolveOwner: { fakeOwner },
        readPassword: { _ in Data("correct-password".utf8) },
        authenticateOwner: { _, _ in true },
        readInstallationReceipt: {
          try VendorFirmwareProvenance.readOptionalFile(at: danglingReceipt)
        })
    }
    let unreadableReceipt = root.appendingPathComponent("unreadable-installation.json")
    try valid.receipt.write(to: unreadableReceipt)
    refused {
      _ = try RecoveryVendorFirmwareExport.export(
        installDataRoot: valid.installData,
        requireEnvironment: {},
        resolveTarget: { target },
        resolveOwner: { fakeOwner },
        readPassword: { _ in Data("correct-password".utf8) },
        authenticateOwner: { _, _ in true },
        readInstallationReceipt: {
          try VendorFirmwareProvenance.readOptionalFile(
            at: unreadableReceipt,
            read: { _, _ in
              throw VendorFirmwareProvenanceError.symlinkOrUnsafePath(
                "Simulated owner/mode check failure.")
            })
        })
    }

    // 9. Owner-authenticated `aura vendorfw-restore`: leaves Stage 2 byte-
    // identical, rolls back on a failed write, refuses legacy baselines and
    // wrong passwords with zero rw mounts/writes, and keeps `RecoveryBaseline.restore`
    // requiring Stage 2.
    func writeFile(_ data: Data, to url: URL) throws {
      try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      try data.write(to: url, options: .atomic)
    }

    let espDir = root.appendingPathComponent("esp", isDirectory: true)
    let stage2URL = espDir.appendingPathComponent("m1n1/boot-ctxr.bin")
    let stage2Bytes = Data("newer-linux-installed-stage2-binary".utf8)
    let oldEspTar = Data("old-esp-tar".utf8)
    let oldEspCpio = Data("old-esp-cpio-from-wifi-refresh".utf8)
    let oldEspManifest = Data("old-esp-manifest\n".utf8)
    try writeFile(stage2Bytes, to: stage2URL)
    try writeFile(oldEspTar, to: espDir.appendingPathComponent("vendorfw/firmware.tar"))
    try writeFile(oldEspCpio, to: espDir.appendingPathComponent("vendorfw/firmware.cpio"))
    try writeFile(oldEspManifest, to: espDir.appendingPathComponent("vendorfw/manifest.txt"))

    // RecoveryBaseline.restore MUST still refuse a vendorfw-only set (Stage 2 stays required).
    let validVendorFiles = try RecoveryBaseline.firmware(
      manifest: valid.manifestDict,
      root: valid.installData.appendingPathComponent("AuraPayloads"))
    refused {
      try RecoveryBaseline.restore(
        files: validVendorFiles, root: espDir,
        backup: root.appendingPathComponent("backup-strict-recover"),
        write: writeFile)
    }

    // RecoveryBaseline.restoreVendorFirmware MUST refuse Stage 2 in its file set.
    var withStage2 = validVendorFiles
    withStage2["m1n1/boot.bin"] = Data("unexpected-stage2".utf8)
    refused {
      try RecoveryBaseline.restoreVendorFirmware(
        files: withStage2, root: espDir,
        backup: root.appendingPathComponent("backup-reject-stage2"),
        write: writeFile)
    }

    // Wrong password -> 0 rw mounts, 0 writes, ESP byte-identical.
    var rwMounts = 0
    var espWrites = 0
    refused {
      _ = try RecoveryVendorFirmwareExport.restore(
        installDataRoot: valid.installData,
        requireEnvironment: {},
        resolveTarget: { target },
        resolveOwner: { fakeOwner },
        readPassword: { _ in Data("wrong-password".utf8) },
        authenticateOwner: { _, pw in pw == Data("correct-password".utf8) },
        readInstallationReceipt: { valid.receipt },
        mountReadWrite: { rwMounts += 1 },
        resolveESP: { espDir },
        backupDirectory: { root.appendingPathComponent("backup-wrong-pw") },
        write: { data, url in
          espWrites += 1
          try writeFile(data, to: url)
        })
    }
    precondition(rwMounts == 0 && espWrites == 0)
    try check(Data(contentsOf: stage2URL) == stage2Bytes)
    try check(
      Data(contentsOf: espDir.appendingPathComponent("vendorfw/firmware.cpio")) == oldEspCpio)

    // Legacy baseline without provenance -> refused BEFORE rw mount/writes, ESP byte-identical.
    refused {
      _ = try RecoveryVendorFirmwareExport.restore(
        installDataRoot: legacy.installData,
        requireEnvironment: {},
        resolveTarget: { target },
        resolveOwner: { fakeOwner },
        readPassword: { _ in Data("correct-password".utf8) },
        authenticateOwner: { _, pw in pw == Data("correct-password".utf8) },
        readInstallationReceipt: { legacy.receipt },
        mountReadWrite: { rwMounts += 1 },
        resolveESP: { espDir },
        backupDirectory: { root.appendingPathComponent("backup-legacy") },
        write: { data, url in
          espWrites += 1
          try writeFile(data, to: url)
        })
    }
    precondition(rwMounts == 0 && espWrites == 0)
    try check(Data(contentsOf: stage2URL) == stage2Bytes)
    try check(
      Data(contentsOf: espDir.appendingPathComponent("vendorfw/firmware.cpio")) == oldEspCpio)

    // Failed write mid-restore MUST roll back all ESP vendorfw/* files and keep Stage 2 intact.
    struct InjectedWriteFailure: Error {}
    let rollbackBackup = root.appendingPathComponent("backup-rollback")
    var espTargetWrites = 0
    refused {
      _ = try RecoveryVendorFirmwareExport.restore(
        installDataRoot: valid.installData,
        requireEnvironment: {},
        resolveTarget: { target },
        resolveOwner: { fakeOwner },
        readPassword: { _ in Data("correct-password".utf8) },
        authenticateOwner: { _, pw in pw == Data("correct-password".utf8) },
        readInstallationReceipt: { valid.receipt },
        mountReadWrite: { rwMounts += 1 },
        resolveESP: { espDir },
        backupDirectory: { rollbackBackup },
        write: { data, url in
          if url.path.hasPrefix(espDir.path) {
            espTargetWrites += 1
            if espTargetWrites == 2 {
              // Simulate failure after overwriting the second ESP file.
              try writeFile(Data("partial-corrupt".utf8), to: url)
              throw InjectedWriteFailure()
            }
          }
          try writeFile(data, to: url)
        })
    }
    try check(Data(contentsOf: stage2URL) == stage2Bytes)
    try check(
      Data(contentsOf: espDir.appendingPathComponent("vendorfw/firmware.tar")) == oldEspTar)
    try check(
      Data(contentsOf: espDir.appendingPathComponent("vendorfw/firmware.cpio")) == oldEspCpio)
    try check(
      Data(contentsOf: espDir.appendingPathComponent("vendorfw/manifest.txt"))
        == oldEspManifest)

    // Valid authenticated restore succeeds, leaves Stage 2 byte-identical,
    // writes exact verified vendorfw/* files, and emits the pinned-Mac radio warning.
    let okBackup = root.appendingPathComponent("backup-ok")
    let restoredSummary = try RecoveryVendorFirmwareExport.restore(
      installDataRoot: valid.installData,
      requireEnvironment: {},
      resolveTarget: { target },
      resolveOwner: { fakeOwner },
      readPassword: { _ in Data("correct-password".utf8) },
      authenticateOwner: { _, pw in pw == Data("correct-password".utf8) },
      readInstallationReceipt: { valid.receipt },
      mountReadWrite: { rwMounts += 1 },
      resolveESP: { espDir },
      backupDirectory: { okBackup },
      write: writeFile)
    precondition(restoredSummary.sha256 == summary.sha256)
    precondition(restoredSummary.bytes == summary.bytes)
    try check(Data(contentsOf: stage2URL) == stage2Bytes)
    try check(
      Data(contentsOf: espDir.appendingPathComponent("vendorfw/firmware.cpio"))
        == valid.archive)
    precondition(fm.fileExists(atPath: okBackup.appendingPathComponent("restore.json").path))
    let restoreReport = RecoveryVendorFirmwareExport.formattedRestoreReport(restoredSummary)
    precondition(restoreReport.contains("sha256:\(summary.sha256)"))
    precondition(restoreReport.contains("Stage 2 was left unchanged"))
    precondition(
      restoreReport.contains("turns its radios off on a signed boot until the pin is moved"))

    print(
      "PASS vendorfw provenance verification, strict duplicate-key rejection, "
        + "legacy refusal with restore compatibility, hand-edited manifest refusal, "
        + "target/Mac binding, symlink rejection, lstat optional receipt check, "
        + "authenticated read-only Recovery export, and vendorfw-only Recovery restore")
  }
}
