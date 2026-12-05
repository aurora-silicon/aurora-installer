import AppKit
import AuroraAppleInstallerTrustCore
import SwiftUI

/// The chooser's fixed geometry. The page column is 640 points wide at every
/// supported window size (800 points and up), so four tiles fill a row and a
/// fifth to eighth distribution wraps to a second row of the same tiles.
enum DistributionChooserLayout {
  static let columnWidth: CGFloat = 640
  static let tilesPerRow = 4
  static let tileSpacing = Space.m
  static let tileWidth =
    (columnWidth - tileSpacing * CGFloat(tilesPerRow - 1)) / CGFloat(tilesPerRow)
  static let tileHeight: CGFloat = 76
  static let monogramSize: CGFloat = 28
  /// The tile name's room: the tile less its inner padding on both sides.
  static let tileTextWidth = tileWidth - 2 * Space.s
  static let desktopColumns = 3
  static let coordinateSpace = "distribution-chooser"
}

struct AuroraWelcomeView: View {
  @Binding var selection: AuroraInstallationSelection
  var device: MacHeaderDisplay
  var channel: ReleaseChannel?
  /// Developer mode may add distributions that aren't ready for everyone.
  var distributions: [AuroraDistribution]
  var onContinue: () -> Void
  /// Reports laid-out frames by identifier, for layout tests.
  private var onLayoutFrame: ((String, CGRect) -> Void)?
  @State private var contentHeight: CGFloat = .infinity
  @FocusState private var focusedTile: Int?
  @FocusState private var focusedDesktop: AuroraDesktop?

  init(
    selection: Binding<AuroraInstallationSelection>, device: MacHeaderDisplay = .unknown,
    channel: ReleaseChannel? = nil,
    distributions: [AuroraDistribution] = AuroraDistribution.installable,
    onContinue: @escaping () -> Void, onLayoutFrame: ((String, CGRect) -> Void)? = nil
  ) {
    self._selection = selection
    self.device = device
    self.channel = channel
    self.distributions = distributions
    self.onContinue = onContinue
    self.onLayoutFrame = onLayoutFrame
  }

  private typealias Layout = DistributionChooserLayout

