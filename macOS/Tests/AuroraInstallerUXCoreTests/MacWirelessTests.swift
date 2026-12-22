#if os(macOS)
  import AuroraAppleInstallerTrustCore
  import XCTest

  @testable import AuroraInstallerUXCore

  @MainActor
  final class MacWirelessTests: XCTestCase {
    private func install(
      _ environment: MockInstallerEnvironment, choosing uses: Bool?
    ) async throws -> InstallerSession {
      let session = InstallerSession(environment: environment)
      await session.inspect()
      await session.continueToPlan()
      session.continueToPlanReview()
      session.setAcknowledged(true)
      if let uses { session.setUsesMacWireless(uses) }
      session.approve()
      session.presentInstallCredentials()
      await session.submit(
        try MachineOwnerAuthorization(username: "owner", password: Data("secret".utf8)))
      return session
    }

    func testMacOSWirelessIsHandedOverOnlyWhenThePersonTurnsItOn() async throws {
      for (choice, handedOver) in [(nil, false), (false, false), (true, true)] {
        let environment = MockInstallerEnvironment()
        let session = try await install(environment, choosing: choice)
        XCTAssertEqual(session.usesMacWireless, handedOver)
        XCTAssertEqual(environment.macWirelessChoices, [handedOver])
      }
    }

    func testAResetNeverPutsTheChoiceInItsInstallConf() async throws {
      let environment = MockInstallerEnvironment()
      environment.plan = MockInstallerEnvironment.samplePreservedPlan
      _ = try await install(environment, choosing: true)
      XCTAssertFalse(environment.macWirelessChoices.isEmpty)
      XCTAssertTrue(environment.macWirelessChoices.allSatisfy { !$0 })
    }

    func testTheExplanationSaysWhatIsCopiedAndByWhom() {
      let detail = PlainLanguage.macWirelessDetail("SteamOS")
      XCTAssertTrue(detail.hasPrefix("SteamOS copies the Wi-Fi passwords and Bluetooth pairings"))
      for text in [detail, PlainLanguage.macWirelessTitle] {
        XCTAssertFalse(text.contains("!"), text)
        XCTAssertFalse(text.contains("'"), text)
        XCTAssertFalse(text.contains("\n"), text)
      }
    }
  }
#endif
