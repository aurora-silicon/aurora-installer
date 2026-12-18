#if os(macOS)
  import AuroraWindowsMedia
  import Foundation
  import XCTest
  @testable import AuroraAppleInstallerTrustCore

  /// The decisions that protect a disk. What Windows itself makes of the
  /// result is checked in a virtual machine: tools/windows-payload/test-e2e.sh.
  final class WindowsSetupTests: XCTestCase {
    private typealias F = RemovalFixtures
    private static let setup = "A3211A4B-B5C6-50F5-A852-179518D230FD"
    private static let windows = "B56AF9CD-4F00-5007-ADAC-EE18495B856A"

    private static func template() -> [String: Any] {
      [
        "omarchy_target": "apple-silicon-full-os", "default_os_name": "Windows 11",
        "layout_kind": "windows-setup-v1",
        "partitions": [
          ["name": "EFI", "type": "EFI", "source": "esp", "format": "fat", "size": "8MiB"],
          ["name": "Boot", "type": "EFI", "image": "boot.img", "size": "16MiB"],
          [
            "name": "Root", "type": "Windows", "image": "root.img", "size": "32MiB", "expand": true,
          ],
        ],
        "windows_setup": [
          "kind": "windows-setup-v1", "image_sha256": String(repeating: "a", count: 64),
          "image_bytes": 5, "image_title": "Windows 11 for Arm64", "setup_image_index": 2,
          "editions": [
            ["index": 1, "name": "Windows 11 Home"], ["index": 3, "name": "Windows 11 Pro"],
          ],
        ] as [String: Any],
      ]
    }

    private static func metadata(_ change: (inout [String: Any]) -> Void = { _ in }) throws -> Data
    {
      var template = template()
      change(&template)
      return try JSONSerialization.data(withJSONObject: ["os_list": [template]])
    }

    func testTheSignedReleaseNamesTheOnlyImageAndEditions() throws {
      let contract = try XCTUnwrap(WindowsSetupContract(metadata: Self.metadata()))
      XCTAssertEqual(contract.imageBytes, 5)
      XCTAssertEqual(contract.editions.map(\.index), [1, 3])
      XCTAssertNil(try WindowsSetupContract(metadata: NativeOSPartitionTests.metadata()))
      // Half a declaration is refused, never read as a Linux release.
      XCTAssertThrowsError(
        try WindowsSetupContract(metadata: Self.metadata { $0["windows_setup"] = nil }))
      XCTAssertThrowsError(
        try WindowsSetupContract(metadata: Self.metadata { $0["layout_kind"] = "alarm-btrfs-v1" }))
      for (key, value) in [
        ("image_sha256", "A"), ("image_bytes", 0), ("image_title", "a\nb"),
        ("setup_image_index", 0), ("editions", [[String: Any]]()), ("extra", 1),
      ] as [(String, Any)] {
        XCTAssertThrowsError(
          try WindowsSetupContract(
            metadata: Self.metadata {
              var setup = $0["windows_setup"] as! [String: Any]
              setup[key] = value
              $0["windows_setup"] = setup
            }), key)
      }
    }

    func testAnotherFileIsRefusedWhateverItsSize() throws {
      let contract = try XCTUnwrap(WindowsSetupContract(metadata: Self.metadata()))
      let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString, isDirectory: true)
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
      defer { try? FileManager.default.removeItem(at: folder) }
      for content in ["wrong", "longer than it"] {
        let file = folder.appendingPathComponent("\(content.count).iso")
        try Data(content.utf8).write(to: file)
        XCTAssertThrowsError(try WindowsDiscImage.verify(file, contract: contract)) {
          XCTAssertEqual($0 as? WindowsSetupError, .differentImage)
        }
      }
    }

    /// The helper's image sits in the install package, which a resumed
    /// install refuses if it holds anything else; a crash must leave no
    /// mount folder there.
    func testTheDiscIsNeverMountedBesideTheImage() throws {
      let package = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString, isDirectory: true)
      try FileManager.default.createDirectory(at: package, withIntermediateDirectories: false)
      defer { try? FileManager.default.removeItem(at: package) }
      let image = package.appendingPathComponent(WindowsSetupContract.imageFileName)
      try Data("not a disc".utf8).write(to: image)

      let first = try WindowsDiscImage.mountFolder()
      let second = try WindowsDiscImage.mountFolder()
      defer { for folder in [first, second] { rmdir(folder.path) } }
      XCTAssertNotEqual(first, second)
      for folder in [first, second] {
        XCTAssertNotEqual(
          folder.deletingLastPathComponent().standardizedFileURL, package.standardizedFileURL)
        let attributes = try FileManager.default.attributesOfItem(atPath: folder.path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o700)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), [])
      }

      XCTAssertThrowsError(try WindowsDiscImage.withContents(image) { _ in }) {
        XCTAssertEqual($0 as? WindowsSetupError, .unreadableImage)
      }
      XCTAssertEqual(
        try FileManager.default.contentsOfDirectory(atPath: package.path),
        [WindowsSetupContract.imageFileName])
    }

    func testThePartitionsAreWindowsOwnTypes() throws {
      let layout = try NativeOSPartitionPlan(metadata: Self.metadata(), available: 80 << 20)
      XCTAssertEqual(layout.parts.map(\.type), ["EFI", "EFI", "Windows"])
      XCTAssertEqual(layout.parts.map(\.bytes), [8 << 20, 16 << 20, 56 << 20])
      // Neither system's types pass for the other's.
      XCTAssertThrowsError(
        try NativeOSPartitionPlan(
          metadata: Self.metadata {
            var rows = $0["partitions"] as! [[String: Any]]
            rows[2]["type"] = "Linux"
            $0["partitions"] = rows
          }, available: 80 << 20))
    }

    func testTheWindowsPartitionStartsAndEndsOnWholeMegabytes() throws {
      // A Mac's partitions are 24 KiB off: diskutil would move Root's ends.
      let start: UInt64 = (64 << 20) + 24576
      let available: UInt64 = 80 << 20
      let layout = try NativeOSPartitionPlan(
        metadata: Self.metadata(), available: available, start: start)
      let sizes = layout.parts.map(\.bytes)
      let root = start + sizes[0] + sizes[1]
      XCTAssertEqual(sizes[0], 8 << 20)
      XCTAssertEqual(sizes[1], (17 << 20) - 24576)
      XCTAssertEqual(root % (1 << 20), 0)
      XCTAssertEqual((root + sizes[2]) % (1 << 20), 0)
      XCTAssertTrue(layout.fills(to: start + available, last: root + sizes[2]))
      XCTAssertFalse(layout.fills(to: start + available + (1 << 20), last: root + sizes[2]))
      XCTAssertFalse(layout.fills(to: root, last: root + sizes[2]))
      // Linux's layout doesn't depend on where it starts, and leaves nothing.
      let linux = try NativeOSPartitionPlan(
        metadata: NativeOSPartitionTests.metadata(), available: available, start: start)
      XCTAssertEqual(
        linux,
        try NativeOSPartitionPlan(metadata: NativeOSPartitionTests.metadata(), available: available)
      )
      XCTAssertFalse(linux.fills(to: start + available, last: start + available - 4096))
    }

    func testSetupNamesExactlyTheTwoPartitionsMadeForIt() {
      XCTAssertEqual(
        String(
          decoding: WindowsSetupMedia.target(
            setupPartition: Self.setup, windowsPartition: Self.windows, edition: 3), as: UTF8.self),
        "set AURORA_SETUP_VOLUME=\\\\?\\Volume{a3211a4b-b5c6-50f5-a852-179518d230fd}\\\r\n"
          + "set AURORA_WINDOWS_VOLUME=\\\\?\\Volume{b56af9cd-4f00-5007-adac-ee18495b856a}\\\r\n"
          + "set AURORA_WINDOWS_INDEX=3\r\n")
    }

    func testOnlyStage2SaysWhereWindowsFirmwareIs() throws {
      let contract = try WindowsSetupContract(metadata: Self.metadata())
      let stage2 = Data("codeSTACKBOT".utf8)
      for path in ["m1n1/boot.bin", "m1n1/boot-ctxr.bin"] {
        XCTAssertEqual(
          try WindowsSetupContract.startupContent(
            stage2, at: path, espUUID: Self.setup, contract: contract),
          stage2
            + Data("winmu=a3211a4b-b5c6-50f5-a852-179518d230fd;aurora-windows/Mu.fd\n".utf8))
        // Linux's Stage 2 stays byte for byte what the payload has.
        XCTAssertEqual(
          try WindowsSetupContract.startupContent(
            stage2, at: path, espUUID: Self.setup, contract: nil), stage2)
      }
      XCTAssertEqual(
        try WindowsSetupContract.startupContent(
          Data("x".utf8), at: "aurora-windows/Mu.fd", espUUID: Self.setup, contract: contract),
        Data("x".utf8))
      // One that already has a configuration would be started with two.
      XCTAssertThrowsError(
        try WindowsSetupContract.startupContent(
          stage2 + Data("chainload=x\n".utf8), at: "m1n1/boot.bin", espUUID: Self.setup,
          contract: contract))
    }

    func testEraseTakesWindowsOnlyRightAfterAurorasOwnPartitions() throws {
      var snapshot = F.fedora()
      let linux = snapshot.partitions.indices.filter {
        snapshot.partitions[$0].type == "Linux Filesystem"
      }
      XCTAssertEqual(linux.count, 2)
      func changed(_ first: String, _ second: String) -> RemovalSnapshot {
        var copy = snapshot
        for (index, type) in zip(linux, [first, second]) {
          let part = copy.partitions[index]
          copy.partitions[index] = RemovalPartition(
            identifier: part.identifier, uuid: part.uuid, type: type, offset: part.offset,
            size: part.size, name: "")
        }
        return copy
      }
      let windows = changed("EFI", "Microsoft Basic Data")
      guard case .installation(let found, _, _) = try RemovalLayout.recognize(windows) else {
        return XCTFail("not recognized")
      }
      XCTAssertEqual(found.linux.map(\.type), ["EFI", "Microsoft Basic Data"])
      for (first, second) in [
        ("Linux Filesystem", "Microsoft Basic Data"), ("Microsoft Basic Data", "EFI"),
        ("Microsoft Basic Data", "Microsoft Basic Data"),
      ] {
        XCTAssertThrowsError(try RemovalLayout.recognize(changed(first, second)))
      }
      snapshot = F.windows()
      XCTAssertThrowsError(try RemovalLayout.recognize(snapshot))
    }

    func testANewFAT32VolumePassesTheSystemsOwnCheck() throws {
      final class Output: WindowsMediaOutput {
        let handle: FileHandle
        init(_ url: URL, bytes: UInt64) throws {
          FileManager.default.createFile(atPath: url.path, contents: nil)
          handle = try FileHandle(forWritingTo: url)
          try handle.truncate(atOffset: bytes)
        }
        func write(_ data: Data, at offset: UInt64) throws {
          XCTAssertEqual(offset % 4096, 0)
          XCTAssertEqual(data.count % 4096, 0)
          try handle.seek(toOffset: offset)
          try handle.write(contentsOf: data)
        }
      }
      let file = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString + ".img")
      defer { try? FileManager.default.removeItem(at: file) }
      let bytes: UInt64 = 4096 * 8 * 66_000 + 4096 * 256
      let volume = try FAT32Volume(
        files: (0..<40).map {
          .init(path: "a folder/Some long name \($0).txt", content: .init(Data(count: $0 * 4097)))
        } + [.init(path: "EFI/BOOT/BOOTAA64.EFI", content: .init(Data(count: 1 << 20)))],
        label: "TEST", volumeID: 1, volumeBytes: bytes)
      try volume.write(to: Output(file, bytes: bytes))
      // The check reads the same structures Windows does.
      let process = Process()
      process.executableURL = URL(fileURLWithPath: "/sbin/fsck_msdos")
      process.arguments = ["-n", file.path]
      process.standardOutput = FileHandle.nullDevice
      process.standardError = FileHandle.nullDevice
      try process.run()
      process.waitUntilExit()
      XCTAssertEqual(process.terminationStatus, 0)
      // Names one volume can't hold apart, or at all.
      for paths in [["a", "A"], ["a/b", "a"], ["../a"], ["a:b"]] {
        XCTAssertThrowsError(
          try FAT32Volume(
            files: paths.map { .init(path: $0, content: .init(Data([1]))) }, label: "TEST",
            volumeID: 1, volumeBytes: bytes), "\(paths)")
      }
    }
  }
#endif
