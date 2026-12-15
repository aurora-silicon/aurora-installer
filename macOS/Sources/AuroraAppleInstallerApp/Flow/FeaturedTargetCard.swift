import AuroraAppleInstallerTrustCore
import SwiftUI

/// The chooser's hero: the flavour's featured target, already selected. Its
/// logo, name and Recommended tag, its pitch and the flavour's note in the
/// left half, a picture of its desktop in the right half (mockup Main). The
/// card takes the height it is given, so the first screen has no empty band.
struct FeaturedTargetCard: View {
  let target: DistributionDescriptor
  var note: String?
  @Environment(\.installerFlavour) private var flavour
  @Environment(\.colorSchemeContrast) private var contrast
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

  private static let radius: CGFloat = 16

  nonisolated static func accessibilitySummary(
    target: DistributionDescriptor, note: String?
  ) -> String {
    ["\(target.shortTitle), recommended", target.pitch, note]
      .compactMap { $0 }
      .filter { !$0.isEmpty }
      .joined(separator: ". ")
  }

  var body: some View {
    InstallerCard(padding: 0, radius: Self.radius) {
      // Two equal halves at every window size: the column is at least 720
      // points wide, which leaves the text half room for the title row.
      HStack(spacing: 0) {
        text
          .padding(Space.xl)
          .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        picture
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
      .frame(maxHeight: .infinity)
      .clipShape(RoundedRectangle(cornerRadius: Self.radius, style: .continuous))
    }
    .overlay(
      RoundedRectangle(cornerRadius: Self.radius, style: .continuous)
        .strokeBorder(
          flavour.palette.accent.color.opacity(contrast == .increased ? 0.9 : 0.55),
          lineWidth: contrast == .increased ? 2 : 1.5)
    )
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

/// A small capsule button: an "Also available" entry.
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
      .font(InstallerTheme.caption)
      .foregroundStyle(flavour.palette.secondaryText.color)
      .padding(.horizontal, Space.s + Space.xxs).padding(.vertical, Space.xs)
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
