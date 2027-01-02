#if os(macOS)
  import CryptoKit
  import Foundation
  import XCTest

  @testable import AuroraAppleInstallerTrustCore

  final class APFSRootInstallTests: XCTestCase {
    private let image = NativeOSPartitionPlan.ImageIDs(
      espSerial: "1234-ABCD",
      bootUUID: "b0000000-0000-4000-8000-00000000000b",
      rootUUID: "a0000000-0000-4000-8000-00000000000a")
    private let plan = String(repeating: "cd", count: 32)

    func testAPFSFormat2InstallIDsDocument() throws {
      let own = NativeInstallIDs(
        stubUUID: "C3D7B2B0-6F1E-4A8E-9C55-0123456789AB", planDigest: plan)
      let encryptedDoc = try own.apfsDocument(
        image: image,
        bootPartitionUUID: "11111111-2222-4333-8444-555555555555",
        rootPartitionUUID: "66666666-7777-4888-9999-AAAAAAAAAAAA",
        rootVolumeUUID: "99999999-8888-4777-8666-BBBBBBBBBBBB",
        encrypted: true)
      XCTAssertEqual(
        String(decoding: encryptedDoc, as: UTF8.self),
        """
        format=2
        root_fstype=apfs
        image_esp_serial=1234-ABCD
        esp_serial=\(own.espSerial)
        image_boot_uuid=b0000000-0000-4000-8000-00000000000b
        image_root_uuid=a0000000-0000-4000-8000-00000000000a
        boot_partuuid=11111111-2222-4333-8444-555555555555
        root_partuuid=66666666-7777-4888-9999-aaaaaaaaaaaa
        boot_uuid=\(own.bootUUID)
        root_apfs_volume_uuid=99999999-8888-4777-8666-bbbbbbbbbbbb
        root_apfs_encrypted=1

        """)

      let plainDoc = try own.apfsDocument(
        image: image,
        bootPartitionUUID: "11111111-2222-4333-8444-555555555555",
        rootPartitionUUID: "66666666-7777-4888-9999-AAAAAAAAAAAA",
        rootVolumeUUID: "99999999-8888-4777-8666-BBBBBBBBBBBB",
        encrypted: false)
      XCTAssertTrue(
        String(decoding: plainDoc, as: UTF8.self).contains("root_apfs_encrypted=0\n"))

      XCTAssertThrowsError(
        try own.apfsDocument(
          image: image,
          bootPartitionUUID: "11111111-2222-4333-8444-555555555555",
          rootPartitionUUID: "66666666-7777-4888-9999-AAAAAAAAAAAA",
          rootVolumeUUID: "not-a-uuid",
          encrypted: true))
    }

    private func makeAPFSRootFixture() -> NativeCollectedDisk {
      let macOSStore = "10000000-0000-4000-8000-000000000001"
      let macOSContainer = "10000000-0000-4000-8000-000000000002"
      let macOSGroup = "10000000-0000-4000-8000-000000000003"
      let stubStore = "20000000-0000-4000-8000-000000000001"
      let stubContainer = "20000000-0000-4000-8000-000000000002"
      let stubGroup = "20000000-0000-4000-8000-000000000003"
      let rootStore = "30000000-0000-4000-8000-000000000001"
      let rootContainer = "30000000-0000-4000-8000-000000000002"
      let rootVolume = "30000000-0000-4000-8000-000000000003"

      let isc = RemovalPartition(
        identifier: "disk0s1", uuid: "00000000-0000-4000-8000-000000000001",
        type: "Apple_APFS_ISC", offset: 4096 * 6, size: 524_288_000, name: "")
      let macOS = RemovalPartition(
        identifier: "disk0s2", uuid: macOSStore,
        type: "Apple_APFS", offset: isc.end, size: 200_000_000_000, name: "")
      let stub = RemovalPartition(
        identifier: "disk0s4", uuid: stubStore,
        type: "Apple_APFS", offset: macOS.end, size: 2_500_000_000, name: "")
      let esp = RemovalPartition(
        identifier: "disk0s5", uuid: "40000000-0000-4000-8000-000000000005",
        type: "EFI", offset: stub.end, size: 500_000_000, name: "EFI - OMARC")
      let boot = RemovalPartition(
        identifier: "disk0s6", uuid: "40000000-0000-4000-8000-000000000006",
        type: "Linux Filesystem", offset: esp.end, size: 1_000_000_000, name: "")
      let root = RemovalPartition(
        identifier: "disk0s7", uuid: rootStore,
        type: "Apple_APFS", offset: boot.end, size: 40_000_000_000, name: "")
      let recovery = RemovalPartition(
        identifier: "disk0s3", uuid: "00000000-0000-4000-8000-000000000009",
        type: "Apple_APFS_Recovery", offset: root.end, size: 5_368_709_120, name: "")

      let snapshot = RemovalSnapshot(
        disk: "disk0",
        devicePath: "/dev/disk0",
        diskSize: recovery.end + 4096 * 6,
        macOSStoreUUID: macOSStore,
        macOSContainerUUID: macOSContainer,
        partitions: [isc, macOS, stub, esp, boot, root, recovery],
        containers: [
          RemovalContainer(
            uuid: macOSContainer, storeUUID: macOSStore,
            volumes: [
              RemovalVolume(
                uuid: "10000000-0000-4000-8000-000000000010", name: "Macintosh HD",
                roles: ["System"], group: macOSGroup, identifier: "disk3s1"),
              RemovalVolume(
                uuid: "10000000-0000-4000-8000-000000000011", name: "Data",
                roles: ["Data"], group: macOSGroup, identifier: "disk3s5"),
              RemovalVolume(
                uuid: "10000000-0000-4000-8000-000000000012", name: "Preboot",
                roles: ["Preboot"], group: nil, identifier: "disk3s2"),
              RemovalVolume(
                uuid: "10000000-0000-4000-8000-000000000013", name: "Recovery",
                roles: ["Recovery"], group: nil, identifier: "disk3s3"),
            ]),
          RemovalContainer(
            uuid: stubContainer, storeUUID: stubStore,
            volumes: [
              RemovalVolume(
                uuid: "20000000-0000-4000-8000-000000000010", name: "Omarchy",
                roles: ["System"], group: stubGroup, identifier: "disk4s1"),
              RemovalVolume(
                uuid: "20000000-0000-4000-8000-000000000011", name: "Omarchy - Data",
                roles: ["Data"], group: stubGroup, identifier: "disk4s2"),
              RemovalVolume(
                uuid: "20000000-0000-4000-8000-000000000012", name: "Preboot",
                roles: ["Preboot"], group: nil, identifier: "disk4s3"),
              RemovalVolume(
                uuid: "20000000-0000-4000-8000-000000000013", name: "Recovery",
                roles: ["Recovery"], group: nil, identifier: "disk4s4"),
            ]),
          RemovalContainer(
            uuid: rootContainer, storeUUID: rootStore,
            volumes: [
              RemovalVolume(
                uuid: rootVolume, name: "Aurora Linux",
                roles: [], group: nil, identifier: "disk5s1")
            ]),
        ])

      let facts = [
        NativeContainerFacts(
          storeUUID: macOSStore, capacity: macOS.size, free: 100_000_000_000,
          preferredMinimum: 100_000_000_000,
          systems: [
            NativeSystemVolumeFacts(
              group: macOSGroup, label: "Macintosh HD", stub: false, version: "15.4")
          ]),
        NativeContainerFacts(
          storeUUID: stubStore, capacity: stub.size, free: 1_000_000_000,
          preferredMinimum: stub.size,
          systems: [
            NativeSystemVolumeFacts(
              group: stubGroup, label: "Omarchy", stub: true, version: "15.4")
          ]),
        NativeContainerFacts(
          storeUUID: rootStore, capacity: root.size, free: 30_000_000_000,
          preferredMinimum: 10_000_000_000,
          systems: []),
      ]
      return NativeCollectedDisk(snapshot: snapshot, containers: facts)
    }

    func testKnownInstallationAndRemovalRecognizeAPFSRoot() throws {
      let disk = makeAPFSRootFixture()
      let known = try NativeKnownInstallations.recognize(disk)
      XCTAssertEqual(known.count, 1)
      XCTAssertEqual(known[0].sourceIdentifier, "disk0s4")
      XCTAssertFalse(known[0].partial)

      let layout = try RemovalLayout.recognize(disk.snapshot)
      guard case .installation(let found, _, _) = layout else {
        return XCTFail("expected APFS root installation to be recognized for removal")
      }
      XCTAssertEqual(found.members.map(\.identifier), ["disk0s4", "disk0s5", "disk0s6", "disk0s7"])
      XCTAssertEqual(found.members[3].type, "Apple_APFS")
    }

    func testStandaloneAPFSDataContainerIsStillRefusedAsForeign() throws {
      let disk = makeAPFSRootFixture()
      var snap = disk.snapshot
      // Remove stub, esp, and boot, leaving only a standalone unroled APFS container.
      snap.partitions.removeAll { ["disk0s4", "disk0s5", "disk0s6"].contains($0.identifier) }
      snap.containers.removeAll { $0.storeUUID == "20000000-0000-4000-8000-000000000001" }
      XCTAssertThrowsError(try RemovalLayout.recognize(snap))
    }

    func testUserAPFSDataContainerAfterThreePartLinuxIsRefusedAsForeign() throws {
      let disk = makeAPFSRootFixture()
      var renamed = disk.snapshot
      renamed.containers = renamed.containers.map { container in
        guard container.storeUUID == "30000000-0000-4000-8000-000000000001" else {
          return container
        }
        return RemovalContainer(
          uuid: container.uuid, storeUUID: container.storeUUID,
          volumes: [
            RemovalVolume(
              uuid: container.volumes[0].uuid, name: "Photos",
              roles: [], group: nil, identifier: "disk5s1")
          ])
      }
      XCTAssertThrowsError(try RemovalLayout.recognize(renamed))
      let knownRenamed = try NativeKnownInstallations.recognize(
        NativeCollectedDisk(snapshot: renamed, containers: disk.containers))
      XCTAssertTrue(knownRenamed.isEmpty)

      // Even if a user volume shares the name "Aurora Linux", a 3-partition
      // Linux install whose slot 2 root exceeds the boot partition bound must
      // not promote the following APFS container.
      let extra: UInt64 = 10_000_000_000
      let base = disk.snapshot
      let shifted = base.partitions.map { part in
        if part.identifier == "disk0s6" {
          return RemovalPartition(
            identifier: part.identifier, uuid: part.uuid, type: part.type,
            offset: part.offset, size: part.size + extra, name: part.name)
        }
        if part.offset > 304_000_000_000 {
          return RemovalPartition(
            identifier: part.identifier, uuid: part.uuid, type: part.type,
            offset: part.offset + extra, size: part.size, name: part.name)
        }
        return part
      }
      let bigSlot2 = RemovalSnapshot(
        disk: base.disk, devicePath: base.devicePath, diskSize: base.diskSize + extra,
        macOSStoreUUID: base.macOSStoreUUID, macOSContainerUUID: base.macOSContainerUUID,
        partitions: shifted, containers: base.containers)
      XCTAssertThrowsError(try RemovalLayout.recognize(bigSlot2))
    }

    func testStagedAPFSDigestVerifiesContentsAndRejectsTruncation() throws {
      let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(
        "aurora-apfs-stage-test-\(UUID().uuidString)", isDirectory: true)
      try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
      defer { try? FileManager.default.removeItem(at: tempDir) }

      let stageDir = tempDir.appendingPathComponent(
        NativeAPFSStageWriter.stageDirName, isDirectory: true)
      try FileManager.default.createDirectory(at: stageDir, withIntermediateDirectories: true)
      let payload =
        Data(repeating: 0x5A, count: 4096) + Data(repeating: 0x00, count: 65_536)
        + Data(repeating: 0xA5, count: 4096)
      try payload.write(to: stageDir.appendingPathComponent(NativeAPFSStageWriter.stageFileName))

      let expected = SHA256.hash(data: payload).map { String(format: "%02x", $0) }.joined()
      let actual = try NativeAPFSStageWriter.digestStaged(
        at: tempDir, expectedBytes: UInt64(payload.count))
      XCTAssertEqual(actual, expected)

      XCTAssertThrowsError(
        try NativeAPFSStageWriter.digestStaged(
          at: tempDir, expectedBytes: UInt64(payload.count) + 4096))
    }
  }
#endif
