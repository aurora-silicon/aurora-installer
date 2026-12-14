#if os(macOS)
  import AuroraFirmware
  import Foundation
  import XCTest
  import zlib
  @testable import AuroraAppleInstallerTrustCore

  /// Runs the engine's partition stage and its Windows setup partition with
  /// the real disk tools, on a disk image laid out like a Mac's disk. Off by
  /// default: tools/windows-payload/test-e2e.sh sets the folder it works in,
  /// then installs Windows from the disk this leaves behind.
  final class WindowsDiskImageTests: XCTestCase, @unchecked Sendable {
    func testTheEngineMakesTheDiskWindowsInstallsFrom() async throws {
      guard
        let folder = ProcessInfo.processInfo.environment["AURORA_WINDOWS_DISK_TEST"]
          .map({ URL(fileURLWithPath: $0, isDirectory: true) })
      else { throw XCTSkip("AURORA_WINDOWS_DISK_TEST names no folder.") }
      let metadata = try Data(contentsOf: folder.appendingPathComponent("installer_data.json"))
      let contract = try XCTUnwrap(WindowsSetupContract(metadata: metadata))
      let disk = try DiskImage(folder.appendingPathComponent("disk.img"))
      defer { disk.detach() }
      let installation = try Installation(disk: disk, metadata: metadata, folder: folder)
      let before = try disk.snapshot()

      try installation.makePartitions()
      let after = try disk.snapshot()
      let made = after.partitions.filter { part in
        !before.partitions.contains { $0.uuid == part.uuid }
      }
      XCTAssertEqual(made.map(\.type), ["EFI", "EFI", "Microsoft Basic Data"])
      XCTAssertEqual(made.first?.offset, installation.stub.end)
      let end = installation.approved.offsetBytes + installation.approved.lengthBytes
      XCTAssertEqual(made.last?.end, end - end % (1 << 20))
      XCTAssertEqual(
        after.partitions.filter { part in before.partitions.contains { $0.uuid == part.uuid } },
        before.partitions)
      // A retry after it finished changes nothing.
      try installation.makePartitions()
      XCTAssertEqual(try disk.snapshot(), after)

      let payload = folder.appendingPathComponent("payload.zip")
      let archive = try await IPSWArchive.open(NativePayloadRangeReader(payload, owner: geteuid()))
      let edition = try XCTUnwrap(contract.editions.last).index
      let setup = NativeWindowsSetup(
        media: try await WindowsSetupMedia(contract: contract, edition: edition, archive: archive),
        image: folder.appendingPathComponent("windows.iso"))
      let platform = NativePayloadImagePlatform(disks: installation.disks)
      let verify: @Sendable (RemovalPartition) throws -> Void = {
        try installation.disks.verifyPartition($0, disk.identifier)
      }
      try setup.check(partitionBytes: made[1].size)
      let receipt = try setup.write(
        to: made[1], windows: made[2], platform: platform, verify: verify)
      XCTAssertEqual(receipt.partitionUUID, made[1].uuid.lowercased())
      let blank = try XCTUnwrap(archive.members.first { $0.name == "root.img" })
      _ = try await NativeRawImageWriter.write(
        archive: archive, member: blank, partition: made[2], verify: verify)
      // Never onto a partition that isn't the one made for it.
      XCTAssertThrowsError(
        try setup.write(to: made[2], windows: made[1], platform: platform, verify: verify))
      XCTAssertThrowsError(
        try setup.write(
          to: before.partitions[1], windows: made[2], platform: platform, verify: verify))
    }

    /// An attached disk image. Nothing here ever names another disk.
    final class DiskImage: @unchecked Sendable {
      static let sector: UInt64 = 4096
      /// Type, size in sectors and whether the installation makes it later.
      static let layout: [(type: String, guid: String, sectors: UInt64, later: Bool)] = [
        ("Apple_APFS_ISC", "69646961-6700-11AA-AA11-00306543ECAC", 128_000, false),
        ("Apple_APFS", "7C3457EF-0000-11AA-AA11-00306543ECAC", 8_000_000, false),
        ("Apple_APFS", "7C3457EF-0000-11AA-AA11-00306543ECAC", 1_500_000, false),
        ("free", "", 18_200_000, true),
        ("Apple_APFS_Recovery", "52637672-7900-11AA-AA11-00306543ECAC", 1_310_720, false),
      ]
      let identifier: String
      let containers: [RemovalContainer]

      init(_ file: URL) throws {
        try Self.create(file)
        let output = String(
          decoding: try MacRemovalDiskOperator.systemRun(
            "/usr/bin/hdiutil",
            [
              "attach", "-nomount", "-imagekey", "diskimage-class=CRawDiskImage", "-blocksize",
              "4096", file.path,
            ], timeout: 120), as: UTF8.self)
        let device = try XCTUnwrap(output.split(whereSeparator: \.isWhitespace).first)
        identifier = String(device.dropFirst("/dev/".count))
        containers = (1...2).map { store in
          let group = Self.uuid(100 + store)
          return RemovalContainer(
            uuid: Self.uuid(200 + store), storeUUID: Self.uuid(store),
            volumes: ["System", "Data", "Preboot", "Recovery"].enumerated().map { index, role in
              RemovalVolume(
                uuid: Self.uuid(300 + store * 10 + index),
                name: role == "Data" ? "System - Data" : role, roles: [role],
                group: index < 2 ? group : nil, identifier: "disk\(90 + store)s\(index + 1)")
            })
        }
        // The one check everything else here rests on.
        let info = try Self.plist(["info", "-plist", identifier])
        guard info["VirtualOrPhysical"] as? String == "Virtual",
          info["BusProtocol"] as? String == "Disk Image", info["Internal"] as? Bool == false,
          info["WholeDisk"] as? Bool == true
        else {
          XCTFail("\(identifier) is not a disk image")
          throw NativeOSPartitionError.changedLayout
        }
      }

      func detach() {
        _ = try? MacRemovalDiskOperator.systemRun(
          "/usr/bin/hdiutil", ["detach", identifier], timeout: 120)
      }

      static func uuid(_ number: Int) -> String {
        String(format: "0A000000-0000-4000-8000-%012d", number)
      }

      static func plist(_ arguments: [String]) throws -> [String: Any] {
        try XCTUnwrap(
          PropertyListSerialization.propertyList(
            from: MacRemovalDiskOperator.systemRun("/usr/sbin/diskutil", arguments, timeout: 120),
            format: nil) as? [String: Any])
      }

      /// Read from the disk each time. The APFS partitions are blank, so what
      /// would be in them is supplied.
      func snapshot() throws -> RemovalSnapshot {
        let list = try Self.plist(["list", "-plist", identifier])
        let whole = try XCTUnwrap((list["AllDisksAndPartitions"] as? [[String: Any]])?.first)
        let parts = try XCTUnwrap(whole["Partitions"] as? [[String: Any]]).map { row in
          let info = try Self.plist([
            "info", "-plist", try XCTUnwrap(row["DeviceIdentifier"] as? String),
          ])
          return RemovalPartition(
            identifier: try XCTUnwrap(info["DeviceIdentifier"] as? String),
            uuid: try XCTUnwrap(info["DiskUUID"] as? String),
            type: try XCTUnwrap(info["Content"] as? String),
            offset: try XCTUnwrap(info["PartitionMapPartitionOffset"] as? NSNumber).uint64Value,
            size: try XCTUnwrap(info["Size"] as? NSNumber).uint64Value,
            name: info["VolumeName"] as? String ?? "")
        }.sorted { $0.offset < $1.offset }
        return RemovalSnapshot(
          disk: identifier, devicePath: "image",
          diskSize: try XCTUnwrap(whole["Size"] as? NSNumber).uint64Value,
          macOSStoreUUID: Self.uuid(1), macOSContainerUUID: Self.uuid(201), partitions: parts,
          containers: containers)
      }

      /// A 4 KiB GPT, as a Mac's own disk has, with room where Aurora goes.
      private static func create(_ file: URL) throws {
        func little<T: FixedWidthInteger>(_ value: T) -> Data {
          withUnsafeBytes(of: value.littleEndian) { Data($0) }
        }
        func guid(_ text: String) -> Data {
          let bytes = withUnsafeBytes(of: UUID(uuidString: text)!.uuid) { [UInt8]($0) }
          return Data([3, 2, 1, 0, 5, 4, 7, 6].map { bytes[$0] } + bytes[8...])
        }
        func checksum(_ data: Data) -> UInt32 {
          data.withUnsafeBytes {
            UInt32(zlib.crc32(0, $0.bindMemory(to: Bytef.self).baseAddress, uInt(data.count)))
          }
        }
        var next: UInt64 = 6
        var table = Data()
        for (index, part) in layout.enumerated() {
          if !part.later {
            table += guid(part.guid) + guid(uuid(index)) + little(next)
            table += little(next + part.sectors - 1) + little(UInt64(0)) + Data(count: 72)
          }
          next += part.sectors
        }
        table += Data(count: 128 * 128 - table.count)
        let total = next + 5
        func header(own: UInt64, other: UInt64, entries: UInt64) -> Data {
          var data = Data("EFI PART".utf8) + little(UInt32(0x10000)) + little(UInt32(92))
          data += little(UInt32(0)) + little(UInt32(0)) + little(own) + little(other)
          data += little(UInt64(6)) + little(total - 6) + guid(uuid(999)) + little(entries)
          data += little(UInt32(128)) + little(UInt32(128)) + little(checksum(table))
          data.replaceSubrange(16..<20, with: little(checksum(data)))
          return data
        }
        var protective = Data(count: Int(sector))
        protective.replaceSubrange(
          446..<462,
          with: Data([0, 0, 2, 0, 0xEE, 0xFF, 0xFF, 0xFF]) + little(UInt32(1))
            + little(UInt32(total - 1)))
        protective.replaceSubrange(510..<512, with: [0x55, 0xAA])
        try? FileManager.default.removeItem(at: file)
        guard FileManager.default.createFile(atPath: file.path, contents: nil) else {
          throw CocoaError(.fileWriteUnknown)
        }
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        try handle.truncate(atOffset: total * sector)
        for (position, data) in [
          (0, protective), (1, header(own: 1, other: total - 1, entries: 2)), (2, table),
          (total - 5, table), (total - 1, header(own: total - 1, other: 1, entries: total - 5)),
        ] as [(UInt64, Data)] {
          try handle.seek(toOffset: position * sector)
          try handle.write(contentsOf: data)
        }
      }
    }

    /// An approved plan for the image's free space, stopped just after the
    /// startup container was made.
    final class Installation: @unchecked Sendable {
      let disk: DiskImage
      let stub: RemovalPartition
      let approved: ValidatedEnginePlan
      private let layout: NativeOSPartitionPlan
      private let package: ImportedEngineHandoffPackage
      private let journal: URL
      private let bootstrap: NativeSourceBootstrap
      private let authorization: MachineOwnerAuthorization

      init(disk: DiskImage, metadata: Data, folder: URL) throws {
        self.disk = disk
        let snapshot = try disk.snapshot()
        let macOS = snapshot.partitions[1]
        let stub = snapshot.partitions[2]
        self.stub = stub
        let end = snapshot.partitions[3].offset
        let vectors = try XCTUnwrap(
          Bundle.module.url(
            forResource: "native-handoff-vectors", withExtension: "json", subdirectory: "Fixtures"))
        let document =
          try JSONSerialization.jsonObject(with: Data(contentsOf: vectors)) as! [String: Any]
        let vector = (document["vectors"] as! [[String: Any]])[0]
        var messages = try (vector["transcript"] as! String).split(separator: "\n").prefix(5).map {
          try JSONSerialization.jsonObject(with: Data($0.utf8)) as! [String: Any]
        }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        func payload<T: Decodable>(_ value: [String: Any], as type: T.Type) throws -> T {
          try decoder.decode(type, from: JSONSerialization.data(withJSONObject: value))
        }
        var inventory = messages[1]["payload"] as! [String: Any]
        inventory["system_store_identifier"] = disk.identifier
        inventory["candidates"] = [
          [
            "kind": "free", "source_identifier": macOS.identifier, "offset_bytes": stub.offset,
            "length_bytes": end - stub.offset, "minimum_install_bytes": 4096,
            "minimum_container_bytes": 0,
          ] as [String: Any]
        ]
        let digest = try payload(inventory, as: EngineInventoryMessage.self).computedLayoutDigest
        inventory["layout_digest"] = digest
        messages[1]["payload"] = inventory
        var plan = messages[2]["payload"] as! [String: Any]
        plan["store_identifier"] = disk.identifier
        plan["layout_digest"] = digest
        plan["candidate_kind"] = "free"
        plan["source_identifier"] = macOS.identifier
        plan["offset_bytes"] = stub.offset
        plan["length_bytes"] = end - stub.offset
        let planDigest = try payload(plan, as: EnginePlanMessage.self).computedPlanDigest
        let target = try NativeAPFSTargetEvidence(plan: planDigest, partition: stub).bytes
        messages[2]["payload"] = plan
        for index in messages.indices {
          var value = messages[index]["payload"] as! [String: Any]
          if value["plan_digest"] != nil { value["plan_digest"] = planDigest }
          if index == 4 { value["evidence_digest"] = SHA256Digest(hashing: target).rawValue }
          messages[index]["payload"] = value
        }
        let transcript = try messages.reduce(into: Data()) {
          $0.append(try JSONSerialization.data(withJSONObject: $1, options: [.sortedKeys]))
          $0.append(10)
        }
        approved = try XCTUnwrap(
          AppleInstallerTrustCore().validateEngineTranscript(transcript).plan)
        layout = try NativeOSPartitionPlan(
          metadata: metadata, available: approved.lengthBytes - stub.size, start: stub.end)

        let journals = folder.appendingPathComponent("journals", isDirectory: true)
        try? FileManager.default.removeItem(at: journals)
        try FileManager.default.createDirectory(
          at: journals, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let binding = String(repeating: "b", count: 64)
        journal = journals.appendingPathComponent(binding + ".jsonl")
        let volumes = NativeStubVolumes(
          planDigest: approved.planDigest, partitionUUID: stub.uuid,
          containerUUID: disk.containers[1].uuid, label: "System",
          volumes: disk.containers[1].volumes)
        for (suffix, bytes) in [
          ("", transcript), (".apfs-target-prepared.evidence", target),
          ("." + NativeStubVolumes.evidenceIdentifier + ".evidence", try volumes.bytes),
          (".native-stub-files.evidence", Data("stub files".utf8)),
        ] {
          let file = journal.path + suffix
          try bytes.write(to: URL(fileURLWithPath: file))
          try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file)
        }
        package = ImportedEngineHandoffPackage(
          packageURL: folder, manifestURL: folder, requestURL: folder, identityURL: folder,
          metadataURL: folder.appendingPathComponent("installer_data.json"),
          payloadURL: folder.appendingPathComponent("payload.zip"),
          bindingDigest: "sha256:" + binding, planDigest: approved.planDigest,
          deviceIdentifier: approved.deviceIdentifier, storeIdentifier: approved.storeIdentifier)
        let system = disk.containers[0].volumes[0]
        bootstrap = try NativeSourceBootstrap(
          systemUUID: system.uuid, groupUUID: system.group!, ownerUUID: DiskImage.uuid(400))
        authorization = try MachineOwnerAuthorization(
          username: "owner", password: Data("unused".utf8))
      }

      /// The live checks and commands, confined to the image.
      var disks: NativeAPFSPlatform {
        let disk = disk
        return NativeAPFSPlatform(
          collect: { throw NativeOSPartitionError.changedLayout },
          snapshot: { try disk.snapshot() },
          verifyPartition: {
            guard $1 == disk.identifier else { throw NativeAPFSError.changedLayout }
            try NativeAPFSPlatform.live.verifyPartition($0, $1)
          },
          verifySourceOwner: { _, _, _, _ in },
          command: { _ in throw NativeOSPartitionError.commandFailed },
          containerReference: { _, _ in throw NativeOSPartitionError.changedLayout })
      }

      func makePartitions() throws {
        let disk = disk
        let live = NativeOSPartitionPlatform.live.command
        let platform = NativeOSPartitionPlatform(
          disks: disks,
          command: { executable, arguments, lease in
            let target =
              executable == "/usr/sbin/diskutil"
              ? arguments[1] : String(arguments.last!.dropFirst(6))
            guard target.hasPrefix(disk.identifier + "s") else {
              XCTFail("\(executable) \(arguments) is not on the image")
              throw NativeOSPartitionError.commandFailed
            }
            try live(executable, arguments, lease)
          })
        try NativeOSPartitionsExecution(
          package: package, approved: approved, layout: layout, stubBytes: stub.size,
          owner: geteuid(), platform: platform
        ).prepare(journal: journal, authorization: authorization, sourceBootstrap: bootstrap)
      }
    }
  }
#endif
