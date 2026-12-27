import AppKit
import AuroraAppleInstallerTrustCore
import AuroraInstallerUXCore
import SwiftUI

/// Swappable visual polish preset for the F1 first page. Keeping every
/// spacing, sizing and selection choice here lets Astra's and Neon's polish
/// styles swap in one line without touching view logic.
struct DistributionChooserStyle: Sendable, Equatable {
  enum ListPresentation: Sendable, Equatable {
    /// One grouped rounded container holding the distribution rows (Astra).
    case groupedWell
    /// Individual stacked rounded cards matching the desktop cards (Neon).
    case individualCards
  }

  enum DesktopPicturePresentation: Sendable, Equatable {
    /// Padded inside the desktop card with rounded inner corners (Astra).
    case inset
    /// Full-bleed to the card's top, leading and bottom edges (Neon).
    case edgeToEdge
  }

  // Pane proportions
  var listWidthFraction: CGFloat
  var listMinWidth: CGFloat
  var listMaxWidth: CGFloat
  var paneSpacing: CGFloat
  var headingSpacing: CGFloat

  // Distribution list (left pane)
  var listPresentation: ListPresentation
  var listInset: CGFloat
  var listRowSpacing: CGFloat
  var listRowHorizontalPadding: CGFloat
  var listRowIconGap: CGFloat
  var listRowCornerRadius: CGFloat
  var listMinRowHeight: CGFloat
  var listMaxRowHeight: CGFloat
  var listLogoHeightRatio: CGFloat
  var listMinLogoSize: CGFloat
  var listMaxLogoSize: CGFloat
  var listLogoColumnPadding: CGFloat
  var listScrollFadeHeight: CGFloat

  // Desktop rows (right pane)
  var desktopPicturePresentation: DesktopPicturePresentation
  var desktopRowSpacing: CGFloat
  var desktopMinRowHeight: CGFloat
  var desktopMaxRowHeight: CGFloat
  var desktopCardPadding: CGFloat
  var desktopCardTrailingPadding: CGFloat
  var desktopContentSpacing: CGFloat
  var desktopPictureAspectRatio: CGFloat
  var desktopPictureMaxWidthFraction: CGFloat
  var desktopPictureCornerRadius: CGFloat

  // Selection cues (never by colour alone)
  var showsLeadingSelectionBar: Bool
  var showsSelectedCheckmark: Bool
  var selectionIndicatorWidth: CGFloat
  var selectionIndicatorInset: CGFloat
  var selectedBorderWidth: CGFloat
  var unselectedBorderWidth: CGFloat
  var increasedContrastBorderWidth: CGFloat
  var selectedListFillOpacityLight: Double
  var selectedListFillOpacityDark: Double
  var selectedCardFillOpacityLight: Double
  var selectedCardFillOpacityDark: Double
  var hoverFillOpacityLight: Double
  var hoverFillOpacityDark: Double

  /// Astra default: grouped list with 65% logos (42 pt floor, up to 96 pt),
  /// inset 16:9 desktop pictures (~188 x 106 pt at 840 x 680), and
  /// tint + 2 pt outline + selected-only checkmark.
  static let astra = DistributionChooserStyle(
    listWidthFraction: 0.34,
    listMinWidth: 224,
    listMaxWidth: 296,
    paneSpacing: Space.l,
    headingSpacing: Space.s,
    listPresentation: .groupedWell,
    listInset: Space.xs,
    listRowSpacing: Space.xxs,
    listRowHorizontalPadding: Space.m,
    listRowIconGap: Space.m,
    listRowCornerRadius: InstallerTheme.controlRadius,
    listMinRowHeight: 42,
    listMaxRowHeight: 96,
    listLogoHeightRatio: 0.65,
    listMinLogoSize: 22,
    listMaxLogoSize: 44,
    listLogoColumnPadding: Space.xs,
    listScrollFadeHeight: 24,
    desktopPicturePresentation: .inset,
    desktopRowSpacing: Space.m,
    desktopMinRowHeight: 72,
    desktopMaxRowHeight: 156,
    desktopCardPadding: Space.xs + Space.xxs,
    desktopCardTrailingPadding: Space.l,
    desktopContentSpacing: Space.l,
    desktopPictureAspectRatio: 16.0 / 9.0,
    desktopPictureMaxWidthFraction: 0.48,
    desktopPictureCornerRadius: 9,
    showsLeadingSelectionBar: false,
    showsSelectedCheckmark: true,
    selectionIndicatorWidth: 3.5,
    selectionIndicatorInset: 8,
    selectedBorderWidth: 2,
    unselectedBorderWidth: 1,
    increasedContrastBorderWidth: 1.5,
    selectedListFillOpacityLight: 0.12,
    selectedListFillOpacityDark: 0.22,
    selectedCardFillOpacityLight: 0.06,
    selectedCardFillOpacityDark: 0.14,
    hoverFillOpacityLight: 0.04,
    hoverFillOpacityDark: 0.06)

  /// Mix preset: Astra's grouped distribution list (65% logos, tint + outline +
  /// selected-only checkmark) paired with Neon's full-bleed edge-to-edge
  /// desktop pictures at 52% of the card width.
  static let mix: DistributionChooserStyle = {
    var value = astra
    value.listWidthFraction = 0.315
    value.desktopPicturePresentation = .edgeToEdge
    value.desktopCardPadding = 0
    value.desktopPictureMaxWidthFraction = 0.52
    value.desktopPictureCornerRadius = 0
    return value
  }()

