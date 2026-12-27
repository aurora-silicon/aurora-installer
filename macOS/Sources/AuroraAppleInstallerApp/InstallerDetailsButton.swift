import AppKit
import AuroraInstallerUXCore
import SwiftUI

/// Show only information the page has not already given. Compare whole
/// sentences so that an error code or a different disk name survives.
enum InstallerErrorDetails {
  static func additionalText(_ technical: String?, visible: [String]) -> String? {
    guard let technical else { return nil }
    func normalized(_ line: String) -> String {
      line.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }
    let text = normalized(technical)
    guard !text.isEmpty else { return nil }
    let shown = visible.map(normalized).filter { !$0.isEmpty }
    if shown.contains(text) || shown.joined(separator: " ") == text { return nil }
    let sentences = Set(shown.flatMap(PlainLanguage.messageLines))
    let details = PlainLanguage.messageLines(text)
    return !details.isEmpty && details.allSatisfy(sentences.contains) ? nil : technical
  }
}

/// Details is the first secondary action. Keep the caller's default,
/// destructive and cancel roles on the buttons that actually do the work.
struct InstallerActionRow<Actions: View>: View {
  var technical: String? = nil
  var visible: [String] = []
  var trailing = false
  @ViewBuilder var actions: () -> Actions

  var body: some View {
    HStack(spacing: Space.m) {
      if trailing { Spacer() }
      if let extra = InstallerErrorDetails.additionalText(technical, visible: visible) {
        InstallerDetailsButton(title: "Details", text: extra, size: .large)
      }
      actions()
    }
  }
}

/// Details stay in a compact prompt instead of expanding the installer page.
/// Compact in progress panels, full size alongside other actions.
struct InstallerDetailsButton: View {
  let title: String
  let text: String
  var size: ControlSize = .small
  @State private var presented = false

  var body: some View {
    Button(InstallerDetailsSheet.buttonTitle(title)) { presented = true }
      .auroraSecondaryButton(size: size)
      .sheet(isPresented: $presented) {
        InstallerDetailsSheet(title: title, text: text) { presented = false }
      }
  }
}

/// The full technical text, never cut: it scrolls once it is taller than
/// `maxTextHeight`. Copy says Copied for a moment so the click is seen.
struct InstallerDetailsSheet: View {
  static let maxTextHeight: CGFloat = 320
  static let copiedFeedback: Duration = .milliseconds(1500)

  let title: String
  let text: String
  let onDone: () -> Void
  @Environment(\.installerFlavour) private var flavour
  @AccessibilityFocusState private var titleFocused: Bool
  @State private var copied = false
  @State private var copiedReset: Task<Void, Never>? = nil

  init(title: String, text: String, onDone: @escaping () -> Void) {
    self.title = title
    self.text = text
    self.onDone = onDone
  }

  /// A push button that opens a sheet ends in an ellipsis.
  static func buttonTitle(_ title: String) -> String {
    title.hasSuffix("…") ? title : title + "…"
  }

  static func copyTitle(copied: Bool) -> String { copied ? "Copied" : "Copy" }

  var body: some View {
    VStack(alignment: .leading, spacing: Space.l) {
      Text(title)
        .font(InstallerTheme.sheetTitle)
        .accessibilityAddTraits(.isHeader)
        .accessibilityFocused($titleFocused)
      ScrollView(.vertical) {
        Text(text).font(InstallerTheme.technical).textSelection(.enabled)
          .fixedSize(horizontal: false, vertical: true)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
      .scrollBounceBehavior(.basedOnSize)
      .frame(maxHeight: Self.maxTextHeight)
      HStack(spacing: Space.m) {
        Button(Self.copyTitle(copied: copied), action: copy)
          .auroraSecondaryButton(size: .large)
        Spacer()
        Button("Done", action: onDone)
          .auroraPrimaryButton(size: .large).keyboardShortcut(.defaultAction)
      }
    }
    .padding(Space.xl).frame(width: 520)
    .foregroundStyle(flavour.palette.text.color)
    .background(flavour.palette.background.color)
    .onAppear { titleFocused = true }
    .onExitCommand(perform: onDone)
    .onDisappear { copiedReset?.cancel() }
  }

  private func copy() {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
    copied = true
    AccessibilityNotification.Announcement("Copied").post()
    copiedReset?.cancel()
    copiedReset = Task { @MainActor in
      try? await Task.sleep(for: Self.copiedFeedback)
      guard !Task.isCancelled else { return }
      copied = false
    }
  }
}
