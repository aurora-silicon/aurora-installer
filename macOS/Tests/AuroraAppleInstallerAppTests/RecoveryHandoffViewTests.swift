#if os(macOS)
  import XCTest
  @testable import AuroraAppleInstallerApp

  @MainActor
  final class RecoveryHandoffViewTests: XCTestCase {
    func testPendingRecordCannotReplaceTheHandoffInARecreatedView() {
      XCTAssertTrue(
        RecoveryHandoffView.showsAccountForm(
          hasRecord: true, useRecovery: false, handoffStarted: false))
      XCTAssertFalse(
        RecoveryHandoffView.showsAccountForm(
          hasRecord: true, useRecovery: true, handoffStarted: false))
      // A new view has lost its local choice. The session still remembers the attempt.
      XCTAssertFalse(
        RecoveryHandoffView.showsAccountForm(
          hasRecord: true, useRecovery: false, handoffStarted: true))
      XCTAssertFalse(
        RecoveryHandoffView.showsAccountForm(
          hasRecord: false, useRecovery: false, handoffStarted: false))
    }

    func testDeclinedShutdownIsAnInstructionWithOneLinePerIdea() {
      let lines = RecoveryHandoffView.declinedShutdownNote.split(separator: "\n")
      XCTAssertEqual(lines.count, 2)
      XCTAssertTrue(lines.last?.contains("Apple menu → Shut Down") ?? false)
    }

    func testReinstallNoteWarnsNotToReinstallAndGivesPowerButtonRecovery() {
      let note = RecoveryHandoffView.Copy.reinstallNote
      XCTAssertTrue(note.contains("“macOS needs to be reinstalled”"))
      XCTAssertTrue(note.contains("don’t reinstall"))
      XCTAssertTrue(note.contains("Hold the power button"))
      XCTAssertTrue(note.contains("Startup Options"))
    }

    func testTheDialogSaysWhatAShortPressDoes() {
      XCTAssertEqual(
        RecoveryHandoffView.Copy.dialogBody(pick: "Aurora"),
        "Once it’s off, hold the power button, then pick Aurora. "
          + "A short press shows “macOS needs to be reinstalled”. Don’t reinstall.")
      XCTAssertTrue(
        RecoveryHandoffView.Copy.steps(pick: "Aurora")[1].contains("don’t just press it"))
    }

    func testAccountHandoffFinishesWithTheRecoveryPassword() {
      let normal = RecoveryHandoffView.Copy.steps(pick: "Test")
      let account = RecoveryHandoffView.Copy.steps(pick: "Test", finishingAccount: true)
      XCTAssertEqual(account.prefix(2), normal.prefix(2))
      XCTAssertTrue(account.last?.contains("recovery password twice") == true)
      XCTAssertTrue(account.last?.contains("Continue") == true)
      XCTAssertFalse(normal.last?.contains("recovery password") == true)
    }

    func testRecoveryPairingStepsKeepThePendingUserInstructions() {
      let normal = RecoveryHandoffView.Copy.steps(pick: "Test", inRecovery: true)
      let account = RecoveryHandoffView.Copy.steps(
        pick: "Test", finishingAccount: true, inRecovery: true)
      XCTAssertEqual(account.count, 3)
      XCTAssertEqual(account.prefix(2), normal.prefix(2))
      XCTAssertTrue(account.first?.contains("this Recovery") == true)
      XCTAssertTrue(account.dropFirst().first?.contains("power button") == true)
      XCTAssertEqual(
        account.last, RecoveryHandoffView.Copy.steps(pick: "Test", finishingAccount: true).last)
      XCTAssertTrue(account.last?.contains("recovery password twice") == true)
      XCTAssertTrue(normal.last?.contains("sign in") == true)
    }

    func testResolvedPickNameKeepsActualAuroraTargetVolume() {
      XCTAssertEqual(
        RecoveryHandoffView.resolvedPickName(
          resolvedTargetVolumeName: "Aurora",
          fallbackVolumeName: "Aurora",
          distributionName: "Fedora",
          targetDetail: "80 GB · ABCD1234"),
        "Aurora (80 GB · ABCD1234)")
      XCTAssertEqual(
        RecoveryHandoffView.resolvedPickName(
          resolvedTargetVolumeName: "Aurora",
          fallbackVolumeName: "Aurora",
          distributionName: "Fedora",
          targetDetail: nil),
        "Aurora")
    }

    func testResolvedPickNameFallsBackToDistributionOnlyWhenTargetIsUnknown() {
      XCTAssertEqual(
        RecoveryHandoffView.resolvedPickName(
          resolvedTargetVolumeName: nil,
          fallbackVolumeName: "Aurora",
          distributionName: "Fedora",
          targetDetail: nil),
        "Fedora")
      XCTAssertEqual(
        RecoveryHandoffView.resolvedPickName(
          resolvedTargetVolumeName: "",
          fallbackVolumeName: "Aurora",
          distributionName: "Arch",
          targetDetail: "64 GB · 11223344"),
        "Arch (64 GB · 11223344)")
      XCTAssertEqual(
        RecoveryHandoffView.resolvedPickName(
          resolvedTargetVolumeName: nil,
          fallbackVolumeName: "Aurora Fedora Remix",
          distributionName: "Fedora",
          targetDetail: nil),
        "Aurora Fedora Remix")
      XCTAssertEqual(
        RecoveryHandoffView.resolvedPickName(
          resolvedTargetVolumeName: "Fedora 2",
          fallbackVolumeName: "Aurora",
          distributionName: "Fedora",
          targetDetail: "96 GB · DEADBEEF"),
        "Fedora 2 (96 GB · DEADBEEF)")
    }
  }
#endif