  /// Neon swappable preset: individual stacked distribution cards, full-bleed
  /// edge-to-edge desktop pictures (53% width), leading accent capsule +
  /// selected-only checkmark. Desktop rows still share `paneHeight` cleanly
  /// so the last card is never cut at the bottom.
  static let neon = DistributionChooserStyle(
    listWidthFraction: 0.32,
    listMinWidth: 228,
    listMaxWidth: 312,
    paneSpacing: Space.l,
    headingSpacing: Space.s,
    listPresentation: .individualCards,
    listInset: 0,
    listRowSpacing: Space.s,
    listRowHorizontalPadding: Space.m,
    listRowIconGap: Space.m,
    listRowCornerRadius: InstallerTheme.cardRadius,
    listMinRowHeight: 42,
    listMaxRowHeight: 112,
    listLogoHeightRatio: 0.56,
    listMinLogoSize: 24,
    listMaxLogoSize: 40,
    listLogoColumnPadding: Space.xs,
    listScrollFadeHeight: 24,
    desktopPicturePresentation: .edgeToEdge,
    desktopRowSpacing: Space.m,
    desktopMinRowHeight: 72,
    desktopMaxRowHeight: 156,
    desktopCardPadding: 0,
    desktopCardTrailingPadding: Space.l,
    desktopContentSpacing: Space.l,
    desktopPictureAspectRatio: 16.0 / 9.0,
    desktopPictureMaxWidthFraction: 0.53,
    desktopPictureCornerRadius: 0,
    showsLeadingSelectionBar: true,
    showsSelectedCheckmark: true,
    selectionIndicatorWidth: 3.5,
    selectionIndicatorInset: 10,
    selectedBorderWidth: 2,
    unselectedBorderWidth: 1,
    increasedContrastBorderWidth: 1.5,
    selectedListFillOpacityLight: 0.12,
    selectedListFillOpacityDark: 0.22,
    selectedCardFillOpacityLight: 0.06,
    selectedCardFillOpacityDark: 0.14,
    hoverFillOpacityLight: 0.04,
    hoverFillOpacityDark: 0.06)
}

/// Centralized layout geometry for the F1 first page, driven by
/// `DistributionChooserLayout.style` (Astra by default, Neon swappable in one
/// line).
enum DistributionChooserLayout {
  /// Active visual polish preset. Swap `.astra` and `.neon` here.
  static let style: DistributionChooserStyle = .astra

  static let minPaneHeight: CGFloat = 240
  static let minRightWidth: CGFloat = 340
  static let backLinkReserve: CGFloat = 32
  static let coordinateSpace = "distribution-chooser"

  /// The hero card's height range (only for flavours configuring a featured
  /// target).
  static let heroMinHeight: CGFloat = 180
  static let heroMaxHeight: CGFloat = 260

  // MARK: Geometry helpers

  static func listWidth(for totalWidth: CGFloat, style: DistributionChooserStyle = style) -> CGFloat
  {
    let proportional = (totalWidth * style.listWidthFraction).rounded(.down)
    return min(style.listMaxWidth, max(style.listMinWidth, proportional))
  }

  /// Divides the available list height evenly across `count` entries so 4–6
  /// entries fill the list with big logos, then clamps to `listMinRowHeight`
  /// so longer lists scroll with a partly visible row at the bottom.
  static func distributionRowHeight(
    count: Int, paneHeight: CGFloat, style: DistributionChooserStyle = style
  ) -> CGFloat {
    guard count > 0 else { return style.listMinRowHeight }
    let innerHeight = max(0, paneHeight - 2 * style.listInset)
    let totalSpacing = style.listRowSpacing * CGFloat(max(count - 1, 0))
    let natural = ((innerHeight - totalSpacing) / CGFloat(count)).rounded(.down)
    return min(style.listMaxRowHeight, max(style.listMinRowHeight, natural))
  }

  static func distributionLogoSize(
    for rowHeight: CGFloat, style: DistributionChooserStyle = style
  ) -> CGFloat {
    let scaled = (rowHeight * style.listLogoHeightRatio).rounded()
    return min(style.listMaxLogoSize, max(style.listMinLogoSize, scaled))
  }

  static func desktopRowHeight(
    count: Int, paneHeight: CGFloat, style: DistributionChooserStyle = style
  ) -> CGFloat {
    guard count > 0 else { return style.desktopMinRowHeight }
    let totalSpacing = style.desktopRowSpacing * CGFloat(max(count - 1, 0))
    let natural = ((paneHeight - totalSpacing) / CGFloat(count)).rounded(.down)
    return min(style.desktopMaxRowHeight, max(style.desktopMinRowHeight, natural))
  }

  static func desktopPictureSize(
    rowHeight: CGFloat, cardWidth: CGFloat, style: DistributionChooserStyle = style
  ) -> CGSize {
    switch style.desktopPicturePresentation {
    case .inset:
      let maxHeight = max(48, rowHeight - 2 * style.desktopCardPadding)
      let maxWidth = max(84, (cardWidth * style.desktopPictureMaxWidthFraction).rounded(.down))
      let width = min(maxWidth, (maxHeight * style.desktopPictureAspectRatio).rounded(.down))
      let height = min(maxHeight, (width / style.desktopPictureAspectRatio).rounded(.down))
      return CGSize(width: width, height: height)
    case .edgeToEdge:
      let width = max(120, (cardWidth * style.desktopPictureMaxWidthFraction).rounded(.down))
      return CGSize(width: width, height: max(48, rowHeight))
    }
  }

