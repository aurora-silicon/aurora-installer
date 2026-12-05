#if os(macOS)
  import XCTest
  @testable import AuroraAppleInstallerApp

  @MainActor
  final class RecoveryHandoffViewTests: XCTestCase {
    func testDeclinedShutdownIsAnInstructionWithOneLinePerIdea() {
      let lines = RecoveryHandoffView.declinedShutdownNote.split(separator: "\n")
      XCTAssertEqual(lines.count, 2)
      XCTAssertTrue(lines.last?.contains("Apple menu → Shut Down") ?? false)
    }
  }
#endif
