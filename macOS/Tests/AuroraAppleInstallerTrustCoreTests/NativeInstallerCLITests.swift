#if os(macOS)
  @testable import AuroraBootc
  import AuroraFirmware
  import XCTest

  @testable import AuroraAppleInstallerTrustCore

  final class NativeInstallerCLITests: XCTestCase {
    private static func der(_ tag: UInt8, _ value: Data) -> Data {
      if value.count < 0x80 { return Data([tag, UInt8(value.count)]) + value }
      if value.count < 0x100 { return Data([tag, 0x81, UInt8(value.count)]) + value }
      return Data([tag, 0x82, UInt8(value.count >> 8), UInt8(value.count & 0xff)]) + value
    }

    private static func text(_ value: String) -> Data { der(0x16, Data(value.utf8)) }

    private static func payload(_ type: String) -> Data {
      der(0x30, text("IM4P") + text(type) + text("1.0") + der(4, Data("CALB synthetic".utf8)))
    }

    private static func record(_ type: String) -> Data {
      let manifest = der(0x30, text("IM4M") + der(2, Data([0])) + der(4, Data("factory".utf8)))
      return der(0x30, text("IMG4") + payload(type) + der(0xa0, manifest))
    }

    private static let seal = der(
      0x30, text("IM4M") + der(2, Data([0])) + der(4, Data("sealing".utf8)))
    private static let trust = Data(repeating: 0x5a, count: 300)

    private static func sealed(_ type: String) -> Data {
      let image = der(0x30, text("IMG4") + payload(type) + der(0xa0, seal))
      return der(
        0x30,
        text("comb") + der(0x30, text("fdrd") + der(4, image))
          + der(0x30, text("secb") + der(4, trust)))
    }

    func testHelpAndUnknownSubcommand() async throws {
      let help = try await NativeInstallerCLI.run(arguments: ["--help"])
      let text = try XCTUnwrap(String(data: help, encoding: .utf8))
      XCTAssertTrue(text.contains("dry-run"))
      XCTAssertTrue(text.contains("install-conf"))
      XCTAssertTrue(text.contains("sensor"))
      XCTAssertTrue(text.contains("vendorfw"))

      do {
        _ = try await NativeInstallerCLI.run(arguments: ["bogus"])
        XCTFail("Expected UsageError")
      } catch is NativeInstallerCLI.UsageError {
      }
    }

    func testInstallConfCreateAndVerify() async throws {
      let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
      defer { try? FileManager.default.removeItem(at: temp) }

      let out = temp.appendingPathComponent("install.conf")
      let written = try await NativeInstallerCLI.run(arguments: [
        "install-conf", "--encrypt", "1", "--lane", "edge", "--out", out.path,
      ])
      XCTAssertEqual(String(data: written, encoding: .utf8), "format=1\nencrypt=1\nlane=edge\n")
      XCTAssertEqual(try Data(contentsOf: out), written)

      let verified = try await NativeInstallerCLI.run(arguments: [
        "install-conf", "--verify", out.path,
      ])
      let report =
        try JSONSerialization.jsonObject(with: verified) as? [String: Any]
      XCTAssertEqual(report?["encrypt"] as? Bool, true)
      XCTAssertEqual(report?["lane"] as? String, "edge")
      XCTAssertEqual(report?["bytes"] as? Int, written.count)
    }

    func testSensorSubcommandResealsFSC2AndPreservesCombinedRecord() async throws {
      let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
      defer { try? FileManager.default.removeItem(at: temp) }

      // 1. Standalone FSC2 record in --records dir is resealed under seal + trust.
      let recDir = temp.appendingPathComponent("records")
      try FileManager.default.createDirectory(at: recDir, withIntermediateDirectories: true)
      try Self.record("FSC2").write(to: recDir.appendingPathComponent("FSC2-001122"))
      try Self.seal.write(to: recDir.appendingPathComponent("seal-001122"))
      try Self.trust.write(to: recDir.appendingPathComponent("trustobject-current"))
      let outResealed = temp.appendingPathComponent("mesacal-resealed.bin")
      let resealOut = try await NativeInstallerCLI.run(arguments: [
        "sensor", "--records", recDir.path, "--out", outResealed.path,
      ])
      let resealReport =
        try JSONSerialization.jsonObject(with: resealOut) as? [String: Any]
      XCTAssertEqual(resealReport?["unchanged"] as? Bool, false)
      let resealedBytes = try Data(contentsOf: outResealed)
      XCTAssertEqual(resealedBytes, Self.sealed("FSC2"))
      XCTAssertEqual(try SignedSensorInputs.preparedCalibration(resealedBytes), resealedBytes)
      let attrs = try FileManager.default.attributesOfItem(atPath: outResealed.path)
      XCTAssertEqual((attrs[.posixPermissions] as? NSNumber)?.intValue, 0o600)

      // 2. Already-combined calibration passed via explicit flags stays byte-identical.
      let combinedFile = temp.appendingPathComponent("fscl")
      let sealFile = temp.appendingPathComponent("seal")
      let trustFile = temp.appendingPathComponent("trust")
      try Self.sealed("FSC2").write(to: combinedFile)
      try Self.seal.write(to: sealFile)
      try Self.trust.write(to: trustFile)
      let outKept = temp.appendingPathComponent("mesacal-kept.bin")
      let keptOut = try await NativeInstallerCLI.run(arguments: [
        "sensor", "--calibration", combinedFile.path, "--seal", sealFile.path,
        "--trust", trustFile.path, "--out", outKept.path,
      ])
      let keptReport =
        try JSONSerialization.jsonObject(with: keptOut) as? [String: Any]
      XCTAssertEqual(keptReport?["unchanged"] as? Bool, true)
      XCTAssertEqual(try Data(contentsOf: outKept), Self.sealed("FSC2"))
    }

    func testParseBasePackageVerifiesFilesLinksAndSourceProvenance() throws {
      let sharedBytes = Data("shared-wifi-payload".utf8)
      let otherBytes = Data("other-controller-payload".utf8)
      let archives = try FirmwarePackageBuilder.build([
        FirmwarePackageInput(
          name: "asmedia/asm2214a-apple.bin", bytes: otherBytes, source: "stub:kernel"),
        FirmwarePackageInput(name: "brcm/a.bin", bytes: sharedBytes, source: "ipsw:25G83"),
        FirmwarePackageInput(name: "brcm/b.bin", bytes: sharedBytes, source: "ipsw:25G83"),
      ])
      let manifest = try XCTUnwrap(String(data: archives.manifest, encoding: .utf8))
      XCTAssertTrue(manifest.contains("LINK brcm/b.bin brcm/a.bin SOURCE ipsw:25G83"))

      // Works with SOURCE-annotated manifests (#302).
      let parsedWithSource = try NativeInstallerCLI.parseBasePackage(
        cpioData: archives.cpio, manifestText: manifest)
      XCTAssertEqual(parsedWithSource["asmedia/asm2214a-apple.bin"], otherBytes)
      XCTAssertEqual(parsedWithSource["brcm/a.bin"], sharedBytes)
      XCTAssertEqual(parsedWithSource["brcm/b.bin"], sharedBytes)

      // Also works with plain 4-field FILE / 3-field LINK manifests and zero-size regular files.
      let plainArchives = try FirmwarePackageBuilder.build([
        FirmwarePackageInput(name: "brcm/a.bin", bytes: sharedBytes),
        FirmwarePackageInput(name: "brcm/b.bin", bytes: sharedBytes),
        FirmwarePackageInput(name: "empty.bin", bytes: Data()),
      ])
      let plainManifest = try XCTUnwrap(String(data: plainArchives.manifest, encoding: .utf8))
      let parsedPlain = try NativeInstallerCLI.parseBasePackage(
        cpioData: plainArchives.cpio, manifestText: plainManifest)
      XCTAssertEqual(parsedPlain["brcm/b.bin"], sharedBytes)
      XCTAssertEqual(parsedPlain["empty.bin"], Data())

      // Rejects tampered digest.
      let tampered = plainManifest.replacingOccurrences(of: "SHA256 ", with: "SHA256 deadbeef")
      XCTAssertThrowsError(
        try NativeInstallerCLI.parseBasePackage(
          cpioData: plainArchives.cpio, manifestText: tampered))
    }

    private func bootablesFixture() throws -> URL {
      let json = #"""
        {
          "schemaVersion": 1,
          "generatedAt": "2027-01-02T00:00:00Z",
          "entries": [
            {
              "id": "aurora-demo",
              "name": "Aurora Demo",
              "image": "ghcr.io/tuna-os/aurora-demo",
              "tag": "stable",
              "ref": "ghcr.io/tuna-os/aurora-demo:stable",
              "source": "tuna-os/aurora-demo",
              "backend": "composefs",
              "architectures": ["arm64"],
              "hardware": ["apple", "aurora"],
              "signature": {
                "keyless": {
                  "issuer": "https://token.actions.githubusercontent.com",
                  "identityRegexp": "^https://github\\.com/tuna-os/aurora-demo/\\.github/workflows/build\\.yml@refs/heads/main$"
                }
              },
              "check": {"ok": true, "digest": "sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"},
              "escapeHatch": {
                "available": true,
                "imageRef": "ghcr.io/tuna-os/aurora-demo@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
              },
              "hidden": false,
              "stale": false
            },
            {
              "id": "asahi-demo",
              "name": "Asahi Demo",
              "image": "ghcr.io/tuna-os/asahi-demo",
              "tag": "stable",
              "ref": "ghcr.io/tuna-os/asahi-demo:stable",
              "source": "tuna-os/asahi-demo",
              "backend": "ostree",
              "architectures": ["arm64"],
              "hardware": ["apple", "asahi"],
              "signature": {
                "key": "https://raw.githubusercontent.com/tuna-os/asahi-demo/0123456789abcdef0123456789abcdef01234567/cosign.pub"
              },
              "check": {"ok": true, "digest": "sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"},
              "hidden": false,
              "stale": false
            },
            {
              "id": "generic-arm",
              "name": "Generic ARM",
              "image": "ghcr.io/bootcrew/generic-arm",
              "tag": "latest",
              "ref": "ghcr.io/bootcrew/generic-arm:latest",
              "source": "bootcrew/generic-arm",
              "backend": "composefs",
              "architectures": ["arm64"],
              "signature": {
                "keyless": {
                  "issuer": "https://token.actions.githubusercontent.com",
                  "identityRegexp": "^https://github\\.com/bootcrew/generic-arm/\\.github/workflows/build\\.yml@refs/heads/main$"
                }
              },
              "check": {"ok": true, "digest": "sha256:cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc"},
              "hidden": false,
              "stale": false
            },
            {
              "id": "ohio",
              "name": "Ohio",
              "image": "ghcr.io/tuna-os/ohio",
              "tag": "stable",
              "ref": "ghcr.io/tuna-os/ohio:stable",
              "source": "tuna-os/ohio",
              "backend": "composefs",
              "architectures": ["amd64"],
              "keywords": ["tunaos"],
              "signature": {
                "keyless": {
                  "issuer": "https://token.actions.githubusercontent.com",
                  "identityRegexp": "^https://github\\.com/tuna-os/(ohio|bst-image-template)/\\.github/workflows/[^@]+@refs/heads/[a-z]+$"
                }
              },
              "check": {"ok": true, "digest": "sha256:dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd"},
              "escapeHatch": {
                "available": true,
                "imageRef": "ghcr.io/tuna-os/ohio@sha256:dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd"
              },
              "hidden": false,
              "stale": false,
              "experimental": true
            },
            {
              "id": "ublue-aurora",
              "name": "Aurora",
              "image": "ghcr.io/ublue-os/aurora",
              "tag": "stable",
              "ref": "ghcr.io/ublue-os/aurora:stable",
              "source": "ublue-os/aurora",
              "backend": "ostree",
              "architectures": ["arm64"],
              "keywords": ["aurora"],
              "signature": {
                "key": "https://raw.githubusercontent.com/ublue-os/aurora/main/cosign.pub"
              },
              "check": {"ok": true, "digest": "sha256:eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee"},
              "hidden": false,
              "stale": false
            },
            {
              "id": "hidden-arm",
              "name": "Hidden ARM",
              "image": "ghcr.io/tuna-os/hidden-arm",
              "tag": "stable",
              "ref": "ghcr.io/tuna-os/hidden-arm:stable",
              "source": "tuna-os/hidden-arm",
              "backend": "composefs",
              "architectures": ["arm64"],
              "hardware": ["apple", "aurora"],
              "signature": {
                "keyless": {
                  "issuer": "https://token.actions.githubusercontent.com",
                  "identityRegexp": "^https://github\\.com/tuna-os/hidden-arm/\\.github/workflows/build\\.yml@refs/heads/main$"
                }
              },
              "check": {"ok": true, "digest": "sha256:ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff"},
              "hidden": true,
              "stale": false
            },
            {
              "id": "stale-arm",
              "name": "Stale ARM",
              "image": "ghcr.io/tuna-os/stale-arm",
              "tag": "stable",
              "ref": "ghcr.io/tuna-os/stale-arm:stable",
              "source": "tuna-os/stale-arm",
              "backend": "composefs",
              "architectures": ["arm64"],
              "hardware": ["apple", "aurora"],
              "signature": {
                "keyless": {
                  "issuer": "https://token.actions.githubusercontent.com",
                  "identityRegexp": "^https://github\\.com/tuna-os/stale-arm/\\.github/workflows/build\\.yml@refs/heads/main$"
                }
              },
              "check": {"ok": true, "digest": "sha256:1111111111111111111111111111111111111111111111111111111111111111"},
              "hidden": false,
              "stale": true
            },
            {
              "id": "failed-check",
              "name": "Failed Check",
              "image": "ghcr.io/tuna-os/failed-check",
              "tag": "stable",
              "ref": "ghcr.io/tuna-os/failed-check:stable",
              "source": "tuna-os/failed-check",
              "backend": "composefs",
              "architectures": ["arm64"],
              "hardware": ["apple", "aurora"],
              "signature": {
                "keyless": {
                  "issuer": "https://token.actions.githubusercontent.com",
                  "identityRegexp": "^https://github\\.com/tuna-os/failed-check/\\.github/workflows/build\\.yml@refs/heads/main$"
                }
              },
              "check": {"ok": false, "digest": "sha256:2222222222222222222222222222222222222222222222222222222222222222"},
              "hidden": false,
              "stale": false
            },
            {
              "id": "bad-digest",
              "name": "Bad Digest",
              "image": "ghcr.io/tuna-os/bad-digest",
              "tag": "stable",
              "ref": "ghcr.io/tuna-os/bad-digest:stable",
              "source": "tuna-os/bad-digest",
              "backend": "composefs",
              "architectures": ["arm64"],
              "hardware": ["apple", "aurora"],
              "signature": {
                "keyless": {
                  "issuer": "https://token.actions.githubusercontent.com",
                  "identityRegexp": "^https://github\\.com/tuna-os/bad-digest/\\.github/workflows/build\\.yml@refs/heads/main$"
                }
              },
              "check": {"ok": true, "digest": "sha256:nothex"},
              "hidden": false,
              "stale": false
            },
            {
              "id": "no-backend",
              "name": "No Backend",
              "image": "ghcr.io/tuna-os/no-backend",
              "tag": "stable",
              "ref": "ghcr.io/tuna-os/no-backend:stable",
              "source": "tuna-os/no-backend",
              "architectures": ["arm64"],
              "hardware": ["apple", "aurora"],
              "signature": {
                "keyless": {
                  "issuer": "https://token.actions.githubusercontent.com",
                  "identityRegexp": "^https://github\\.com/tuna-os/no-backend/\\.github/workflows/build\\.yml@refs/heads/main$"
                }
              },
              "check": {"ok": true, "digest": "sha256:3333333333333333333333333333333333333333333333333333333333333333"},
              "hidden": false,
              "stale": false
            }
          ]
        }
        """#
      let url = FileManager.default.temporaryDirectory.appendingPathComponent(
        "bootables-\(UUID().uuidString).json")
      try Data(json.utf8).write(to: url)
      return url
    }

    private func assertBootablesUsageError(
      _ args: [String],
      file: StaticString = #filePath,
      line: UInt = #line
    ) async {
      do {
        _ = try await BootablesCLI.run(arguments: args)
        XCTFail("Expected UsageError for \(args)", file: file, line: line)
      } catch is BootablesCLI.UsageError {
      } catch {
        XCTFail("Unexpected error \(error) for \(args)", file: file, line: line)
      }
    }

    private func assertBootablesError(
      _ expected: BootablesError,
      _ args: [String],
      file: StaticString = #filePath,
      line: UInt = #line
    ) async {
      do {
        _ = try await BootablesCLI.run(arguments: args)
        XCTFail("Expected \(expected) for \(args)", file: file, line: line)
      } catch let error as BootablesError {
        XCTAssertEqual(error, expected, file: file, line: line)
      } catch {
        XCTFail("Unexpected error \(error) for \(args)", file: file, line: line)
      }
    }

    func testBootablesDecodeValidatesSchemaAndSize() throws {
      XCTAssertThrowsError(try BootablesCatalog.decode(from: Data())) { error in
        XCTAssertEqual(error as? BootablesError, .invalidCatalog)
      }
      let unsupported = Data(#"{"schemaVersion":2,"entries":[]}"#.utf8)
      XCTAssertThrowsError(try BootablesCatalog.decode(from: unsupported)) { error in
        XCTAssertEqual(error as? BootablesError, .unsupportedSchemaVersion(2))
      }
      let oversized = Data(repeating: 0x20, count: BootablesCatalog.maximumBytes + 1)
      XCTAssertThrowsError(try BootablesCatalog.decode(from: oversized)) { error in
        XCTAssertEqual(
          error as? BootablesError, .oversizedCatalog(BootablesCatalog.maximumBytes + 1))
      }
    }

    func testBootablesFetchRejectsNonHTTPSURLs() async throws {
      for string in [
        "http://bootables.org/v1/catalog.json",
        "file:///tmp/catalog.json",
        "https://user:pass@bootables.org/v1/catalog.json",
        "https://bootables.org/v1/catalog.json#fragment",
        "https://bootables.org:444/v1/catalog.json",
        "https://127.0.0.1/v1/catalog.json",
        "https://localhost/v1/catalog.json",
        "https://example.com/v1/catalog.json",
        "https://bootables.org.evil.example/v1/catalog.json",
      ] {
        guard let url = URL(string: string) else {
          XCTFail("bad fixture URL \(string)")
          continue
        }
        do {
          _ = try await BootablesCatalog.fetch(from: url)
          XCTFail("Expected invalidCatalogURL for \(string)")
        } catch let error as BootablesError {
          XCTAssertEqual(error, .invalidCatalogURL)
        }
      }
    }

    func testBootablesCLIFiltersAppleSiliconCategories() async throws {
      let fixture = try bootablesFixture()
      defer { try? FileManager.default.removeItem(at: fixture) }

      let appleSiliconData = try await BootablesCLI.run(arguments: [
        "--catalog", fixture.path, "--arch", "arm64",
      ])
      let appleSilicon = try JSONDecoder().decode([BootablesEntry].self, from: appleSiliconData)
      let appleIDs = Set(appleSilicon.map(\.id))
      XCTAssertTrue(appleIDs.contains("aurora-demo"))
      XCTAssertTrue(appleIDs.contains("asahi-demo"))
      XCTAssertFalse(appleIDs.contains("generic-arm"))
      XCTAssertFalse(appleIDs.contains("ublue-aurora"))
      XCTAssertFalse(appleIDs.contains("hidden-arm"))
      XCTAssertFalse(appleIDs.contains("ohio"))

      let allARMData = try await BootablesCLI.run(arguments: [
        "--catalog", fixture.path, "--arch", "arm64", "--apple-silicon", "0",
      ])
      let allARM = try JSONDecoder().decode([BootablesEntry].self, from: allARMData)
      let allIDs = Set(allARM.map(\.id))
      XCTAssertTrue(allIDs.contains("generic-arm"))
      XCTAssertTrue(allIDs.contains("ublue-aurora"))
      XCTAssertFalse(allIDs.contains("hidden-arm"))

      let digest = BootablesCatalog.digest(of: try Data(contentsOf: fixture))
      let pinned = try await BootablesCLI.run(arguments: [
        "--catalog", fixture.path, "--catalog-sha256", String(digest.dropFirst("sha256:".count)),
        "--arch", "arm64",
      ])
      XCTAssertEqual(
        Set(try JSONDecoder().decode([BootablesEntry].self, from: pinned).map(\.id)), appleIDs)
      XCTAssertTrue(
        BootcInstallPlan.isValidCosignIdentity(
          #"^https://github\.com/tuna-os/tunaOS/\.github/workflows/[^@]+@refs/heads/main$"#,
          source: "tuna-os/tunaOS"))
      XCTAssertFalse(
        BootcInstallPlan.isValidCosignIdentity(
          #"^https://github\.com/tuna-os/(aurora-demo|evil-repo)/\.github/workflows/build\.yml@refs/heads/main$"#,
          source: "tuna-os/aurora-demo"))
      XCTAssertFalse(
        BootcInstallPlan.isValidCosignIdentity(
          #"^https://github\.com/tuna-os/aurora.demo/\.github/workflows/build\.yml@refs/heads/main$"#,
          source: "tuna-os/aurora-demo"))
      XCTAssertFalse(
        BootcInstallPlan.isValidCosignIdentity(
          #"^https://github\.com/tuna-os/aurora-demo/\.github/workflows/build\.yml@refs/heads/[a-z]+$"#,
          source: "tuna-os/aurora-demo"))
      do {
        _ = try await BootablesCatalog.fetch(
          from: URL(string: "https://bootables.org/v1/catalog.json")!)
        XCTFail("Expected catalogPinRequired")
      } catch let error as BootablesError {
        XCTAssertEqual(error, .catalogPinRequired)
      }
      await assertBootablesError(
        .catalogDigestMismatch("sha256:" + String(repeating: "0", count: 64)),
        [
          "--catalog", fixture.path, "--catalog-sha256", String(repeating: "0", count: 64),
          "--arch", "arm64",
        ])
      await assertBootablesUsageError(["--catalog-sha256", "not-a-digest", "--arch", "arm64"])

      let entryData = try await BootablesCLI.run(arguments: [
        "--catalog", fixture.path, "--id", "aurora-demo",
      ])
      let entry = try JSONDecoder().decode(BootablesEntry.self, from: entryData)
      XCTAssertEqual(entry.id, "aurora-demo")
      XCTAssertEqual(entry.hardware, ["apple", "aurora"])
    }

    func testBootablesCustomOCIUriPlan() async throws {
      await assertBootablesError(
        .unpinnedReference("ghcr.io/tuna-os/bonito:gnome-asahi"),
        ["--oci-uri", "oci://ghcr.io/tuna-os/bonito:gnome-asahi", "--plan", "1"])
      let uriData = try await BootablesCLI.run(arguments: [
        "--oci-uri", "oci://ghcr.io/tuna-os/bonito:gnome-asahi", "--plan", "1",
        "--allow-unpinned-oci", "1",
      ])
      let uriPlan = try JSONDecoder().decode(BootcInstallPlan.self, from: uriData)
      XCTAssertEqual(uriPlan.entryId, "custom")
      XCTAssertEqual(uriPlan.targetImageRef, "ghcr.io/tuna-os/bonito:gnome-asahi")
      XCTAssertNil(uriPlan.targetDigest)
      XCTAssertEqual(uriPlan.appleSiliconSupport, .asahi)
      XCTAssertEqual(uriPlan.backend, "composefs")
      XCTAssertTrue(uriPlan.preserveAuroraESP)
      XCTAssertTrue(uriPlan.experimental)
      XCTAssertNil(uriPlan.cosignIssuer)
      XCTAssertNil(uriPlan.cosignIdentityRegexp)
      XCTAssertNil(uriPlan.cosignPublicKey)

      let digest = "sha256:" + String(repeating: "d", count: 64)
      let pinnedData = try await BootablesCLI.run(arguments: [
        "--oci-uri", "ghcr.io/tuna-os/aurora-demo@\(digest)", "--plan", "1",
        "--support", "aurora", "--filesystem", "btrfs", "--backend", "ostree",
      ])
      let pinned = try JSONDecoder().decode(BootcInstallPlan.self, from: pinnedData)
      XCTAssertEqual(pinned.targetImageRef, "ghcr.io/tuna-os/aurora-demo@\(digest)")
      XCTAssertEqual(pinned.targetDigest, digest)
      XCTAssertEqual(pinned.appleSiliconSupport, .aurora)
      XCTAssertEqual(pinned.rootFilesystem, "btrfs")
      XCTAssertEqual(pinned.backend, "ostree")
      XCTAssertTrue(pinned.experimental)

      XCTAssertNil(BootcImageReference("ghcr.io/foo/bar"))
      XCTAssertNil(BootcImageReference("ghcr.io/Foo/bar:tag"))
      XCTAssertNil(BootcImageReference("ghcr.io/foo/bar:bad tag"))
      XCTAssertNil(BootcImageReference("ghcr.io/foo/bar@sha256:nothex"))
      XCTAssertNil(BootcImageReference("https://ghcr.io/foo/bar:tag"))
      XCTAssertNil(BootcImageReference("-ghcr.io/foo/bar:tag"))
      XCTAssertNil(BootcImageReference("localhost/foo/bar:tag"))
      XCTAssertNil(BootcImageReference("127.0.0.1:5000/foo/bar:tag"))
      XCTAssertNil(BootcImageReference("169.254.169.254/foo/bar:tag"))
      XCTAssertNil(BootcImageReference("evil.com:99999/foo/bar:tag"))
      XCTAssertNil(BootcImageReference("a:b:c/foo/bar:tag"))
      XCTAssertNil(BootcImageReference("ghcr.io/foo/../bar:tag"))
      XCTAssertNil(BootcImageReference("ghcr.io/foo/bar:-tag"))
      XCTAssertNil(BootcImageReference("ghcr.io/foo/bar:"))
      XCTAssertNil(BootcImageReference("ghcr.io/foo/bar:tag:extra"))
      XCTAssertNil(
        BootcImageReference(
          "ghcr.io/foo/bar@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa@sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
        ))
      XCTAssertNil(BootcImageReference("ghcr.io/foo/bar:tag@sha256:xyz"))
      XCTAssertNotNil(BootcImageReference("ghcr.io/foo/bar:Tag_1.0"))
      XCTAssertNotNil(BootcImageReference("ghcr.io/foo/bar:_private"))

      await assertBootablesUsageError(["--oci-uri", "ghcr.io/tuna-os/bonito:gnome-asahi"])
      await assertBootablesUsageError([
        "--oci-uri", "ghcr.io/tuna-os/bonito:gnome-asahi", "--plan", "1", "--id", "ohio",
      ])
      await assertBootablesUsageError([
        "--oci-uri", "ghcr.io/tuna-os/bonito:gnome-asahi", "--plan", "1", "--support", "generic",
      ])
      await assertBootablesUsageError([
        "--oci-uri", "ghcr.io/tuna-os/bonito:gnome-asahi", "--plan", "1", "--image-ref",
        "ghcr.io/tuna-os/bonito:tag",
      ])
      await assertBootablesUsageError([
        "--oci-uri", "ghcr.io/tuna-os/bonito:gnome-asahi", "--plan", "1", "--catalog",
        "catalog.json",
      ])
      await assertBootablesUsageError([
        "--oci-uri", "ghcr.io/tuna-os/bonito:gnome-asahi", "--plan", "1",
        "--catalog-sha256", String(repeating: "a", count: 64),
      ])
      await assertBootablesUsageError([
        "--oci-uri", "ghcr.io/tuna-os/bonito@sha256:\(String(repeating: "a", count: 64))",
        "--plan", "1", "--support", "asahi", "--prepare", "/tmp/out",
      ])
      await assertBootablesUsageError([
        "--oci-uri", "ghcr.io/tuna-os/bonito@sha256:\(String(repeating: "a", count: 64))",
        "--plan", "1", "--allow-unverified-image", "1", "--disk-image", "/tmp/disk.img",
      ])
      await assertBootablesUsageError([
        "--oci-uri", "ghcr.io/tuna-os/bonito@sha256:\(String(repeating: "a", count: 64))",
        "--plan", "1", "--allow-unverified-image", "1", "--prepare", "/tmp/out",
        "--native-payload", "/tmp/native",
      ])
      await assertBootablesUsageError(["--oci-uri", "", "--plan", "1"])
      await assertBootablesUsageError(["--catalog", ""])
      await assertBootablesUsageError([
        "--oci-uri", "ghcr.io/tuna-os/bonito:gnome-asahi", "--plan", "1", "--apple-silicon", "1",
      ])
      await assertBootablesUsageError(["--id", "ohio", "--arch", "arm64"])
      await assertBootablesError(
        .missingAppleSiliconSupport("ghcr.io/tuna-os/bonito:latest"),
        ["--oci-uri", "ghcr.io/tuna-os/bonito:latest", "--plan", "1", "--allow-unpinned-oci", "1"])
      await assertBootablesError(
        .invalidImageReference("http://ghcr.io/tuna-os/bonito:asahi"),
        ["--oci-uri", "http://ghcr.io/tuna-os/bonito:asahi", "--plan", "1"])
    }

    func testBootablesCLIPlanValidationAndOutputs() async throws {
      let fixture = try bootablesFixture()
      defer { try? FileManager.default.removeItem(at: fixture) }
      let catalog = ["--catalog", fixture.path]
      let digestA = "sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
      let digestB = "sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
      let digestC = "sha256:cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc"

      await assertBootablesUsageError(catalog + ["--id", "aurora-demo", "--plan", "banana"])
      await assertBootablesUsageError(catalog + ["--plan", "1"])
      await assertBootablesUsageError(catalog + ["--id", "aurora-demo", "--filesystem", "ext4"])
      await assertBootablesUsageError(
        catalog + ["--id", "aurora-demo", "--disk-image", "/tmp/disk.img"])
      await assertBootablesUsageError(["--disk-image", "/tmp/disk.img"])
      await assertBootablesUsageError(
        catalog + ["--id", "aurora-demo", "--native-payload", "/tmp/payload"])
      await assertBootablesUsageError(["--native-payload", "/tmp/payload"])
      await assertBootablesUsageError(
        catalog + ["--id", "aurora-demo", "--image-ref", "ghcr.io/tuna-os/aurora-demo:stable"])
      await assertBootablesUsageError(catalog + ["--apple-silicon", "banana"])
      await assertBootablesUsageError(["--catalog", "http://bootables.org/v1/catalog.json"])
      await assertBootablesUsageError(["--catalog", "ftp://bootables.org/v1/catalog.json"])
      await assertBootablesUsageError(["--catalog", "https://example.com/v1/catalog.json"])
      await assertBootablesError(
        .catalogPinRequired,
        ["--catalog", "https://bootables.org/v1/catalog.json", "--arch", "arm64"])

      let auroraData = try await BootablesCLI.run(arguments: [
        "--catalog", fixture.path, "--id", "aurora-demo", "--plan", "1",
        "--filesystem", "ext4",
      ])
      let auroraPlan = try JSONDecoder().decode(BootcInstallPlan.self, from: auroraData)
      XCTAssertEqual(auroraPlan.entryId, "aurora-demo")
      XCTAssertEqual(auroraPlan.sourceRepository, "tuna-os/aurora-demo")
      XCTAssertEqual(auroraPlan.appleSiliconSupport, .aurora)
      XCTAssertEqual(auroraPlan.targetImageRef, "ghcr.io/tuna-os/aurora-demo@\(digestA)")
      XCTAssertEqual(auroraPlan.targetDigest, digestA)
      XCTAssertEqual(auroraPlan.backend, "composefs")
      XCTAssertEqual(auroraPlan.rootFilesystem, "ext4")
      XCTAssertTrue(auroraPlan.preserveAuroraESP)
      XCTAssertTrue(auroraPlan.preserveVendorFirmware)
      XCTAssertTrue(auroraPlan.updateBootBinOnBoot)
      XCTAssertEqual(auroraPlan.cosignIssuer, "https://token.actions.githubusercontent.com")
      XCTAssertNotNil(auroraPlan.cosignIdentityRegexp)
      XCTAssertNil(auroraPlan.cosignPublicKey)

      let asahiData = try await BootablesCLI.run(arguments: [
        "--catalog", fixture.path, "--id", "asahi-demo", "--plan", "1",
      ])
      let asahiPlan = try JSONDecoder().decode(BootcInstallPlan.self, from: asahiData)
      XCTAssertEqual(asahiPlan.appleSiliconSupport, .asahi)
      XCTAssertEqual(asahiPlan.backend, "ostree")
      XCTAssertEqual(asahiPlan.targetImageRef, "ghcr.io/tuna-os/asahi-demo:stable")
      XCTAssertEqual(asahiPlan.targetDigest, digestB)
      XCTAssertNil(asahiPlan.cosignIssuer)
      XCTAssertNil(asahiPlan.cosignIdentityRegexp)
      XCTAssertEqual(
        asahiPlan.cosignPublicKey,
        "https://raw.githubusercontent.com/tuna-os/asahi-demo/0123456789abcdef0123456789abcdef01234567/cosign.pub"
      )

      let overrideData = try await BootablesCLI.run(arguments: [
        "--catalog", fixture.path, "--id", "aurora-demo", "--plan", "1",
        "--filesystem", "btrfs", "--image-ref", "ghcr.io/tuna-os/aurora-demo:aurora@\(digestC)",
      ])
      let overridePlan = try JSONDecoder().decode(BootcInstallPlan.self, from: overrideData)
      XCTAssertEqual(
        overridePlan.targetImageRef, "ghcr.io/tuna-os/aurora-demo:aurora@\(digestC)")
      XCTAssertEqual(overridePlan.targetDigest, digestC)
      XCTAssertEqual(overridePlan.appleSiliconSupport, .aurora)
      XCTAssertEqual(overridePlan.rootFilesystem, "btrfs")
      XCTAssertNil(overridePlan.cosignIssuer)
      XCTAssertNil(overridePlan.cosignIdentityRegexp)
      XCTAssertNil(overridePlan.cosignPublicKey)
      XCTAssertTrue(overridePlan.experimental)

      let pinnedData = try await BootablesCLI.run(arguments: [
        "--catalog", fixture.path, "--id", "aurora-demo", "--plan", "1",
        "--image-ref", "ghcr.io/tuna-os/aurora-demo:aurora-silicon@\(digestC)",
      ])
      let pinnedPlan = try JSONDecoder().decode(BootcInstallPlan.self, from: pinnedData)
      XCTAssertEqual(pinnedPlan.targetDigest, digestC)
      XCTAssertEqual(pinnedPlan.appleSiliconSupport, .aurora)
      XCTAssertNil(pinnedPlan.cosignIssuer)
      XCTAssertTrue(pinnedPlan.experimental)

      let sameDigestData = try await BootablesCLI.run(arguments: [
        "--catalog", fixture.path, "--id", "aurora-demo", "--plan", "1",
        "--image-ref", "ghcr.io/tuna-os/aurora-demo:aurora-silicon@\(digestA)",
      ])
      let sameDigestPlan = try JSONDecoder().decode(BootcInstallPlan.self, from: sameDigestData)
      XCTAssertEqual(sameDigestPlan.targetDigest, digestA)
      XCTAssertEqual(sameDigestPlan.cosignIssuer, "https://token.actions.githubusercontent.com")
      XCTAssertFalse(sameDigestPlan.experimental)

      await assertBootablesError(
        .missingAppleSiliconSupport("generic-arm"),
        catalog + ["--id", "generic-arm", "--plan", "1"])
      await assertBootablesError(
        .unsupportedArchitecture("ohio"), catalog + ["--id", "ohio", "--plan", "1"])
      await assertBootablesError(
        .unsupportedArchitecture("ohio"),
        catalog + [
          "--id", "ohio", "--plan", "1", "--image-ref",
          "ghcr.io/tuna-os/ohio:aurora-silicon@\(digestC)",
        ])
      await assertBootablesError(
        .imageReferenceMismatch("aurora-demo"),
        catalog + [
          "--id", "aurora-demo", "--plan", "1", "--image-ref",
          "ghcr.io/evil/aurora-demo:aurora-silicon@\(digestC)",
        ])
      await assertBootablesError(
        .unpinnedReference("ghcr.io/tuna-os/aurora-demo:aurora"),
        catalog + [
          "--id", "aurora-demo", "--plan", "1", "--image-ref", "ghcr.io/tuna-os/aurora-demo:aurora",
        ])
      await assertBootablesError(
        .unsupportedFilesystem("xfs"),
        catalog + ["--id", "aurora-demo", "--plan", "1", "--filesystem", "xfs"])
      await assertBootablesError(
        .invalidImageReference("ghcr.io/tuna-os/aurora-demo:aurora bad"),
        catalog + [
          "--id", "aurora-demo", "--plan", "1", "--image-ref",
          "ghcr.io/tuna-os/aurora-demo:aurora bad",
        ])
      await assertBootablesError(
        .entryUnavailable("hidden-arm"), catalog + ["--id", "hidden-arm", "--plan", "1"])
      await assertBootablesError(
        .entryUnavailable("stale-arm"), catalog + ["--id", "stale-arm", "--plan", "1"])
      await assertBootablesError(
        .failedCheck("failed-check"), catalog + ["--id", "failed-check", "--plan", "1"])
      await assertBootablesError(
        .invalidDigest("bad-digest"), catalog + ["--id", "bad-digest", "--plan", "1"])
      await assertBootablesError(
        .unsupportedBackend(""), catalog + ["--id", "no-backend", "--plan", "1"])
    }
  }
#endif