  var body: some View {
    VStack(spacing: 0) {
      // The same column as every other page: the logo's left edge to the
      // device identity's right edge.
      InstallerMasthead(device: device, channel: channel).inPageColumn().padding(.top, Space.l)
      Text("Choose what to install")
        .font(InstallerTheme.title)
        .inPageColumn().padding(.top, Space.xl)
      // The choices take their own height and scroll only when the window is
      // too short for them, so no blank band opens above the notice.
      ScrollView(.vertical) {
        choices
          .inPageColumn()
          .padding(.vertical, Space.m)
          .fixedSize(horizontal: false, vertical: true)
          .onGeometryChange(for: CGFloat.self) {
            $0.size.height
          } action: {
            contentHeight = $0
          }
      }
      .scrollBounceBehavior(.basedOnSize)
      .frame(maxHeight: contentHeight)
      .layoutPriority(1)
      .chooserFrame("choices", to: onLayoutFrame)
      // The notice and Continue never scroll away.
      Text(Self.notice(for: selection.distribution))
        .font(InstallerTheme.caption).foregroundStyle(.secondary)
        .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
        .inPageColumn(alignment: .center).padding(.top, Space.s)
        .chooserFrame("notice", to: onLayoutFrame)
      Spacer(minLength: 0)
      Button("Continue", action: onContinue)
        .auroraPrimaryButton()
        .keyboardShortcut(.defaultAction)
        .chooserFrame("continue", to: onLayoutFrame)
        .frame(minHeight: InstallerTheme.buttonHeight)
        .inPageColumn(alignment: .trailing)
        .padding(.top, Space.m).padding(.bottom, Space.l)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(Color(nsColor: .windowBackgroundColor))
    .coordinateSpace(.named(Layout.coordinateSpace))
  }

  private var choices: some View {
    VStack(alignment: .leading, spacing: Space.s) {
      sectionTitle("Distribution")
      distributionGrid
      if selection.distribution.supportsDesktop {
        sectionTitle("Desktop").padding(.top, Space.m)
        desktopChoice
      }
    }
  }

  /// Fixed-size tiles, four to a row, in reading order.
  private var distributionGrid: some View {
    let rows = stride(from: 0, to: distributions.count, by: Layout.tilesPerRow).map {
      Array(distributions.indices[$0..<min($0 + Layout.tilesPerRow, distributions.count)])
    }
    return Grid(
      alignment: .leading, horizontalSpacing: Layout.tileSpacing,
      verticalSpacing: Layout.tileSpacing
    ) {
      ForEach(rows, id: \.first) { row in
        GridRow {
          ForEach(row, id: \.self) { index in
            distributionTile(distributions[index], index: index)
          }
        }
      }
    }
    // Arrow keys move the choice like a radio group, a row at a time for
    // up and down.
    .onMoveCommand { direction in
      let step =
        switch direction {
        case .left: -1
        case .right: 1
        case .up: -Layout.tilesPerRow
        case .down: Layout.tilesPerRow
        @unknown default: 0
        }
      let current = focusedTile ?? distributions.firstIndex(of: selection.distribution) ?? 0
      let next = current + step
      guard step != 0, distributions.indices.contains(next) else { return }
      selection.selectDistribution(distributions[next])
      focusedTile = next
    }
    .accessibilityElement(children: .contain)
    .accessibilityLabel("Distribution")
  }

  private func distributionTile(_ distribution: AuroraDistribution, index: Int) -> some View {
    SelectionCard(
      selected: selection.distribution == distribution,
      label: Self.tileAccessibilityLabel(for: distribution)
    ) {
      selection.selectDistribution(distribution)
    } content: {
      VStack(spacing: Space.xs) {
        DistributionMonogram(distribution: distribution)
          .padding(.bottom, Space.xxs)
        // Never truncated or shrunk: the tile is sized for the longest name,
        // and the layout tests measure every name against it.
        Text(distribution.shortTitle).font(InstallerTheme.label)
          .lineLimit(1).fixedSize()
          .chooserFrame("tile-title-\(index)", to: onLayoutFrame)
        if let subtitle = distribution.tileSubtitle {
          Text(subtitle).font(InstallerTheme.caption).foregroundStyle(.secondary)
            .lineLimit(1).fixedSize()
        }
      }
      .padding(.horizontal, Space.s)
      .frame(width: Layout.tileWidth, height: Layout.tileHeight)
    }
    .focused($focusedTile, equals: index)
    .chooserFrame("tile-\(index)", to: onLayoutFrame)
  }

  /// VoiceOver reads the installation's full name, not the tile's short one.
  nonisolated static func tileAccessibilityLabel(for distribution: AuroraDistribution) -> String {
    distribution.title
  }

  @ViewBuilder private var desktopChoice: some View {
    let desktops = selection.distribution.availableDesktops
    if desktops.count == 1, let desktop = desktops.first {
      // Nothing to choose: one row names the desktop instead of a lone card.
      HStack(spacing: Space.s) {
        Image(systemName: "macwindow").foregroundStyle(.secondary)
          .accessibilityHidden(true)
        Text(desktop.title).font(InstallerTheme.label)
        Text(desktopDescription(desktop)).font(InstallerTheme.caption)
          .foregroundStyle(.secondary)
      }
      .lineLimit(1)
      .accessibilityElement(children: .combine)
      .chooserFrame("desktop-only", to: onLayoutFrame)
    } else {
      // Always three columns, so a card is the same size whatever the count.
      LazyVGrid(
        columns: Array(
          repeating: GridItem(.flexible(minimum: 0), spacing: Space.l, alignment: .top),
          count: Layout.desktopColumns),
        spacing: Space.l
      ) {
        ForEach(desktops) { desktop in
          SelectionCard(
            selected: selection.desktop == desktop,
            label: desktop.title + ", " + desktopDescription(desktop)
          ) {
            selection.desktop = desktop
          } content: {
            VStack(alignment: .leading, spacing: Space.s) {
              DesktopPreview(desktop: desktop).clipShape(RoundedRectangle(cornerRadius: 9))
              Text(desktop.title).font(InstallerTheme.label).lineLimit(1)
              Text(desktopDescription(desktop)).font(InstallerTheme.caption)
                .foregroundStyle(.secondary).lineLimit(1)
            }.padding(Space.m).frame(maxWidth: .infinity, alignment: .leading)
          }
          .focused($focusedDesktop, equals: desktop)
          .chooserFrame("desktop-\(desktop.rawValue)", to: onLayoutFrame)
        }
      }
      .onMoveCommand { direction in
        guard let current = desktops.firstIndex(of: focusedDesktop ?? selection.desktop)
        else { return }
        let next =
          switch direction {
          case .left: current - 1
          case .right: current + 1
          default: current
          }
        guard next != current, desktops.indices.contains(next) else { return }
        selection.desktop = desktops[next]
        focusedDesktop = desktops[next]
      }
      .accessibilityElement(children: .contain)
      .accessibilityLabel("Desktop")
    }
  }

  /// What each distribution's trademark terms ask a modified release to say.
  static func noticeMarkdown(for distribution: AuroraDistribution) -> String {
    distribution.descriptor?.noticeMarkdown ?? ""
  }

  static func notice(for distribution: AuroraDistribution) -> AttributedString {
    let markdown = noticeMarkdown(for: distribution)
    return (try? AttributedString(markdown: markdown)) ?? AttributedString(markdown)
  }

  private func sectionTitle(_ text: String) -> some View {
    Text(text).font(InstallerTheme.sectionLabel).foregroundStyle(.secondary)
  }

  private func desktopDescription(_ desktop: AuroraDesktop) -> String {
    desktop.descriptor?.blurb ?? ""
  }
}

/// One choice in a group of mutually exclusive cards: a button with the
/// selected trait, the accent border and checkmark when chosen, and a keyboard
/// focus ring that follows the card's rounded shape.
private struct SelectionCard<Content: View>: View {
  let selected: Bool
  let label: String
  let action: () -> Void
  @ViewBuilder var content: () -> Content

