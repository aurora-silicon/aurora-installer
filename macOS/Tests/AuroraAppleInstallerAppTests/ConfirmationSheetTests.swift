#if os(macOS)
  import AuroraInstallerUXCore
  import XCTest
  @testable import AuroraAppleInstallerApp

  @MainActor
  final class ConfirmationSheetTests: XCTestCase {
    func testReturnPressesTheActionOnlyWhenItIsNotDestructive() {
      let plain = ConfirmationSheet(
        title: "t", message: "m", action: "a", onConfirm: {}, onCancel: {})
      XCTAssertFalse(plain.destructive)
      XCTAssertEqual(plain.returnKeyChoice, .action)

      let destructive = ConfirmationSheet(
        title: "t", message: "m", action: "a", destructive: true, onConfirm: {}, onCancel: {})
      XCTAssertEqual(destructive.returnKeyChoice, .cancel)
    }

    func testStartOverIsDestructiveSoReturnCancels() {
      let sheet = ConfirmationSheet.startOver(onConfirm: {}, onCancel: {})
      XCTAssertTrue(sheet.destructive)
      XCTAssertEqual(sheet.returnKeyChoice, .cancel)
      XCTAssertEqual(sheet.title, PlainLanguage.startOverConfirmationTitle)
      XCTAssertEqual(sheet.action, PlainLanguage.startOverConfirmationAction)
    }

    func testInstallAndBootLoaderUpdateShareOneShutDownConfirmation() {
      let install = ConfirmationSheet.shutDown(
        volumeName: "Aurora Fedora Remix", onConfirm: {}, onCancel: {})
      let update = ConfirmationSheet.shutDown(
        updatingBootLoader: true, onConfirm: {}, onCancel: {})
      for sheet in [install, update] {
        XCTAssertFalse(sheet.destructive)
        XCTAssertEqual(sheet.returnKeyChoice, .action)
        XCTAssertEqual(sheet.title, PlainLanguage.shutdownConfirmationTitle)
        XCTAssertEqual(sheet.action, PlainLanguage.shutdownConfirmationAction)
      }
      XCTAssertEqual(
        install.message, PlainLanguage.shutdownConfirmationBody(volumeName: "Aurora Fedora Remix"))
      XCTAssertEqual(update.message, PlainLanguage.bootLoaderShutdownBody)
    }

    func testTheRecoveryHandoffNamesThePreparationItsActionRuns() {
      let handoff = ConfirmationSheet.shutDown(
        volumeName: "Aurora Fedora Remix",
        action: PlainLanguage.prepareAndShutDownConfirmationAction, onConfirm: {}, onCancel: {})
      XCTAssertEqual(handoff.action, "Prepare and Shut Down Now")
      XCTAssertEqual(handoff.returnKeyChoice, .action)
      XCTAssertEqual(
        handoff.message, PlainLanguage.shutdownConfirmationBody(volumeName: "Aurora Fedora Remix"))
    }

    func testTheButtonThatOpensTheConfirmationEndsInAnEllipsis() {
      XCTAssertEqual(PlainLanguage.recoveryShutDown, "Shut Down…")
      XCTAssertEqual(PlainLanguage.shutdownConfirmationAction, "Shut Down")
    }

    func testCredentialSheetNamesResetActionAndSystemAndFreshInstallSystem() {
      let resetSheet = CredentialSheet(
        context: CredentialSheetContext(
          kind: .install, bindingDigest: "digest", isReset: true,
          installationName: "Aurora Debian Testing"),
        isSimulation: false, onCancel: {}, onSubmit: { _ in }, systemName: "Debian Testing")
      XCTAssertEqual(resetSheet.sheetTitle, "Reset Aurora Debian Testing")
      XCTAssertEqual(
        resetSheet.sheetDescription,
        "Use a macOS administrator account. Your password approves erasing Linux on this installation and installing Debian Testing."
      )
      XCTAssertEqual(resetSheet.primaryTitle, "Reset")

      let resetWithoutSystemSheet = CredentialSheet(
        context: CredentialSheetContext(
          kind: .install, bindingDigest: "digest", isReset: true,
          installationName: "Aurora Debian Testing"),
        isSimulation: false, onCancel: {}, onSubmit: { _ in })
      XCTAssertEqual(
        resetWithoutSystemSheet.sheetDescription,
        "Use a macOS administrator account. Your password approves erasing Linux on this installation."
      )

      let numberedResetSheet = CredentialSheet(
        context: CredentialSheetContext(
          kind: .install, bindingDigest: "digest", isReset: true,
          installationName: "Aurora Fedora Remix 3"),
        isSimulation: false, onCancel: {}, onSubmit: { _ in }, systemName: "Fedora Remix")
      XCTAssertEqual(numberedResetSheet.sheetTitle, "Reset Aurora Fedora Remix 3")
      XCTAssertEqual(numberedResetSheet.primaryTitle, "Reset")

      let freshSheet = CredentialSheet(
        context: CredentialSheetContext(kind: .install, bindingDigest: "digest"),
        isSimulation: false, onCancel: {}, onSubmit: { _ in }, systemName: "Debian Testing")
      XCTAssertEqual(freshSheet.sheetTitle, "Approve installation")
      XCTAssertEqual(
        freshSheet.sheetDescription,
        "Use a macOS administrator account. Your password approves installing Debian Testing and the disk changes you reviewed."
      )
      XCTAssertEqual(freshSheet.primaryTitle, "Install")

      let customCopySheet = CredentialSheet(
        context: CredentialSheetContext(kind: .retryRecoveryAuthorization, bindingDigest: ""),
        isSimulation: false, onCancel: {}, onSubmit: { _ in },
        copy: CredentialSheet.Copy(
          title: "Choose the startup disk", description: "Custom copy", action: "Shut Down"))
      XCTAssertEqual(customCopySheet.sheetTitle, "Choose the startup disk")
      XCTAssertEqual(customCopySheet.sheetDescription, "Custom copy")
      XCTAssertEqual(customCopySheet.primaryTitle, "Shut Down")
    }
  }
#endif
