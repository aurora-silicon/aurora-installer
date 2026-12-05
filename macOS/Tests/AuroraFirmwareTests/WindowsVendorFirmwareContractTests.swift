// SPDX-License-Identifier: MIT
import Foundation
import XCTest

@testable import AuroraFirmware

final class WindowsVendorFirmwareContractTests: XCTestCase {
  func testVerifiesFirmwarePackageBuilderArchiveWithLinksLongPathsAndDriverInventory() throws {
    let isp = Data([0x22, 0x24, 0x01, 0x06] + Array(repeating: UInt8(0x11), count: 60))
    let als = Data("synthetic-als-calibration".utf8)
    let centauri = Data("synthetic-j813-n1-ftab".utf8)
    let brcmWifi = Data("synthetic-brcm-wifi".utf8)
    let mtp = Data("synthetic-j813-mtp".utf8)
    let longPath = String(repeating: "d", count: 110) + "/long-file.bin"

    let archives = try FirmwarePackageBuilder.build([
      FirmwarePackageInput(
        name: "apple/aop-als-cal.bin", bytes: als, source: "machine:calibration"),
      FirmwarePackageInput(
        name: "apple/centauri/j813-ftab.bin", bytes: centauri, source: "stub:preboot"),
      FirmwarePackageInput(
        name: "apple/isp_2224_01XX.dat", bytes: isp, source: "stub:recovery"),
      FirmwarePackageInput(
        name: "apple/tpmtfw-j813.bin", bytes: mtp, source: "stub:preboot"),
      FirmwarePackageInput(
        name: "brcm/brcmfmac4388c2-pcie.apple,jura.bin", bytes: brcmWifi, source: "ipsw:26B123"),
      FirmwarePackageInput(
        name: "brcm/brcmfmac4388c2-pcie.apple,jura-X0.bin", bytes: brcmWifi, source: "ipsw:26B123"),
      FirmwarePackageInput(name: longPath, bytes: Data("long-path-bytes".utf8)),
    ])

    let plan = try WindowsVendorFirmwareContract.verify(
      tar: archives.tar, manifest: archives.manifest)
    XCTAssertEqual(plan.files.count, 7)
    XCTAssertEqual(plan.ispSetfiles.map(\.relativePath), ["apple/isp_2224_01XX.dat"])
    XCTAssertEqual(
      plan.ispSetfiles.first?.ntPath,
      #"\SystemRoot\System32\drivers\aurora-firmware\apple\isp_2224_01XX.dat"#)
    XCTAssertEqual(plan.alsCalibration?.relativePath, "apple/aop-als-cal.bin")
    XCTAssertEqual(plan.centauriFirmware.map(\.relativePath), ["apple/centauri/j813-ftab.bin"])
    XCTAssertEqual(plan.centauriFirmware.first?.sha256, centauri.sha256)
    XCTAssertEqual(plan.multitouchFirmware.map(\.relativePath), ["apple/tpmtfw-j813.bin"])
    XCTAssertEqual(plan.broadcomFirmware.count, 2)

    let linked = try XCTUnwrap(plan.file(at: "brcm/brcmfmac4388c2-pcie.apple,jura-X0.bin"))
    XCTAssertEqual(linked.materializedFromLink, "brcm/brcmfmac4388c2-pcie.apple,jura.bin")
    XCTAssertEqual(linked.sha256, brcmWifi.sha256)
    XCTAssertEqual(linked.byteCount, brcmWifi.count)
    XCTAssertEqual(linked.source, "ipsw:26B123")
    XCTAssertNotNil(plan.file(at: longPath))
  }

  func testAcceptsLegacyManifestWithoutSourceSuffix() throws {
    let payload = Data("legacy-manifest-payload".utf8)
    let archives = try FirmwarePackageBuilder.build([
      FirmwarePackageInput(name: "apple/isp_2224_01XX.dat", bytes: payload),
      FirmwarePackageInput(name: "apple/isp_alias.dat", bytes: payload),
    ])
    let text = String(decoding: archives.manifest, as: UTF8.self)
    XCTAssertFalse(text.contains("SOURCE"))
    let plan = try WindowsVendorFirmwareContract.verify(
      tar: archives.tar, manifest: archives.manifest)
    XCTAssertEqual(plan.files.count, 2)
    XCTAssertNil(plan.files[0].source)
    XCTAssertEqual(plan.files[1].materializedFromLink, "apple/isp_2224_01XX.dat")
  }

  func testRejectsWindowsUnsafePathsReservedDeviceNamesAndCaseCollisions() throws {
    for bad in [
      "", "/apple/a.bin", "../escape.bin", "apple/../escape.bin", #"apple\bad.bin"#,
      "apple/bad:name.bin", "apple/bad*name.bin", "apple/bad?name.bin", "apple/bad<name>.bin",
      "apple/bad|name.bin", "apple/trailing.", "apple/CON", "apple/nul.bin", "apple/COM1.dat",
      "apple/lpt9.txt", ".vendorfw.manifest",
    ] {
      XCTAssertFalse(WindowsVendorFirmwareContract.isWindowsSafeRelative(bad), bad)
    }

    let a = Data("alpha".utf8)
    let b = Data("beta".utf8)
    let colliding = try FirmwarePackageBuilder.build([
      FirmwarePackageInput(name: "apple/Case.bin", bytes: a),
      FirmwarePackageInput(name: "apple/case.bin", bytes: b),
    ])
    XCTAssertThrowsError(
      try WindowsVendorFirmwareContract.verify(tar: colliding.tar, manifest: colliding.manifest))
  }

  func testRejectsTamperedArchiveDigestSymlinkOrUnmanifestedEntries() throws {
    let payload = Data("verified-firmware-bytes".utf8)
    let archives = try FirmwarePackageBuilder.build([
      FirmwarePackageInput(name: "apple/isp_2224_01XX.dat", bytes: payload)
    ])

    var tampered = archives.tar
    tampered[512] ^= 0xff
    XCTAssertThrowsError(
      try WindowsVendorFirmwareContract.verify(tar: tampered, manifest: archives.manifest))

    // Mutate tar typeflag to symlink ('2') and recompute USTAR header checksum.
    var symlinkTar = archives.tar
    symlinkTar[156] = UInt8(ascii: "2")
    let zeroSize = Data("00000000000\0".utf8)
    symlinkTar.replaceSubrange(124..<136, with: zeroSize)
    symlinkTar.replaceSubrange(148..<156, with: Data("        ".utf8))
    let sum = symlinkTar[0..<512].reduce(0) { $0 + Int($1) }
    let octal = String(sum, radix: 8)
    let cksum = String(repeating: "0", count: 6 - octal.count) + octal + "\0 "
    symlinkTar.replaceSubrange(148..<156, with: Data(cksum.utf8))
    XCTAssertThrowsError(
      try WindowsVendorFirmwareContract.verify(tar: symlinkTar, manifest: archives.manifest))

    // Manifest referencing a missing file or forward/chained LINK must fail.
    let badLinkManifest = Data(
      """
      LINK apple/b.bin apple/a.bin
      FILE apple/a.bin SHA256 \(payload.sha256)
      """.utf8)
    XCTAssertThrowsError(
      try WindowsVendorFirmwareContract.verify(tar: archives.tar, manifest: badLinkManifest))

    let extraArchive = try FirmwarePackageBuilder.build([
      FirmwarePackageInput(name: "apple/isp_2224_01XX.dat", bytes: payload),
      FirmwarePackageInput(name: "apple/extra.bin", bytes: Data("extra".utf8)),
    ])
    XCTAssertThrowsError(
      try WindowsVendorFirmwareContract.verify(tar: extraArchive.tar, manifest: archives.manifest))
  }
}
