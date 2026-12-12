#if os(macOS)
  import Foundation
  import XCTest

  @testable import AuroraAppleInstallerTrustCore

  final class NativeStubOverrideTests: XCTestCase {
    private let neo = NativeInspectionHardware(
      chipID: 0x8140, bootVersion: "mBoot-18000.161.10", macOSVersion: "26.6.2",
      recoveryVersion: "25.7.83.0.0,0")
    private let oldNeo = NativeInspectionHardware(
      chipID: 0x8140, bootVersion: "mBoot-18000.161.9", macOSVersion: "26.6",
      recoveryVersion: "25.7.72.0.0,0")

    private func metadata(supported: [String]?) throws -> NativeInstallationMetadata {
      var template: [String: Any] = [
        "omarchy_target": "apple-silicon-full-os", "default_os_name": "Fixture",
        "partitions": [["size": "1GiB"]],
      ]
      if let supported { template["supported_fw"] = supported }
      return try NativeInstallationMetadata(
        data: JSONSerialization.data(withJSONObject: ["os_list": [template]]))
    }

    private func choose(
      _ hardware: NativeInspectionHardware, supported: [String]? = nil,
      override: StubOverrideChoice?
    ) throws -> NativeFirmwareSelection {
      try NativeFirmwareSelection.choose(
        deviceIdentifier: "apple,j700",
        facts: .init(deviceIdentifier: "apple,j700", hardware: hardware),
        metadata: metadata(supported: supported), policy: NativeInspectionPolicy.sealed(),
        stubOverride: override)
    }

    func testTheCandidatesAreThisMacsPolicyEntriesOnly() throws {
      let policy = try NativeInspectionPolicy.sealed()
      XCTAssertEqual(
        try NativeStubOverride.candidates(
          deviceIdentifier: "apple,j700", hardware: neo, policy: policy),
        [
          StubOverrideChoice(version: "26.6", build: "25G72"),
          StubOverrideChoice(version: "26.6.2", build: "25G83"),
        ])
      // Every candidate of every Mac the policy knows is one of its entries.
      let known = Set(policy.firmware.map(\.stubChoice))
      for (model, _) in policy.devices {
        for (chip, _) in policy.chipMinimum {
          let hardware = NativeInspectionHardware(
            chipID: UInt64(chip)!, bootVersion: nil, macOSVersion: nil, recoveryVersion: nil)
          let choices =
            (try? NativeStubOverride.candidates(
              deviceIdentifier: "apple," + model, hardware: hardware, policy: policy)) ?? []
          XCTAssertTrue(Set(choices).isSubset(of: known), model)
        }
      }
    }

    func testNoOverrideKeepsTheDefault() throws {
      let standard = try choose(neo, override: nil)
      XCTAssertEqual(standard.version, "26.6.2")
      XCTAssertEqual(standard.stubChoice, StubOverrideChoice(version: "26.6.2", build: "25G83"))
      // Naming the default is the default.
      XCTAssertEqual(try choose(neo, override: standard.stubChoice), standard)
    }

    func testTheOverridePicksTheNamedEntryAndKeepsItsChecks() throws {
      let picked = try choose(neo, override: StubOverrideChoice(version: "26.6", build: "25G72"))
      XCTAssertEqual(picked.version, "26.6")
      XCTAssertTrue(picked.sourceURL.lastPathComponent.hasSuffix("_25G72_Restore.ipsw"))
      XCTAssertEqual(picked.stubBytes, 5_999_951_872)
      XCTAssertEqual(picked.cautions, [])
      // Warn before block: an older Neo below the entry's floors still gets
      // the pick, with the missed floors as the amber warning.
      let short = try choose(
        oldNeo, override: StubOverrideChoice(version: "26.6.2", build: "25G83"))
      XCTAssertEqual(short.version, "26.6.2")
      XCTAssertEqual(short.cautions.count, 1)
      XCTAssertTrue(short.cautions[0].contains("may not start"))
      // Without an override the floors still choose for the owner.
      XCTAssertEqual(try choose(oldNeo, override: nil).version, "26.6")
    }

    func testTheOverrideBypassesTheBoardListButNotTheFloors() throws {
      // 26B123 doesn't list the J700, but an override may still name it. Its
      // floors become a caution on this Neo, not a refusal.
      let early = try choose(neo, override: StubOverrideChoice(version: "27.2", build: "26B123"))
      XCTAssertEqual(early.pin?.build, "26B123")
      XCTAssertEqual(early.cautions.count, 1)
      let current = NativeInspectionHardware(
        chipID: 0x8140, bootVersion: "mBoot-20457.41.3", macOSVersion: "27.2.1",
        recoveryVersion: "26.2.131.0.0,0")
      let picked = try choose(
        current, override: StubOverrideChoice(version: "27.2", build: "26B123"))
      XCTAssertEqual(picked.stubChoice, StubOverrideChoice(version: "27.2", build: "26B123"))
      XCTAssertEqual(picked.pin?.build, "26B123")
      // Without an override the same Mac keeps its qualified default.
      XCTAssertNotEqual(try choose(current, override: nil).pin?.build, "26B123")
      // The release's firmware list doesn't hold an override back either.
      XCTAssertEqual(
        try choose(
          neo, supported: ["26.6"], override: StubOverrideChoice(version: "26.6.2", build: "25G83")
        ).version, "26.6.2")
    }

    func testACustomStubComesFromApplesCatalogWithItsBuildChecked() throws {
      let url =
        "https://swcdn.apple.com/content/downloads/57/06/142-52990-A_M5PDCSKEVA/"
        + "zkg1s5t3ro2xe0lskvh7wyyc6cf37j4i4f/InstallAssistant.pkg"
      let custom = StubOverrideChoice(version: "27.2.1", build: "26B131", sourceURL: url)
      XCTAssertTrue(custom.isWellFormed)
      XCTAssertTrue(custom.isCustom)
      let picked = try choose(neo, override: custom)
      XCTAssertEqual(picked.version, "27.2.1")
      XCTAssertEqual(picked.sourceURL.absoluteString, url)
      XCTAssertNil(picked.pin)
      XCTAssertEqual(picked.expectedBuild, "26B131")
      XCTAssertEqual(picked.cautions.count, 1)
      XCTAssertEqual(NativeRestoreSourceLayout(sourceURL: picked.sourceURL), .updateArchive)
      // Its manifest must name the requested build.
      XCTAssertNoThrow(try picked.requirePinnedManifest(Data(), buildNumber: "26B131"))
      XCTAssertThrowsError(try picked.requirePinnedManifest(Data(), buildNumber: "26B123"))
      // Below the chip's minimum it provably can't start: refused.
      XCTAssertThrowsError(
        try choose(
          neo, override: StubOverrideChoice(version: "15.7", build: "24G1", sourceURL: url))
      ) {
        guard case .stubOverride(.belowMinimum)? = $0 as? NativeFirmwareSelectionError else {
          return XCTFail("\($0)")
        }
      }
      // Only Apple's installer packages are a source.
      for bad in [
        "https://example.com/content/downloads/x/InstallAssistant.pkg",
        "http://swcdn.apple.com/content/downloads/x/InstallAssistant.pkg",
        "https://swcdn.apple.com/content/downloads/x/Other.pkg",
        "https://swcdn.apple.com/content/downloads/x/InstallAssistant.pkg?x=1",
      ] {
        let choice = StubOverrideChoice(version: "27.2.1", build: "26B131", sourceURL: bad)
        XCTAssertFalse(choice.isWellFormed, bad)
        XCTAssertThrowsError(try choose(neo, override: choice), bad)
      }
      // The helper's request carries it as source_url.
      let encoded = try JSONEncoder().encode(custom)
      let object = try JSONSerialization.jsonObject(with: encoded) as? [String: String]
      XCTAssertEqual(object?["source_url"], url)
      XCTAssertEqual(try JSONDecoder().decode(StubOverrideChoice.self, from: encoded), custom)
      let plain = try JSONDecoder().decode(
        StubOverrideChoice.self, from: Data(#"{"version":"26.6","build":"25G72"}"#.utf8))
      XCTAssertNil(plain.sourceURL)
    }

    func testOverlappingCustomLookupsResolveOnce() async throws {
      final class Calls: @unchecked Sendable {
        let lock = NSLock()
        var count = 0
      }
      let calls = Calls()
      let url =
        "https://swcdn.apple.com/content/downloads/57/06/142-52990-A_M5PDCSKEVA/"
        + "zkg1s5t3ro2xe0lskvh7wyyc6cf37j4i4f/InstallAssistant.pkg"
      let resolution = CustomStubResolution(request: "27.2.1") { request in
        let call = calls.lock.withLock { () -> Int in
          calls.count += 1
          return calls.count
        }
        try await Task.sleep(for: .milliseconds(50))
        // A second lookup, if one ran, would answer differently.
        return StubOverrideChoice(
          version: request, build: call == 1 ? "26B131" : "26B999", sourceURL: url)
      }
      let results = await withTaskGroup(of: String?.self) { group in
        for _ in 0..<8 { group.addTask { try? await resolution.value().get().build } }
        var builds = [String?]()
        for await build in group { builds.append(build) }
        return builds
      }
      XCTAssertEqual(Set(results), ["26B131"])
      XCTAssertEqual(calls.count, 1)
      let later = try await resolution.value().get().build
      XCTAssertEqual(later, "26B131")
    }

    func testAnUnknownOverrideOrOneBelowTheChipIsRefused() throws {
      let policy = try NativeInspectionPolicy.sealed()
      let known = try NativeStubOverride.bypassCandidates(
        deviceIdentifier: "apple,j700", hardware: neo, policy: policy
      ).map(\.title)
      XCTAssertTrue(known.contains("macOS 27.2 (26B123)"))
      // Below the chip's minimum (the T8140 needs 26.0) is never offered.
      XCTAssertFalse(known.contains { $0.hasPrefix("macOS 13.5") })
      XCTAssertThrowsError(
        try choose(neo, override: StubOverrideChoice(version: "13.5", build: "22G74"))
      ) {
        guard
          case .stubOverride(.unknown(let requested, let listed))? =
            $0 as? NativeFirmwareSelectionError
        else { return XCTFail("\($0)") }
        XCTAssertEqual(requested, "macOS 13.5 (22G74)")
        XCTAssertEqual(listed, known)
      }
    }

    /// A board the pinned 27.2 entry names is stopped below 27.2 by default,
    /// but an expert override to one of its older entries is the owner's
    /// explicit choice and selects that entry.
    func testAnOverrideIsNotStoppedByThePinnedBoardRule() throws {
      let policy = try NativeInspectionPolicy.sealed()
      let j615 = NativeInspectionHardware(
        chipID: 0x8122, bootVersion: "mBoot-18000.161.10", macOSVersion: "26.6.2",
        recoveryVersion: "25.7.83.0.0,0")
      func choose(_ override: StubOverrideChoice?) throws -> NativeFirmwareSelection {
        try NativeFirmwareSelection.choose(
          deviceIdentifier: "apple,j615",
          facts: .init(deviceIdentifier: "apple,j615", hardware: j615),
          metadata: metadata(supported: nil), policy: policy, stubOverride: override)
      }
      XCTAssertThrowsError(try choose(nil)) {
        XCTAssertEqual(
          $0 as? NativeFirmwareSelectionError, .macOSUpdateRequired(version: "27.2"))
      }
      let older = try XCTUnwrap(policy.firmware.first { $0.version == "14.8.3" }).stubChoice
      XCTAssertEqual(try choose(older).version, "14.8.3")
    }

    func testResolveTakesAVersionOrABuildAndRefusesTheRest() throws {
      let policy = try NativeInspectionPolicy.sealed()
      func resolve(_ text: String) throws -> StubOverrideChoice {
        try NativeStubOverride.resolve(
          text, deviceIdentifier: "apple,j700", hardware: neo, policy: policy)
      }
      XCTAssertEqual(try resolve("26.6"), StubOverrideChoice(version: "26.6", build: "25G72"))
      XCTAssertEqual(try resolve("25g83"), StubOverrideChoice(version: "26.6.2", build: "25G83"))
      // 27.2 has three builds and the J700's entries list none of them: the
      // general image, last in policy order, wins.
      XCTAssertEqual(try resolve("27.2"), StubOverrideChoice(version: "27.2", build: "26B123"))
      XCTAssertEqual(try resolve("26B8125"), StubOverrideChoice(version: "27.2", build: "26B8125"))
      XCTAssertThrowsError(try resolve("26.7")) {
        XCTAssertTrue(
          ($0 as? NativeStubOverrideError)?.message.contains("not one this installer knows")
            ?? false)
      }
    }

    func testTheWarningNamesBothStubs() {
      XCTAssertEqual(
        NativeStubOverride.warning(
          chosen: StubOverrideChoice(version: "26.6", build: "25G72"),
          default: StubOverrideChoice(version: "26.6.2", build: "25G83")),
        "macOS stub override: 26.6 (25G72) instead of the default 26.6.2 (25G83); this combination is untested"
      )
      XCTAssertEqual(
        NativeStubOverride.warning(
          chosen: StubOverrideChoice(version: "27.2", build: "26B123"),
          default: StubOverrideChoice(version: "13.5", build: "22G74"), qualified: false),
        "macOS stub override: 27.2 (26B123) instead of the default 13.5 (22G74); this stub is not qualified for this Mac, use it at your own risk"
      )
    }

    func testTheBuildComesFromThePinOrTheRestoreImageName() {
      XCTAssertEqual(
        NativeStubOverride.build(
          inSourceURL: "https://updates.cdn-apple.com/x/UniversalMac_26.6.2_25G83_Restore.ipsw"),
        "25G83")
      XCTAssertEqual(
        NativeStubOverride.build(inSourceURL: "https://updates.cdn-apple.com/x/f6d1.zip"), "")
    }
  }
#endif
