#if os(macOS)
  import AuroraInstallerUXCore
  import XCTest
  @testable import AuroraAppleInstallerApp

  final class PartitionStripTests: XCTestCase {
    func testWidthsFillTheStripAndKeepSmallPartsVisible() {
      let bytes: [UInt64] = [
        524_288_000, 260_000_000_000, 80_000_000_000, 36_000_000_000, 5_368_709_120,
      ]
      let widths = PartitionStrip.widths(bytes, width: 640)
      let spacing = PartitionStrip.spacing * CGFloat(bytes.count - 1)
      XCTAssertEqual(widths.reduce(0, +) + spacing, 640, accuracy: 0.001)
      XCTAssertEqual(widths[0], PartitionStrip.minimumWidth)
      XCTAssertGreaterThan(widths[4], PartitionStrip.minimumWidth)
      // Larger parts stay in proportion to each other.
      XCTAssertEqual(widths[1] / widths[2], 260 / 80, accuracy: 0.001)
      XCTAssertTrue(PartitionStrip.widths([], width: 640).isEmpty)
    }

    @MainActor
    func testResetConfirmationTitleIncludesCopyNumber() {
      let first = DiskLayoutDisplay.Row(
        id: "disk0s4", kind: .aurora, name: "Aurora Fedora Remix",
        bytes: 80_000_000_000, icon: .auroraVolume, reset: .available)
      let third = DiskLayoutDisplay.Row(
        id: "disk0s12", kind: .aurora, name: "Aurora Fedora Remix 3",
        bytes: 80_000_000_000, icon: .auroraVolume, reset: .available)
      XCTAssertEqual(ResetInstallationSheet.title(for: first), "Reset Aurora Fedora Remix?")
      XCTAssertEqual(ResetInstallationSheet.title(for: third), "Reset Aurora Fedora Remix 3?")
    }
  }
#endif
