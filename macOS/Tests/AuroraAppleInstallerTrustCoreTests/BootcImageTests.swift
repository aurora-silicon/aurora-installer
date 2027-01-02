#if os(macOS)
  import XCTest

  @testable import AuroraAppleInstallerTrustCore

  final class BootcImageTests: XCTestCase {
    private func syntheticRootfs() throws -> (Ext4Node, URL) {
      let root = Ext4Node(kind: .directory, permissions: 0o755, uid: 0, gid: 0, mtime: 0)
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
        plan: plan, rootfs: rootfs, outputDirectory: output, additionalRootFreeBytes: 0)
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

    func testPlanDecodeRejectsInvariantViolations() throws {
      let digest = "sha256:" + String(repeating: "a", count: 64)
      let identity =
        "^https://github\\.com/example/test/\\.github/workflows/build\\.yml@refs/heads/main$"
      let plan = try BootcInstallPlan(
        entryId: "test",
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
#endif
