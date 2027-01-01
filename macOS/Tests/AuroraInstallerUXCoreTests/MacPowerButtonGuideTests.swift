#if os(macOS)
  import XCTest
  @testable import AuroraInstallerUXCore

  final class MacPowerButtonGuideTests: XCTestCase {
    func testNotebookAndCompactDesktopSelection() {
      for id in ["apple,j293", "apple,J493", "apple,j413", "apple,j700"] {
        XCTAssertEqual(MacPowerButtonGuide(deviceIdentifier: id, modelIdentifier: ""), .notebook)
      }
      for (device, model) in [
        ("apple,j274", "Macmini9,1"), ("apple,j473", "Mac14,3"), ("apple,j474s", "Mac14,12"),
        ("apple,j274", ""), ("apple,j375c", ""), ("apple,j475d", ""),
      ] {
        XCTAssertEqual(
          MacPowerButtonGuide(deviceIdentifier: device, modelIdentifier: model), .desktopRear,
          "\(device) / \(model)")
      }
    }

    func testFullHeightProKeyboardsUseTouchIDGuide() {
      for id in ["apple,j314s", "apple,j414s", "apple,j704", "apple,j714s", "apple,J716S"] {
        let guide = MacPowerButtonGuide(deviceIdentifier: id, modelIdentifier: "")
        XCTAssertEqual(guide, .proTouchID, id)
        XCTAssertEqual(guide.assetName, "MacBookProPowerButton")
        XCTAssertTrue(guide.location.contains("Touch ID"))
        XCTAssertTrue(guide.location.contains("top right"))
      }
    }

    func testUndersideButtonDoesNotUseRearButtonArtwork() {
      for (device, model) in [
        ("unknown", "Mac16,10"), ("unknown", "Mac16,11"),
        ("apple,j773g", "Mac16,10"), ("apple,j773s", "Mac16,11"),
        ("apple,j773g", ""), ("apple,j773s", ""),
        ("apple,j873s", ""), ("apple,j873g", ""),
      ] {
        let guide = MacPowerButtonGuide(deviceIdentifier: device, modelIdentifier: model)
        XCTAssertEqual(guide, .desktopUnderside, "\(device) / \(model)")
        XCTAssertNil(guide.assetName, "\(device) / \(model)")
        XCTAssertTrue(guide.holdInstruction.contains("underside"), "\(device) / \(model)")
      }
    }

    func testUnknownAndOtherEnclosuresUseGenericGuidance() {
      for id in ["unknown", "apple,j456", "apple,j180d"] {
        let guide = MacPowerButtonGuide(deviceIdentifier: id, modelIdentifier: "unknown")
        XCTAssertEqual(guide, .generic)
        XCTAssertNil(guide.assetName)
      }
    }
  }
#endif
