import AppKit
import AuroraAppleInstallerTrustCore
import AuroraInstallerUXCore
import SwiftUI

/// Centralized spacing, sizing and presentation tokens for the F1 first page.
/// Desktop pictures always render whole in their native aspect ratio (never
/// cropped) with equal top, left and right padding inside their cards.
struct DistributionChooserStyle: Sendable, Equatable {
  enum DesktopLayout: Sendable, Equatable {
    /// Graphical desktops side by side as cards, with a slim shell row below
    /// (decided layout for 4.3).
    case sideBySide
    /// Graphical desktops stacked as horizontal rows, with a slim shell row
    /// below.
    case rows
  }

  // Pane proportions
  var listWidthFraction: CGFloat
  var listMinWidth: CGFloat
  var listMaxWidth: CGFloat
  var paneSpacing: CGFloat
  var headingSpacing: CGFloat

  // Distribution list (left pane)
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

  // Desktop pane (right pane) — pictures always uncropped in native proportions
  var desktopLayout: DesktopLayout
  var desktopRowSpacing: CGFloat
  var desktopMinRowHeight: CGFloat
  var desktopMaxRowHeight: CGFloat
  var slimShellHeightWeight: CGFloat
  var slimShellMinHeight: CGFloat
  var slimShellMaxHeight: CGFloat
  /// One shared padding constant for top, left and right around desktop
  /// pictures so margins are always equal.
  var desktopCardPadding: CGFloat
  var desktopCardTrailingPadding: CGFloat
  var desktopContentSpacing: CGFloat
  /// Shared 16:10 frame proportion so desktop titles align horizontally while
  /// each screenshot renders whole inside it without cropping.
  var desktopFrameAspectRatio: CGFloat
  var desktopPictureMaxWidthFraction: CGFloat
  var desktopPictureCornerRadius: CGFloat
  var shellMinTextWidth: CGFloat
  var shellCompactHeightThreshold: CGFloat

  // Selection cues (never by colour alone)
  var selectedBorderWidth: CGFloat
  var unselectedBorderWidth: CGFloat
  var increasedContrastBorderWidth: CGFloat
  var selectedListFillOpacityLight: Double
  var selectedListFillOpacityDark: Double
  var selectedCardFillOpacityLight: Double
  var selectedCardFillOpacityDark: Double
  var hoverFillOpacityLight: Double
  var hoverFillOpacityDark: Double

  /// Decided 4.3 "Side by side" preset: grouped distribution list (~31% width,
  /// 42–96 pt rows, 65% logos, tint + 2 pt outline + selected-only tick),
  /// graphical desktops side by side with equal top/left/right margins around
  /// whole uncropped 16:10 pictures, and the shell desktop as a slim row below.
  static let sideBySide = DistributionChooserStyle(
    listWidthFraction: 0.30,
    listMinWidth: 216,
    listMaxWidth: 256,
    paneSpacing: Space.l,
    headingSpacing: Space.s,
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
    desktopLayout: .sideBySide,
    desktopRowSpacing: Space.m,
    desktopMinRowHeight: 72,
    desktopMaxRowHeight: 176,
    slimShellHeightWeight: 0.46,
    slimShellMinHeight: 52,
    slimShellMaxHeight: 80,
    desktopCardPadding: Space.s,
    desktopCardTrailingPadding: Space.l,
    desktopContentSpacing: Space.l,
    desktopFrameAspectRatio: 1.6,
    desktopPictureMaxWidthFraction: 0.48,
    desktopPictureCornerRadius: 9,
    shellMinTextWidth: 200,
    shellCompactHeightThreshold: 84,
    selectedBorderWidth: 2,
    unselectedBorderWidth: 1,
    increasedContrastBorderWidth: 1.5,
    selectedListFillOpacityLight: 0.12,
    selectedListFillOpacityDark: 0.22,
    selectedCardFillOpacityLight: 0.06,
    selectedCardFillOpacityDark: 0.14,
    hoverFillOpacityLight: 0.04,
    hoverFillOpacityDark: 0.06)

  /// Alternate stacked-rows preset, kept swappable in one line.
  static let rows: DistributionChooserStyle = {
    var value = sideBySide
    value.desktopLayout = .rows
    return value
  }()
}

