#if os(macOS)
  import Darwin
  import Foundation
  import XCTest
  @testable import AuroraAppleInstallerTrustCore

  /// Replays synthetic macOS 26 vs 27 `diskutil` XML plist fixtures modeling a
  /// MacBook Neo running macOS 26.7.5 with a macOS 27.2 Aurora stub container.
  final class CrossVersionDiskLayoutTests: XCTestCase {
    private static let macStoreUUID = "26270000-0000-4000-8000-000000000002"
    private static let stubStoreUUID = "26270000-0000-4000-8000-000000000003"
    private static let espUUID = "26270000-0000-4000-8000-000000000004"
    private static let bootUUID = "26270000-0000-4000-8000-000000000005"
    private static let rootUUID = "26270000-0000-4000-8000-000000000006"
    private static let macContainerUUID = "26270000-0000-4000-8000-000000000102"
    private static let stubContainerUUID = "26270000-0000-4000-8000-000000000103"
    private static let stubGroupUUID = "26270000-0000-4000-8000-000000000300"

    func testMacOS27BaselineFixtureParsesAndCollectsCleanly() throws {
      let fixture = try CrossVersionFixture()
      let snapshot = try fixture.makeOperator().snapshot(maximumPartitions: 4096)
      XCTAssertEqual(snapshot.disk, "disk0")
      XCTAssertEqual(snapshot.macOSStoreUUID, Self.macStoreUUID)
      XCTAssertEqual(snapshot.macOSContainerUUID, Self.macContainerUUID)
      XCTAssertEqual(snapshot.partitions.count, 7)
      XCTAssertEqual(snapshot.containers.count, 4)

      let collected = try NativeDiskCollector(disks: fixture.makeOperator()).collect(
        host: fixture.host())
      XCTAssertEqual(collected.containers.count, 2)
      let macFacts = try XCTUnwrap(
        collected.containers.first { $0.storeUUID == Self.macStoreUUID })
      XCTAssertEqual(macFacts.systems.first?.version, "26.7.5")
      XCTAssertEqual(macFacts.systems.first?.stub, false)
      let stubFacts = try XCTUnwrap(
        collected.containers.first { $0.storeUUID == Self.stubStoreUUID })
      XCTAssertEqual(stubFacts.systems.first?.stub, true)
      XCTAssertEqual(stubFacts.systems.first?.version, "27.2")
    }

    func testUnnamedVolumeIn272ContainerOrMacOSContainerDoesNotBlock() throws {
      let fixture = try CrossVersionFixture(apfsList: "apfs-list-26-unnamed-update.plist")
      let snapshot = try fixture.makeOperator().snapshot(maximumPartitions: 4096)
      XCTAssertEqual(snapshot.macOSContainerUUID, Self.macContainerUUID)
      XCTAssertEqual(snapshot.containers.count, 4)
      let stub = try XCTUnwrap(
        snapshot.containers.first { $0.uuid == Self.stubContainerUUID })
      XCTAssertEqual(stub.volumes.first { $0.roles == ["Update"] }?.name, "")
      let mac = try XCTUnwrap(
        snapshot.containers.first { $0.uuid == Self.macContainerUUID })
      XCTAssertEqual(mac.volumes.first { $0.roles == ["Update"] }?.name, "")

      let collected = try NativeDiskCollector(disks: fixture.makeOperator()).collect(
        host: fixture.host())
      XCTAssertEqual(collected.containers.count, 2)
    }

    func testExternalContainerMissingPhysicalStoresDoesNotBlock() throws {
      let fixture = try CrossVersionFixture(apfsList: "apfs-list-26-external-missing-stores.plist")
      let snapshot = try fixture.makeOperator().snapshot(maximumPartitions: 4096)
      XCTAssertEqual(snapshot.macOSContainerUUID, Self.macContainerUUID)
      XCTAssertEqual(snapshot.containers.count, 4)
      XCTAssertTrue(snapshot.containers.contains { $0.uuid == Self.stubContainerUUID })
    }

    func testUnreadable272StubMissingRolesOrVolumesLeavesPartitionIntact() throws {
      for apfsList in [
        "apfs-list-26-missing-roles.plist",
        "apfs-list-26-missing-volumes.plist",
      ] {
        let fixture = try CrossVersionFixture(apfsList: apfsList)
        let snapshot = try fixture.makeOperator().snapshot(maximumPartitions: 4096)
        XCTAssertEqual(snapshot.partitions.count, 7, apfsList)
        XCTAssertTrue(
          snapshot.partitions.contains { $0.uuid == Self.stubStoreUUID }, apfsList)
        XCTAssertFalse(
          snapshot.containers.contains { $0.uuid == Self.stubContainerUUID }, apfsList)
        XCTAssertTrue(
          snapshot.containers.contains { $0.uuid == Self.macContainerUUID }, apfsList)

        let extents = try NativeDiskInventory.extents(snapshot)
        XCTAssertFalse(
          extents.contains { row in
            row.partition == nil
              && snapshot.partitions.first { $0.uuid == Self.stubStoreUUID }.map { stub in
                row.offset < stub.end && stub.offset < row.offset + row.length
              } == true
          }, apfsList)

        let collected = try NativeDiskCollector(disks: fixture.makeOperator()).collect(
          host: fixture.host())
        XCTAssertEqual(collected.containers.map(\.storeUUID), [Self.macStoreUUID], apfsList)
      }
    }

    func testMalformedAndUnpinnedVolumeGroupsOnNonRootContainersDoNotBlock() throws {
      let malformedStub = try CrossVersionFixture(
        volumeGroups: "apfs-volumegroups-26-malformed-stub.plist")
      let stubSnapshot = try malformedStub.makeOperator().snapshot(maximumPartitions: 4096)
      XCTAssertTrue(stubSnapshot.containers.contains { $0.uuid == Self.macContainerUUID })
      XCTAssertFalse(stubSnapshot.containers.contains { $0.uuid == Self.stubContainerUUID })

      let unpinned = try CrossVersionFixture(
        volumeGroups: "apfs-volumegroups-26-unpinned-external.plist")
      let unpinnedSnapshot = try unpinned.makeOperator().snapshot(maximumPartitions: 4096)
      XCTAssertTrue(unpinnedSnapshot.containers.contains { $0.uuid == Self.macContainerUUID })
      XCTAssertTrue(unpinnedSnapshot.containers.contains { $0.uuid == Self.stubContainerUUID })

      let polluted = try CrossVersionFixture(
        volumeGroups: "apfs-volumegroups-26-duplicate-pollutes-later.plist")
      let pollutedSnapshot = try polluted.makeOperator().snapshot(maximumPartitions: 4096)
      let mac = try XCTUnwrap(
        pollutedSnapshot.containers.first { $0.uuid == Self.macContainerUUID })
      let macSystem = try XCTUnwrap(mac.volumes.first { $0.roles == ["System"] })
      XCTAssertEqual(macSystem.group, "26270000-0000-4000-8000-000000000200")
      XCTAssertFalse(pollutedSnapshot.containers.contains { $0.uuid == Self.stubContainerUUID })
    }

    func testUnmountable272SiblingSystemVolumeDoesNotBlockCollector() throws {
      let fixture = try CrossVersionFixture()
      fixture.refuseMount.insert("disk5s2")
      let collected = try NativeDiskCollector(disks: fixture.makeOperator()).collect(
        host: fixture.host())
      XCTAssertEqual(collected.snapshot.partitions.count, 7)
      XCTAssertTrue(collected.snapshot.partitions.contains { $0.uuid == Self.stubStoreUUID })
      XCTAssertEqual(collected.containers.map(\.storeUUID), [Self.macStoreUUID])

      // Both the unmountable sibling container and EFI remain protected on the
      // Partitions screen (never offered as an erasable Data partition).
      let stub = try XCTUnwrap(
        collected.snapshot.partitions.first { $0.uuid == Self.stubStoreUUID })
      let esp = try XCTUnwrap(collected.snapshot.partitions.first { $0.uuid == Self.espUUID })
      XCTAssertNotNil(NativePartitionErase.refusal(members: [stub], disk: collected))
      XCTAssertNotNil(NativePartitionErase.refusal(members: [esp], disk: collected))
      let layout = try NativeDiskLayout(collected)
      let stubRegion = try XCTUnwrap(layout.regions.first { $0.uuid == Self.stubStoreUUID })
      XCTAssertFalse(stubRegion.isErasable)
      XCTAssertEqual(stubRegion.name, "Aurora")
    }

    func testEraseLinuxStaysReachableWhen272StubIsUnmountableWithNativeJournal() throws {
      let fixture = try CrossVersionFixture()
      fixture.refuseMount.insert("disk5s2")
      let baseline = try fixture.makeOperator().snapshot()
      let journal = try fixture.makeNativeJournal(for: baseline)
      defer { try? FileManager.default.removeItem(at: journal.working) }

      let plan = try AuroraRemovalPlan(disks: fixture.makeOperator(), journals: journal.journals)
      XCTAssertEqual(plan.kind, .installation)
      XCTAssertEqual(plan.nativeJournal, journal.binding)
      XCTAssertEqual(
        plan.members.map(\.uuid),
        [Self.stubStoreUUID, Self.espUUID, Self.bootUUID, Self.rootUUID])

      let mutating = fixture.makeMutatingDisk(initial: baseline)
      try AuroraRemovalExecutor(disks: mutating, journals: journal.journals).execute(plan) { _ in }
      XCTAssertEqual(
        mutating.operations,
        [
          "container:\(Self.stubStoreUUID)", "erase:\(Self.espUUID)", "erase:\(Self.bootUUID)",
          "erase:\(Self.rootUUID)", "grow:\(Self.macStoreUUID)",
        ])
    }

    func testEraseLinuxStaysReachableWhen272StubIsUnlistedWithNativeJournal() throws {
      let baselineFixture = try CrossVersionFixture()
      let baseline = try baselineFixture.makeOperator().snapshot()
      let journal = try baselineFixture.makeNativeJournal(for: baseline)
      defer { try? FileManager.default.removeItem(at: journal.working) }

      let unlistedFixture = try CrossVersionFixture(apfsList: "apfs-list-26-missing-roles.plist")
      let unlistedSnapshot = try unlistedFixture.makeOperator().snapshot()
      XCTAssertFalse(unlistedSnapshot.containers.contains { $0.uuid == Self.stubContainerUUID })

      let plan = try AuroraRemovalPlan(
        disks: unlistedFixture.makeOperator(), journals: journal.journals)
      XCTAssertEqual(plan.kind, .installation)
      XCTAssertEqual(
        plan.members.map(\.uuid),
        [Self.stubStoreUUID, Self.espUUID, Self.bootUUID, Self.rootUUID])
      XCTAssertEqual(plan.ticket(id: UUID()).startupContainerUUID, Self.stubStoreUUID)

      let mutating = unlistedFixture.makeMutatingDisk(initial: unlistedSnapshot)
      try AuroraRemovalExecutor(disks: mutating, journals: journal.journals).execute(plan) { _ in }
      XCTAssertEqual(
        mutating.operations,
        [
          "container:\(Self.stubStoreUUID)", "erase:\(Self.espUUID)", "erase:\(Self.bootUUID)",
          "erase:\(Self.rootUUID)", "grow:\(Self.macStoreUUID)",
        ])
    }

    func testUnreadableRunningMacOSContainerAlwaysRefuses() throws {
      let mutations: [([String: Any]) -> [String: Any]] = [
        // Missing Roles on running macOS System volume.
        { listing in
          var copy = listing
          var containers = copy["Containers"] as! [[String: Any]]
          let index = containers.firstIndex { $0["ContainerReference"] as? String == "disk4" }!
          var volumes = containers[index]["Volumes"] as! [[String: Any]]
          volumes[0]["Roles"] = nil
          containers[index]["Volumes"] = volumes
          copy["Containers"] = containers
          return copy
        },
        // Missing Volumes on running macOS container.
        { listing in
          var copy = listing
          var containers = copy["Containers"] as! [[String: Any]]
          let index = containers.firstIndex { $0["ContainerReference"] as? String == "disk4" }!
          containers[index]["Volumes"] = nil
          copy["Containers"] = containers
          return copy
        },
        // Missing PhysicalStores on running macOS container.
        { listing in
          var copy = listing
          var containers = copy["Containers"] as! [[String: Any]]
          let index = containers.firstIndex { $0["ContainerReference"] as? String == "disk4" }!
          containers[index]["PhysicalStores"] = nil
          copy["Containers"] = containers
          return copy
        },
      ]
      for mutate in mutations {
        let fixture = try CrossVersionFixture()
        fixture.mutateAPFSList = mutate
        XCTAssertThrowsError(try fixture.makeOperator().snapshot(maximumPartitions: 4096))
      }

      // Unpinned malformed entry in listVolumeGroups when running macOS is absent must refuse.
      let missingMacVG = try CrossVersionFixture()
      missingMacVG.mutateVolumeGroups = { _ in
        ["Containers": [["VolumeGroups": [["APFSVolumeGroupUUID": Self.stubGroupUUID]]]]]
      }
      XCTAssertThrowsError(try missingMacVG.makeOperator().snapshot(maximumPartitions: 4096))
    }

    func testUnlistedOrUnmountableContainerWithoutMatchingJournalIsNeverErased() throws {
      let fixture = try CrossVersionFixture(apfsList: "apfs-list-26-missing-roles.plist")
      let snapshot = try fixture.makeOperator().snapshot()
      XCTAssertThrowsError(try AuroraRemovalPlan(disks: fixture.makeOperator(), journals: nil))

      let baseline = try CrossVersionFixture().makeOperator().snapshot()
      let journal = try fixture.makeNativeJournal(for: baseline)
      defer { try? FileManager.default.removeItem(at: journal.working) }

      // Holding the journal lock must prevent removal.
      let held = open(journal.journalFile.path, O_RDONLY | O_CLOEXEC)
      XCTAssertGreaterThanOrEqual(held, 0)
      defer { close(held) }
      XCTAssertEqual(flock(held, LOCK_EX | LOCK_NB), 0)
      XCTAssertThrowsError(
        try AuroraRemovalPlan(disks: fixture.makeOperator(), journals: journal.journals))

      // Partition Erase still refuses unlisted APFS partitions.
      let stub = try XCTUnwrap(snapshot.partitions.first { $0.uuid == Self.stubStoreUUID })
      let collected = try NativeDiskCollector(disks: fixture.makeOperator()).collect(
        host: fixture.host())
      XCTAssertNotNil(NativePartitionErase.refusal(members: [stub], disk: collected))
    }

    func testEmptyVolumesContainerWithUsedSpaceCannotBeErasedAndProtectsEFI() throws {
      let fixture = try CrossVersionFixture(apfsList: "apfs-list-26-empty-volumes.plist")
      let collected = try NativeDiskCollector(disks: fixture.makeOperator()).collect(
        host: fixture.host())
      // Empty Volumes: [] with 1.5 GB used is treated as unreadable (omitted
      // from snapshot.containers), so it is never offered for resize or Erase.
      XCTAssertFalse(
        collected.snapshot.containers.contains { $0.uuid == Self.stubContainerUUID })
      let stub = try XCTUnwrap(
        collected.snapshot.partitions.first { $0.uuid == Self.stubStoreUUID })
      let esp = try XCTUnwrap(collected.snapshot.partitions.first { $0.uuid == Self.espUUID })
      XCTAssertEqual(
        NativePartitionErase.refusal(members: [stub], disk: collected),
        "disk0s3 couldn’t be listed as an APFS container, so its contents can’t be reviewed for erasure."
      )
      XCTAssertNotNil(NativePartitionErase.refusal(members: [esp], disk: collected))

      // Erase Linux stays reachable for it when a digest-bound journal proves it.
      let baseline = try CrossVersionFixture().makeOperator().snapshot()
      let journal = try fixture.makeNativeJournal(for: baseline)
      defer { try? FileManager.default.removeItem(at: journal.working) }
      let plan = try AuroraRemovalPlan(disks: fixture.makeOperator(), journals: journal.journals)
      XCTAssertEqual(plan.kind, .installation)
      XCTAssertEqual(
        plan.members.map(\.uuid),
        [Self.stubStoreUUID, Self.espUUID, Self.bootUUID, Self.rootUUID])

      // A genuinely empty APFS container (<= 64 MiB overhead) stays listed and erasable.
      let emptyFixture = try CrossVersionFixture(apfsList: "apfs-list-26-empty-volumes.plist")
      emptyFixture.mutateAPFSList = { listing in
        var copy = listing
        var containers = copy["Containers"] as! [[String: Any]]
        let index = containers.firstIndex { $0["ContainerReference"] as? String == "disk5" }!
        let ceiling = containers[index]["CapacityCeiling"] as! NSNumber
        containers[index]["CapacityFree"] = ceiling.uint64Value - 8_388_608
        copy["Containers"] = containers
        return copy
      }
      let genuinelyEmpty = try NativeDiskCollector(disks: emptyFixture.makeOperator()).collect(
        host: emptyFixture.host())
      let emptyStub = try XCTUnwrap(
        genuinelyEmpty.snapshot.partitions.first { $0.uuid == Self.stubStoreUUID })
      XCTAssertNil(NativePartitionErase.refusal(members: [emptyStub], disk: genuinelyEmpty))
    }
  }

  private final class CrossVersionFixture: @unchecked Sendable {
    let directory: URL
    let apfsListFile: String
    let volumeGroupsFile: String
    let rootTree: URL
    let stubTree: URL
    var refuseMount = Set<String>()
    var mutateAPFSList: (([String: Any]) -> [String: Any])?
    var mutateVolumeGroups: (([String: Any]) -> [String: Any])?
    private let lock = NSLock()
    private var mounted = [String: String]()

    init(
      apfsList: String = "apfs-list-27-baseline.plist",
      volumeGroups: String = "apfs-volumegroups-27-baseline.plist"
    ) throws {
      let root = try XCTUnwrap(
        Bundle.module.url(
          forResource: "macos26-with-272-container", withExtension: nil, subdirectory: "Fixtures"))
      directory = root
      apfsListFile = apfsList
      volumeGroupsFile = volumeGroups
      rootTree = FileManager.default.temporaryDirectory.appendingPathComponent(
        "cx-inst-root-\(UUID())")
      stubTree = FileManager.default.temporaryDirectory.appendingPathComponent(
        "cx-inst-stub-\(UUID())")
      try Self.writeSystemTree(rootTree, version: "26.7.5", stub: false)
      try Self.writeSystemTree(stubTree, version: "27.2", stub: true)
    }

    deinit {
      try? FileManager.default.removeItem(at: rootTree)
      try? FileManager.default.removeItem(at: stubTree)
    }

    private static func writeSystemTree(_ dir: URL, version: String, stub: Bool) throws {
      let core = dir.appendingPathComponent("System/Library/CoreServices")
      try FileManager.default.createDirectory(at: core, withIntermediateDirectories: true)
      if !stub {
        try FileManager.default.createDirectory(
          at: dir.appendingPathComponent("Library"), withIntermediateDirectories: true)
      }
      let plist = try PropertyListSerialization.data(
        fromPropertyList: ["ProductVersion": version], format: .xml, options: 0)
      try plist.write(to: core.appendingPathComponent("SystemVersion.plist"))
    }

    func host() throws -> AppleSiliconHostInspection {
      let data = try Data(contentsOf: directory.appendingPathComponent("info-root.plist"))
      let info = try XCTUnwrap(
        PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
      return AppleSiliconHostInspection(
        identity: AppleMacIdentity(
          model: "Mac17,5", chip: "Apple A18 Pro", deviceIdentifier: "apple,j700"),
        eligibility: .requiresSignedCatalog,
        macOSVersion: "Version 26.7.5 (Build 25G450)",
        powerSource: .ac, fileVaultEnabled: true,
        storage: APFSStorageInspection(
          containerIdentifier: try XCTUnwrap(info["APFSContainerReference"] as? String),
          physicalStoreIdentifier: "disk0s2", isInternal: true,
          containerSizeBytes: try XCTUnwrap(info["APFSContainerSize"] as? NSNumber).uint64Value,
          containerFreeBytes: try XCTUnwrap(info["APFSContainerFree"] as? NSNumber).uint64Value,
          minimumPreferredSizeBytes: 120_000_000_000))
    }

    func makeOperator() -> MacRemovalDiskOperator {
      MacRemovalDiskOperator(
        commands: { try self.run($0) },
        targetType: { "j700" },
        startupTools: { tool in
          switch tool {
          case .nvramPrint:
            return Data(
              ("auto-boot\ttrue\nboot-volume\t"
                + RemovalFixtures.bootVolume(
                  store: "26270000-0000-4000-8000-000000000002",
                  group: "26270000-0000-4000-8000-000000000200") + "\n").utf8)
          case .blessGetBoot:
            return Data("/dev/disk4s1\n".utf8)
          }
        },
        openTree: { path, _ in
          let url = path == "/" ? self.rootTree : self.stubTree
          return try RemovalFileTree(
            descriptor: open(url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW))
        },
        makeMountPoint: {
          let url = FileManager.default.temporaryDirectory.appendingPathComponent(
            "cx-inst-mount-\(UUID())")
          try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
          return url
        },
        openFAT: { _, _, _ in
          try AuroraRemovalFATVolumeTests.volume(
            FATImageBuilder.esp(
              RemovalInstallFiles(
                espBootObject: Data("AURORA".utf8), stubInfo: nil, installerLog: nil,
                stubHasLibrary: false, stubBootObject: nil)
            ).data)
        })
    }

    private func run(_ arguments: [String]) throws -> Data {
      lock.lock()
      defer { lock.unlock() }
      let key = arguments.joined(separator: " ")
      if arguments.first == "mount" {
        let identifier = arguments.last!
        if refuseMount.contains(identifier) {
          throw RemovalFailure(message: "\(identifier) couldn’t be mounted read-only.")
        }
        let path = arguments[arguments.count - 2]
        mounted[identifier] = path
        return Data()
      }
      if arguments.first == "unmount" {
        mounted.removeValue(forKey: arguments[1])
        return Data()
      }
      if arguments.count == 5, arguments[0...1] == ["apfs", "resizeContainer"],
        arguments[3...] == ["limits", "-plist"]
      {
        if arguments[2] == "disk0s3" {
          return try Self.encodePlist([
            "CurrentSize": 5_999_951_872 as UInt64,
            "MinimumSizePreferred": 100_000_000 as UInt64,
            "MaximumSize": 5_999_951_872 as UInt64,
          ])
        }
        return try Self.encodePlist([
          "CurrentSize": 177_509_482_496 as UInt64,
          "MinimumSizePreferred": 120_000_000_000 as UInt64,
          "MaximumSize": 245_083_144_192 as UInt64,
        ])
      }
      switch key {
      case "info -plist /":
        return try Data(contentsOf: directory.appendingPathComponent("info-root.plist"))
      case "list -plist internal physical":
        return try Data(contentsOf: directory.appendingPathComponent("list.plist"))
      case "apfs list -plist":
        let raw = try Data(contentsOf: directory.appendingPathComponent(apfsListFile))
        guard let mutateAPFSList else { return raw }
        let obj = try XCTUnwrap(
          PropertyListSerialization.propertyList(from: raw, format: nil) as? [String: Any])
        return try Self.encodePlist(mutateAPFSList(obj))
      case "apfs listVolumeGroups -plist":
        let raw = try Data(contentsOf: directory.appendingPathComponent(volumeGroupsFile))
        guard let mutateVolumeGroups else { return raw }
        let obj = try XCTUnwrap(
          PropertyListSerialization.propertyList(from: raw, format: nil) as? [String: Any])
        return try Self.encodePlist(mutateVolumeGroups(obj))
      case "info -plist disk4s1":
        return try Self.encodePlist([
          "DeviceIdentifier": "disk4s1",
          "DiskUUID": "26270000-0000-4000-8000-000000000201",
          "APFSContainerReference": "disk4",
          "APFSPhysicalStores": [["APFSPhysicalStore": "disk0s2"]],
          "APFSVolumeGroupID": "26270000-0000-4000-8000-000000000200",
          "VolumeName": "Macintosh HD",
        ])
      case "info -plist disk5s2":
        return try Self.encodePlist([
          "DeviceIdentifier": "disk5s2",
          "DiskUUID": "26270000-0000-4000-8000-000000000302",
          "APFSContainerReference": "disk5",
          "APFSPhysicalStores": [["APFSPhysicalStore": "disk0s3"]],
          "APFSVolumeGroupID": "26270000-0000-4000-8000-000000000300",
          "VolumeName": "Aurora",
          "MountPoint": mounted["disk5s2"] ?? "",
          "WritableVolume": false,
        ])
      default:
        break
      }
      if arguments.count == 3, arguments[0] == "info", arguments[1] == "-plist" {
        let file = directory.appendingPathComponent("info/\(arguments[2]).plist")
        if FileManager.default.fileExists(atPath: file.path) {
          return try Data(contentsOf: file)
        }
      }
      throw RemovalFailure(message: "unexpected diskutil command: \(key)")
    }

    func makeNativeJournal(for snapshot: RemovalSnapshot) throws -> (
      working: URL, journalFile: URL, binding: String, journals: NativeRemovalInstallJournals
    ) {
      let stub = try XCTUnwrap(snapshot.partitions.first { $0.identifier == "disk0s3" })
      let esp = try XCTUnwrap(snapshot.partitions.first { $0.identifier == "disk0s4" })
      let boot = try XCTUnwrap(snapshot.partitions.first { $0.identifier == "disk0s5" })
      let root = try XCTUnwrap(snapshot.partitions.first { $0.identifier == "disk0s6" })

      let vectorURL = try XCTUnwrap(
        Bundle.module.url(
          forResource: "native-handoff-vectors", withExtension: "json", subdirectory: "Fixtures"))
      let doc =
        try JSONSerialization.jsonObject(with: Data(contentsOf: vectorURL)) as! [String: Any]
      let vector = (doc["vectors"] as! [[String: Any]])[0]
      let rawLines = (vector["transcript"] as! String).split(separator: "\n")
      let prefixLines = rawLines.prefix(4)
      let planLine =
        try JSONSerialization.jsonObject(with: Data(rawLines[2].utf8)) as! [String: Any]
      let planDigest = (planLine["payload"] as! [String: Any])["plan_digest"] as! String

      let targetEvidence = try NativeAPFSTargetEvidence(plan: planDigest, partition: stub).bytes
      let installedReceipt = try JSONSerialization.data(
        withJSONObject: [
          "plan_digest": planDigest,
          "apfs_vgid": "26270000-0000-4000-8000-000000000300",
          "system_volume": "disk5s2",
          "efi_partition": esp.uuid.lowercased(),
          "populated_partitions": zip(["EFI", "Boot", "Root"], [esp, boot, root]).map {
            name, part in
            [
              "name": name, "partition_identifier": part.identifier,
              "partition_uuid": part.uuid.lowercased(), "partition_size_bytes": part.size,
            ] as [String: Any]
          },
        ], options: [.sortedKeys])

      let stubVolumes = try NativeStubVolumes(
        planDigest: planDigest, partitionUUID: stub.uuid,
        containerUUID: "26270000-0000-4000-8000-000000000103", label: "Aurora",
        volumes: snapshot.containers.first { $0.storeUUID == stub.uuid }?.volumes ?? []
      ).bytes

      func jsonLine(_ sequence: Int, _ type: String, _ payload: [String: Any]) throws -> Data {
        var body = payload
        body["plan_digest"] = planDigest
        return try JSONSerialization.data(
          withJSONObject: [
            "schema_version": 1, "sequence": sequence, "type": type, "payload": body,
          ], options: [.sortedKeys]) + Data([10])
      }

      var transcript = Data((prefixLines.joined(separator: "\n") + "\n").utf8)
      transcript += try jsonLine(
        5, "checkpoint",
        [
          "identifier": "apfs-target-prepared", "phase": "apfs_preparation",
          "evidence_digest": SHA256Digest(hashing: targetEvidence).rawValue,
        ])
      transcript += try jsonLine(6, "event", ["name": "stub_and_esp_started"])
      transcript += try jsonLine(
        7, "checkpoint",
        [
          "identifier": "stub-and-esp-installed", "phase": "stub_and_esp",
          "evidence_digest": SHA256Digest(hashing: installedReceipt).rawValue,
        ])

      let working = FileManager.default.temporaryDirectory.appendingPathComponent(
        "cx-inst-journals-\(UUID())")
      let journalsDir = working.appendingPathComponent("execution-journals")
      for path in [working, journalsDir] {
        try FileManager.default.createDirectory(
          at: path, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
      }
      let binding = String(repeating: "a", count: 64)
      let journalFile = journalsDir.appendingPathComponent("\(binding).jsonl")
      try transcript.write(to: journalFile)
      try targetEvidence.write(
        to: URL(fileURLWithPath: journalFile.path + ".apfs-target-prepared.evidence"))
      try stubVolumes.write(
        to: URL(fileURLWithPath: journalFile.path + ".native-stub-volumes.evidence"))
      try installedReceipt.write(
        to: URL(fileURLWithPath: journalFile.path + ".stub-and-esp-installed.evidence"))
      for suffix in [
        "", ".apfs-target-prepared.evidence", ".native-stub-volumes.evidence",
        ".stub-and-esp-installed.evidence",
      ] {
        try FileManager.default.setAttributes(
          [.posixPermissions: 0o600], ofItemAtPath: journalFile.path + suffix)
      }
      return (
        working, journalFile, binding,
        NativeRemovalInstallJournals(workingDirectory: working, owner: geteuid())
      )
    }

    func makeMutatingDisk(initial: RemovalSnapshot) -> FakeRemovalDisk {
      FakeRemovalDisk(initial, install: nil)
    }

    private static func encodePlist(_ value: [String: Any]) throws -> Data {
      try PropertyListSerialization.data(fromPropertyList: value, format: .xml, options: 0)
    }
  }
#endif
