#if os(macOS)
  import XCTest

  @testable import AuroraAppleInstallerTrustCore

  final class InstallConfTests: XCTestCase {
    func testSerializesFormatEncryptAndLane() throws {
      let conf = try InstallConf(encrypt: true, lane: "rc")
      XCTAssertEqual(conf.serialized, "format=1\nencrypt=1\nlane=rc\n")
      XCTAssertEqual(try InstallConf.parse(conf.serialized), conf)
      XCTAssertEqual(try InstallConf.parse(conf.serializedData), conf)
    }

    func testSerializesOptOutAndEveryAppChannel() throws {
      XCTAssertEqual(InstallConf.allowedLanes, Set(ReleaseChannel.allCases.map(\.rawValue)))
      for lane in ["stable", "rc", "testing", "edge"] {
        let conf = try InstallConf(encrypt: false, lane: lane)
        XCTAssertEqual(conf.serialized, "format=1\nencrypt=0\nlane=\(lane)\n")
        XCTAssertEqual(try InstallConf.parse(conf.serialized).lane, lane)
        XCTAssertFalse(try InstallConf.parse(conf.serialized).encrypt)
      }
    }

    func testSerializesOptionalAuthorizedKey() throws {
      let ed25519 =
        "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl owner@host"
      let conf = try InstallConf(encrypt: false, lane: "edge", authorizedKey: ed25519)
      XCTAssertEqual(
        conf.serialized,
        "format=1\nencrypt=0\nlane=edge\nauthorized_key=\(ed25519)\n")
      XCTAssertEqual(try InstallConf.parse(conf.serialized), conf)
      XCTAssertLessThanOrEqual(conf.serializedData.count, InstallConf.maximumBytes)

      let noComment =
        "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl"
      let withoutComment = try InstallConf(encrypt: true, lane: "stable", authorizedKey: noComment)
      XCTAssertEqual(try InstallConf.parse(withoutComment.serialized), withoutComment)

      // A document without authorized_key stays three lines and parses as nil.
      XCTAssertNil(try InstallConf.parse("format=1\nencrypt=0\nlane=stable\n").authorizedKey)
    }

    func testRejectsInvalidAuthorizedKeysAndDocuments() {
      let validEd25519 =
        "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl"
      let mismatchedType =
        "ssh-rsa AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl"
      for key in [
        "",
        "ssh-ed25519",
        "ssh-dss AAAAB3NzaC1kc3MAAACBAAAA",
        "command=\"/bin/sh\" \(validEd25519)",
        mismatchedType,
        "ssh-ed25519 not-valid-base64!!!",
        " \(validEd25519)",
        "\(validEd25519) ",
        "\(validEd25519)\nlane=edge",
        "\(validEd25519)\tcomment",
        "\(validEd25519) " + String(repeating: "a", count: InstallConf.maximumAuthorizedKeyBytes),
      ] {
        XCTAssertFalse(InstallConf.isValidAuthorizedKey(key), "Expected rejection for: \(key)")
        XCTAssertThrowsError(try InstallConf(encrypt: true, lane: "rc", authorizedKey: key)) {
          XCTAssertEqual($0 as? InstallConfError, .invalidAuthorizedKey)
        }
      }
      for text in [
        "format=1\nencrypt=1\nlane=rc\nauthorized_key=\n",
        "format=1\nencrypt=1\nlane=rc\nauthorized_key=\(mismatchedType)\n",
        "format=1\nencrypt=1\nlane=rc\nauthorized_key=\(validEd25519)\nauthorized_key=\(validEd25519)\n",
        "format=1\nencrypt=1\nlane=rc\nssh_key=\(validEd25519)\n",
      ] {
        XCTAssertThrowsError(try InstallConf.parse(text)) {
          XCTAssertEqual($0 as? InstallConfError, .invalidDocument)
        }
      }
    }

    func testRejectsUnknownLanesAndMalformedDocuments() {
      for lane in ["dev", "rc-aurora", ""] {
        XCTAssertThrowsError(try InstallConf(encrypt: true, lane: lane)) {
          XCTAssertEqual($0 as? InstallConfError, .invalidLane)
        }
      }
      XCTAssertThrowsError(try InstallConf.parse("format=1\nencrypt=1\n")) {
        XCTAssertEqual($0 as? InstallConfError, .invalidDocument)
      }
      XCTAssertThrowsError(try InstallConf.parse("format=2\nencrypt=1\nlane=rc\n")) {
        XCTAssertEqual($0 as? InstallConfError, .invalidDocument)
      }
      XCTAssertThrowsError(try InstallConf.parse("format=1\nencrypt=yes\nlane=rc\n")) {
        XCTAssertEqual($0 as? InstallConfError, .invalidDocument)
      }
    }
  }
#endif