  static func listOverflows(
    count: Int, paneHeight: CGFloat, style: DistributionChooserStyle = style
  ) -> Bool {
    guard count > 0 else { return false }
    let rowHeight = distributionRowHeight(count: count, paneHeight: paneHeight, style: style)
    let contentHeight =
      CGFloat(count) * rowHeight + CGFloat(max(count - 1, 0)) * style.listRowSpacing
      + 2 * style.listInset
    return contentHeight > paneHeight + 1
  }
}

struct AuroraWelcomeView: View {
  @Binding var selection: AuroraInstallationSelection
  var device: MacHeaderDisplay
  var channel: ReleaseChannel?
  /// What that channel offers the selection on this Mac, once it is known.
  var availability: ReleaseChannelAvailability?
  /// Developer mode may add distributions that aren't ready for everyone.
  var distributions: [DistributionDescriptor]
  var style: DistributionChooserStyle
  var onContinue: () -> Void
  private var onCheckRecovery: (() -> Void)?
  private var unfinishedOwner: Bool
  /// Reports laid-out frames by identifier, for layout tests.
  private var onLayoutFrame: ((String, CGRect) -> Void)?
  @FocusState private var focusedRow: Int?
  @FocusState private var focusedDesktop: AuroraDesktop?

  init(
    selection: Binding<AuroraInstallationSelection>, device: MacHeaderDisplay = .unknown,
    channel: ReleaseChannel? = nil, availability: ReleaseChannelAvailability? = nil,
    distributions: [DistributionDescriptor] = DistributionRegistry.installable,
    style: DistributionChooserStyle = DistributionChooserLayout.style,
    unfinishedOwner: Bool = false, onCheckRecovery: (() -> Void)? = nil,
    onContinue: @escaping () -> Void, onLayoutFrame: ((String, CGRect) -> Void)? = nil
  ) {
    self._selection = selection
    self.device = device
    self.channel = channel
    self.availability = availability
    self.distributions = distributions
    self.style = style
    self.onContinue = onContinue
    self.onCheckRecovery = onCheckRecovery
    self.unfinishedOwner = unfinishedOwner
    self.onLayoutFrame = onLayoutFrame
  }

  private typealias Layout = DistributionChooserLayout

  /// The selected distribution's data: from the shown list, else the
  /// registry.
  private var selectedDistribution: DistributionDescriptor? {
    shown.first { $0.distribution == selection.distribution }
      ?? selection.distribution.descriptor
  }

