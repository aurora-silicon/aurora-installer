import AppKit
import SwiftUI

extension View {
  /// Sets `hovered` while the pointer is over this view, from an AppKit
  /// tracking area. SwiftUI's own `onHover` can keep the main thread busy on
  /// macOS 27.3: it re-evaluates the pointer after every layout pass, and the
  /// highlight it sets starts the next one. A tracking area reports only the
  /// pointer crossing the edge.
  func tracksHover(_ hovered: Binding<Bool>) -> some View {
    background(HoverTrackingArea(hovered: hovered).accessibilityHidden(true))
  }
}

private struct HoverTrackingArea: NSViewRepresentable {
  @Binding var hovered: Bool

  func makeNSView(context: Context) -> HoverTrackingView { HoverTrackingView() }

  func updateNSView(_ view: HoverTrackingView, context: Context) {
    view.onChange = { hovered = $0 }
  }
}

/// Reports the pointer entering and leaving, once each. It never takes a click.
final class HoverTrackingView: NSView {
  var onChange: ((Bool) -> Void)?
  private var inside = false

  override init(frame: NSRect) {
    super.init(frame: frame)
    // `inVisibleRect` makes AppKit follow size and scrolling by itself.
    addTrackingArea(
      NSTrackingArea(
        rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
        owner: self))
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func hitTest(_ point: NSPoint) -> NSView? { nil }
  override func mouseEntered(with event: NSEvent) { pointer(isInside: true) }
  override func mouseExited(with event: NSEvent) { pointer(isInside: false) }

  func pointer(isInside: Bool) {
    guard inside != isInside else { return }
    inside = isInside
    onChange?(isInside)
  }
}
