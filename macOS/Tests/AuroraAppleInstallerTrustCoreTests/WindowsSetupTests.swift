#if os(macOS)
  import AuroraFirmware
  import AuroraWindowsMedia
  import CryptoKit
  import Foundation
  import RecoveryAccountCore
  import XCTest
  import zlib
  @testable import AuroraAppleInstallerTrustCore

  /// The decisions that protect a disk. What Windows itself makes of the
  /// result is checked in a virtual machine: tools/windows-payload/test-e2e.sh.
  final class WindowsSetupTests: XCTestCase {
    private typealias F = RemovalFixtures
    private static let esp = "C7F9442D-4C80-4F92-9B18-62C1E2F59011"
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

    func testSetupIncludesESPVolumeWhenProvidedAndRejectsInvalidESP() async throws {
      XCTAssertEqual(
        String(
          decoding: WindowsSetupMedia.target(
            setupPartition: Self.setup, windowsPartition: Self.windows, edition: 3,
            espPartition: Self.esp), as: UTF8.self),
        "set AURORA_SETUP_VOLUME=\\\\?\\Volume{a3211a4b-b5c6-50f5-a852-179518d230fd}\\\r\n"
          + "set AURORA_WINDOWS_VOLUME=\\\\?\\Volume{b56af9cd-4f00-5007-adac-ee18495b856a}\\\r\n"
          + "set AURORA_WINDOWS_INDEX=3\r\n"
          + "set AURORA_ESP_VOLUME=\\\\?\\Volume{c7f9442d-4c80-4f92-9b18-62c1e2f59011}\\\r\n")
      // Malformed or injected ESP UUIDs are never emitted into target.cmd.
      for bad in ["", "not-a-uuid", "\(Self.esp)\r\nset EVIL=1"] {
        XCTAssertEqual(
          String(
            decoding: WindowsSetupMedia.target(
              setupPartition: Self.setup, windowsPartition: Self.windows, edition: 3,
              espPartition: bad), as: UTF8.self),
          "set AURORA_SETUP_VOLUME=\\\\?\\Volume{a3211a4b-b5c6-50f5-a852-179518d230fd}\\\r\n"
            + "set AURORA_WINDOWS_VOLUME=\\\\?\\Volume{b56af9cd-4f00-5007-adac-ee18495b856a}\\\r\n"
            + "set AURORA_WINDOWS_INDEX=3\r\n", bad)
      }

      // WindowsSetupCheck.Request preserves optional espPartition and defaults to nil.
      let tmp = FileManager.default.temporaryDirectory
      let withoutESP = WindowsSetupCheck.Request(
        payload: tmp, metadata: tmp, image: tmp, edition: 3, output: tmp, offset: 0,
        setupPartition: Self.setup, windowsPartition: Self.windows)
      XCTAssertNil(withoutESP.espPartition)
      let withESP = WindowsSetupCheck.Request(
        payload: tmp, metadata: tmp, image: tmp, edition: 3, output: tmp, offset: 0,
        setupPartition: Self.setup, windowsPartition: Self.windows, espPartition: Self.esp)
      XCTAssertEqual(withESP.espPartition, Self.esp)

      // NativeWindowsSetup.write rejects non-EFI, colliding, or malformed ESP targets before I/O.
      let contract = try XCTUnwrap(WindowsSetupContract(metadata: Self.metadata()))
      let archive = try await IPSWArchive.open(
        NativeRawImageWriterTests.Source(bytes: Self.storedZIP(Self.minimalWindowsEntries())))
      let media = try await WindowsSetupMedia(contract: contract, edition: 3, archive: archive)
      let setupTarget = NativeWindowsSetup(
        media: media, image: tmp.appendingPathComponent("unused-\(UUID().uuidString).iso"))
      let bootPart = RemovalPartition(
        identifier: "disk0s6", uuid: Self.setup, type: "EFI", offset: 8 << 20, size: 16 << 20,
        name: "WINSETUP")
      let winPart = RemovalPartition(
        identifier: "disk0s7", uuid: Self.windows, type: "Microsoft Basic Data", offset: 24 << 20,
        size: 32 << 20, name: "")
      let badESPs = [
        RemovalPartition(
          identifier: "disk0s5", uuid: Self.esp, type: "Microsoft Basic Data", offset: 0,
          size: 8 << 20, name: "EFI"),
        RemovalPartition(
          identifier: "disk0s5", uuid: Self.setup, type: "EFI", offset: 0, size: 8 << 20,
          name: "EFI"),
        RemovalPartition(
          identifier: "disk0s5", uuid: Self.windows, type: "EFI", offset: 0, size: 8 << 20,
          name: "EFI"),
        RemovalPartition(
          identifier: "disk0s5", uuid: "not-a-uuid", type: "EFI", offset: 0, size: 8 << 20,
          name: "EFI"),
      ]
      for badESP in badESPs {
        XCTAssertThrowsError(
          try setupTarget.write(
            to: bootPart, windows: winPart, esp: badESP, platform: NativePayloadImagePlatform(),
            verify: { _ in XCTFail("Must reject invalid ESP before verification or disk I/O") })
        ) { error in
          XCTAssertEqual(error as? NativeRawImageError, .invalidTarget)
        }
      }
    }

    func testOptionalHalextAndCaseInsensitiveInfAreValidatedAndStagedIntoBootWim() async throws {
      let contract = try XCTUnwrap(WindowsSetupContract(metadata: Self.metadata()))

      // 1. Existing payload without halext/ and with uppercase .INF in storage/ stays valid.
      let uppercaseStorage = Self.minimalWindowsEntries(storageInfName: "AppleNvme.INF")
      let baselineArchive = try await IPSWArchive.open(
        NativeRawImageWriterTests.Source(bytes: Self.storedZIP(uppercaseStorage)))
      let baselineMedia = try await WindowsSetupMedia(
        contract: contract, edition: 3, archive: baselineArchive)
      let baselineAdditions = baselineMedia.bootImageAdditions()
      XCTAssertEqual(baselineAdditions["aurora/storage/AppleNvme.INF"], Data("[Version]\r\n".utf8))
      XCTAssertEqual(
        baselineAdditions["Windows/System32/winpeshl.ini"], Data("[LaunchApps]\r\n".utf8))
      XCTAssertFalse(baselineAdditions.keys.contains { $0.hasPrefix("aurora/halext/") })

      // 2. Optional windows/winpe/halext/* (including uppercase .INF) stages into aurora/halext/.
      let halDLL = Data("MZ-synthetic-aic-halext-binary".utf8)
      let halINF = Data("[Version]\r\nClass=Computer\r\n".utf8)
      let halCAT = Data("synthetic-catalog".utf8)
      let withHalEntries =
        uppercaseStorage
        + [
          ("windows/winpe/halext/HalExtAppleInterruptController.dll", halDLL),
          ("windows/winpe/halext/HalExtAppleInterruptController.INF", halINF),
          ("windows/winpe/halext/HalExtAppleInterruptController.cat", halCAT),
        ]
      let withHalArchive = try await IPSWArchive.open(
        NativeRawImageWriterTests.Source(bytes: Self.storedZIP(withHalEntries)))
      let withHalMedia = try await WindowsSetupMedia(
        contract: contract, edition: 3, archive: withHalArchive)
      let halAdditions = withHalMedia.bootImageAdditions()
      XCTAssertEqual(
        halAdditions["aurora/halext/HalExtAppleInterruptController.dll"], halDLL)
      XCTAssertEqual(
        halAdditions["aurora/halext/HalExtAppleInterruptController.INF"], halINF)
      XCTAssertEqual(
        halAdditions["aurora/halext/HalExtAppleInterruptController.cat"], halCAT)

      // 3. A bare HAL extension DLL under halext/ (without an INF) is also accepted and staged.
      let bareHalArchive = try await IPSWArchive.open(
        NativeRawImageWriterTests.Source(
          bytes: Self.storedZIP(
            uppercaseStorage + [("windows/winpe/halext/HalExtAppleInterruptController.dll", halDLL)]
          )))
      let bareHalMedia = try await WindowsSetupMedia(
        contract: contract, edition: 3, archive: bareHalArchive)
      XCTAssertEqual(
        bareHalMedia.bootImageAdditions()["aurora/halext/HalExtAppleInterruptController.dll"],
        halDLL)

      // Path traversal is blocked immediately when opening the archive.
      do {
        _ = try await IPSWArchive.open(
          NativeRawImageWriterTests.Source(
            bytes: Self.storedZIP(
              uppercaseStorage + [("windows/winpe/halext/../escape.dll", halDLL)])))
        XCTFail("Expected IPSWArchive.open to reject halext path traversal")
      } catch {}

      // 4. Invalid storage/ or halext/ entries are refused by path, type, collision, and size guards.
      let noStorageInf = Self.minimalWindowsEntries().filter {
        !$0.0.lowercased().hasSuffix(".inf")
      }
      let invalidPayloads: [(String, Data)] = [
        ("missing storage inf", Self.storedZIP(noStorageInf)),
        (
          "halext without inf or dll",
          Self.storedZIP(uppercaseStorage + [("windows/winpe/halext/README.txt", Data("x".utf8))])
        ),
        (
          "halext illegal fat colon",
          Self.storedZIP(
            uppercaseStorage + [("windows/winpe/halext/bad:name.dll", halDLL)])
        ),
        (
          "halext trailing dot",
          Self.storedZIP(
            uppercaseStorage + [("windows/winpe/halext/trailing.", halDLL)])
        ),
        (
          "halext case-insensitive collision",
          Self.storedZIP(
            uppercaseStorage
              + [
                ("windows/winpe/halext/AicHal.dll", halDLL),
                ("windows/winpe/halext/aichal.DLL", halDLL),
              ])
        ),
        (
          "halext exceeds 128 MiB file guard",
          Self.storedZIP(
            uppercaseStorage,
            oversizedEntry: ("windows/winpe/halext/huge.dll", (128 << 20) + 1))
        ),
        (
          "pep without sys binary",
          Self.storedZIP(
            uppercaseStorage
              + [
                ("windows/winpe/pep/AppleCpuFreqPep.inf", Data("[DefaultInstall.NTARM64]\r\n".utf8))
              ])
        ),
        (
          "pep without primitive inf",
          Self.storedZIP(
            uppercaseStorage
              + [("windows/winpe/pep/AppleCpuFreqPep.sys", Data("MZ-PEP".utf8))])
        ),
      ]
      for (label, zipBytes) in invalidPayloads {
        let badArchive = try await IPSWArchive.open(
          NativeRawImageWriterTests.Source(bytes: zipBytes))
        do {
          _ = try await WindowsSetupMedia(contract: contract, edition: 3, archive: badArchive)
          XCTFail("Expected invalidPayload for \(label)")
        } catch let error as WindowsSetupError {
          XCTAssertEqual(error, .invalidPayload, label)
        }
      }

      // 4b. Optional windows/winpe/pep/* (AppleCpuFreqPep Primitive INF + .sys + helper) stages into aurora/pep/.
      let pepSYS = Data("MZ-synthetic-cpufreq-pep".utf8)
      let pepINF = Data("[Version]\r\n[DefaultInstall.NTARM64]\r\n".utf8)
      let pepCAT = Data("synthetic-pep-cat".utf8)
      let pepPS1 = Data("Write-Output 'pep'\r\n".utf8)
      let withPepArchive = try await IPSWArchive.open(
        NativeRawImageWriterTests.Source(
          bytes: Self.storedZIP(
            withHalEntries
              + [
                ("windows/winpe/pep/AppleCpuFreqPep.sys", pepSYS),
                ("windows/winpe/pep/AppleCpuFreqPep.inf", pepINF),
                ("windows/winpe/pep/AppleCpuFreqPep.cat", pepCAT),
                ("windows/winpe/pep/Install-AppleCpuFreqPep.ps1", pepPS1),
              ])))
      let withPepMedia = try await WindowsSetupMedia(
        contract: contract, edition: 3, archive: withPepArchive)
      let pepAdditions = withPepMedia.bootImageAdditions()
      XCTAssertEqual(pepAdditions["aurora/pep/AppleCpuFreqPep.sys"], pepSYS)
      XCTAssertEqual(pepAdditions["aurora/pep/AppleCpuFreqPep.inf"], pepINF)
      XCTAssertEqual(pepAdditions["aurora/pep/AppleCpuFreqPep.cat"], pepCAT)
      XCTAssertEqual(pepAdditions["aurora/pep/Install-AppleCpuFreqPep.ps1"], pepPS1)

      // 5. End-to-end boot.wim injection + FAT32 setup volume generation with espPartition.
      let disc = FileManager.default.temporaryDirectory
        .appendingPathComponent("aurora-win-disc-" + UUID().uuidString, isDirectory: true)
      defer { try? FileManager.default.removeItem(at: disc) }
      try Self.writeSyntheticDisc(at: disc)

      // Malformed espPartition is refused by volume().
      XCTAssertThrowsError(
        try withHalMedia.volume(
          disc: disc, bytes: 4096 * 8 * 66_000 + 4096 * 256, offset: 0,
          setupPartition: Self.setup, windowsPartition: Self.windows, espPartition: "not-a-uuid")
      ) { error in
        XCTAssertEqual(error as? NativeRawImageError, .invalidTarget)
      }

      // Injecting into the real WindowsImage produces a readable WIM containing halext & storage.
      let baseBoot = try WindowsImage(url: disc.appendingPathComponent("sources/boot.wim"))
      let patchedBoot = try baseBoot.adding(withHalMedia.bootImageAdditions(), toImage: 2)
      let patchedBootURL = disc.appendingPathComponent("patched-boot.wim")
      var patchedBootData = Data()
      patchedBootData.reserveCapacity(Int(patchedBoot.bytes))
      try patchedBoot.stream(chunkBytes: 1 << 20) { chunk, _ in patchedBootData.append(chunk) }
      try patchedBootData.write(to: patchedBootURL)
      let reopened = try WindowsImage(url: patchedBootURL)
      XCTAssertEqual(reopened.imageCount, 2)
      XCTAssertNotNil(patchedBootData.range(of: halDLL))
      XCTAssertNotNil(
        patchedBootData.range(
          of: "HalExtAppleInterruptController.dll".data(using: .utf16LittleEndian)!))

      // Full FAT32 volume builds cleanly and passes fsck_msdos -n.
      let volumeBytes: UInt64 = 4096 * 8 * 66_000 + 4096 * 256
      let volume = try withHalMedia.volume(
        disc: disc, bytes: volumeBytes, offset: 4096 * 128,
        setupPartition: Self.setup, windowsPartition: Self.windows, espPartition: Self.esp)
      let imgURL = disc.appendingPathComponent("setup.img")
      FileManager.default.createFile(atPath: imgURL.path, contents: nil)
      let handle = try FileHandle(forWritingTo: imgURL)
      defer { try? handle.close() }
      try handle.truncate(atOffset: volumeBytes)
      final class SparseOutput: WindowsMediaOutput {
        let handle: FileHandle
        init(_ handle: FileHandle) { self.handle = handle }
        func write(_ data: Data, at offset: UInt64) throws {
          try handle.seek(toOffset: offset)
          try handle.write(contentsOf: data)
        }
      }
      try volume.write(to: SparseOutput(handle))
      let expectedTarget = WindowsSetupMedia.target(
        setupPartition: Self.setup, windowsPartition: Self.windows, edition: 3,
        espPartition: Self.esp)
      // Verify the written FAT32 volume carries AURORA_ESP_VOLUME and passes fsck_msdos.
      let writtenPrefix = try FileHandle(forReadingFrom: imgURL).read(upToCount: 32 << 20) ?? Data()
      XCTAssertNotNil(writtenPrefix.range(of: expectedTarget))
      let fsck = Process()
      fsck.executableURL = URL(fileURLWithPath: "/sbin/fsck_msdos")
      fsck.arguments = ["-n", imgURL.path]
      fsck.standardOutput = FileHandle.nullDevice
      fsck.standardError = FileHandle.nullDevice
      try fsck.run()
      fsck.waitUntilExit()
      XCTAssertEqual(fsck.terminationStatus, 0)
    }

    func testWindowsConfinedStage2ReservesHeadroomForAppendedFirmwareLine() async throws {
      let headroom = Int(WindowsSetupContract.stage2ConfigurationHeadroom)
      XCTAssertEqual(headroom, 256)
      let slot = Int(ExecuteWindow.auraSlot)
      let contract = try XCTUnwrap(WindowsSetupContract(metadata: Self.metadata()))

      // 1. NativeBootChain.admit reserves 256 bytes of headroom for Windows confined Stage 2.
      func windowsMetadata(from base: Data) throws -> Data {
        var doc = try JSONSerialization.jsonObject(with: base) as! [String: Any]
        var list = doc["os_list"] as! [[String: Any]]
        list[0]["layout_kind"] = WindowsSetupContract.layoutKind
        list[0]["windows_setup"] = Self.template()["windows_setup"]
        doc["os_list"] = list
        return try JSONSerialization.data(withJSONObject: doc)
      }
      let name = "esp/m1n1/boot-ctxr.bin"
      let (baseMeta, fitsBytes, _) = try await NativeMachOStage1Tests.payload(
        extraBytes: [name: slot - headroom]
      ) { NativeMachOStage1Tests.object(wrapping: $0) }
      let winMeta = try windowsMetadata(from: baseMeta)
      let fitsArchive = try await IPSWArchive.open(
        NativeRawImageWriterTests.Source(bytes: fitsBytes))
      _ = try await NativeBootChain.admit(
        metadata: winMeta, archive: fitsArchive, deviceIdentifier: "apple,j700", firmware: "26.6.2",
        executeWindow: true)

      for oversizedCount in [slot - headroom + 1, slot] {
        let (_, tooBigBytes, _) = try await NativeMachOStage1Tests.payload(
          extraBytes: [name: oversizedCount]
        ) { NativeMachOStage1Tests.object(wrapping: $0) }
        let tooBigArchive = try await IPSWArchive.open(
          NativeRawImageWriterTests.Source(bytes: tooBigBytes))
        do {
          _ = try await NativeBootChain.admit(
            metadata: winMeta, archive: tooBigArchive, deviceIdentifier: "apple,j700",
            firmware: "26.6.2", executeWindow: true)
          XCTFail("Admitted Windows confined Stage 2 of \(oversizedCount) bytes without headroom")
        } catch let error as NativeBootChainError {
          XCTAssertEqual(error, .confinedStage2TooLarge)
        }
        // Unconfined chips never load boot-ctxr.bin, so the execute-window cap does not apply.
        _ = try await NativeBootChain.admit(
          metadata: winMeta, archive: tooBigArchive, deviceIdentifier: "apple,j700",
          firmware: "26.6.2", executeWindow: false)
      }

      // 2. NativeESPPayloadPlan.useCustomStage2 enforces headroom for Windows, not Linux.
      func makeStage2(bytes count: Int) -> Data {
        Data(repeating: 0x55, count: count - 8) + Data("STACKBOT".utf8)
      }
      var windowsPlan = try await NativeESPFileTests.plan(deviceIdentifier: "apple,j700")
      windowsPlan.executeWindow = true
      windowsPlan.windows = contract
      try windowsPlan.useCustomStage2(makeStage2(bytes: slot - headroom))
      XCTAssertEqual(windowsPlan.customStage2Data?.count, slot - headroom)
      for oversizedCount in [slot - headroom + 1, slot] {
        XCTAssertThrowsError(try windowsPlan.useCustomStage2(makeStage2(bytes: oversizedCount))) {
          error in
          XCTAssertEqual(error as? NativeBootChainError, .confinedStage2TooLarge)
        }
      }
      var linuxPlan = try await NativeESPFileTests.plan(deviceIdentifier: "apple,j700")
      linuxPlan.executeWindow = true
      linuxPlan.windows = nil
      try linuxPlan.useCustomStage2(Data(repeating: 0x55, count: slot))
      XCTAssertEqual(linuxPlan.customStage2Data?.count, slot)

      // 3. startupContent itself refuses an appended confined Stage 2 exceeding ExecuteWindow.auraSlot.
      let lineBytes = WindowsSetupContract.startLine(espUUID: Self.esp).count
      let exactFinal = try WindowsSetupContract.startupContent(
        makeStage2(bytes: slot - lineBytes), at: "m1n1/boot-ctxr.bin", espUUID: Self.esp,
        contract: contract)
      XCTAssertEqual(exactFinal.count, slot)
      XCTAssertThrowsError(
        try WindowsSetupContract.startupContent(
          makeStage2(bytes: slot - lineBytes + 1), at: "m1n1/boot-ctxr.bin", espUUID: Self.esp,
          contract: contract)
      ) { error in
        XCTAssertEqual(error as? NativeBootChainError, .confinedStage2TooLarge)
      }
      // Unconfined m1n1/boot.bin is not bounded by ExecuteWindow.auraSlot.
      let unconfined = try WindowsSetupContract.startupContent(
        makeStage2(bytes: slot), at: "m1n1/boot.bin", espUUID: Self.esp, contract: contract)
      XCTAssertEqual(unconfined.count, slot + lineBytes)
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

    // MARK: - Synthetic Windows Payload & Disc Helpers

    private static func minimalWindowsEntries(storageInfName: String = "AppleNvme.inf") -> [(
      String, Data
    )] {
      [
        ("windows/BCD", Data("regf-synthetic-bcd".utf8)),
        ("windows/winpe/start.cmd", Data("@echo off\r\n".utf8)),
        ("windows/winpe/install.cmd", Data("@echo off\r\n".utf8)),
        ("windows/winpe/driver.cmd", Data("set AURORA_STORAGE_SERVICE=AppleNvme\r\n".utf8)),
        ("windows/winpe/certificate.reg", Data("Windows Registry Editor Version 5.00\r\n".utf8)),
        ("windows/winpe/winpeshl.ini", Data("[LaunchApps]\r\n".utf8)),
        ("windows/winpe/storage/\(storageInfName)", Data("[Version]\r\n".utf8)),
        ("windows/winpe/storage/AppleNvme.sys", Data("MZ-nvme".utf8)),
        ("windows/setup/unattend.xml", Data("<unattend/>\r\n".utf8)),
        ("windows/setup/drivers.cmd", Data("@echo off\r\n".utf8)),
        ("windows/setup/SetupComplete.cmd", Data("@echo off\r\n".utf8)),
      ]
    }

    /// Minimal uncompressed (method 0) ZIP archive builder supporting arbitrary entry names
    /// and an optional oversized declared-size entry for testing size guards without large buffers.
    private static func storedZIP(
      _ entries: [(String, Data)], oversizedEntry: (String, UInt32)? = nil
    ) -> Data {
      func le<T: FixedWidthInteger>(_ value: T) -> Data {
        withUnsafeBytes(of: value.littleEndian) { Data($0) }
      }
      var body = Data()
      var central = Data()
      var count: UInt16 = 0
      func add(name: String, data: Data, declaredSize: UInt32? = nil) {
        let nameBytes = Data(name.utf8)
        let crc = data.withUnsafeBytes {
          UInt32(zlib.crc32(0, $0.bindMemory(to: Bytef.self).baseAddress, uInt(data.count)))
        }
        let localOffset = UInt32(body.count)
        let compressedSize = UInt32(data.count)
        let uncompressedSize = declaredSize ?? UInt32(data.count)
        body += le(UInt32(0x0403_4B50)) + le(UInt16(20)) + le(UInt16(0)) + le(UInt16(0))
        body += le(UInt16(0)) + le(UInt16(0)) + le(crc) + le(compressedSize) + le(uncompressedSize)
        body += le(UInt16(nameBytes.count)) + le(UInt16(0)) + nameBytes + data

        central += le(UInt32(0x0201_4B50)) + le(UInt16(20)) + le(UInt16(20)) + le(UInt16(0))
        central += le(UInt16(0)) + le(UInt16(0)) + le(UInt16(0)) + le(crc)
        central += le(compressedSize) + le(uncompressedSize) + le(UInt16(nameBytes.count))
        central += le(UInt16(0)) + le(UInt16(0)) + le(UInt16(0)) + le(UInt16(0))
        central += le(UInt32(0)) + le(localOffset) + nameBytes
        count += 1
      }
      for (name, data) in entries { add(name: name, data: data) }
      if let oversizedEntry {
        add(name: oversizedEntry.0, data: Data([0]), declaredSize: oversizedEntry.1)
      }
      let centralOffset = UInt32(body.count)
      let centralSize = UInt32(central.count)
      var end = le(UInt32(0x0605_4B50)) + le(UInt16(0)) + le(UInt16(0))
      end += le(count) + le(count) + le(centralSize) + le(centralOffset) + le(UInt16(0))
      return body + central + end
    }

    /// Minimal valid uncompressed WIM file with `imageCount` empty root-directory images.
    private static func minimalWIM(imageCount: Int) -> Data {
      func le<T: FixedWidthInteger>(_ value: T) -> Data {
        withUnsafeBytes(of: value.littleEndian) { Data($0) }
      }
      func resource(stored: UInt64, flags: UInt8, offset: UInt64, original: UInt64) -> Data {
        le(stored | (UInt64(flags) << 56)) + le(offset) + le(original)
      }
      // Security block (8 bytes) + empty root directory record (104 bytes) + terminator (8 bytes).
      var metadata = Data(count: 8 + 104 + 8)
      metadata.replaceSubrange(0..<4, with: le(UInt32(8)))
      metadata.replaceSubrange(8..<16, with: le(UInt64(104)))
      metadata.replaceSubrange(16..<20, with: le(UInt32(0x10)))
      let metadataSHA1 = Data(Insecure.SHA1.hash(data: metadata))

      var body = Data()
      var table = Data()
      for _ in 0..<imageCount {
        let offset = UInt64(208 + body.count)
        body.append(metadata)
        table += resource(
          stored: UInt64(metadata.count), flags: 0x02, offset: offset,
          original: UInt64(metadata.count))
        table += le(UInt16(1)) + le(UInt32(1)) + metadataSHA1
      }
      let tableOffset = UInt64(208 + body.count)
      body.append(table)
      let xml = "<WIM></WIM>".data(using: .utf16LittleEndian)!
      let xmlOffset = UInt64(208 + body.count)
      body.append(xml)

      var header = Data(count: 208)
      header.replaceSubrange(0..<8, with: Data("MSWIM\0\0\0".utf8))
      header.replaceSubrange(8..<12, with: le(UInt32(208)))
      header.replaceSubrange(12..<16, with: le(UInt32(0x0001_0D00)))
      header.replaceSubrange(40..<42, with: le(UInt16(1)))
      header.replaceSubrange(42..<44, with: le(UInt16(1)))
      header.replaceSubrange(44..<48, with: le(UInt32(imageCount)))
      header.replaceSubrange(
        48..<72,
        with: resource(
          stored: UInt64(table.count), flags: 0x02, offset: tableOffset,
          original: UInt64(table.count)))
      header.replaceSubrange(
        72..<96,
        with: resource(
          stored: UInt64(xml.count), flags: 0, offset: xmlOffset, original: UInt64(xml.count)))
      return header + body
    }

    private static func writeSyntheticDisc(at disc: URL) throws {
      for sub in ["efi/boot", "boot", "sources"] {
        try FileManager.default.createDirectory(
          at: disc.appendingPathComponent(sub), withIntermediateDirectories: true)
      }
      try Data("MZ-bootaa64".utf8).write(to: disc.appendingPathComponent("efi/boot/bootaa64.efi"))
      try Data("SDI0001".utf8).write(to: disc.appendingPathComponent("boot/boot.sdi"))
      try minimalWIM(imageCount: 2).write(to: disc.appendingPathComponent("sources/boot.wim"))
      try minimalWIM(imageCount: 3).write(to: disc.appendingPathComponent("sources/install.wim"))
    }
  }
#endif
