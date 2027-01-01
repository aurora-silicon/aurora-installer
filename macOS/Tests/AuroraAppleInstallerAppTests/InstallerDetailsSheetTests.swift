#if os(macOS)
  import XCTest
  @testable import AuroraAppleInstallerApp

  @MainActor
  final class InstallerDetailsSheetTests: XCTestCase {
    func testDetailsButtonsEndInAnEllipsisOnce() {
      XCTAssertEqual(InstallerDetailsSheet.buttonTitle("Details"), "Details…")
      XCTAssertEqual(InstallerDetailsSheet.buttonTitle("Details…"), "Details…")
    }

    func testDetailsOmitVisibleReasonsEvenWithDifferentLineBreaks() {
      let reason = "Start this installer from macOS on your Mac’s internal storage."
      let visible = ["This Mac isn’t ready yet", reason, "Try again."]
      for text: String? in [
        nil, "", " \n ", visible[0], "  " + reason, reason + "\nTry again.", "Try again.",
      ] {
        XCTAssertNil(InstallerErrorDetails.additionalText(text, visible: visible))
      }
    }

    func testDetailsKeepTheOriginalTextWhenThereIsSomethingNew() {
      let visible = ["Couldn’t resize disk0s2.", "Check again."]
      for text in [
        "Couldn’t resize disk0s3.", "Couldn’t resize disk0s2.\nError 17. ",
        "Couldn’t resize disk0s2.\n  disk0s2: 2048 bytes",
      ] {
        XCTAssertEqual(InstallerErrorDetails.additionalText(text, visible: visible), text)
      }
    }

    func testCopyShowsCopiedBriefly() {
      XCTAssertEqual(InstallerDetailsSheet.copyTitle(copied: false), "Copy")
      XCTAssertEqual(InstallerDetailsSheet.copyTitle(copied: true), "Copied")
      XCTAssertEqual(InstallerDetailsSheet.copiedFeedback, .milliseconds(1500))
    }

    func testTextScrollsInsteadOfBeingCut() {
      XCTAssertEqual(InstallerDetailsSheet.maxTextHeight, 320)
    }
  }
#endif
