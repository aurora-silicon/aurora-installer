#if os(macOS)
  import AuroraInstallerUXCore
  import XCTest
  @testable import AuroraAppleInstallerApp

  @MainActor
  final class RecoveryHandoffViewTests: XCTestCase {
    func testStartupHelpPrecedesResetAndWorksWithoutResetApproval() throws {
      for availability in [DiskLayoutDisplay.Availability.available, .unavailable("Unavailable")] {
        let row = DiskLayoutDisplay.Row(
          id: "disk0s3", kind: .aurora, name: "Aurora Ubuntu 26.04 2", bytes: 150_000_000_000,
          icon: .auroraVolume, reset: availability)
        let items = PartitionRowMenu.items(for: row)
        let first = try XCTUnwrap(items.first)
        XCTAssertEqual(first.action, .startupHelp)
        XCTAssertTrue(first.enabled)
        XCTAssertTrue(RecoveryHandoffView.Copy.notReady.contains(first.title))
        let layout = DiskLayoutDisplay(
          totalBytes: row.bytes, segments: [], rows: [row], options: [])
        XCTAssertTrue(PartitionRowMenu.subtitle(for: layout).contains(first.title))
        XCTAssertEqual(
          items.map(\.action), [.startupHelp, .reset, .updateBootLoader, .openStartupDisk])
        XCTAssertEqual(items.first { $0.action == .reset }?.enabled, availability.isAvailable)
        let help = PartitionRowMenu.startupHelp(for: row)
        for phrase in [
          row.name, "Startup Disk", "power button", "If you see Finish Installation",
          "Installer Log", "Reset erases",
        ] {
          XCTAssertTrue(help.contains(phrase), phrase)
        }
      }
    }

    func testNoStartupHelpForOrphanOrPartialRows() {
      for row in [
        DiskLayoutDisplay.Row(
          id: "partial", kind: .aurora, name: "Aurora", bytes: 1, icon: .auroraVolume,
          partial: true),
        DiskLayoutDisplay.Row(
          id: "orphan", kind: .otherLinux, name: "Linux", bytes: 1, icon: .linuxDrive,
          hasStartupVolume: false),
      ] {
        XCTAssertFalse(PartitionRowMenu.items(for: row).contains { $0.action == .startupHelp })
        let layout = DiskLayoutDisplay(
          totalBytes: row.bytes, segments: [], rows: [row], options: [])
        XCTAssertEqual(PartitionRowMenu.subtitle(for: layout), layout.subtitle)
      }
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
