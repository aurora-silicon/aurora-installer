#if os(macOS)
  import AuroraInstallerUXCore
  import XCTest
  @testable import AuroraAppleInstallerApp

  @MainActor
  final class DeveloperSetupCopyTests: XCTestCase {
    func testShellQuotedPreservesEmbeddedQuotesAndMetacharacters() {
      XCTAssertEqual(DeveloperSetupView.shellQuoted("26.6.2"), "26.6.2")
      XCTAssertEqual(
        DeveloperSetupView.shellQuoted(#"Lab "A" Setup"#),
        #"'Lab "A" Setup'"#
      )
      XCTAssertEqual(
        DeveloperSetupView.shellQuoted("Lab 'A' Setup"),
        #"'Lab '\''A'\'' Setup'"#
      )
    }

    func testCopyableCommandLineShellQuotesStubNameAndCustomStub() {
      let request = DeveloperSetupRequest(
        stub: .custom,
        customStub: #"26.6 "test""#,
        mode: .chainload,
        stubName: #"Lab "A" Setup"#,
        stubSize: "6.0 GB"
      )
      XCTAssertEqual(
        DeveloperSetupView.copyableCommandLine(for: request),
        #"aurora-installer --stub-version '26.6 "test"' --chainload --stub-name 'Lab "A" Setup'"#
      )
    }
  }
#endif
