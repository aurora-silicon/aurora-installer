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

    func testReinstallNoteWarnsNotToReinstallAndGivesPowerButtonRecovery() {
      let note = RecoveryHandoffView.Copy.reinstallNote
      XCTAssertTrue(note.contains("“macOS needs to be reinstalled”"))
      XCTAssertTrue(note.contains("don’t reinstall"))
      XCTAssertTrue(note.contains("Hold the power button"))
      XCTAssertTrue(note.contains("Startup Options"))
    }

    func testTheDialogSaysWhatAShortPressDoes() {
      let lines = RecoveryHandoffView.Copy.dialogBody(pick: "Aurora").split(separator: "\n")
      XCTAssertEqual(lines.first, "Once it’s off, hold the power button, then pick Aurora.")
      XCTAssertEqual(lines.count, 2)
      XCTAssertTrue(lines[1].contains("short press"))
      XCTAssertTrue(lines[1].contains("Don’t reinstall"))
      XCTAssertTrue(
        RecoveryHandoffView.Copy.steps(pick: "Aurora")[1].contains("don’t just press it"))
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
