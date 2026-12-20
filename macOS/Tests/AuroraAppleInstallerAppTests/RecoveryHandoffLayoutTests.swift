#if os(macOS)
  import AppKit
  import SwiftUI
  import XCTest
  @testable import AuroraAppleInstallerApp

  /// The "One restart to finish" page at the window's minimum and default
  /// sizes: the last step stays clear of the "Shut down this Mac now?"
  /// dialog and of the footer, and so does the dialog.
  @MainActor
  final class RecoveryHandoffLayoutTests: XCTestCase {
    private static let sizes = [CGSize(width: 800, height: 580), CGSize(width: 840, height: 680)]
    /// Short, typical, and the longest name the page shows (a twin disk's ID).
    private static let names = [
      "Aurora",
      "Aurora, based on Debian testing (236 GB)",
      "Aurora, based on Debian testing (236 GB · ID 1B7DC7DF)",
    ]

    @MainActor private final class FrameBox {
      var frames: [String: CGRect] = [:]
    }

    private func layout(_ size: CGSize, name: String) -> [String: CGRect] {
      let window = NSWindow(
        contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless],
        backing: .buffered, defer: false)
      window.isReleasedWhenClosed = false
      let box = FrameBox()
      let hosting = NSHostingView(
        rootView: RecoveryHandoffView(
          volumeName: name, device: .simulation,
          onLayoutFrame: { id, frame in box.frames[id] = frame }
        )
        .frame(width: size.width, height: size.height))
      hosting.sizingOptions = []
      hosting.frame = CGRect(origin: .zero, size: size)
      window.contentView = hosting
      for _ in 0..<10 {
        hosting.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
      }
      window.orderOut(nil)
      return box.frames
    }

    func testLastStepClearsTheDialogAndTheFooter() throws {
      for size in Self.sizes {
        for name in Self.names {
          let frames = layout(size, name: name)
          let label = "\(Int(size.width))x\(Int(size.height)) \(name)"
          let steps = try XCTUnwrap(frames["handoff-steps"], label)
          let dialog = try XCTUnwrap(frames["handoff-dialog"], label)
          let note = try XCTUnwrap(frames["handoff-note"], label)
          // SwiftUI's global space runs top down.
          XCTAssertFalse(
            steps.insetBy(dx: -Space.l, dy: -Space.l).intersects(dialog),
            "\(label): the steps meet the dialog")
          XCTAssertLessThanOrEqual(
            dialog.maxY + Space.l, note.minY, "\(label): the dialog meets the footer")
          XCTAssertLessThanOrEqual(
            steps.maxY + Space.xl, note.minY, "\(label): step 3 meets the footer")
          XCTAssertGreaterThan(steps.minY, 0, label)
        }
      }
    }
  }
#endif
