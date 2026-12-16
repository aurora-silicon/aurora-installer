import SwiftUI

/// Every installer button: filled for the page's one default action, a
/// raised neutral for the others. Each state reads at a glance: hover
/// lightens, a press presses in, keyboard focus draws the system ring on
/// the button's shape, and a disabled button loses its colour, so an enabled
/// Continue never looks grey (it keeps its fill in an inactive window too).
struct InstallerButtonStyle: ButtonStyle {
  enum Role: Sendable {
    /// The page's default action, filled with the flavour's primary colour.
    case primary
    case secondary
    /// Erase and other destructive actions: a neutral button with red text,
    /// never the default action.
    case destructive
  }

  var role: Role

  func makeBody(configuration: Configuration) -> some View {
    InstallerButtonBody(configuration: configuration, role: role)
  }
}

private struct InstallerButtonBody: View {
  let configuration: ButtonStyleConfiguration
  let role: InstallerButtonStyle.Role
  @Environment(\.isEnabled) private var isEnabled
  @Environment(\.controlSize) private var controlSize
  @Environment(\.installerFlavour) private var flavour
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.colorSchemeContrast) private var contrast
  @State private var hovered = false

  private var palette: InstallerPalette { flavour.palette }
  private var isLarge: Bool { controlSize == .large || controlSize == .extraLarge }
  private var radius: CGFloat { isLarge ? 10 : 8 }
  private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: radius, style: .continuous) }

  var body: some View {
    configuration.label
      .font(isLarge ? Font.body.weight(.semibold) : Font.callout.weight(.semibold))
      .lineLimit(1)
      .padding(.horizontal, isLarge ? (role == .primary ? 22 : 18) : 14)
      .frame(minHeight: isLarge ? 36 : 28)
      .foregroundStyle(foreground)
      .background(shape.fill(fill))
      .overlay(shape.strokeBorder(stroke, lineWidth: contrast == .increased ? 1.5 : 1))
      .shadow(
        color: role == .primary && isEnabled ? palette.primary.color.opacity(0.35) : .clear,
        radius: 10, y: 4
      )
      .brightness(hovered && isEnabled && !configuration.isPressed ? 0.06 : 0)
      .scaleEffect(configuration.isPressed && !reduceMotion ? 0.98 : 1)
      .contentShape(shape)
      .contentShape(.focusEffect, shape)
      .onHover { hovered = $0 }
      .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: configuration.isPressed)
      .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hovered)
  }

  private var fill: Color {
    guard isEnabled else { return palette.raised.color.opacity(0.6) }
    switch role {
    case .primary:
      return configuration.isPressed
        ? palette.primary.color.opacity(0.85) : palette.primary.color
    case .secondary, .destructive:
      return palette.raised.color
    }
  }

  private var foreground: Color {
    guard isEnabled else { return palette.tertiaryText.color.opacity(0.8) }
    switch role {
    case .primary: return palette.onPrimary.color
    case .secondary: return palette.text.color
    case .destructive: return palette.danger.color
    }
  }

  private var stroke: Color {
    switch role {
    case .primary: return isEnabled ? .clear : palette.border.color
    case .secondary, .destructive: return palette.strongBorder.color
    }
  }
}

/// A text button in the link colour: Change, Back to Omarchy, Details.
struct InstallerLinkButtonStyle: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    InstallerLinkBody(configuration: configuration)
  }
}

private struct InstallerLinkBody: View {
  let configuration: ButtonStyleConfiguration
  @Environment(\.installerFlavour) private var flavour
  @Environment(\.isEnabled) private var isEnabled
  @State private var hovered = false

  var body: some View {
    configuration.label
      .font(Font.callout.weight(.medium))
      .foregroundStyle(
        isEnabled ? flavour.palette.link.color : flavour.palette.tertiaryText.color
      )
      .underline(hovered && isEnabled)
      .opacity(configuration.isPressed ? 0.7 : 1)
      .contentShape(Rectangle())
      .contentShape(.focusEffect, RoundedRectangle(cornerRadius: 4, style: .continuous))
      .pointerStyle(isEnabled ? .link : .default)
      .onHover { hovered = $0 }
  }
}

#Preview("Buttons") {
  VStack(alignment: .leading, spacing: 16) {
    HStack {
      Button("Back") {}.auroraSecondaryButton()
      Button("Continue") {}.auroraPrimaryButton()
      Button("Continue") {}.auroraPrimaryButton().disabled(true)
    }
    HStack {
      Button("Erase…") {}.auroraDangerButton()
      Button("Change") {}.buttonStyle(InstallerLinkButtonStyle())
    }
  }
  .padding(40)
  .background(InstallerTheme.window)
}
