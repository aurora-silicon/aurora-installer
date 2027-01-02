#if os(macOS)
  @testable import AuroraBootc
  import AuroraFirmware
  import XCTest

  @testable import AuroraAppleInstallerTrustCore

  final class BootcImageTests: XCTestCase {
    private func syntheticRootfs() throws -> (Ext4Node, URL) {
      let root = Ext4Node(
        kind: .directory, permissions: 0o755, uid: 0, gid: 0, mtime: 0,
        xattrs: ["security.selinux": Data("system_u:object_r:root_t:s0\0".utf8)])
      func addFile(_ components: [String], _ data: Data) throws {
        var node = root
        for dir in components.dropLast() {
          if let existing = node.children[dir] {
            node = existing
          } else {
            let created = Ext4Node(kind: .directory, permissions: 0o755, uid: 0, gid: 0, mtime: 0)
            node.setChild(dir, created)
            node = created
          }
        }
        node.setChild(
          components.last!,
          Ext4Node(kind: .regular, permissions: 0o644, uid: 0, gid: 0, mtime: 0, inlineData: data))
      }
      try addFile(["usr", "lib", "modules", "7.0-test", "vmlinuz"], Data("KERNEL".utf8))
      try addFile(["usr", "lib", "modules", "7.0-test", "initramfs.img"], Data("INITRAMFS".utf8))
      try addFile(
        ["usr", "lib", "modules", "7.0-test", "dtb", "apple", "t8103-j313.dtb"], Data("DTB".utf8))
      try addFile(["usr", "lib", "m1n1", "m1n1.bin"], Data("M1N1".utf8))
      try addFile(["usr", "share", "uboot", "apple_m1", "u-boot-nodtb.bin"], Data("UBOOT".utf8))
      try addFile(
        ["usr", "lib", "efi", "grub2", "1", "EFI", "test", "grubaa64.efi"], Data("GRUB".utf8))
      try addFile(["etc", "os-release"], Data("ID=test\n".utf8))
      let temp = FileManager.default.temporaryDirectory.appendingPathComponent(
        "bootc-image-test-\(UUID().uuidString)", isDirectory: true)
      try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
      let blob = temp.appendingPathComponent("blobs.bin")
      FileManager.default.createFile(atPath: blob.path, contents: nil)
      return (root, blob)
    }

    func testImageBuilderCreatesRootBootAndESP() throws {
      let (root, blob) = try syntheticRootfs()
      defer { try? FileManager.default.removeItem(at: blob.deletingLastPathComponent()) }
      let digest = "sha256:" + String(repeating: "a", count: 64)
      let identity =
        "^https://github\\.com/example/test/\\.github/workflows/build\\.yml@refs/heads/main$"
      let plan = try BootcInstallPlan(
        entryId: "test",
        sourceRepository: "example/test",
        targetImageRef: "ghcr.io/example/test:asahi@\(digest)",
        targetDigest: digest,
        backend: "composefs",
        appleSiliconSupport: .asahi,
        cosignIssuer: "https://token.actions.githubusercontent.com",
        cosignIdentityRegexp: identity)
      let rootfs = BootcExtractedRootfs(
        root: root, blobURL: blob, temporaryDirectory: blob.deletingLastPathComponent())
      let output = FileManager.default.temporaryDirectory.appendingPathComponent(
        "bootc-output-\(UUID().uuidString)", isDirectory: true)
      defer { try? FileManager.default.removeItem(at: output) }
      let builder = BootcImageBuilder()
      let images = try builder.prepare(
        plan: plan, rootfs: rootfs, outputDirectory: output, additionalRootFreeBytes: 0,
        allowUnverifiedImage: true)
      XCTAssertTrue(FileManager.default.fileExists(atPath: images.rootImageURL.path))
      XCTAssertTrue(FileManager.default.fileExists(atPath: images.bootImageURL.path))
      XCTAssertEqual(images.kernelVersion, "7.0-test")
      XCTAssertNotNil(images.espFiles["m1n1/boot.bin"])
      XCTAssertEqual(images.espFiles["EFI/BOOT/BOOTAA64.EFI"], Data("GRUB".utf8))
      XCTAssertTrue(images.espFiles["EFI/BOOT/grub.cfg"]?.isEmpty == false)
      let rootBytes = try Data(contentsOf: images.rootImageURL, options: .mappedIfSafe)
      XCTAssertEqual(rootBytes[1024 + 56], 0x53)
      XCTAssertEqual(rootBytes[1024 + 57], 0xEF)
      let bootBytes = try Data(contentsOf: images.bootImageURL, options: .mappedIfSafe)
      XCTAssertEqual(bootBytes[1024 + 56], 0x53)
      XCTAssertEqual(bootBytes[1024 + 57], 0xEF)
      let planData = try JSONEncoder().encode(plan)
      let decoded = try JSONDecoder().decode(BootcInstallPlan.self, from: planData)
      XCTAssertEqual(decoded, plan)

      let diskURL = output.appendingPathComponent("disk.img")
      let disk = try BootcDiskImageBuilder().build(
        images: images, outputURL: diskURL, additionalRootPartitionBytes: 0)
      XCTAssertEqual(
        disk.bytes,
        UInt64(
          (try FileManager.default.attributesOfItem(
            atPath: diskURL.path)[.size] as? NSNumber)!.uint64Value))
      XCTAssertEqual(disk.espOffsetBytes, 1 << 20)
      XCTAssertEqual(disk.bootOffsetBytes, disk.espOffsetBytes + disk.espBytes)
      XCTAssertEqual(disk.rootOffsetBytes, disk.bootOffsetBytes + disk.bootBytes)
      let handle = try FileHandle(forReadingFrom: diskURL)
      defer { try? handle.close() }
      func read(_ offset: UInt64, _ count: Int) throws -> Data {
        try handle.seek(toOffset: offset)
        return try handle.read(upToCount: count) ?? Data()
      }
      XCTAssertEqual(try read(512, 8), Data("EFI PART".utf8))
      let espBoot = try read(disk.espOffsetBytes, 512)
      XCTAssertEqual(espBoot[510], 0x55)
      XCTAssertEqual(espBoot[511], 0xAA)
      XCTAssertEqual(String(decoding: espBoot[82..<90], as: UTF8.self), "FAT32   ")
      XCTAssertEqual(try read(disk.bootOffsetBytes + 0x438, 2), Data([0x53, 0xEF]))
      XCTAssertEqual(try read(disk.rootOffsetBytes + 0x438, 2), Data([0x53, 0xEF]))
      XCTAssertLessThanOrEqual(disk.bootOffsetBytes + disk.bootBytes, disk.rootOffsetBytes)
      XCTAssertLessThanOrEqual(disk.rootOffsetBytes + disk.rootBytes, disk.bytes)
    }

    func testNativePayloadBuilderProducesValidatedArchiveAndMetadata() async throws {
      let (root, blob) = try syntheticRootfs()
      defer { try? FileManager.default.removeItem(at: blob.deletingLastPathComponent()) }
      func addFile(_ components: [String], _ data: Data) throws {
        var node = root
        for dir in components.dropLast() {
          if let existing = node.children[dir] {
            node = existing
          } else {
            let created = Ext4Node(
              kind: .directory, permissions: 0o755, uid: 0, gid: 0, mtime: 0)
            node.setChild(dir, created)
            node = created
          }
        }
        node.setChild(
          components.last!,
          Ext4Node(
            kind: .regular, permissions: 0o644, uid: 0, gid: 0, mtime: 0, inlineData: data))
      }
      let stage1Data = Data("RAW".utf8)
      let machoData = Data([0xCF, 0xFA, 0xED, 0xFE]) + Data("MACHO".utf8)
      let secureMachoData = Data([0xCF, 0xFA, 0xED, 0xFE]) + Data("SECURE".utf8)
      try addFile(["usr", "share", "aura", "stage1", "aura-raw.bin"], stage1Data)
      try addFile(["usr", "share", "aura", "stage1", "aura-boot.macho"], machoData)
      try addFile(
        ["usr", "share", "aura", "stage1", "aura-secure-boot.macho"], secureMachoData)
      let qualification = try BootcStage1Qualification(
        stage1Sha256: BootablesCatalog.digest(of: stage1Data),
        machoBootSha256: BootablesCatalog.digest(of: machoData),
        secureMachoSha256: BootablesCatalog.digest(of: secureMachoData),
        qualifiedMachines: ["j274ap": ["27.2", "13.5"]])
      let digest = "sha256:" + String(repeating: "a", count: 64)
      let identity =
        "^https://github\\.com/example/test/\\.github/workflows/build\\.yml@refs/heads/main$"
      let plan = try BootcInstallPlan(
        entryId: "test",
        sourceRepository: "example/test",
        targetImageRef: "ghcr.io/example/test:aurora@\(digest)",
        targetDigest: digest,
        backend: "composefs",
        appleSiliconSupport: .aurora,
        cosignIssuer: "https://token.actions.githubusercontent.com",
        cosignIdentityRegexp: identity)
      let rootfs = BootcExtractedRootfs(
        root: root, blobURL: blob, temporaryDirectory: blob.deletingLastPathComponent())
      let output = FileManager.default.temporaryDirectory.appendingPathComponent(
        "bootc-native-test-\(UUID().uuidString)", isDirectory: true)
      defer { try? FileManager.default.removeItem(at: output) }
      let images = try BootcImageBuilder().prepare(
        plan: plan, rootfs: rootfs, outputDirectory: output, additionalRootFreeBytes: 0,
        allowUnverifiedImage: true)
      let nativeDirectory = output.appendingPathComponent("native", isDirectory: true)
      XCTAssertThrowsError(
        try BootcNativePayloadBuilder().build(
          plan: plan, images: images, outputDirectory: nativeDirectory,
          qualification: qualification, displayName: "Test Aurora")
      ) { error in
        XCTAssertEqual(error as? BootcNativePayloadError, .unverifiedImageNotAllowed)
      }
      let missingSecure = try BootcStage1Qualification(
        stage1Sha256: BootablesCatalog.digest(of: stage1Data),
        machoBootSha256: BootablesCatalog.digest(of: machoData),
        qualifiedMachines: ["j274ap": ["27.2", "13.5"]])
      XCTAssertThrowsError(
        try BootcNativePayloadBuilder().build(
          plan: plan, images: images, outputDirectory: nativeDirectory,
          qualification: missingSecure, allowUnverifiedImage: true, displayName: "Test Aurora"))
      let payload = try BootcNativePayloadBuilder().build(
        plan: plan, images: images, outputDirectory: nativeDirectory,
        qualification: qualification, allowUnverifiedImage: true, displayName: "Test Aurora")
      let metadata = try Data(contentsOf: payload.metadataURL)
      let document = try XCTUnwrap(
        JSONSerialization.jsonObject(with: metadata) as? [String: Any])
      XCTAssertEqual(Set(document.keys), ["os_list"])
      let templates = try XCTUnwrap(document["os_list"] as? [[String: Any]])
      XCTAssertEqual(templates.count, 1)
      let template = templates[0]
      XCTAssertEqual(template["omarchy_target"] as? String, "apple-silicon-full-os")
      XCTAssertEqual(template["package"] as? String, "payload.zip")
      XCTAssertEqual(template["icon"] as? String, "omarchy-volume.icns")
      let stage1 = try XCTUnwrap(template["aurora_stage1"] as? [String: Any])
      XCTAssertEqual(stage1["kind"] as? String, "common-raw-v1")
      let acab = try XCTUnwrap(template["aurora_macho_boot"] as? [String: Any])
      XCTAssertEqual(acab["stage1_member"] as? String, "esp/aurora/stage1.macho")
      let reader = BootcPayloadTestReader(data: try Data(contentsOf: payload.payloadURL))
      let archive = try await IPSWArchive.open(reader)
      try await archive.validateEntries()
      let names = Set(archive.members.map(\.name))
      XCTAssertTrue(names.contains("boot.img"))
      XCTAssertTrue(names.contains("root.img"))
      XCTAssertTrue(names.contains("esp/aurora/stage1.bin"))
      XCTAssertTrue(names.contains("esp/aurora/stage1.macho"))
      XCTAssertTrue(names.contains("esp/aurora/stage1-secure.macho"))
      try await NativePayloadPreflight.validate(
        metadata: metadata, payloadName: "payload.zip", archive: archive)

      let zip64Directory = output.appendingPathComponent("native64", isDirectory: true)
      let zip64 = try BootcNativePayloadBuilder().build(
        plan: plan, images: images, outputDirectory: zip64Directory,
        qualification: qualification, allowUnverifiedImage: true, displayName: "Test Aurora",
        forceZIP64: true)
      let zip64Reader = BootcPayloadTestReader(data: try Data(contentsOf: zip64.payloadURL))
      let zip64Archive = try await IPSWArchive.open(zip64Reader)
      try await zip64Archive.validateEntries()
    }

    func testNativePayloadRejectsUnboundQualification() throws {
      let (root, blob) = try syntheticRootfs()
      defer { try? FileManager.default.removeItem(at: blob.deletingLastPathComponent()) }
      func addFile(_ components: [String], _ data: Data) throws {
        var node = root
        for dir in components.dropLast() {
          if let existing = node.children[dir] {
            node = existing
          } else {
            let created = Ext4Node(
              kind: .directory, permissions: 0o755, uid: 0, gid: 0, mtime: 0)
            node.setChild(dir, created)
            node = created
          }
        }
        node.setChild(
          components.last!,
          Ext4Node(
            kind: .regular, permissions: 0o644, uid: 0, gid: 0, mtime: 0, inlineData: data))
      }
      try addFile(["usr", "share", "aura", "stage1", "aura-raw.bin"], Data("RAW".utf8))
      try addFile(
        ["usr", "share", "aura", "stage1", "aura-boot.macho"],
        Data([0xCF, 0xFA, 0xED, 0xFE]) + Data("MACHO".utf8))
      let digest = "sha256:" + String(repeating: "a", count: 64)
      let identity =
        "^https://github\\.com/example/test/\\.github/workflows/build\\.yml@refs/heads/main$"
      let plan = try BootcInstallPlan(
        entryId: "test", sourceRepository: "example/test",
        targetImageRef: "ghcr.io/example/test:aurora@\(digest)", targetDigest: digest,
        backend: "composefs", appleSiliconSupport: .aurora,
        cosignIssuer: "https://token.actions.githubusercontent.com",
        cosignIdentityRegexp: identity)
      let rootfs = BootcExtractedRootfs(
        root: root, blobURL: blob, temporaryDirectory: blob.deletingLastPathComponent())
      let output = FileManager.default.temporaryDirectory.appendingPathComponent(
        "bootc-native-reject-\(UUID().uuidString)", isDirectory: true)
      defer { try? FileManager.default.removeItem(at: output) }
      let images = try BootcImageBuilder().prepare(
        plan: plan, rootfs: rootfs, outputDirectory: output, additionalRootFreeBytes: 0,
        allowUnverifiedImage: true)
      let wrongDigest = "sha256:" + String(repeating: "0", count: 64)
      let badJSON = Data(
        "{\"schemaVersion\":1,\"stage1Sha256\":\"bad\",\"machoBootSha256\":\"bad\",\"qualifiedMachines\":{\"j274ap\":[\"27.2\"]}}"
          .utf8)
      XCTAssertThrowsError(try JSONDecoder().decode(BootcStage1Qualification.self, from: badJSON))
      XCTAssertThrowsError(
        try BootcStage1Qualification(
          stage1Sha256: wrongDigest, machoBootSha256: wrongDigest,
          qualifiedMachines: ["not-a-board": ["27.2"]]))
      let qualification = try BootcStage1Qualification(
        stage1Sha256: wrongDigest,
        machoBootSha256: wrongDigest,
        qualifiedMachines: ["j274ap": ["27.2"]])
      XCTAssertThrowsError(
        try BootcNativePayloadBuilder().build(
          plan: plan, images: images,
          outputDirectory: output.appendingPathComponent("native"),
          qualification: qualification, allowUnverifiedImage: true))
    }

    func testImageBuilderRequiresExplicitSELinuxOptInForUnlabeledRoot() throws {
      let root = Ext4Node(kind: .directory, permissions: 0o755, uid: 0, gid: 0, mtime: 0)
      func addFile(_ components: [String], _ data: Data) {
        var node = root
        for dir in components.dropLast() {
          if let existing = node.children[dir] {
            node = existing
          } else {
            let created = Ext4Node(
              kind: .directory, permissions: 0o755, uid: 0, gid: 0, mtime: 0)
            node.setChild(dir, created)
            node = created
          }
        }
        node.setChild(
          components.last!,
          Ext4Node(
            kind: .regular, permissions: 0o644, uid: 0, gid: 0, mtime: 0, inlineData: data))
      }
      addFile(["usr", "lib", "modules", "7.0-test", "vmlinuz"], Data("KERNEL".utf8))
      addFile(["usr", "lib", "modules", "7.0-test", "initramfs.img"], Data("INITRAMFS".utf8))
      addFile(
        ["usr", "lib", "modules", "7.0-test", "dtb", "apple", "t8103-j313.dtb"], Data("DTB".utf8))
      addFile(["usr", "lib", "m1n1", "m1n1.bin"], Data("M1N1".utf8))
      addFile(["usr", "share", "uboot", "apple_m1", "u-boot-nodtb.bin"], Data("UBOOT".utf8))
      addFile(
        ["usr", "lib", "efi", "grub2", "1", "EFI", "test", "grubaa64.efi"], Data("GRUB".utf8))
      let temp = FileManager.default.temporaryDirectory.appendingPathComponent(
        "bootc-unlabeled-\(UUID().uuidString)", isDirectory: true)
      try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
      defer { try? FileManager.default.removeItem(at: temp) }
      let blob = temp.appendingPathComponent("blobs.bin")
      FileManager.default.createFile(atPath: blob.path, contents: nil)
      let digest = "sha256:" + String(repeating: "a", count: 64)
      let plan = try BootcInstallPlan(
        entryId: "test", sourceRepository: "example/test",
        targetImageRef: "ghcr.io/example/test:asahi@\(digest)", targetDigest: digest,
        backend: "composefs", appleSiliconSupport: .asahi, experimental: true)
      let rootfs = BootcExtractedRootfs(
        root: root, blobURL: blob, temporaryDirectory: temp)
      XCTAssertThrowsError(
        try BootcImageBuilder().prepare(
          plan: plan, rootfs: rootfs, outputDirectory: temp.appendingPathComponent("out"))
      ) { error in
        XCTAssertEqual(error as? BootcImageBuildError, .unverifiedImageNotAllowed)
      }
      XCTAssertThrowsError(
        try BootcImageBuilder().prepare(
          plan: plan, rootfs: rootfs, outputDirectory: temp.appendingPathComponent("out"),
          allowUnverifiedImage: true))
      let images = try BootcImageBuilder().prepare(
        plan: plan, rootfs: rootfs, outputDirectory: temp.appendingPathComponent("out"),
        selinuxMode: .disabled, allowUnverifiedImage: true)
      XCTAssertTrue(FileManager.default.fileExists(atPath: images.rootImageURL.path))
    }

    func testExt4WriterSupportsDepthOneExtentTree() throws {
      let temp = FileManager.default.temporaryDirectory.appendingPathComponent(
        "ext4-extent-test-\(UUID().uuidString)", isDirectory: true)
      try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
      defer { try? FileManager.default.removeItem(at: temp) }
      let blob = temp.appendingPathComponent("blob.bin")
      let blockCount = 200
      let payload = Data(repeating: 0x5A, count: blockCount * Ext4ImageWriter.blockSize)
      try payload.write(to: blob)
      let root = Ext4Node(kind: .directory, permissions: 0o755, uid: 0, gid: 0, mtime: 0)
      let node = Ext4Node(
        kind: .regular, permissions: 0o644, uid: 0, gid: 0, mtime: 0,
        source: Ext4FileSource(url: blob, offset: 0, length: UInt64(payload.count)))
      root.setChild("fragmented", node)
      let writer = Ext4ImageWriter(
        uuid: UUID(), volumeName: "EXTENT", timestamp: 1_700_000_000)
      writer.maxExtentRunLength = 16
      let image = temp.appendingPathComponent("extent.img")
      try writer.write(root, to: image, additionalFreeBytes: 0)
      let data = try Data(contentsOf: image)
      func le16(_ offset: Int) -> UInt16 {
        UInt16(data[offset]) | UInt16(data[offset + 1]) << 8
      }
      func le32(_ offset: Int) -> UInt32 {
        UInt32(data[offset]) | UInt32(data[offset + 1]) << 8 | UInt32(data[offset + 2]) << 16
          | UInt32(data[offset + 3]) << 24
      }
      let inodeSize = Int(le16(1024 + 88))
      let inodeTableBlock = Int(le32(4096 + 8))
      let inodeOffset = inodeTableBlock * 4096 + 11 * inodeSize
      let extentHeader = inodeOffset + 40
      XCTAssertEqual(le16(extentHeader), 0xF30A)
      XCTAssertEqual(le16(extentHeader + 2), 1)
      XCTAssertEqual(le16(extentHeader + 6), 1)
      let leafLogical = Int(le32(extentHeader + 12))
      let leafBlock = Int(le32(extentHeader + 16))
      let leafOffset = leafBlock * 4096
      XCTAssertEqual(leafLogical, 0)
      XCTAssertEqual(le16(leafOffset), 0xF30A)
      let leafEntries = Int(le16(leafOffset + 2))
      XCTAssertEqual(leafEntries, 13)
      XCTAssertEqual(le16(leafOffset + 6), 0)
      var totalBlocks: UInt32 = 0
      for index in 0..<leafEntries {
        let entry = leafOffset + 12 + index * 12
        let length = UInt32(le16(entry + 4))
        XCTAssertEqual(le32(entry), totalBlocks)
        XCTAssertGreaterThan(length, 0)
        totalBlocks += length
      }
      XCTAssertEqual(totalBlocks, UInt32(blockCount))
    }

    func testOCIClientRejectsUnsafeHostBeforeNetwork() async throws {
      let temp = FileManager.default.temporaryDirectory.appendingPathComponent(
        "bootc-oci-host-\(UUID().uuidString)", isDirectory: true)
      try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
      defer { try? FileManager.default.removeItem(at: temp) }
      let unverified = BootcOCIClient(verifyDigests: true)
      do {
        _ = try await unverified.fetchRootfs(
          reference: "registry.invalid/tuna-os/bonito:asahi", workingDirectory: temp)
        XCTFail("Expected verificationUnavailable")
      } catch let error as BootcOCIError {
        XCTAssertEqual(error, .verificationUnavailable)
      }
      let client = BootcOCIClient(verifyDigests: true, allowUnverifiedImage: true)
      do {
        _ = try await client.fetchRootfs(
          reference: "registry.invalid/tuna-os/bonito:asahi", workingDirectory: temp)
        XCTFail("Expected hostNotPublic")
      } catch let error as BootcOCIError {
        XCTAssertEqual(error, .hostNotPublic("registry.invalid"))
      }
      let blob = temp.appendingPathComponent("blob.bin")
      try Data("abc".utf8).write(to: blob)
      XCTAssertEqual(
        try BootcOCIClient.fileSHA256(blob),
        "sha256:ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
      XCTAssertTrue(
        BootcOCIClient.isAllowedRealmHost("auth.docker.io", registryHost: "registry-1.docker.io"))
      XCTAssertFalse(
        BootcOCIClient.isAllowedRealmHost("auth.evil.example", registryHost: "registry-1.docker.io")
      )
      XCTAssertFalse(
        BootcOCIClient.isAllowedRealmHost(
          "auth.tenant2.co.uk", registryHost: "registry.tenant1.co.uk"))
      XCTAssertTrue(
        BootcOCIClient.isAllowedRealmHost("ghcr.io", registryHost: "ghcr.io"))
      XCTAssertTrue(isPrivateIPv6([0x00, 0x64, 0xFF, 0x9B, 0, 0, 0, 0, 0, 0, 0, 0, 1, 2, 3, 4]))
      XCTAssertTrue(isPrivateIPv6([0x20, 0x02, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1]))
      XCTAssertFalse(
        isPrivateIPv6([0x26, 0x06, 0x47, 0, 0x47, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1]))
    }

    func testTarLayerExtractorHonorsUSTARPrefixAndChecksum() throws {
      func header(
        name: String, prefix: String, data: Data, typeflag: UInt8 = UInt8(ascii: "0")
      ) -> Data {
        var bytes = [UInt8](repeating: 0, count: 512)
        func put(_ value: String, at offset: Int, length: Int) {
          let encoded = Array(value.utf8.prefix(length))
          for (index, byte) in encoded.enumerated() { bytes[offset + index] = byte }
        }
        func octal(_ value: UInt64, at offset: Int, length: Int) {
          let text = String(value, radix: 8)
          let padded = String(repeating: "0", count: max(0, length - 1 - text.count)) + text
          put(padded, at: offset, length: length - 1)
          bytes[offset + length - 1] = 0
        }
        put(name, at: 0, length: 100)
        octal(0o644, at: 100, length: 8)
        octal(0, at: 108, length: 8)
        octal(0, at: 116, length: 8)
        octal(UInt64(data.count), at: 124, length: 12)
        octal(0, at: 136, length: 12)
        bytes[156] = typeflag
        put("ustar", at: 257, length: 5)
        bytes[262] = 0
        put("00", at: 263, length: 2)
        put(prefix, at: 345, length: 155)
        for i in 148..<156 { bytes[i] = 32 }
        let checksum = bytes.reduce(0) { $0 + Int($1) }
        let text = String(checksum, radix: 8)
        let padded = String(repeating: "0", count: max(0, 6 - text.count)) + text
        put(padded, at: 148, length: 6)
        bytes[154] = 0
        bytes[155] = 32
        return Data(bytes)
      }
      func paddedData(_ data: Data) -> Data {
        let remainder = data.count % 512
        return data + Data(repeating: 0, count: remainder == 0 ? 0 : 512 - remainder)
      }
      let entries: [(String, String, String)] = [
        ("same", "one", "ONE"), ("same", "two", "TWO"), ("same", "", "ROOT"),
      ]
      var tar = Data()
      for (name, prefix, body) in entries {
        let payload = Data(body.utf8)
        let headerData = header(name: name, prefix: prefix, data: payload)
        if prefix == "one" {
          // Also verify the extraction rejects a corrupted checksummed header.
          var bad = Array(headerData)
          bad[0] = UInt8(ascii: "X")
          let temp = FileManager.default.temporaryDirectory.appendingPathComponent(
            "bad-tar-\(UUID().uuidString).tar")
          defer { try? FileManager.default.removeItem(at: temp) }
          var badTar = Data(bad) + paddedData(payload)
          badTar.append(Data(repeating: 0, count: 1024))
          try badTar.write(to: temp)
          let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(
            "bad-tar-root-\(UUID().uuidString)", isDirectory: true)
          try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
          defer { try? FileManager.default.removeItem(at: tempDir) }
          let blobURL = tempDir.appendingPathComponent("blob.bin")
          FileManager.default.createFile(atPath: blobURL.path, contents: nil)
          let handle = try FileHandle(forWritingTo: blobURL)
          let extractor = try TarLayerExtractor(
            root: Ext4Node(kind: .directory, permissions: 0o755, mtime: 0),
            blobURL: blobURL, blobHandle: handle, startOffset: 0)
          XCTAssertThrowsError(try extractor.extract(temp))
          try? handle.close()
        }
        tar.append(headerData)
        tar.append(paddedData(payload))
      }
      tar.append(Data(repeating: 0, count: 1024))
      let temp = FileManager.default.temporaryDirectory.appendingPathComponent(
        "ustar-test-\(UUID().uuidString)", isDirectory: true)
      try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
      defer { try? FileManager.default.removeItem(at: temp) }
      let tarURL = temp.appendingPathComponent("layer.tar")
      try tar.write(to: tarURL)
      let blobURL = temp.appendingPathComponent("blob.bin")
      FileManager.default.createFile(atPath: blobURL.path, contents: nil)
      let handle = try FileHandle(forWritingTo: blobURL)
      let root = Ext4Node(kind: .directory, permissions: 0o755, mtime: 0)
      let extractor = try TarLayerExtractor(
        root: root, blobURL: blobURL, blobHandle: handle, startOffset: 0)
      try extractor.extract(tarURL)
      try handle.close()
      let blob = try Data(contentsOf: blobURL)
      func contents(_ components: [String]) throws -> String {
        var node = root
        for name in components {
          node = try XCTUnwrap(node.children[name])
        }
        let source = try XCTUnwrap(node.source)
        return String(
          decoding: blob[Int(source.offset)..<Int(source.offset + source.length)], as: UTF8.self)
      }
      XCTAssertEqual(try contents(["one", "same"]), "ONE")
      XCTAssertEqual(try contents(["two", "same"]), "TWO")
      XCTAssertEqual(try contents(["same"]), "ROOT")
    }

    func testPlanDecodeRejectsInvariantViolations() throws {
      let digest = "sha256:" + String(repeating: "a", count: 64)
      let identity =
        "^https://github\\.com/example/test/\\.github/workflows/build\\.yml@refs/heads/main$"
      let plan = try BootcInstallPlan(
        entryId: "test",
        sourceRepository: "example/test",
        targetImageRef: "ghcr.io/example/test:asahi@\(digest)",
        targetDigest: digest,
        backend: "composefs",
        appleSiliconSupport: .asahi,
        cosignIssuer: "https://token.actions.githubusercontent.com",
        cosignIdentityRegexp: identity)
      var object = try XCTUnwrap(
        JSONSerialization.jsonObject(with: try JSONEncoder().encode(plan)) as? [String: Any])
      object["preserveAuroraESP"] = false
      let tampered = try JSONSerialization.data(withJSONObject: object)
      XCTAssertThrowsError(try JSONDecoder().decode(BootcInstallPlan.self, from: tampered))
      var object2 = try XCTUnwrap(
        JSONSerialization.jsonObject(with: try JSONEncoder().encode(plan)) as? [String: Any])
      object2["targetDigest"] = "sha256:" + String(repeating: "b", count: 64)
      let tampered2 = try JSONSerialization.data(withJSONObject: object2)
      XCTAssertThrowsError(try JSONDecoder().decode(BootcInstallPlan.self, from: tampered2))
      var object3 = try XCTUnwrap(
        JSONSerialization.jsonObject(with: try JSONEncoder().encode(plan)) as? [String: Any])
      object3["cosignIdentityRegexp"] = "^https://github\\.com/example/test/.*$"
      let tampered3 = try JSONSerialization.data(withJSONObject: object3)
      XCTAssertThrowsError(try JSONDecoder().decode(BootcInstallPlan.self, from: tampered3))
      var object4 = try XCTUnwrap(
        JSONSerialization.jsonObject(with: try JSONEncoder().encode(plan)) as? [String: Any])
      object4["preserveVendorFirmware"] = false
      let tampered4 = try JSONSerialization.data(withJSONObject: object4)
      XCTAssertThrowsError(try JSONDecoder().decode(BootcInstallPlan.self, from: tampered4))
      var object5 = try XCTUnwrap(
        JSONSerialization.jsonObject(with: try JSONEncoder().encode(plan)) as? [String: Any])
      object5["cosignPublicKey"] =
        "https://raw.githubusercontent.com/example/test/0123456789abcdef0123456789abcdef01234567/cosign.pub"
      let tampered5 = try JSONSerialization.data(withJSONObject: object5)
      XCTAssertThrowsError(try JSONDecoder().decode(BootcInstallPlan.self, from: tampered5))
    }
  }

  private struct BootcPayloadTestReader: FirmwareRangeReading {
    let data: Data
    var sizeBytes: Int { data.count }
    func read(offset: Int, count: Int) async throws -> Data {
      guard offset >= 0, count >= 0, offset <= data.count - count else {
        throw BootcImageBuildError.failed("payload read out of range")
      }
      return data.subdata(in: offset..<(offset + count))
    }
  }
#endif
