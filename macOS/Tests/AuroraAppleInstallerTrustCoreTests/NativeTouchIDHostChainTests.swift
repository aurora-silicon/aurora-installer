#if os(macOS)
  import Darwin
  import Foundation
  import XCTest
  @testable import AuroraAppleInstallerTrustCore

  /// Synthetic certificates with the host chain's subject and issuer names.
  /// They are well-formed DER but unsigned: the installer checks structure
  /// only. No Apple-issued certificate is used by these tests.
  enum SyntheticHostChain {
    static let commonName: [UInt8] = [0x55, 0x04, 0x03]
    static let organization: [UInt8] = [0x55, 0x04, 0x0a]
    static let unit: [UInt8] = [0x55, 0x04, 0x0b]
    static let hex = String(repeating: "0123456789abcdef", count: 4)
    static let onlineCA = "Basic Attestation User Sub CA2"
    static let factoryCA = "Basic Attestation Factory Sub CA3"
    static let rootCA = "Basic Attestation User Root CA"
    static let devicePurpose: UInt8 = 4
    static let otherKeyPurpose: UInt8 = 3

    static func tlv(_ tag: UInt8, _ content: [UInt8]) -> [UInt8] {
      let count = content.count
      if count < 0x80 { return [tag, UInt8(count)] + content }
      if count < 0x100 { return [tag, 0x81, UInt8(count)] + content }
      return [tag, 0x82, UInt8(count >> 8), UInt8(count & 0xff)] + content
    }

    static func name(_ attributes: [([UInt8], String)]) -> [UInt8] {
      tlv(
        0x30,
        attributes.flatMap {
          tlv(0x31, tlv(0x30, tlv(0x06, $0.0) + tlv(0x0c, Array($0.1.utf8))))
        })
    }

    /// Key usage properties carrying an attestation purpose, mixing short and
    /// high tag numbers like the real extension.
    static func properties(purpose: UInt8?, extra: [UInt8] = []) -> [UInt8] {
      var items: [UInt8] =
        tlv(0xa4, tlv(0x02, [0x0d]))
        + [0xbf, 0x89, 0x30, 0x03, 0x02, 0x01, 0x01]
        + extra
        + [0xbf, 0x8b, 0x0c, 0x04, 0x02, 0x02, 0x01, 0x00]
      if let purpose {
        items += tlv(0xaa, tlv(0x02, [purpose]))
      }
      return tlv(
        0x30,
        tlv(0x06, NativeTouchIDHostChain.keyUsagePropertiesOID) + tlv(0x04, tlv(0x30, items)))
    }

    static func certificate(
      subject: [([UInt8], String)], issuer: [([UInt8], String)], serial: UInt8,
      signatureSize: Int = 70, extensions: [UInt8] = []
    ) -> [UInt8] {
      let algorithm = tlv(0x30, tlv(0x06, [0x2a, 0x86, 0x48, 0xce, 0x3d, 0x04, 0x03, 0x02]))
      let validity = tlv(
        0x30, tlv(0x17, Array("260101000000Z".utf8)) + tlv(0x17, Array("260102000000Z".utf8)))
      let key = tlv(
        0x30,
        tlv(
          0x30,
          tlv(0x06, [0x2a, 0x86, 0x48, 0xce, 0x3d, 0x02, 0x01])
            + tlv(0x06, [0x2a, 0x86, 0x48, 0xce, 0x3d, 0x03, 0x01, 0x07]))
          + tlv(0x03, [0x00, 0x04] + [UInt8](repeating: serial, count: 64)))
      let tbs = tlv(
        0x30,
        tlv(0xa0, tlv(0x02, [0x02])) + tlv(0x02, [0x01, serial]) + algorithm + name(issuer)
          + validity + name(subject) + key + tlv(0xa3, tlv(0x30, extensions)))
      let signature = tlv(0x03, [0x00] + [UInt8](repeating: 0x5a, count: signatureSize))
      return tlv(0x30, tbs + algorithm + signature)
    }

    static func leaf(
      _ hex: String = hex,
      unit unitValue: String = "BAA Certification",
      issuer issuerName: String = onlineCA, serial: UInt8 = 1,
      signatureSize: Int = 70, purpose: UInt8? = devicePurpose
    ) -> [UInt8] {
      certificate(
        subject: [(commonName, hex), (unit, unitValue), (organization, "Apple Inc.")],
        issuer: [(commonName, issuerName), (organization, "Apple Inc.")], serial: serial,
        signatureSize: signatureSize, extensions: properties(purpose: purpose))
    }

    /// Factory chains name the leaf differently; only the purpose identifies it.
    static func factoryLeaf(
      serial: UInt8 = 1, signatureSize: Int = 70, purpose: UInt8? = devicePurpose
    ) -> [UInt8] {
      leaf(
        "sik-" + hex.uppercased(), unit: "Devices", issuer: factoryCA, serial: serial,
        signatureSize: signatureSize, purpose: purpose)
    }

    static func intermediate(serial: UInt8 = 2, cn: String = onlineCA) -> [UInt8] {
      certificate(
        subject: [(commonName, cn), (organization, "Apple Inc.")],
        issuer: [(commonName, rootCA), (organization, "Apple Inc.")],
        serial: serial)
    }

    static func chain(_ leaf: [UInt8] = leaf(), intermediate: [UInt8] = intermediate()) -> [UInt8] {
      leaf + intermediate
    }

    static func factoryChain(
      serial: UInt8 = 1, signatureSize: Int = 70, purpose: UInt8? = devicePurpose
    ) -> [UInt8] {
      factoryLeaf(serial: serial, signatureSize: signatureSize, purpose: purpose)
        + intermediate(serial: 5, cn: factoryCA)
    }

    static func pem(_ der: [UInt8]) -> String {
      let body = Data(der).base64EncodedString(options: [
        .lineLength64Characters, .endLineWithLineFeed,
      ])
      return "-----BEGIN CERTIFICATE-----\n" + body + "\n-----END CERTIFICATE-----\n"
    }
  }

  final class NativeTouchIDHostChainTests: XCTestCase {
    typealias Chain = NativeTouchIDHostChain

    private func result(_ blobs: [Data]) throws -> Data? {
      var scanner = Chain.Scanner()
      for blob in blobs { scanner.add(blob) }
      return try scanner.result()
    }

    func testSyntheticCertificatesUseTwoByteLengths() {
      for der in [SyntheticHostChain.leaf(), SyntheticHostChain.intermediate()] {
        XCTAssertEqual(Array(der.prefix(2)), [0x30, 0x82])
      }
      XCTAssertEqual(
        Chain.certificate(
          SyntheticHostChain.leaf(), at: 0, end: SyntheticHostChain.leaf().count)?.kind, .leaf)
    }

    func testRawDERInsideOtherBytesIsFound() throws {
      let chain = SyntheticHostChain.chain()
      let blob = Data([0x30, 0x82, 0xff, 0xff, 0x00] + chain + [0x30, 0x82, 0x01])
      XCTAssertEqual(try result([blob]), Data(chain))
    }

    func testPEMAndXMLPlistBase64AreFound() throws {
      let leaf = SyntheticHostChain.leaf()
      let intermediate = SyntheticHostChain.intermediate()
      let pem = SyntheticHostChain.pem(leaf) + SyntheticHostChain.pem(intermediate)
      XCTAssertEqual(try result([Data(pem.utf8)]), Data(leaf + intermediate))

      let plist = try PropertyListSerialization.data(
        fromPropertyList: ["HostChain": Data(leaf + intermediate), "Other": "text"],
        format: .xml, options: 0)
      XCTAssertTrue(String(decoding: plist, as: UTF8.self).contains("MII"))
      XCTAssertEqual(try result([plist]), Data(leaf + intermediate))
    }

    func testBinaryPlistWithSeparateRecordsIsPaired() throws {
      let plist = try PropertyListSerialization.data(
        fromPropertyList: [
          "certificates": [
            Data(SyntheticHostChain.intermediate()), Data(SyntheticHostChain.leaf()),
          ]
        ], format: .binary, options: 0)
      XCTAssertEqual(try result([plist]), Data(SyntheticHostChain.chain()))
    }

    func testCopiesOfOneChainAreOneChain() throws {
      let chain = Data(SyntheticHostChain.chain())
      let base64 = Data(chain.base64EncodedString().utf8)
      XCTAssertEqual(try result([chain, base64, chain + chain]), chain)
    }

    func testTwoDifferentChainsAreAmbiguous() {
      let other = SyntheticHostChain.leaf(String(repeating: "f", count: 64), serial: 9)
      XCTAssertThrowsError(
        try result([Data(SyntheticHostChain.chain()), Data(SyntheticHostChain.chain(other))])
      ) { XCTAssertEqual($0 as? Chain.Failure, .ambiguous(2)) }
    }

    func testAbsenceAndIncompleteChains() throws {
      XCTAssertNil(try result([]))
      XCTAssertNil(try result([Data("no certificates here".utf8)]))
      XCTAssertNil(try result([Data(SyntheticHostChain.intermediate())]))
      XCTAssertThrowsError(try result([Data(SyntheticHostChain.leaf())])) {
        XCTAssertEqual($0 as? Chain.Failure, .incomplete)
      }
      // A leaf alone in one file still pairs with the only intermediate.
      XCTAssertEqual(
        try result([Data(SyntheticHostChain.leaf()), Data(SyntheticHostChain.intermediate())]),
        Data(SyntheticHostChain.chain()))
    }

    func testOnlineAndFactoryDeviceAttestationChains() throws {
      for pair in [SyntheticHostChain.chain(), SyntheticHostChain.factoryChain()] {
        XCTAssertTrue(Chain.isChain(Data(pair)))
        XCTAssertEqual(try result([Data(pair)]), Data(pair))
      }
      // Subject naming is not what identifies the leaf.
      let unusual = SyntheticHostChain.chain(
        SyntheticHostChain.leaf(String(repeating: "A", count: 63), unit: "Other"))
      XCTAssertEqual(try result([Data(unusual)]), Data(unusual))
    }

    func testOtherCertificatesAreIgnored() throws {
      for leaf in [
        SyntheticHostChain.leaf(purpose: SyntheticHostChain.otherKeyPurpose),
        SyntheticHostChain.leaf(purpose: nil),
        SyntheticHostChain.leaf(purpose: 0x44),
        SyntheticHostChain.factoryLeaf(purpose: SyntheticHostChain.otherKeyPurpose),
        SyntheticHostChain.leaf(issuer: "Basic Attestation User Sub CA1"),
        SyntheticHostChain.leaf(issuer: SyntheticHostChain.rootCA),
      ] {
        let pair = Data(SyntheticHostChain.chain(leaf))
        XCTAssertNil(try result([pair]))
        XCTAssertFalse(Chain.isChain(pair))
      }
      let bare = SyntheticHostChain.certificate(
        subject: [(SyntheticHostChain.commonName, SyntheticHostChain.hex)],
        issuer: [(SyntheticHostChain.commonName, SyntheticHostChain.onlineCA)], serial: 1)
      XCTAssertNil(try result([Data(bare)]))
      // Two purposes, or properties that do not parse, are not a device key.
      for extra: [UInt8] in [
        SyntheticHostChain.tlv(0xaa, SyntheticHostChain.tlv(0x02, [0x04])),
        [0xbf, 0x80, 0x01, 0x00],
        [0xbf, 0x89],
      ] {
        let malformed = SyntheticHostChain.certificate(
          subject: [(SyntheticHostChain.commonName, SyntheticHostChain.hex)],
          issuer: [(SyntheticHostChain.commonName, SyntheticHostChain.onlineCA)], serial: 1,
          extensions: SyntheticHostChain.properties(
            purpose: SyntheticHostChain.devicePurpose, extra: extra))
        XCTAssertNil(try result([Data(malformed)]))
      }
    }

    func testLeafNeedsItsOwnIntermediate() throws {
      XCTAssertFalse(
        Chain.isChain(Data(SyntheticHostChain.chain(SyntheticHostChain.factoryLeaf()))))
      XCTAssertFalse(
        Chain.isChain(
          Data(
            SyntheticHostChain.leaf()
              + SyntheticHostChain.intermediate(cn: SyntheticHostChain.factoryCA))))
      XCTAssertThrowsError(
        try result([
          Data(SyntheticHostChain.factoryLeaf()), Data(SyntheticHostChain.intermediate()),
        ])
      ) { XCTAssertEqual($0 as? Chain.Failure, .incomplete) }
      let both = Data(
        SyntheticHostChain.factoryLeaf() + SyntheticHostChain.intermediate()
          + SyntheticHostChain.intermediate(serial: 5, cn: SyntheticHostChain.factoryCA))
      XCTAssertEqual(try result([both]), Data(SyntheticHostChain.factoryChain()))
    }

    func testOtherEnclaveKeysBesideTheDeviceChain() throws {
      let other = Data(
        SyntheticHostChain.chain(
          SyntheticHostChain.leaf(
            String(repeating: "e", count: 64), serial: 9,
            purpose: SyntheticHostChain.otherKeyPurpose)))
      let factory = Data(SyntheticHostChain.factoryChain())
      let online = Data(SyntheticHostChain.chain())
      // A factory chain with an online chain for another key on the volume.
      XCTAssertEqual(try result([other, factory]), factory)
      // Two online chains from the same intermediate.
      XCTAssertEqual(try result([online, other]), online)
      XCTAssertEqual(try result([other + online]), online)
    }

    func testMalformedLengthsAreRejectedWithoutCrashing() throws {
      var chain = SyntheticHostChain.chain()
      XCTAssertNil(try result([Data(chain.dropLast(chain.count - 200))]))
      // A non-minimal outer length.
      let leaf = SyntheticHostChain.leaf()
      let padded = [0x30, 0x83, 0x00] + leaf.dropFirst(2)
      XCTAssertNil(Chain.certificate(padded, at: 0, end: padded.count))
      // An inner length past the outer element.
      chain[6] = 0xff
      XCTAssertNil(Chain.certificate(chain, at: 0, end: chain.count))
      var generator = SystemRandomNumberGenerator()
      for _ in 0..<64 {
        var noise = SyntheticHostChain.chain()
        for _ in 0..<8 {
          noise[Int.random(in: 0..<noise.count, using: &generator)] = UInt8.random(
            in: 0...255, using: &generator)
        }
        var scanner = Chain.Scanner()
        scanner.add(Data(noise))
        _ = try? scanner.result()
      }
    }

    func testKeyboardTransportLimit() throws {
      // Keep the signature length in long-form DER for both sizes.
      let base = SyntheticHostChain.chain(SyntheticHostChain.leaf(signatureSize: 256)).count
      for size in [4096, 4097] {
        let leaf = SyntheticHostChain.leaf(signatureSize: 256 + size - base)
        let pair = Data(SyntheticHostChain.chain(leaf))
        XCTAssertEqual(pair.count, size)
        XCTAssertEqual(Chain.isChain(pair), size == 4096)
        if size == 4096 {
          XCTAssertEqual(try result([pair]), pair)
        } else {
          XCTAssertThrowsError(try result([pair]))
        }
      }
    }

    func testCollectionRequiresSameHardwareVolume() throws {
      var info: [String: Any] = [
        "Internal": true, "MountPoint": NativeSensorInputCollector.hardwareVolume.path,
        "APFSPhysicalStores": [["APFSPhysicalStore": "disk0s1"]],
        "DeviceIdentifier": "test-device", "VolumeUUID": "before",
      ]
      let pair = Data(SyntheticHostChain.chain())
      XCTAssertEqual(
        try Chain.checked(storeIdentifier: "disk0", information: { info }, read: { pair }), pair)
      XCTAssertThrowsError(
        try Chain.checked(storeIdentifier: "disk1", information: { info }) {
          XCTFail("Unexpected read from another store")
          return nil
        })
      XCTAssertThrowsError(
        try Chain.checked(storeIdentifier: "disk0", information: { info }) {
          info["VolumeUUID"] = "after"
          return pair
        })
    }

    func testPublicationNeedsExactlyLeafThenIntermediate() throws {
      let chain = Data(SyntheticHostChain.chain())
      XCTAssertEqual(try Chain.files(chain: nil), [:])
      XCTAssertEqual(try Chain.files(chain: chain), ["apple/stac-host-chain.der": chain])
      for bad in [
        Data(SyntheticHostChain.intermediate() + SyntheticHostChain.leaf()),
        Data(SyntheticHostChain.leaf()), chain + Data([0]),
      ] {
        XCTAssertThrowsError(try Chain.files(chain: bad)) {
          XCTAssertEqual($0 as? Chain.Failure, .malformed)
        }
      }
    }

    func testCollectionFailureDoesNotStopTheInstallation() throws {
      XCTAssertEqual(try Chain.collect { throw Chain.Failure.ambiguous(2) }, [:])
      XCTAssertEqual(try Chain.collect { Data([1, 2, 3]) }, [:])
      XCTAssertEqual(try Chain.collect { nil }, [:])
      XCTAssertThrowsError(try Chain.collect { throw CancellationError() }) {
        XCTAssertTrue($0 is CancellationError)
      }
    }

    func testVolumeScanIsBoundedAndSkipsLinks() throws {
      let root = FileManager.default.temporaryDirectory.appendingPathComponent(
        "touchid-host-chain-" + UUID().uuidString)
      let outside = root.appendingPathComponent("outside")
      let volume = root.appendingPathComponent("volume")
      defer { try? FileManager.default.removeItem(at: root) }
      let nested = volume.appendingPathComponent("a/b/c")
      try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
      try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
      let chain = Data(SyntheticHostChain.chain())
      try chain.write(to: nested.appendingPathComponent("record.der"))
      try Data(SyntheticHostChain.pem(SyntheticHostChain.leaf()).utf8).write(
        to: volume.appendingPathComponent("copy.pem"))
      // A different chain behind a symlink and in an oversized file.
      let other = Data(
        SyntheticHostChain.chain(SyntheticHostChain.leaf(String(repeating: "e", count: 64))))
      try other.write(to: outside.appendingPathComponent("other.der"))
      try FileManager.default.createSymbolicLink(
        at: volume.appendingPathComponent("link.der"),
        withDestinationURL: outside.appendingPathComponent("other.der"))
      try FileManager.default.createSymbolicLink(
        at: volume.appendingPathComponent("linkdir"), withDestinationURL: outside)
      try (other + Data(count: 1 << 20)).write(to: volume.appendingPathComponent("big.bin"))

      let scan = try Chain.scan(root: volume, limits: .init())
      XCTAssertEqual(try scan.scanner.result(), chain)
      XCTAssertEqual(scan.unreadable, 0)

      XCTAssertThrowsError(try Chain.scan(root: volume, limits: .init(files: 3))) {
        XCTAssertEqual($0 as? Chain.Failure, .limit)
      }
      XCTAssertThrowsError(try Chain.scan(root: volume, limits: .init(depth: 2))) {
        XCTAssertEqual($0 as? Chain.Failure, .limit)
      }
      XCTAssertThrowsError(try Chain.scan(root: volume, limits: .init(totalBytes: 100))) {
        XCTAssertEqual($0 as? Chain.Failure, .limit)
      }
      let missing = try Chain.scan(
        root: root.appendingPathComponent("missing"), limits: .init())
      XCTAssertNil(try missing.scanner.result())
    }

    func testDCRTIsPreferred() throws {
      let root = FileManager.default.temporaryDirectory.appendingPathComponent(
        "touchid-dcrt-" + UUID().uuidString)
      let volume = root.appendingPathComponent("volume")
      defer { try? FileManager.default.removeItem(at: root) }
      let dcrtDir = volume.appendingPathComponent("MobileActivation/dcrt")
      let dcrt = dcrtDir.appendingPathComponent("dcrt.der")
      let logs = volume.appendingPathComponent("MobileActivation/logs")
      try FileManager.default.createDirectory(at: dcrtDir, withIntermediateDirectories: true)
      try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)

      let older = Data(SyntheticHostChain.chain(SyntheticHostChain.leaf(serial: 3)))
      try older.write(to: logs.appendingPathComponent("old.der"))
      let otherPem = SyntheticHostChain.pem(
        SyntheticHostChain.leaf(
          String(repeating: "e", count: 64), purpose: SyntheticHostChain.otherKeyPurpose))
      try Data(otherPem.utf8).write(to: logs.appendingPathComponent("other.pem"))

      for current in [Data(SyntheticHostChain.factoryChain()), Data(SyntheticHostChain.chain())] {
        try current.write(to: dcrt)
        XCTAssertThrowsError(try Chain.scan(root: volume, limits: .init()).scanner.result()) {
          XCTAssertEqual($0 as? Chain.Failure, .ambiguous(2))
        }
        XCTAssertEqual(Chain.readDCRT(root: volume), current)
        XCTAssertEqual(try Chain.readVolume(volume), current)
      }

      let alias = root.appendingPathComponent("volume-link")
      try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: volume)
      XCTAssertNil(Chain.readDCRT(root: alias))
      XCTAssertNil(try Chain.readVolume(alias))

      // A dcrt.der that is not exactly a device chain falls back to the search.
      try FileManager.default.removeItem(at: logs.appendingPathComponent("old.der"))
      let plist = try PropertyListSerialization.data(
        fromPropertyList: ["c": Data(SyntheticHostChain.chain())], format: .binary, options: 0)
      try plist.write(to: logs.appendingPathComponent("record.plist"))
      for content in [
        Data(SyntheticHostChain.chain()) + Data([0]),
        Data(
          SyntheticHostChain.chain(
            SyntheticHostChain.leaf(purpose: SyntheticHostChain.otherKeyPurpose))),
        Data(SyntheticHostChain.leaf()),
      ] {
        try content.write(to: dcrt)
        XCTAssertNil(Chain.readDCRT(root: volume))
        XCTAssertEqual(try Chain.readVolume(volume), Data(SyntheticHostChain.chain()))
      }

      // Symlinks are not followed.
      let elsewhere = root.appendingPathComponent("elsewhere.der")
      try Data(SyntheticHostChain.factoryChain()).write(to: elsewhere)
      try FileManager.default.removeItem(at: dcrt)
      try FileManager.default.createSymbolicLink(at: dcrt, withDestinationURL: elsewhere)
      XCTAssertNil(Chain.readDCRT(root: volume))

      let moved = root.appendingPathComponent("dcrt")
      try FileManager.default.createDirectory(at: moved, withIntermediateDirectories: true)
      try Data(SyntheticHostChain.factoryChain()).write(
        to: moved.appendingPathComponent("dcrt.der"))
      try FileManager.default.removeItem(at: dcrt)
      try FileManager.default.removeItem(at: dcrtDir)
      try FileManager.default.createSymbolicLink(at: dcrtDir, withDestinationURL: moved)
      XCTAssertNil(Chain.readDCRT(root: volume))
      XCTAssertNil(Chain.readDCRT(root: root.appendingPathComponent("missing")))
    }
  }
#endif