  var body: some View {
    Button(action: action) {
      SelectionCardChrome(selected: selected, content: content)
    }
    .buttonStyle(.plain)
    // The chrome draws a ring on the card's shape instead of the system's
    // rectangle around the button's bounds.
    .focusEffectDisabled()
    .accessibilityLabel(label).accessibilityAddTraits(selected ? .isSelected : [])
  }
}

private struct SelectionCardChrome<Content: View>: View {
  let selected: Bool
  @ViewBuilder var content: () -> Content
  @Environment(\.isFocused) private var focused
  @State private var hovered = false
  private let shape = RoundedRectangle(cornerRadius: InstallerTheme.cardRadius)

  var body: some View {
    content()
      .background(InstallerTheme.card, in: shape)
      .overlay {
        shape.strokeBorder(
          selected
            ? InstallerTheme.accent
            : (hovered ? Color.primary.opacity(0.25) : InstallerTheme.separator),
          lineWidth: selected ? 2 : 1)
      }
      .overlay {
        if focused {
          RoundedRectangle(cornerRadius: InstallerTheme.cardRadius + 3)
            .strokeBorder(Color(nsColor: .keyboardFocusIndicatorColor), lineWidth: 3)
            .padding(-3)
            .accessibilityHidden(true)
        }
      }
      .overlay(alignment: .topTrailing) {
        if selected {
          Image(systemName: "checkmark.circle.fill")
            .imageScale(.large)
            .symbolRenderingMode(.palette)
            .foregroundStyle(.white, InstallerTheme.accent)
            .padding(Space.s)
            .accessibilityHidden(true)
        }
      }
      .contentShape(shape)
      .onHover { hovered = $0 }
  }
}

/// A neutral lettermark for a distribution. Upstream logos are left out: the
/// Fedora logo is not licensed to remixes, and the others need permission or
/// have no published terms for a third party's picker.
private struct DistributionMonogram: View {
  let distribution: AuroraDistribution

  var body: some View {
    Text(String(distribution.shortTitle.prefix(1)))
      .font(.system(.title3, design: .rounded).weight(.semibold))
      .foregroundStyle(.secondary)
      .frame(
        width: DistributionChooserLayout.monogramSize,
        height: DistributionChooserLayout.monogramSize
      )
      .background(
        InstallerTheme.track, in: RoundedRectangle(cornerRadius: InstallerTheme.controlRadius)
      )
      .accessibilityHidden(true)
  }
}

extension View {
  fileprivate func chooserFrame(_ id: String, to report: ((String, CGRect) -> Void)?)
    -> some View
  {
    onGeometryChange(for: CGRect.self) {
      $0.frame(in: .named(DistributionChooserLayout.coordinateSpace))
    } action: {
      report?(id, $0)
    }
  }
}

struct BrandImage: View {
  let name: String
  init(_ name: String) { self.name = name }
  var body: some View {
    if let url = Bundle.main.url(forResource: name, withExtension: "png"),
      let image = NSImage(contentsOf: url)
    {
      Image(nsImage: image).resizable().interpolation(.high).scaledToFit()
    }
  }
}

struct AuroraMark: View {
  var body: some View { BrandImage("AuroraLogo").accessibilityLabel("Aurora") }
}
