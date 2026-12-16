import AuroraAppleInstallerTrustCore
import SwiftUI

/// The chooser's hero: the flavour's featured target, already selected. Its
/// logo, name and Recommended tag, its pitch and the flavour's note in the
/// left half, a picture of its desktop in the right half (mockup Main). The
/// card takes the height it is given, up to `maxHeight`; the text is centred
/// in its half. One shape draws the fill, clips both halves and strokes the
/// border, so the picture's wash ends exactly on the border at every corner.
struct FeaturedTargetCard: View {
  let target: DistributionDescriptor
  var note: String?
  @Environment(\.installerFlavour) private var flavour
  @Environment(\.colorSchemeContrast) private var contrast
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

  private static let radius: CGFloat = 16
  private static var shape: RoundedRectangle {
    RoundedRectangle(cornerRadius: radius, style: .continuous)
  }

  nonisolated static func accessibilitySummary(
    target: DistributionDescriptor, note: String?
  ) -> String {
    ["\(target.shortTitle), recommended", target.pitch, note]
      .compactMap { $0 }
      .filter { !$0.isEmpty }
      .joined(separator: ". ")
  }

  var body: some View {
    // Two equal halves at every window size: the column is at least 720
    // points wide, which leaves the text half room for the title row.
    HStack(spacing: 0) {
      text
        .padding(Space.xl)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
      picture
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    // Zero minimums: the card is exactly the size it is given, so nothing
    // inside can grow it past its own border.
    .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
    .background(flavour.palette.surface.color)
    .clipShape(Self.shape)
    .overlay(
      Self.shape.strokeBorder(
        flavour.palette.accent.color.opacity(contrast == .increased ? 0.9 : 0.55),
        lineWidth: contrast == .increased ? 2 : 1.5)
    )
    .contentShape(Self.shape)
    .accessibilityElement(children: .combine)
    .accessibilityLabel(Self.accessibilitySummary(target: target, note: note))
    .accessibilityAddTraits(.isSelected)
  }

  private var text: some View {
    VStack(alignment: .leading, spacing: Space.m) {
      HStack(spacing: Space.m) {
        TargetLogo(target: target, size: 40)
        Text(target.shortTitle)
          .font(Font.title.weight(.bold))
          .foregroundStyle(flavour.palette.text.color)
          .lineLimit(2)
          .fixedSize(horizontal: false, vertical: true)
        RecommendedTag().fixedSize()
      }
      if let pitch = target.pitch {
        Text(pitch)
          .font(InstallerTheme.body)
          .foregroundStyle(flavour.palette.secondaryText.color)
          .fixedSize(horizontal: false, vertical: true)
      }
      if let note {
        Text(note)
          .font(InstallerTheme.caption)
          .foregroundStyle(flavour.palette.tertiaryText.color)
          .fixedSize(horizontal: false, vertical: true)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  /// The default desktop's screenshot or illustration (Omarchy: the
  /// Hyprland tiling drawing), centred on a soft wash of the flavour's
  /// gradient.
  @ViewBuilder private var picture: some View {
    if let desktop = target.desktops.first(where: { $0.desktop == target.defaultDesktop })
      ?? target.desktops.first
    {
      DesktopPreview(desktop: desktop)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
          RoundedRectangle(cornerRadius: 10, style: .continuous)
            .strokeBorder(flavour.palette.border.color)
        )
        .padding(Space.xl)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
          if reduceTransparency {
            flavour.palette.raised.color.opacity(0.45)
          } else {
            LinearGradient(
              colors: flavour.palette.gradientColors.map { $0.opacity(0.18) },
              startPoint: .topLeading, endPoint: .bottomTrailing)
          }
        }
        // One hairline between the halves, as the design canvas draws it.
        .overlay(alignment: .leading) {
          Rectangle().fill(flavour.palette.border.color).frame(width: 1)
        }
        .accessibilityHidden(true)
    }
  }
}

/// "Recommended" in the accent colour.
struct RecommendedTag: View {
  @Environment(\.installerFlavour) private var flavour

  var body: some View {
    Text("RECOMMENDED")
      .font(Font.caption2.weight(.heavy))
      .tracking(0.6)
      .foregroundStyle(flavour.palette.onAccent.color)
      .padding(.horizontal, Space.s).padding(.vertical, 3)
      .background(
        RoundedRectangle(cornerRadius: 5, style: .continuous).fill(flavour.palette.accent.color)
      )
      .accessibilityLabel("Recommended")
  }
}

/// A capsule button for an "Also available" entry: the same height, text
/// size and text colour as the large secondary button beside it, so the row
/// shares one centre line and reads at full contrast.
struct InstallerChipButtonStyle: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    InstallerChipBody(configuration: configuration)
  }
}

private struct InstallerChipBody: View {
  let configuration: ButtonStyleConfiguration
  @Environment(\.installerFlavour) private var flavour
  @Environment(\.colorSchemeContrast) private var contrast
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var hovered = false

  var body: some View {
    configuration.label
      .font(InstallerTheme.label)
      .foregroundStyle(flavour.palette.text.color)
      .padding(.horizontal, Space.m)
      .frame(minHeight: InstallerTheme.buttonHeight)
      .background(
        Capsule().fill(hovered ? flavour.palette.raised.color : flavour.palette.surface.color)
      )
      .overlay(
        Capsule().strokeBorder(
          flavour.palette.strongBorder.color, lineWidth: contrast == .increased ? 1.5 : 1)
      )
      .opacity(configuration.isPressed ? 0.7 : 1)
      .contentShape(Capsule())
      .contentShape(.focusEffect, Capsule())
      .onHover { hovered = $0 }
      .animation(reduceMotion ? nil : .easeOut(duration: InstallerMotion.fast), value: hovered)
  }
}

#Preview("Featured card") {
  FeaturedTargetCard(target: .omarchy, note: "Our flagship, tuned for Apple silicon.")
    .padding(40)
    .frame(width: 900)
    .background(InstallerTheme.window)
}