/// Centralized layout geometry for the F1 first page, driven by
/// `DistributionChooserLayout.style` (`.sideBySide` for 4.3).
enum DistributionChooserLayout {
  /// Active layout preset (decided: Side by side).
  static let style: DistributionChooserStyle = .sideBySide

  static let minPaneHeight: CGFloat = 120
  static let minRightWidth: CGFloat = 340
  /// Room around desktop cards inside their scroll view (compensated by an
  /// equal negative outer margin so columns stay flush while the 3 pt focus
  /// ring is never clipped on any edge).
  static let desktopFocusRingPadding: CGFloat = 4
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
  /// entries fill the list with big logos, then clamps near `listMinRowHeight`
  /// when scrolling and picks a row height in `[min, min + 6]` whose bottom
  /// row peeks partly into view so scrollability is visible at every size.
  static func distributionRowHeight(
    count: Int, paneHeight: CGFloat, style: DistributionChooserStyle = style
  ) -> CGFloat {
    guard count > 0 else { return style.listMinRowHeight }
    let innerHeight = max(0, paneHeight - 2 * style.listInset)
    let totalSpacing = style.listRowSpacing * CGFloat(max(count - 1, 0))
    let natural = ((innerHeight - totalSpacing) / CGFloat(count)).rounded(.down)
    if natural >= style.listMinRowHeight {
      return min(style.listMaxRowHeight, natural)
    }
    var bestHeight = style.listMinRowHeight
    var bestDistance = CGFloat.greatestFiniteMagnitude
    for delta in stride(from: CGFloat(0), through: 6, by: 1) {
      let candidate = style.listMinRowHeight + delta
      let strideHeight = candidate + style.listRowSpacing
      guard strideHeight > 0 else { continue }
      let visibleRows = (innerHeight + style.listRowSpacing) / strideHeight
      let fraction = visibleRows - floor(visibleRows)
      // Keep the bottom peeking row clearly cut (target ~0.45 of a row).
      let distance = abs(fraction - 0.45)
      if distance < bestDistance {
        bestDistance = distance
        bestHeight = candidate
      }
    }
    return bestHeight
  }

  static func distributionLogoSize(
    for rowHeight: CGFloat, style: DistributionChooserStyle = style
  ) -> CGFloat {
    let scaled = (rowHeight * style.listLogoHeightRatio).rounded()
    return min(style.listMaxLogoSize, max(style.listMinLogoSize, scaled))
  }

  /// Computes per-row heights for stacked desktop rows. When a shell desktop
  /// sits alongside graphical desktops, it takes a slim height so graphical
  /// screenshots stay as large as possible without cropping.
  static func desktopRowHeights(
    desktops: [DesktopDescriptor], paneHeight: CGFloat, style: DistributionChooserStyle = style
  ) -> [CGFloat] {
    guard !desktops.isEmpty else { return [] }
    let totalSpacing = style.desktopRowSpacing * CGFloat(max(desktops.count - 1, 0))
    let available = max(0, paneHeight - totalSpacing)
    let hasGraphical = desktops.contains { $0.illustration != .shell }
    let slimIndices = Set(
      desktops.indices.filter { hasGraphical && desktops[$0].illustration == .shell })

    if slimIndices.isEmpty {
      let each = min(
        style.desktopMaxRowHeight,
        max(style.desktopMinRowHeight, (available / CGFloat(desktops.count)).rounded(.down)))
      return Array(repeating: each, count: desktops.count)
    }

    let graphicalCount = desktops.count - slimIndices.count
    let totalWeight =
      CGFloat(graphicalCount) + CGFloat(slimIndices.count) * style.slimShellHeightWeight
    let rawSlim = ((available * style.slimShellHeightWeight) / totalWeight).rounded(.down)
    let slimHeight = min(style.slimShellMaxHeight, max(style.slimShellMinHeight, rawSlim))
    let remaining = max(0, available - CGFloat(slimIndices.count) * slimHeight)
    let rawGraphical = (remaining / CGFloat(max(graphicalCount, 1))).rounded(.down)
    let graphicalHeight = min(
      style.desktopMaxRowHeight, max(style.desktopMinRowHeight, rawGraphical))
    return desktops.indices.map { slimIndices.contains($0) ? slimHeight : graphicalHeight }
  }

