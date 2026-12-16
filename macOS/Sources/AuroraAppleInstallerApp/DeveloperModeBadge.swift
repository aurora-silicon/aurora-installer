import AuroraInstallerUXCore
import SwiftUI

/// Shown under the masthead's title while Developer mode is on, so nobody
/// installs from a developer channel without knowing it. Its button, or
/// Command-D again, turns Developer mode off. `InstallerMasthead` lays it
/// out from the `developerModeTurnOff` environment value.
struct DeveloperModeBadge: View {
  var onTurnOff: () -> Void
  @Environment(\.installerFlavour) private var flavour
  @Environment(\.colorSchemeContrast) private var contrast
  private var tint: Color { flavour.palette.developer.color }

  var body: some View {
    HStack(spacing: Space.s) {
      Image(systemName: "hammer.fill").imageScale(.small)
        .foregroundStyle(tint).accessibilityHidden(true)
      Text(PlainLanguage.developerModeBadge).font(InstallerTheme.badge)
      Button(PlainLanguage.developerModeLeave, action: onTurnOff)
        .buttonStyle(.borderless).controlSize(.small).font(InstallerTheme.badge)
        .contentShape(.focusEffect, Capsule())
        .accessibilityLabel(
          PlainLanguage.developerModeLeave + " " + PlainLanguage.developerModeBadge)
    }
    // Primary-colour text: orange text fails contrast in the light appearance.
    .foregroundStyle(flavour.palette.text.color)
    .padding(.horizontal, Space.m).padding(.vertical, Space.xs)
    .background(Capsule().fill(tint.opacity(contrast == .increased ? 0.22 : 0.14)))
    .overlay(
      Capsule().strokeBorder(
        tint.opacity(contrast == .increased ? 0.9 : 0.5),
        lineWidth: contrast == .increased ? 1.5 : 1)
    )
    .help(PlainLanguage.developerModeBadgeHelp)
    .accessibilityElement(children: .contain)
    .accessibilityLabel(PlainLanguage.developerModeBadge)
  }
}
