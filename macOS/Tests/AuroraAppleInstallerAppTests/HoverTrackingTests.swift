import AppKit
import XCTest

@testable import AuroraAppleInstallerApp

@MainActor
final class HoverTrackingTests: XCTestCase {
  func testOnlyCrossingTheEdgeIsReported() {
    let view = HoverTrackingView(frame: NSRect(x: 0, y: 0, width: 100, height: 40))
    var changes = [Bool]()
    view.onChange = { changes.append($0) }
    for inside in [false, true, true, true, false, false, true] { view.pointer(isInside: inside) }
    XCTAssertEqual(changes, [true, false, true])
  }

  func testTheTrackingViewFollowsItsSizeAndNeverTakesAClick() {
    let view = HoverTrackingView(frame: NSRect(x: 0, y: 0, width: 100, height: 40))
    XCTAssertEqual(view.trackingAreas.count, 1)
    XCTAssertTrue(view.trackingAreas[0].options.contains([.mouseEnteredAndExited, .inVisibleRect]))
    XCTAssertNil(view.hitTest(NSPoint(x: 50, y: 20)))
  }

  /// `onHover` can hang the chooser on macOS 27.3; `tracksHover` replaces it.
  func testTheAppDoesNotUseSwiftUIHover() throws {
    let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .appendingPathComponent("../../Sources/AuroraAppleInstallerApp").standardizedFileURL
    let files = try XCTUnwrap(
      FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
    var checked = 0
    for case let file as URL in files where file.pathExtension == "swift" {
      checked += 1
      let text = try String(contentsOf: file, encoding: .utf8)
      XCTAssertFalse(text.contains(".onHover"), file.lastPathComponent)
    }
    XCTAssertGreaterThan(checked, 20)
  }
}