  /// Shared 16:10 frame for an uncropped desktop preview inside a horizontal
  /// row card (top, left and bottom margins stay equal to `desktopCardPadding`).
  static func desktopPictureFrameSize(
    rowHeight: CGFloat, cardWidth: CGFloat, isSlim: Bool, style: DistributionChooserStyle = style
  ) -> CGSize {
    let maxHeight = max(32, rowHeight - 2 * style.desktopCardPadding)
    let maxWidth =
      isSlim
      ? min(144, (cardWidth * 0.30).rounded(.down))
      : max(84, (cardWidth * style.desktopPictureMaxWidthFraction).rounded(.down))
    let width = min(maxWidth, (maxHeight * style.desktopFrameAspectRatio).rounded(.down))
    let height = min(maxHeight, (width / style.desktopFrameAspectRatio).rounded(.down))
    return CGSize(width: width, height: height)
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
  /// True when the distribution list is scrolled to its bottom row (hides the
  /// bottom scroll-cue fade so it never covers the last item).
  @State private var distributionListAtBottom = false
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
          .foregroundStyle(flavour.palette.footerNoteText.color)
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
    VStack(alignment: .leading, spacing: Space.s) {
      GeometryReader { geometry in
        let totalWidth = geometry.size.width
        let listWidth = Layout.listWidth(for: totalWidth, style: style)
        let rightWidth = max(Layout.minRightWidth, totalWidth - listWidth - style.paneSpacing)

        VStack(alignment: .leading, spacing: style.headingSpacing) {
          HStack(alignment: .firstTextBaseline, spacing: style.paneSpacing) {
            SectionLabel(text: "Distribution")
              .frame(width: listWidth, alignment: .leading)
              .chooserFrame("heading-distribution", to: onLayoutFrame)
            SectionLabel(text: "Desktop")
              .frame(width: rightWidth, alignment: .leading)
              .chooserFrame("heading-desktop", to: onLayoutFrame)
          }

          GeometryReader { panes in
            let paneHeight = max(Layout.minPaneHeight, panes.size.height)
            HStack(alignment: .top, spacing: style.paneSpacing) {
              distributionList(width: listWidth, height: paneHeight)
              desktopPane(width: rightWidth, height: paneHeight)
            }
          }
          .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(width: totalWidth, alignment: .topLeading)
        .chooserFrame("choices", to: onLayoutFrame)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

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
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
  }

  /// Left pane: grouped distribution list (~1/3 width). Rows and logos grow
  /// to fill the available height when there are few entries, and clamp to a
  /// minimum height when scrolling (leaving a partly visible row at the
  /// bottom).
  private func distributionList(width: CGFloat, height: CGFloat) -> some View {
    let distributions = listedDistributions
    let links = flavour.externalTargets
    let rowCount = distributions.count + links.count
    let rowHeight = Layout.distributionRowHeight(
      count: rowCount, paneHeight: height, style: style)
    let logoSize = Layout.distributionLogoSize(for: rowHeight, style: style)
    let logoColumnWidth = logoSize + style.listLogoColumnPadding
    let overflows = Layout.listOverflows(count: rowCount, paneHeight: height, style: style)
    let shape = RoundedRectangle(cornerRadius: InstallerTheme.cardRadius, style: .continuous)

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
      .onScrollGeometryChange(for: Bool.self) { geometry in
        let maxOffset = max(0, geometry.contentSize.height - geometry.visibleRect.height)
        return maxOffset <= 1 || geometry.contentOffset.y >= maxOffset - 4
      } action: { _, atBottom in
        distributionListAtBottom = atBottom
      }
      .onAppear {
        if let selectedIndex = distributions.firstIndex(where: {
          $0.distribution == selection.distribution
        }) {
          scrollProxy.scrollTo(selectedIndex, anchor: .center)
        }
      }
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
    .background(flavour.palette.surface.color, in: shape)
    .overlay(alignment: .bottom) {
      if overflows, !distributionListAtBottom {
        LinearGradient(
          colors: [.clear, flavour.palette.surface.color.opacity(0.92)],
          startPoint: .top, endPoint: .bottom
        )
        .frame(height: style.listScrollFadeHeight)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
      }
    }
    .overlay {
      shape.strokeBorder(
        contrast == .increased
          ? flavour.palette.strongBorder.color : flavour.palette.border.color,
        lineWidth: contrast == .increased
          ? style.increasedContrastBorderWidth : style.unselectedBorderWidth)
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
        if isSelected {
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

  /// Right pane: displays the selected distribution's desktops with every
  /// picture shown whole in its native proportions and equal top/left/right
  /// margins (`style.desktopCardPadding`).
  @ViewBuilder
  private func desktopPane(width: CGFloat, height: CGFloat) -> some View {
    let desktops = selectedDistribution?.desktops ?? []
    let graphical = desktops.filter { $0.illustration != .shell }
    if style.desktopLayout == .sideBySide, graphical.count >= 2 {
      desktopSideBySide(desktops: desktops, width: width, height: height)
    } else {
      desktopRows(desktops: desktops, width: width, height: height)
    }
  }

  private func desktopSideBySide(
    desktops: [DesktopDescriptor], width: CGFloat, height: CGFloat
  ) -> some View {
    let inset = Layout.desktopFocusRingPadding
    let graphical = desktops.filter { $0.illustration != .shell }
    let shells = desktops.filter { $0.illustration == .shell }
    let shellCount = shells.count
    let columnSpacing = style.desktopRowSpacing
    let columnWidth =
      ((width - columnSpacing * CGFloat(max(graphical.count - 1, 0))) / CGFloat(graphical.count))
      .rounded(.down)
    let cardInnerWidth = max(80, columnWidth - 2 * style.desktopCardPadding)
    let naturalPictureHeight = (cardInnerWidth / style.desktopFrameAspectRatio).rounded(.down)
    let verticalGaps = style.desktopRowSpacing * CGFloat(shellCount)
    // Graphical cards hug their picture + caption with no empty band below;
    // cap picture height only on very short windows so the shell row keeps at
    // least `slimShellMinHeight` without overflowing.
    let reservedForShells = CGFloat(shellCount) * style.slimShellMinHeight + verticalGaps
    let maxGraphicalHeight = max(style.desktopMinRowHeight, height - reservedForShells)
    let maxPictureHeight = max(48, maxGraphicalHeight - 2 * style.desktopCardPadding - 48)
    let pictureSlotHeight = min(naturalPictureHeight, maxPictureHeight)

    return ScrollView(.vertical) {
      SideBySideDesktopStack(
        spacing: style.desktopRowSpacing,
        minTotalHeight: height,
        minShellHeight: style.slimShellMinHeight
      ) {
        HStack(alignment: .top, spacing: columnSpacing) {
          ForEach(graphical) { desktop in
            let isSelected = selection.desktop == desktop.desktop
            SelectionCard(
              selected: isSelected,
              style: style,
              label: desktop.title + ", " + desktop.blurb
            ) {
              selection.desktop = desktop.desktop
            } content: {
              VStack(alignment: .leading, spacing: Space.xs + Space.xxs) {
                // Top-aligned inside the 16:10 slot so every desktop picture
                // keeps exact `desktopCardPadding` on top, left and right while
                // keeping its own native aspect ratio (never cropped).
                Color.clear
                  .frame(maxWidth: .infinity)
                  .frame(height: pictureSlotHeight)
                  .overlay(alignment: .top) {
                    DesktopPreview(desktop: desktop, aspectRatio: nil)
                      .clipShape(
                        RoundedRectangle(
                          cornerRadius: style.desktopPictureCornerRadius, style: .continuous)
                      )
                      .chooserFrame(
                        "desktop-picture-\(desktop.desktop.rawValue)", to: onLayoutFrame)
                  }

                HStack(alignment: .center, spacing: Space.s) {
                  VStack(alignment: .leading, spacing: Space.xxs) {
                    Text(desktop.title)
                      .font(InstallerTheme.heading)
                      .foregroundStyle(flavour.palette.text.color)
                      .lineLimit(1)
                    Text(desktop.blurb)
                      .font(InstallerTheme.caption)
                      .foregroundStyle(flavour.palette.secondaryText.color)
                      .lineLimit(2)
                      .fixedSize(horizontal: false, vertical: true)
                      .chooserFrame("desktop-blurb-\(desktop.desktop.rawValue)", to: onLayoutFrame)
                  }
                  Spacer(minLength: Space.xs)
                  if isSelected {
                    Image(systemName: "checkmark.circle.fill")
                      .font(.body)
                      .foregroundStyle(flavour.palette.accent.color)
                      .accessibilityHidden(true)
                  }
                }
                .padding(.horizontal, Space.xxs)
              }
              .padding(style.desktopCardPadding)
              .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            .focused($focusedDesktop, equals: desktop.desktop)
            .chooserFrame("desktop-\(desktop.desktop.rawValue)", to: onLayoutFrame)
          }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(width: width, alignment: .topLeading)

        ForEach(shells) { desktop in
          sideBySideShellCard(
            desktop: desktop, isSelected: selection.desktop == desktop.desktop,
            maxPictureHeight: pictureSlotHeight)
        }
      }
      .frame(width: width, alignment: .topLeading)
      .padding(inset)
      .frame(width: width + 2 * inset, alignment: .topLeading)
    }
    .scrollBounceBehavior(.basedOnSize)
    .scrollIndicators(.automatic)
    .frame(width: width + 2 * inset, height: height + 2 * inset, alignment: .topLeading)
    .chooserFrame("desktop-scroll", to: onLayoutFrame)
    .padding(-inset)
    .frame(width: width, height: height, alignment: .topLeading)
    .onMoveCommand { direction in
      let focused = focusedDesktop ?? selection.desktop
      let ordered = graphical + shells
      guard let current = ordered.firstIndex(where: { $0.desktop == focused }) else { return }
      let next: Int
      switch direction {
      case .left:
        next = current < graphical.count ? max(0, current - 1) : current
      case .right:
        next = current < graphical.count ? min(graphical.count - 1, current + 1) : current
      case .down:
        next =
          current < graphical.count && !shells.isEmpty
          ? graphical.count : min(ordered.count - 1, current + 1)
      case .up:
        next = current >= graphical.count ? 0 : current
      default:
        next = current
      }
      guard next != current, ordered.indices.contains(next) else { return }
      selection.desktop = ordered[next].desktop
      focusedDesktop = ordered[next].desktop
    }
    .accessibilityElement(children: .contain)
    .accessibilityLabel("Desktop")
    .chooserFrame("desktop-list", to: onLayoutFrame)
  }

  /// Full-width shell row below side-by-side graphical cards: takes the
  /// remaining pane height so both columns end flush, scaling its 16:10
  /// terminal preview up to the graphical desktop picture height (never larger
  /// than KDE/GNOME) with symmetric vertical margins and leading alignment.
  private func sideBySideShellCard(
    desktop: DesktopDescriptor, isSelected: Bool, maxPictureHeight: CGFloat
  ) -> some View {
    SelectionCard(
      selected: isSelected,
      style: style,
      label: desktop.title + ", " + desktop.blurb
    ) {
      selection.desktop = desktop.desktop
    } content: {
      GeometryReader { cardGeometry in
        let innerHeight = max(36, cardGeometry.size.height - 2 * style.desktopCardPadding)
        let cappedHeight = min(innerHeight, maxPictureHeight)
        let maxPictureWidth = max(
          64, (cardGeometry.size.width - style.shellMinTextWidth).rounded(.down))
        let pictureWidth = min(
          maxPictureWidth, (cappedHeight * style.desktopFrameAspectRatio).rounded(.down))
        let pictureHeight = min(
          cappedHeight, (pictureWidth / style.desktopFrameAspectRatio).rounded(.down))
        let isCompact = cardGeometry.size.height < style.shellCompactHeightThreshold

        HStack(alignment: .center, spacing: style.desktopContentSpacing) {
          Color.clear
            .frame(width: pictureWidth, height: pictureHeight)
            .overlay(alignment: .topLeading) {
              DesktopPreview(desktop: desktop, aspectRatio: nil)
                .clipShape(
                  RoundedRectangle(
                    cornerRadius: style.desktopPictureCornerRadius, style: .continuous)
                )
                .chooserFrame("desktop-picture-\(desktop.desktop.rawValue)", to: onLayoutFrame)
            }

          VStack(alignment: .leading, spacing: isCompact ? Space.xxs : Space.xs) {
            Text(desktop.title)
              .font(isCompact ? InstallerTheme.label : InstallerTheme.heading)
              .foregroundStyle(flavour.palette.text.color)
              .lineLimit(1)
            Text(desktop.blurb)
              .font(isCompact ? InstallerTheme.caption : InstallerTheme.detail)
              .foregroundStyle(flavour.palette.secondaryText.color)
              .lineLimit(2)
              .fixedSize(horizontal: false, vertical: true)
              .chooserFrame("desktop-blurb-\(desktop.desktop.rawValue)", to: onLayoutFrame)
          }
          .frame(maxWidth: .infinity, alignment: .leading)

          if isSelected {
            Image(systemName: "checkmark.circle.fill")
              .font(isCompact ? .body : .title3)
              .foregroundStyle(flavour.palette.accent.color)
              .accessibilityHidden(true)
          }
        }
        .padding(.leading, style.desktopCardPadding)
        .padding(.vertical, style.desktopCardPadding)
        .padding(.trailing, style.desktopCardTrailingPadding)
        .frame(
          width: cardGeometry.size.width, height: cardGeometry.size.height, alignment: .leading)
      }
      .frame(maxWidth: .infinity, minHeight: style.slimShellMinHeight, maxHeight: .infinity)
    }
    .focused($focusedDesktop, equals: desktop.desktop)
    .chooserFrame("desktop-\(desktop.desktop.rawValue)", to: onLayoutFrame)
  }

  private func desktopRows(
    desktops: [DesktopDescriptor], width: CGFloat, height: CGFloat
  ) -> some View {
    let inset = Layout.desktopFocusRingPadding
    let heights = Layout.desktopRowHeights(desktops: desktops, paneHeight: height, style: style)
    let hasGraphical = desktops.contains { $0.illustration != .shell }
    let singleDesktop = desktops.count == 1
    let sharedGraphicalHeight =
      desktops.indices
      .first { desktops[$0].illustration != .shell }
      .map { heights[$0] } ?? heights.first ?? style.desktopMinRowHeight
    let sharedPictureWidth = Layout.desktopPictureFrameSize(
      rowHeight: sharedGraphicalHeight, cardWidth: width, isSlim: false, style: style
    ).width

    return ScrollView(.vertical) {
      VStack(alignment: .leading, spacing: style.desktopRowSpacing) {
        ForEach(Array(desktops.enumerated()), id: \.element.id) { index, desktop in
          let rowHeight = heights[index]
          let isSlim = hasGraphical && desktop.illustration == .shell
          let pictureSize: CGSize =
            isSlim
            ? Layout.desktopPictureFrameSize(
              rowHeight: rowHeight, cardWidth: width, isSlim: true, style: style)
            : CGSize(
              width: sharedPictureWidth,
              height: max(48, rowHeight - 2 * style.desktopCardPadding))
          desktopRowCard(
            desktop: desktop, isSelected: singleDesktop || selection.desktop == desktop.desktop,
            rowHeight: rowHeight, pictureSize: pictureSize, isSlim: isSlim)
        }
      }
      .padding(inset)
      .frame(width: width + 2 * inset, alignment: .topLeading)
    }
    .scrollBounceBehavior(.basedOnSize)
    .scrollIndicators(.automatic)
    .frame(width: width + 2 * inset, height: height + 2 * inset, alignment: .topLeading)
    .chooserFrame("desktop-scroll", to: onLayoutFrame)
    .padding(-inset)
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

  private func desktopRowCard(
    desktop: DesktopDescriptor, isSelected: Bool, rowHeight: CGFloat, pictureSize: CGSize,
    isSlim: Bool
  ) -> some View {
    SelectionCard(
      selected: isSelected,
      style: style,
      label: desktop.title + ", " + desktop.blurb
    ) {
      selection.desktop = desktop.desktop
    } content: {
      HStack(alignment: .center, spacing: style.desktopContentSpacing) {
        Color.clear
          .frame(width: pictureSize.width, height: pictureSize.height)
          .overlay(alignment: .topLeading) {
            DesktopPreview(desktop: desktop, aspectRatio: nil)
              .clipShape(
                RoundedRectangle(
                  cornerRadius: style.desktopPictureCornerRadius, style: .continuous)
              )
              .chooserFrame("desktop-picture-\(desktop.desktop.rawValue)", to: onLayoutFrame)
          }

        VStack(alignment: .leading, spacing: isSlim ? Space.xxs : Space.xs) {
          Text(desktop.title)
            .font(isSlim ? InstallerTheme.label : InstallerTheme.heading)
            .foregroundStyle(flavour.palette.text.color)
            .lineLimit(1)
          Text(desktop.blurb)
            .font(isSlim ? InstallerTheme.caption : InstallerTheme.detail)
            .foregroundStyle(flavour.palette.secondaryText.color)
            .lineLimit(2)
            .fixedSize(horizontal: false, vertical: true)
            .chooserFrame("desktop-blurb-\(desktop.desktop.rawValue)", to: onLayoutFrame)
        }
        .frame(maxWidth: .infinity, alignment: .leading)

        if isSelected {
          Image(systemName: "checkmark.circle.fill")
            .font(isSlim ? .body : .title3)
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

/// One row in the left distribution list: tinted surface, crisp accent border,
/// and a rounded keyboard focus ring.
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
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var hovered = false

  private var shape: RoundedRectangle {
    RoundedRectangle(cornerRadius: style.listRowCornerRadius, style: .continuous)
  }

  private var fill: Color {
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
      .background(fill, in: shape)
      .overlay {
        if selected {
          shape.strokeBorder(
            flavour.palette.accent.color,
            lineWidth: style.selectedBorderWidth)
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

/// One choice in the desktop pane: a button with the selected trait, tint and
/// accent border when chosen, and a keyboard focus ring that follows the
/// card's rounded shape.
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

/// Stacks the side-by-side graphical desktop row at its exact natural height (so
/// cards end right below their caption with no empty band) and gives any shell
/// row below the remaining pane height so both columns end flush at the bottom.
private struct SideBySideDesktopStack: Layout {
  let spacing: CGFloat
  let minTotalHeight: CGFloat
  let minShellHeight: CGFloat

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    guard let top = subviews.first else {
      return CGSize(width: proposal.width ?? 0, height: minTotalHeight)
    }
    let width = proposal.width ?? 0
    let topSize = top.sizeThatFits(ProposedViewSize(width: width, height: nil))
    let shells = subviews.dropFirst()
    let shellMinSum = shells.reduce(CGFloat(0)) { total, subview in
      let natural = subview.sizeThatFits(ProposedViewSize(width: width, height: nil)).height
      return total + max(minShellHeight, natural)
    }
    let totalGaps = spacing * CGFloat(shells.count)
    let needed = topSize.height + totalGaps + shellMinSum
    return CGSize(width: width, height: max(minTotalHeight, needed))
  }

  func placeSubviews(
    in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
  ) {
    guard let top = subviews.first else { return }
    let width = bounds.width
    let topHeight = top.sizeThatFits(ProposedViewSize(width: width, height: nil)).height
    top.place(
      at: CGPoint(x: bounds.minX, y: bounds.minY),
      proposal: ProposedViewSize(width: width, height: topHeight))

    let shells = Array(subviews.dropFirst())
    guard !shells.isEmpty else { return }
    let totalGaps = spacing * CGFloat(shells.count)
    let remaining = max(
      CGFloat(shells.count) * minShellHeight,
      bounds.height - topHeight - totalGaps)
    let eachShellHeight = (remaining / CGFloat(shells.count)).rounded(.down)
    var y = bounds.minY + topHeight + spacing
    for (index, shell) in shells.enumerated() {
      let shellHeight =
        index == shells.count - 1
        ? max(minShellHeight, bounds.maxY - y)
        : eachShellHeight
      shell.place(
        at: CGPoint(x: bounds.minX, y: y),
        proposal: ProposedViewSize(width: width, height: shellHeight))
      y += shellHeight + spacing
    }
  }
}