  @Environment(\.installerFlavour) private var flavour
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.colorSchemeContrast) private var contrast
  @Environment(\.openURL) private var openURL

  /// What this flavour may show: a flavour with its own target list (the
  /// Omarchy flavour lists only Omarchy) shows exactly that list, its
  /// featured target included, whatever a caller hands it; a flavour
  /// without one shows the list as given.
  private var shown: [DistributionDescriptor] {
    Self.shown(distributions, in: flavour)
  }

  nonisolated static func shown(
    _ distributions: [DistributionDescriptor], in flavour: InstallerFlavour
  ) -> [DistributionDescriptor] {
    if !flavour.allowsDistributionPicker || flavour.targetOrder != nil {
      return flavour.offered(from: distributions)
    }
    return flavour.withoutExternalTargets(distributions)
  }

  /// Distributions shown on the chooser list: omits the featured hero entry
  /// when a flavour presents one ahead of the list, unless no other choices
  /// exist.
  nonisolated static func listDistributions(
    _ distributions: [DistributionDescriptor], in flavour: InstallerFlavour
  ) -> [DistributionDescriptor] {
    let all = shown(distributions, in: flavour)
    guard let featured = flavour.featured(in: all) else { return all }
    let others = all.filter { $0.targetID != featured.targetID }
    return others.isEmpty ? all : others
  }

  private var listedDistributions: [DistributionDescriptor] {
    Self.listDistributions(distributions, in: flavour)
  }

  /// The full list instead of the hero card.
  @State private var showsAll = false
  /// The Arch Linux ARM egg's toast and its click count.
  @State private var egg: String?
  @State private var archTaps = RepeatTapCounter(
    needed: InstallerEasterEgg.archClicks, window: InstallerEasterEgg.archWindow)

  /// The hero card's entry, when the flavour features one on offer here.
  private var featured: DistributionDescriptor? { flavour.featured(in: shown) }
  private var showsHero: Bool { featured != nil && !showsAll }

  /// A single-target flavour's welcome, in place of the chooser.
  private var welcome: (target: DistributionDescriptor, view: AnyView)? {
    guard flavour.isSingleTarget(shown), let target = shown.first,
      let view = flavour.artwork.welcome(target: target, onContinue: onContinue)
    else { return nil }
    return (target, view)
  }

  var body: some View {
    if let welcome {
      InstallerPage(
        header: InstallerPageHeader(device: device, channel: channel), step: .choose,
        centersContent: true, scrolls: true, grows: true
      ) {
        welcome.view
      } note: {
        if unfinishedOwner {
          Text("Your recovery user isn’t finished yet.").fontWeight(.semibold)
        } else {
          Text(OmarchyStrings.current.greeterHint)
        }
      } actions: {
        recoveryCheck
        Button("Install \(welcome.target.shortTitle)") {
          select(welcome.target)
          onContinue()
        }
        .auroraPrimaryButton()
        .keyboardShortcut(.defaultAction)
      }
      .onAppear {
        // The one target is the choice, whatever came before.
        let clamped = flavour.clampSelection(selection)
        if selection != clamped { selection = clamped }
      }
    } else {
      chooser
    }
  }

  @ViewBuilder
  private var recoveryCheck: some View {
    if let onCheckRecovery {
      Button(
        unfinishedOwner ? "Finish Recovery User…" : "Check Recovery User…", action: onCheckRecovery
      )
      .auroraSecondaryButton()
      .chooserFrame("check-recovery", to: onLayoutFrame)
    }
  }

  private var chooser: some View {
    InstallerPage(
      header: InstallerPageHeader(device: device, channel: channel), step: .choose,
      title: "What would you like to install?", scrolls: showsHero, grows: showsHero
    ) {
      Group {
        if showsHero, let featured {
          hero(featured)
            .chooserFrame("hero", to: onLayoutFrame)
            .transition(.opacity)
        } else {
          splitChooser
            .transition(.opacity)
        }
      }
      .animation(
        reduceMotion ? nil : .easeInOut(duration: InstallerMotion.standard),
        value: showsAll
      )
      .frame(
        maxWidth: .infinity, maxHeight: .infinity, alignment: showsHero ? .center : .topLeading)
    } note: {
      VStack(alignment: .leading, spacing: Space.xs) {
        if unfinishedOwner {
          Text("Your recovery user isn’t finished yet.").fontWeight(.semibold)
        }
        if let channelNotice {
          Text(channelNotice)
            .foregroundStyle(flavour.palette.text.color)
        }
        Text(selectedDistribution.map { Self.notice(for: $0) } ?? AttributedString())
      }
      .chooserFrame("notice", to: onLayoutFrame)
    } actions: {
      recoveryCheck
      Button("Continue", action: onContinue)
        .auroraPrimaryButton()
        .keyboardShortcut(.defaultAction)
        .chooserFrame("continue", to: onLayoutFrame)
    } onLayoutFrame: { id, frame in
      onLayoutFrame?(id, frame)
    }
    .installerEggToast($egg)
    .coordinateSpace(.named(Layout.coordinateSpace))
    .onAppear {
      // The hero is preselected by the app; coming back with another
      // choice opens the list on it.
      if let featured, selection.distribution != featured.distribution,
        shown.contains(where: { $0.distribution == selection.distribution })
      {
        showsAll = true
      }
      // A saved installation can bring back a system that is only a link now.
      if flavour.externalTargets.contains(where: { $0.id == selection.distribution.rawValue }),
        let first = listedDistributions.first
      {
        select(first)
      }
    }
  }

  /// Says when the channel in use has no build of the selection for this Mac.
  private var channelNotice: String? {
    guard let channel, let selectedDistribution else { return nil }
    let desktop = selectedDistribution.desktop(selection.desktop)?.title
    return PlainLanguage.channelHasNoBuild(
      channel, of: selectedDistribution.shortTitle, desktop: desktop, availability: availability)
  }

  /// Every pick goes through here.
  private func select(_ distribution: DistributionDescriptor) {
    selection.select(distribution)
  }

  /// A click on a distribution row. Selecting Arch Linux ARM shows nothing;
  /// three more clicks on it while it is selected show the hidden
  /// "I use Arch, btw."
  private func tapRow(_ distribution: DistributionDescriptor) {
    let wasSelected = selection.distribution == distribution.distribution
    select(distribution)
    guard wasSelected, distribution.targetID == InstallerEasterEgg.archTargetID else {
      archTaps.reset()
      return
    }
    if archTaps.tap() { egg = PlainLanguage.easterEggArch }
  }

  // MARK: Hero

  private func hero(_ featured: DistributionDescriptor) -> some View {
    VStack(alignment: .leading, spacing: Space.m) {
      FeaturedTargetCard(target: featured, note: flavour.featuredNote)
        .frame(
          minHeight: Layout.heroMinHeight, maxHeight: Layout.heroMaxHeight, alignment: .top
        )
        .chooserFrame("hero-card", to: onLayoutFrame)
      let others = shown.filter { $0.targetID != featured.targetID }
      if !others.isEmpty {
        HStack(alignment: .center, spacing: Space.s) {
          ViewThatFits(in: .horizontal) {
            alsoAvailable(others, labelled: true)
            alsoAvailable(others, labelled: false)
            alsoAvailable(Array(others.prefix(3)), labelled: true)
            alsoAvailable(Array(others.prefix(3)), labelled: false)
            alsoAvailable(Array(others.prefix(2)), labelled: false)
            EmptyView()
          }
          .accessibilityElement(children: .contain)
          .accessibilityLabel("Also available")
          Spacer(minLength: Space.m)
          Button {
            if let firstOther = listedDistributions.first,
              selection.distribution == featured.distribution
            {
              select(firstOther)
            }
            showsAll = true
          } label: {
            HStack(spacing: Space.xs) {
              Text("Other distributions")
              Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .accessibilityHidden(true)
            }
          }
          .buttonStyle(InstallerLinkButtonStyle())
          .fixedSize()
        }
      }
    }
  }

  private func alsoAvailable(_ entries: [DistributionDescriptor], labelled: Bool) -> some View {
    HStack(spacing: Space.s) {
      if labelled {
        Text("Also available:")
          .font(InstallerTheme.detail)
          .foregroundStyle(flavour.palette.secondaryText.color)
          .fixedSize()
      }
      ForEach(entries) { entry in
        Button {
          select(entry)
          showsAll = true
        } label: {
          HStack(spacing: Space.xs + Space.xxs) {
            TargetLogo(target: entry, size: 18)
            Text(entry.shortTitle).lineLimit(1).fixedSize()
          }
        }
        .buttonStyle(InstallerChipButtonStyle())
        .accessibilityLabel(entry.shortTitle)
      }
    }
  }

  // MARK: F1 two-pane chooser

  private var splitChooser: some View {
    GeometryReader { geometry in
      let totalWidth = geometry.size.width
      let totalHeight = geometry.size.height
      let backReserve: CGFloat = featured != nil ? Layout.backLinkReserve : 0
      let listWidth = Layout.listWidth(for: totalWidth, style: style)
      let rightWidth = max(Layout.minRightWidth, totalWidth - listWidth - style.paneSpacing)
      // Reserve space for the section headings above both panes.
      let headingHeight: CGFloat = 15 + style.headingSpacing
      let paneHeight = max(Layout.minPaneHeight, totalHeight - headingHeight - backReserve)

      VStack(alignment: .leading, spacing: Space.s) {
        HStack(alignment: .top, spacing: style.paneSpacing) {
          VStack(alignment: .leading, spacing: style.headingSpacing) {
            SectionLabel(text: "Distribution")
              .chooserFrame("heading-distribution", to: onLayoutFrame)
            distributionList(width: listWidth, height: paneHeight)
          }
          .frame(width: listWidth, alignment: .topLeading)

          VStack(alignment: .leading, spacing: style.headingSpacing) {
            SectionLabel(text: "Desktop")
              .chooserFrame("heading-desktop", to: onLayoutFrame)
            desktopList(width: rightWidth, height: paneHeight)
          }
          .frame(width: rightWidth, alignment: .topLeading)
        }
        .frame(width: totalWidth, alignment: .topLeading)
        .chooserFrame("choices", to: onLayoutFrame)

        if let featured {
          Button {
            select(featured)
            showsAll = false
          } label: {
            Label("Back to \(featured.shortTitle)", systemImage: "arrow.left")
          }
          .buttonStyle(SubtleBackLinkStyle())
          .keyboardShortcut(.cancelAction)
        }
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
  }

  /// Left pane: distribution list (~1/3 width). Rows and logos grow to fill
  /// the available height when there are few entries, and clamp to a minimum
  /// height when scrolling (leaving a partly visible row at the bottom).
  private func distributionList(width: CGFloat, height: CGFloat) -> some View {
    let distributions = listedDistributions
    let links = flavour.externalTargets
    let rowCount = distributions.count + links.count
    let rowHeight = Layout.distributionRowHeight(
      count: rowCount, paneHeight: height, style: style)
    let logoSize = Layout.distributionLogoSize(for: rowHeight, style: style)
    let logoColumnWidth = logoSize + style.listLogoColumnPadding
    let overflows = Layout.listOverflows(count: rowCount, paneHeight: height, style: style)
    let isGrouped = style.listPresentation == .groupedWell
    let shape = RoundedRectangle(cornerRadius: InstallerTheme.cardRadius, style: .continuous)
    let fadeColor = isGrouped ? flavour.palette.surface.color : flavour.palette.background.color

    return ScrollViewReader { scrollProxy in
      ScrollView(.vertical) {
        VStack(alignment: .leading, spacing: style.listRowSpacing) {
          ForEach(Array(distributions.enumerated()), id: \.offset) { index, distribution in
            distributionRow(
              distribution, index: index, rowHeight: rowHeight, logoSize: logoSize,
              logoColumnWidth: logoColumnWidth
            )
            .id(index)
          }
          ForEach(Array(links.enumerated()), id: \.offset) { offset, link in
            let index = distributions.count + offset
            externalRow(
              link, index: index, rowHeight: rowHeight, logoSize: logoSize,
              logoColumnWidth: logoColumnWidth
            )
            .id(index)
          }
        }
        .padding(style.listInset)
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      .scrollBounceBehavior(.basedOnSize)
      .scrollIndicators(.automatic)
      .onMoveCommand { direction in
        let step =
          switch direction {
          case .up: -1
          case .down: 1
          default: 0
          }
        let current =
          focusedRow
          ?? distributions.firstIndex(where: { $0.distribution == selection.distribution }) ?? 0
        let next = current + step
        guard step != 0, (0..<rowCount).contains(next) else { return }
        // Reaching an external link focuses it; opening it takes a click or Space.
        if next < distributions.count { select(distributions[next]) }
        focusedRow = next
        withAnimation(reduceMotion ? nil : .easeOut(duration: InstallerMotion.fast)) {
          scrollProxy.scrollTo(next)
        }
      }
    }
    .frame(width: width, height: height, alignment: .topLeading)
    .background {
      if isGrouped {
        shape.fill(flavour.palette.surface.color)
      }
    }
    .overlay(alignment: .bottom) {
      if overflows {
        LinearGradient(
          colors: [.clear, fadeColor.opacity(0.92)],
          startPoint: .top, endPoint: .bottom
        )
        .frame(height: style.listScrollFadeHeight)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
      }
    }
    .overlay {
      if isGrouped {
        shape.strokeBorder(
          contrast == .increased
            ? flavour.palette.strongBorder.color : flavour.palette.border.color,
          lineWidth: contrast == .increased
            ? style.increasedContrastBorderWidth : style.unselectedBorderWidth)
      }
    }
    .clipShape(shape)
    .accessibilityElement(children: .contain)
    .accessibilityLabel("Distribution")
    .chooserFrame("distribution-list", to: onLayoutFrame)
  }

  private func distributionRow(
    _ distribution: DistributionDescriptor, index: Int, rowHeight: CGFloat, logoSize: CGFloat,
    logoColumnWidth: CGFloat
  ) -> some View {
    let isSelected = selection.distribution == distribution.distribution
    return DistributionListRow(
      selected: isSelected,
      style: style,
      label: Self.tileAccessibilityLabel(for: distribution)
    ) {
      tapRow(distribution)
    } content: {
      HStack(spacing: style.listRowIconGap) {
        TargetLogo(target: distribution, size: logoSize)
          .frame(width: logoColumnWidth, alignment: .center)
        Text(distribution.shortTitle)
          .font(isSelected ? Font.body.weight(.semibold) : InstallerTheme.label)
          .foregroundStyle(flavour.palette.text.color)
          .lineLimit(2)
          .multilineTextAlignment(.leading)
          .fixedSize(horizontal: false, vertical: true)
          .chooserFrame("tile-title-\(index)", to: onLayoutFrame)
        Spacer(minLength: Space.xs)
        if isSelected, style.showsSelectedCheckmark {
          Image(systemName: "checkmark.circle.fill")
            .font(.body)
            .foregroundStyle(flavour.palette.accent.color)
            .accessibilityHidden(true)
        }
      }
      .padding(.horizontal, style.listRowHorizontalPadding)
      .frame(maxWidth: .infinity, minHeight: rowHeight, alignment: .leading)
    }
    .accessibilityValue(Self.tileAccessibilityValue(for: distribution))
    .focused($focusedRow, equals: index)
    .chooserFrame("tile-\(index)", to: onLayoutFrame)
  }

  /// A system with its own installer: sits at the end of the distribution list
  /// with a trailing arrow and no redundant "Opens <site>" text (chip-specific
  /// warnings stay visible so Neo/M4/M5 owners don't lose them).
  private func externalRow(
    _ link: ExternalTarget, index: Int, rowHeight: CGFloat, logoSize: CGFloat,
    logoColumnWidth: CGFloat
  ) -> some View {
    let note = link.tileNote(chip: device.chip)
    let explanation = link.explanation(chip: device.chip)
    return DistributionListRow(
      selected: false,
      style: style,
      label: link.target.shortTitle
    ) {
      openURL(link.page)
    } content: {
      HStack(spacing: style.listRowIconGap) {
        TargetLogo(target: link.target, size: logoSize)
          .frame(width: logoColumnWidth, alignment: .center)
        VStack(alignment: .leading, spacing: Space.xxs) {
          HStack(spacing: Space.xs) {
            Text(link.target.shortTitle)
              .font(InstallerTheme.label)
              .foregroundStyle(flavour.palette.text.color)
              .lineLimit(1)
            Image(systemName: "arrow.up.forward")
              .font(InstallerTheme.caption.weight(.medium))
              .foregroundStyle(flavour.palette.secondaryText.color)
              .accessibilityHidden(true)
          }
          .chooserFrame("tile-title-\(index)", to: onLayoutFrame)
          if let note {
            Text(note)
              .font(InstallerTheme.caption)
              .foregroundStyle(flavour.palette.secondaryText.color)
              .lineLimit(1)
              .minimumScaleFactor(0.85)
          }
        }
        Spacer(minLength: 0)
      }
      .padding(.horizontal, style.listRowHorizontalPadding)
      .frame(maxWidth: .infinity, minHeight: rowHeight, alignment: .leading)
    }
    .help(explanation)
    .accessibilityValue(note == nil ? "" : explanation)
    .accessibilityHint("Opens \(link.site) in your browser")
    .accessibilityAddTraits(.isLink)
    .focused($focusedRow, equals: index)
    .chooserFrame("tile-\(index)", to: onLayoutFrame)
  }

  /// Right pane: stacked desktop picture rows (~2/3 width). Nothing is shown
  /// twice; each row pairs the desktop picture on the left with its name,
  /// short line and a clear non-colour selection badge on the right.
  private func desktopList(width: CGFloat, height: CGFloat) -> some View {
    let desktops = selectedDistribution?.desktops ?? []
    let rowHeight = Layout.desktopRowHeight(
      count: desktops.count, paneHeight: height, style: style)
    let pictureSize = Layout.desktopPictureSize(
      rowHeight: rowHeight, cardWidth: width, style: style)
    let singleDesktop = desktops.count == 1
    let isEdgeToEdge = style.desktopPicturePresentation == .edgeToEdge

    return ScrollView(.vertical) {
      VStack(alignment: .leading, spacing: style.desktopRowSpacing) {
        ForEach(desktops) { desktop in
          let isSelected = singleDesktop || selection.desktop == desktop.desktop
          SelectionCard(
            selected: isSelected,
            style: style,
            label: desktop.title + ", " + desktop.blurb
          ) {
            selection.desktop = desktop.desktop
          } content: {
            HStack(alignment: .center, spacing: style.desktopContentSpacing) {
              DesktopPreview(desktop: desktop, fills: true)
                .frame(width: pictureSize.width, height: pictureSize.height)
                .clipShape(
                  RoundedRectangle(
                    cornerRadius: style.desktopPictureCornerRadius, style: .continuous)
                )
                .chooserFrame("desktop-picture-\(desktop.desktop.rawValue)", to: onLayoutFrame)

              VStack(alignment: .leading, spacing: Space.xs) {
                Text(desktop.title)
                  .font(InstallerTheme.heading)
                  .foregroundStyle(flavour.palette.text.color)
                  .lineLimit(2)
                  .fixedSize(horizontal: false, vertical: true)
                Text(desktop.blurb)
                  .font(InstallerTheme.detail)
                  .foregroundStyle(flavour.palette.secondaryText.color)
                  .lineLimit(2)
                  .fixedSize(horizontal: false, vertical: true)
                  .chooserFrame("desktop-blurb-\(desktop.desktop.rawValue)", to: onLayoutFrame)
              }
              .padding(.vertical, isEdgeToEdge ? Space.s : 0)
              .frame(maxWidth: .infinity, alignment: .leading)

              if isSelected, style.showsSelectedCheckmark {
                Image(systemName: "checkmark.circle.fill")
                  .font(.title3)
                  .foregroundStyle(flavour.palette.accent.color)
                  .accessibilityHidden(true)
              }
            }
            .padding(.leading, style.desktopCardPadding)
            .padding(.vertical, style.desktopCardPadding)
            .padding(.trailing, style.desktopCardTrailingPadding)
            .frame(maxWidth: .infinity, minHeight: rowHeight, alignment: .leading)
          }
          .focused($focusedDesktop, equals: desktop.desktop)
          .chooserFrame("desktop-\(desktop.desktop.rawValue)", to: onLayoutFrame)
        }
      }
      .frame(width: width, alignment: .topLeading)
    }
    .scrollBounceBehavior(.basedOnSize)
    .scrollIndicators(.automatic)
    .frame(width: width, height: height, alignment: .topLeading)
    .onMoveCommand { direction in
      let focused = focusedDesktop ?? selection.desktop
      guard let current = desktops.firstIndex(where: { $0.desktop == focused }) else { return }
      let next =
        switch direction {
        case .up: current - 1
        case .down: current + 1
        default: current
        }
      guard next != current, desktops.indices.contains(next) else { return }
      selection.desktop = desktops[next].desktop
      focusedDesktop = desktops[next].desktop
    }
    .accessibilityElement(children: .contain)
    .accessibilityLabel("Desktop")
    .chooserFrame("desktop-list", to: onLayoutFrame)
  }

  /// VoiceOver's label starts with the name the row shows, so voice control
  /// matches what is on screen.
  nonisolated static func tileAccessibilityLabel(for distribution: DistributionDescriptor)
    -> String
  {
    distribution.shortTitle
  }

  /// The installation's full name, read after the row's name.
  nonisolated static func tileAccessibilityValue(for distribution: DistributionDescriptor)
    -> String
  {
    distribution.title
  }

  /// The distribution's trademark notice, with its markdown links live.
  static func notice(for distribution: DistributionDescriptor) -> AttributedString {
    let markdown = distribution.noticeMarkdown
    return (try? AttributedString(markdown: markdown)) ?? AttributedString(markdown)
  }
}

/// One row in the left distribution list: renders either inside Astra's
/// grouped well or as Neon's individual card, with tint, accent outline,
/// optional leading accent capsule, and a rounded keyboard focus ring.
private struct DistributionListRow<Content: View>: View {
  let selected: Bool
  let style: DistributionChooserStyle
  let label: String
  let action: () -> Void
  @ViewBuilder var content: () -> Content

  var body: some View {
    Button(action: action) {
      DistributionListRowChrome(selected: selected, style: style, content: content)
    }
    .buttonStyle(.plain)
    .focusEffectDisabled()
    .accessibilityLabel(label)
    .accessibilityAddTraits(selected ? .isSelected : [])
  }
}

private struct DistributionListRowChrome<Content: View>: View {
  let selected: Bool
  let style: DistributionChooserStyle
  @ViewBuilder var content: () -> Content
  @Environment(\.isFocused) private var focused
  @Environment(\.installerFlavour) private var flavour
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.colorSchemeContrast) private var contrast
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var hovered = false

  private var shape: RoundedRectangle {
    RoundedRectangle(cornerRadius: style.listRowCornerRadius, style: .continuous)
  }

  private var isCard: Bool { style.listPresentation == .individualCards }

  private var overlayFill: Color {
    if selected {
      return flavour.palette.accent.color.opacity(
        colorScheme == .dark
          ? style.selectedListFillOpacityDark : style.selectedListFillOpacityLight)
    }
    if hovered {
      return Color.primary.opacity(
        colorScheme == .dark ? style.hoverFillOpacityDark : style.hoverFillOpacityLight)
    }
    return .clear
  }

  var body: some View {
    content()
      .background {
        if isCard {
          shape.fill(flavour.palette.surface.color)
        }
        shape.fill(overlayFill)
      }
      .overlay(alignment: .leading) {
        if selected, style.showsLeadingSelectionBar {
          Capsule(style: .continuous)
            .fill(flavour.palette.accent.color)
            .frame(width: style.selectionIndicatorWidth)
            .padding(.vertical, style.selectionIndicatorInset)
            .padding(.leading, Space.xs)
            .accessibilityHidden(true)
        }
      }
      .overlay {
        if selected {
          shape.strokeBorder(
            flavour.palette.accent.color,
            lineWidth: style.selectedBorderWidth)
        } else if isCard {
          shape.strokeBorder(
            hovered
              ? Color.primary.opacity(0.25)
              : (contrast == .increased
                ? flavour.palette.strongBorder.color : flavour.palette.border.color),
            lineWidth: contrast == .increased
              ? style.increasedContrastBorderWidth : style.unselectedBorderWidth)
        }
      }
      .overlay {
        if focused {
          RoundedRectangle(
            cornerRadius: style.listRowCornerRadius + 2, style: .continuous
          )
          .strokeBorder(Color(nsColor: .keyboardFocusIndicatorColor), lineWidth: 2.5)
          .padding(-2)
          .accessibilityHidden(true)
        }
      }
      .contentShape(shape)
      .onHover { hovered = $0 }
      .animation(reduceMotion ? nil : .easeOut(duration: InstallerMotion.fast), value: hovered)
  }
}

/// One choice in the desktop rows: a button with the selected trait, tint and
/// accent border when chosen, full-bleed clipping when edge-to-edge, and a
/// keyboard focus ring that follows the card's rounded shape.
private struct SelectionCard<Content: View>: View {
  let selected: Bool
  let style: DistributionChooserStyle
  let label: String
  let action: () -> Void
  @ViewBuilder var content: () -> Content

  var body: some View {
    Button(action: action) {
      SelectionCardChrome(selected: selected, style: style, content: content)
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
  let style: DistributionChooserStyle
  @ViewBuilder var content: () -> Content
  @Environment(\.isFocused) private var focused
  @Environment(\.installerFlavour) private var flavour
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.colorSchemeContrast) private var contrast
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var hovered = false

  private let shape = RoundedRectangle(cornerRadius: InstallerTheme.cardRadius, style: .continuous)

  var body: some View {
    content()
      .background {
        shape.fill(flavour.palette.surface.color)
        if selected {
          shape.fill(
            flavour.palette.accent.color.opacity(
              colorScheme == .dark
                ? style.selectedCardFillOpacityDark : style.selectedCardFillOpacityLight))
        }
      }
      .clipShape(shape)
      .overlay {
        shape.strokeBorder(
          selected
            ? flavour.palette.accent.color
            : (hovered
              ? Color.primary.opacity(0.25)
              : (contrast == .increased
                ? flavour.palette.strongBorder.color : flavour.palette.border.color)),
          lineWidth: selected
            ? style.selectedBorderWidth
            : (contrast == .increased
              ? style.increasedContrastBorderWidth : style.unselectedBorderWidth))
      }
      .overlay {
        if focused {
          RoundedRectangle(cornerRadius: InstallerTheme.cardRadius + 3, style: .continuous)
            .strokeBorder(Color(nsColor: .keyboardFocusIndicatorColor), lineWidth: 3)
            .padding(-3)
            .accessibilityHidden(true)
        }
      }
      .contentShape(shape)
      .onHover { hovered = $0 }
      .animation(reduceMotion ? nil : .easeOut(duration: InstallerMotion.fast), value: hovered)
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
  var subdirectory: String?
  init(_ name: String, in subdirectory: String? = nil) {
    self.name = name
    self.subdirectory = subdirectory
  }
  var body: some View {
    if let url = InstallerResources.png(name, in: subdirectory),
      let image = NSImage(contentsOf: url)
    {
      Image(nsImage: image).resizable().interpolation(.high).scaledToFit()
    }
  }
}

struct AuroraMark: View {
  var body: some View { BrandImage("AuroraLogo").accessibilityLabel("Aurora") }
}

/// Quiet muted-gray return link placed beneath the chooser.
private struct SubtleBackLinkStyle: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    SubtleBackLinkBody(configuration: configuration)
  }
}

private struct SubtleBackLinkBody: View {
  let configuration: ButtonStyleConfiguration
  @Environment(\.installerFlavour) private var flavour
  @Environment(\.isEnabled) private var isEnabled
  @State private var hovered = false

  var body: some View {
    configuration.label
      .font(Font.callout.weight(.medium))
      .foregroundStyle(
        hovered && isEnabled
          ? flavour.palette.text.color : flavour.palette.secondaryText.color
      )
      .opacity(configuration.isPressed ? 0.7 : 1)
      .contentShape(Rectangle())
      .contentShape(.focusEffect, RoundedRectangle(cornerRadius: 4, style: .continuous))
      .pointerStyle(isEnabled ? .link : .default)
      .onHover { hovered = $0 }
  }
}
