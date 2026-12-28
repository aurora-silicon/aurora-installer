#if os(macOS)
  import AppKit
  import AuroraAppleInstallerTrustCore
  import SwiftUI
  import XCTest
  @testable import AuroraAppleInstallerApp

  @MainActor
  final class DistributionChooserLayoutTests: XCTestCase {
    private typealias Layout = DistributionChooserLayout

    /// The window's minimum, default and large content sizes.
    private static let sizes = [
      CGSize(width: 800, height: 580),
      CGSize(width: 840, height: 680),
      CGSize(width: 1024, height: 768),
    ]
    /// 4, 6 (shipped), 9, 12 total entries (counting Omarchy link) plus the
    /// test-only SteamOS/Omarchy Next registry.
    private static let lists: [[DistributionDescriptor]] = [
      DistributionFixtures.fourEntries,
      DistributionRegistry.all,
      DistributionFixtures.nineEntries,
      DistributionFixtures.twelveEntries,
      DistributionFixtures.registry,
    ]

    @MainActor private final class Hosted {
      let window: NSWindow
      let view: NSView
      var frames: [String: CGRect] = [:]
      /// The frames after further layout, unlike `frames`.
      var latestFrames: [String: CGRect] { box.frames }
      private let box = FrameBox()
      var bounds: CGRect { view.bounds }

      init(
        size: CGSize, distributions: [DistributionDescriptor],
        selection: AuroraInstallationSelection, flavour: InstallerFlavour = .aurora,
        style: DistributionChooserStyle = DistributionChooserLayout.style,
        channel: ReleaseChannel? = nil, availability: ReleaseChannelAvailability? = nil,
        checkRecovery: Bool = false, unfinishedOwner: Bool = false,
        dynamicTypeSize: DynamicTypeSize = .large
      ) {
        window = NSWindow(
          contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless],
          backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
        let box = self.box
        let hosting = NSHostingView(
          rootView: AuroraWelcomeView(
            selection: .constant(selection), device: .simulation,
            channel: channel, availability: availability,
            distributions: distributions, style: style, unfinishedOwner: unfinishedOwner,
            onCheckRecovery: checkRecovery ? {} : nil, onContinue: {},
            onLayoutFrame: { id, frame in box.frames[id] = frame }
          )
          .environment(\.colorScheme, .light)
          .environment(\.dynamicTypeSize, dynamicTypeSize)
          .environment(\.installerFlavour, flavour)
          .frame(width: size.width, height: size.height))
        hosting.sizingOptions = []
        hosting.frame = CGRect(origin: .zero, size: size)
        window.contentView = hosting
        view = hosting
        for _ in 0..<10 {
          hosting.layoutSubtreeIfNeeded()
          RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        frames = box.frames
      }
    }

    @MainActor private final class FrameBox {
      var frames: [String: CGRect] = [:]
    }

    private func host(
      _ size: CGSize, _ distributions: [DistributionDescriptor],
      selection: AuroraInstallationSelection = AuroraInstallationSelection(),
      flavour: InstallerFlavour = .aurora,
      style: DistributionChooserStyle = DistributionChooserLayout.style,
      dynamicTypeSize: DynamicTypeSize = .large
    ) -> Hosted {
      Hosted(
        size: size, distributions: distributions, selection: selection, flavour: flavour,
        style: style, dynamicTypeSize: dynamicTypeSize)
    }

    func testRecoveryUserCheckFitsBesideContinueOnTheWelcomePage() throws {
      for owner in [false, true] {
        for size in [Self.sizes[0], Self.sizes[1]] {
          let hosted = Hosted(
            size: size, distributions: DistributionRegistry.all,
            selection: AuroraInstallationSelection(), flavour: .aurora,
            checkRecovery: true, unfinishedOwner: owner)
          defer { hosted.window.close() }
          let check = try XCTUnwrap(hosted.frames["check-recovery"])
          let next = try XCTUnwrap(hosted.frames["continue"])
          let notice = try XCTUnwrap(hosted.frames["notice"])
          XCTAssertGreaterThan(check.width, 0)
          XCTAssertTrue(hosted.bounds.contains(check))
          XCTAssertFalse(check.intersects(next))
          XCTAssertFalse(check.intersects(notice))
          XCTAssertTrue(hosted.bounds.contains(notice))
        }
      }
    }

    /// With the shipped 6 entries, every distribution's desktops stand above
    /// the footer with whole uncropped pictures and text inside each card,
    /// from the smallest window through large windows, across all three
    /// Recovery footer states.
    func testEveryDistributionsDesktopsFitAboveTheFooter() throws {
      let offered = InstallerFlavour.aurora.offered(from: DistributionRegistry.installable)
      let listed = AuroraWelcomeView.listDistributions(offered, in: .aurora)
      XCTAssertGreaterThanOrEqual(listed.count, 5)
      let recoveryStates: [(Bool, Bool)] = [(false, false), (true, false), (true, true)]
      for size in Self.sizes + [CGSize(width: 840, height: 640)] {
        for distribution in listed {
          for (recovery, unfinishedOwner) in recoveryStates {
            let hosted = Hosted(
              size: size, distributions: offered,
              selection: AuroraInstallationSelection(distribution), flavour: .aurora,
              checkRecovery: recovery, unfinishedOwner: unfinishedOwner)
            defer { hosted.window.close() }
            let label =
              "\(distribution.id) at \(size), recovery \(recovery), unfinished \(unfinishedOwner)"
            let footer = try XCTUnwrap(hosted.frames["page-footer"], label)
            let content = try XCTUnwrap(hosted.frames["page-content"], label)
            let desktopList = try XCTUnwrap(hosted.frames["desktop-list"], label)
            XCTAssertTrue(hosted.bounds.contains(footer), label)
            XCTAssertLessThanOrEqual(desktopList.maxY, footer.minY + 0.5, label)
            for desktop in distribution.desktops {
              let id = desktop.desktop.rawValue
              let card = try XCTUnwrap(hosted.frames["desktop-\(id)"], "\(label): \(id)")
              let picture = try XCTUnwrap(hosted.frames["desktop-picture-\(id)"], label)
              let blurb = try XCTUnwrap(hosted.frames["desktop-blurb-\(id)"], label)
              XCTAssertTrue(
                content.insetBy(dx: -0.5, dy: -0.5).contains(card), "\(label): \(id) \(card)")
              XCTAssertLessThan(card.maxY, footer.minY + 0.5, "\(label): \(id)")
              XCTAssertTrue(card.insetBy(dx: -0.5, dy: -0.5).contains(picture), "\(label): \(id)")
              XCTAssertTrue(card.insetBy(dx: -0.5, dy: -0.5).contains(blurb), "\(label): \(id)")
              if desktop.illustration == .shell || distribution.desktops.count < 3 {
                XCTAssertGreaterThanOrEqual(blurb.minX, picture.maxX - 0.5, "\(label): \(id)")
              } else {
                XCTAssertGreaterThanOrEqual(blurb.minY, picture.maxY - 0.5, "\(label): \(id)")
              }
              XCTAssertGreaterThanOrEqual(picture.height, 32, label)
            }
          }
        }
      }
    }

    /// Headings sit above both panes, the left list takes roughly one third of
    /// the column, and desktops take the remaining two thirds.
    func testF1TwoPaneProportionsHeadingsAndRowStacking() throws {
      for size in Self.sizes {
        for list in Self.lists {
          let listed = AuroraWelcomeView.listDistributions(list, in: .aurora)
          let totalRows = listed.count + InstallerFlavour.aurora.externalTargets.count
          let hosted = host(size, list)
          defer { hosted.window.close() }
          let label = "\(totalRows) rows at \(size)"
          let choices = try XCTUnwrap(hosted.frames["choices"], label)
          let distHeading = try XCTUnwrap(hosted.frames["heading-distribution"], label)
          let deskHeading = try XCTUnwrap(hosted.frames["heading-desktop"], label)
          let distList = try XCTUnwrap(hosted.frames["distribution-list"], label)
          let deskList = try XCTUnwrap(hosted.frames["desktop-list"], label)

          XCTAssertEqual(distHeading.minY, deskHeading.minY, accuracy: 1.0, label)
          XCTAssertLessThan(distHeading.maxY, distList.minY, label)
          XCTAssertLessThan(deskHeading.maxY, deskList.minY, label)
          XCTAssertEqual(distList.minY, deskList.minY, accuracy: 1.0, label)
          XCTAssertEqual(distList.height, deskList.height, accuracy: 1.0, label)
          XCTAssertEqual(distList.minX, choices.minX, accuracy: 1.0, label)
          XCTAssertEqual(deskList.maxX, choices.maxX, accuracy: 1.0, label)
          XCTAssertEqual(
            deskList.minX - distList.maxX, Layout.style.paneSpacing, accuracy: 1.0, label)
          let fraction = distList.width / choices.width
          XCTAssertGreaterThanOrEqual(fraction, 0.28, label)
          XCTAssertLessThanOrEqual(fraction, 0.38, label)

          let rows = try (0..<totalRows).map {
            try XCTUnwrap(hosted.frames["tile-\($0)"], "\(label): row \($0)")
          }
          for index in rows.indices {
            XCTAssertEqual(rows[index].width, rows[0].width, accuracy: 1.0, label)
            XCTAssertGreaterThanOrEqual(
              rows[index].height, Layout.style.listMinRowHeight - 0.5, label)
            if index > 0 {
              XCTAssertGreaterThanOrEqual(rows[index].minY, rows[index - 1].maxY - 0.5, label)
            }
          }
        }
      }
    }

    /// Both uncropped presets ("Rows" and "Side by side") keep every desktop
    /// card above the footer at minimum, default and large window sizes, with
    /// the shell row slim beneath graphical desktops.
    func testRowsAndSideBySidePresetsFitAllDesktopCardsAboveFooter() throws {
      for preset in [DistributionChooserStyle.rows, .sideBySide] {
        for size in Self.sizes {
          let hosted = host(
            size, DistributionRegistry.all,
            selection: AuroraInstallationSelection(distribution: .fedora, desktop: .gnome),
            flavour: .aurora, style: preset)
          defer { hosted.window.close() }
          let footer = try XCTUnwrap(hosted.frames["page-footer"])
          let desktopScroll = try XCTUnwrap(hosted.frames["desktop-scroll"])
          let kde = try XCTUnwrap(hosted.frames["desktop-kde"])
          let gnome = try XCTUnwrap(hosted.frames["desktop-gnome"])
          let minimal = try XCTUnwrap(hosted.frames["desktop-minimal"])
          XCTAssertLessThanOrEqual(minimal.maxY, footer.minY + 0.5, "\(preset) at \(size)")
          if preset.desktopLayout == .rows {
            XCTAssertLessThan(
              minimal.height, kde.height, "shell row is slim in \(preset) at \(size)")
          } else {
            XCTAssertGreaterThanOrEqual(
              minimal.height, preset.slimShellMinHeight - 0.5,
              "shell row keeps at least its floor height in \(preset) at \(size)")
          }
          // Every desktop card sits inset by at least 3 pt inside the scroll
          // view so its 3 pt keyboard focus ring is never clipped on any edge.
          for card in [kde, gnome, minimal] {
            XCTAssertGreaterThanOrEqual(
              card.minX - desktopScroll.minX, 3.0, "leading focus ring room in \(preset) at \(size)"
            )
            XCTAssertGreaterThanOrEqual(
              desktopScroll.maxX - card.maxX, 3.0,
              "trailing focus ring room in \(preset) at \(size)")
            XCTAssertGreaterThanOrEqual(
              card.minY - desktopScroll.minY, 3.0, "top focus ring room in \(preset) at \(size)")
            XCTAssertGreaterThanOrEqual(
              desktopScroll.maxY - card.maxY, 3.0, "bottom focus ring room in \(preset) at \(size)")
          }
          if preset.desktopLayout == .sideBySide {
            XCTAssertEqual(kde.minY, gnome.minY, accuracy: 1.0, "KDE and GNOME side by side")
            XCTAssertGreaterThan(minimal.minY, kde.maxY, "shell row below side-by-side desktops")
          } else {
            XCTAssertEqual(kde.height, gnome.height, accuracy: 1.0, "graphical rows match height")
            XCTAssertGreaterThan(gnome.minY, kde.maxY, "desktops stacked in rows")
            XCTAssertGreaterThan(minimal.minY, gnome.maxY, "shell row at bottom")
          }
        }
      }
    }

    /// With 6 entries at the default window, rows grow to fill the list so
    /// there is no empty lower half; with 12 entries rows shrink to the
    /// minimum height and scroll with a partly visible row at the bottom.
    func testListFillsHeightForSixEntriesAndScrollsWithPeekForTwelve() throws {
      let size = Self.sizes[1]  // 840 x 680
      let six = host(size, DistributionRegistry.all)
      defer { six.window.close() }
      let twelve = host(size, DistributionFixtures.twelveEntries)
      defer { twelve.window.close() }

      let sixList = try XCTUnwrap(six.frames["distribution-list"])
      let sixFirst = try XCTUnwrap(six.frames["tile-0"])
      let sixLast = try XCTUnwrap(six.frames["tile-5"])
      XCTAssertGreaterThan(sixFirst.height, Layout.style.listMinRowHeight + 8)
      XCTAssertLessThanOrEqual(sixList.maxY - sixLast.maxY, Layout.style.listInset + 12)

      let twelveList = try XCTUnwrap(twelve.frames["distribution-list"])
      let twelveFirst = try XCTUnwrap(twelve.frames["tile-0"])
      let twelveLast = try XCTUnwrap(twelve.frames["tile-11"])
      XCTAssertGreaterThanOrEqual(twelveFirst.height, Layout.style.listMinRowHeight - 0.5)
      XCTAssertLessThanOrEqual(twelveFirst.height, Layout.style.listMinRowHeight + 7.0)
      XCTAssertGreaterThan(twelveLast.maxY, twelveList.maxY, "12 entries overflow and scroll")
      let rows = try (0..<12).map { try XCTUnwrap(twelve.frames["tile-\($0)"]) }
      let hasPartlyVisibleRow = rows.contains {
        $0.minY < twelveList.maxY - 2 && $0.maxY > twelveList.maxY + 2
      }
      XCTAssertTrue(hasPartlyVisibleRow, "a partly visible row shows the list scrolls")
    }

    /// A scroll bar in the left list must never move or narrow either pane or
    /// trigger a layout feedback loop.
    func testTheScrollBarNeverMovesOrNarrowsTheContent() throws {
      func scrollViews(_ view: NSView) -> [NSScrollView] {
        (view as? NSScrollView).map { [$0] } ?? view.subviews.flatMap(scrollViews)
      }
      for list in [DistributionRegistry.all, DistributionFixtures.twelveEntries] {
        for style in [NSScroller.Style.legacy, .overlay] {
          for height in stride(from: CGFloat(580), through: 720, by: 20) {
            let label =
              "\(list.count) \(style == .legacy ? "permanent" : "automatic") at \(height)"
            let hosted = host(CGSize(width: 840, height: height), list, flavour: .aurora)
            defer { hosted.window.close() }
            let scrolls = scrollViews(hosted.view)
            XCTAssertFalse(scrolls.isEmpty, label)
            let beforeChoices = try XCTUnwrap(hosted.latestFrames["choices"], label)
            let beforeDesktops = try XCTUnwrap(hosted.latestFrames["desktop-list"], label)
            for scroll in scrolls { scroll.scrollerStyle = style }
            for _ in 0..<5 {
              hosted.view.layoutSubtreeIfNeeded()
              RunLoop.main.run(until: Date().addingTimeInterval(0.01))
            }
            let afterChoices = try XCTUnwrap(hosted.latestFrames["choices"], label)
            let afterDesktops = try XCTUnwrap(hosted.latestFrames["desktop-list"], label)
            XCTAssertEqual(afterChoices.width, 840 - 2 * 40, accuracy: 0.5, label)
            XCTAssertEqual(afterChoices.minX, 40, accuracy: 0.5, label)
            XCTAssertEqual(afterChoices.width, beforeChoices.width, accuracy: 0.5, label)
            XCTAssertEqual(afterDesktops.width, beforeDesktops.width, accuracy: 0.5, label)
          }
        }
      }
    }

    func testTheLinkRowSitsAtTheEndOfTheList() throws {
      let list = DistributionRegistry.all
      let listed = AuroraWelcomeView.listDistributions(list, in: .aurora)
      XCTAssertEqual(listed.map(\.id), ["fedora", "arch", "nixos", "debian", "ubuntu"])
      for size in [Self.sizes[0], Self.sizes[1]] {
        for selection in [AuroraDistribution.fedora, .omarchy] {
          let hosted = host(
            size, list, selection: AuroraInstallationSelection(distribution: selection),
            flavour: .aurora)
          defer { hosted.window.close() }
          XCTAssertNil(hosted.frames["hero"], "\(size)")
          let rows = try (0...listed.count).map { try XCTUnwrap(hosted.frames["tile-\($0)"]) }
          XCTAssertNil(hosted.frames["tile-\(listed.count + 1)"], "\(size)")
          for row in rows {
            XCTAssertEqual(row.width, rows[0].width, accuracy: 1, "\(size)")
            XCTAssertEqual(row.height, rows[0].height, accuracy: 1, "\(size)")
          }
          let title = try XCTUnwrap(hosted.frames["tile-title-\(listed.count)"])
          XCTAssertTrue(rows[listed.count].insetBy(dx: -0.5, dy: -0.5).contains(title), "\(size)")
        }
      }
    }

    func testOtherDistributionsOmitsFeaturedHero() throws {
      let withOmarchy: [DistributionDescriptor] = [.omarchy, .fedora, .arch, .nixos]
      let listed = AuroraWelcomeView.listDistributions(withOmarchy, in: .featuringOmarchy)
      XCTAssertEqual(listed.map(\.id), ["fedora", "arch", "nixos"])

      let hosted = host(
        Self.sizes[1], withOmarchy, selection: AuroraInstallationSelection(.fedora),
        flavour: .featuringOmarchy)
      defer { hosted.window.close() }
      for index in listed.indices {
        XCTAssertNotNil(hosted.frames["tile-\(index)"])
      }
      XCTAssertNil(hosted.frames["tile-3"], "Omarchy omitted from Other distributions")
    }

    func testEveryRowTitleFitsInsideItsRow() throws {
      for size in Self.sizes {
        for list in [DistributionRegistry.all, DistributionFixtures.twelveEntries] {
          let listed = AuroraWelcomeView.listDistributions(list, in: .aurora)
          let totalRows = listed.count + InstallerFlavour.aurora.externalTargets.count
          let hosted = host(size, list)
          defer { hosted.window.close() }
          for index in 0..<totalRows {
            let row = try XCTUnwrap(hosted.frames["tile-\(index)"])
            let title = try XCTUnwrap(hosted.frames["tile-title-\(index)"])
            XCTAssertTrue(
              row.insetBy(dx: -0.5, dy: -0.5).contains(title),
              "row \(index) title \(title) outside \(row) at \(size)")
          }
        }
      }
    }

    func testNoticeAndContinueStayInTheWindow() throws {
      for size in Self.sizes {
        for list in [DistributionRegistry.all, DistributionFixtures.twelveEntries] {
          for distribution in [list.first!, list.last!] {
            let hosted = host(size, list, selection: AuroraInstallationSelection(distribution))
            defer { hosted.window.close() }
            let label = "\(distribution.id) of \(list.count) at \(size)"
            let continueButton = try XCTUnwrap(hosted.frames["continue"], label)
            let notice = try XCTUnwrap(hosted.frames["notice"], label)
            let footer = try XCTUnwrap(hosted.frames["page-footer"], label)
            let content = try XCTUnwrap(hosted.frames["page-content"], label)
            XCTAssertGreaterThanOrEqual(continueButton.height, 28, label)
            XCTAssertTrue(hosted.bounds.contains(continueButton), "\(label): \(continueButton)")
            XCTAssertTrue(hosted.bounds.contains(notice), "\(label): \(notice)")
            XCTAssertTrue(hosted.bounds.contains(footer), "\(label): \(footer)")
            XCTAssertTrue(footer.insetBy(dx: -0.5, dy: -0.5).contains(notice), label)
            XCTAssertTrue(footer.insetBy(dx: -0.5, dy: -0.5).contains(continueButton), label)
            XCTAssertLessThanOrEqual(content.maxY, footer.minY + 0.5, label)
            XCTAssertLessThanOrEqual(notice.maxX, continueButton.minX, label)
          }
        }
      }
    }

    func testTheNoBuildLineStaysInTheFooter() throws {
      for size in [Self.sizes[0], Self.sizes[1]] {
        for distribution in DistributionFixtures.fourEntries {
          let plain = host(
            size, DistributionFixtures.fourEntries,
            selection: AuroraInstallationSelection(distribution))
          defer { plain.window.close() }
          let hosted = Hosted(
            size: size, distributions: DistributionFixtures.fourEntries,
            selection: AuroraInstallationSelection(distribution), flavour: .aurora,
            channel: .edge, availability: .notPublished)
          defer { hosted.window.close() }
          let label = "\(distribution.id) at \(size)"
          let notice = try XCTUnwrap(hosted.frames["notice"], label)
          let footer = try XCTUnwrap(hosted.frames["page-footer"], label)
          let content = try XCTUnwrap(hosted.frames["page-content"], label)
          let button = try XCTUnwrap(hosted.frames["continue"], label)
          XCTAssertGreaterThan(
            notice.height, try XCTUnwrap(plain.frames["notice"], label).height, label)
          XCTAssertTrue(hosted.bounds.contains(footer), "\(label): \(footer)")
          XCTAssertTrue(footer.insetBy(dx: -0.5, dy: -0.5).contains(notice), label)
          XCTAssertLessThanOrEqual(notice.maxX, button.minX, label)
          XCTAssertLessThanOrEqual(content.maxY, footer.minY + 0.5, label)
        }
      }
    }

    func testLargestTextFitsMinimumWindowWithoutFooterCollision() throws {
      let hosted = host(
        Self.sizes[0], DistributionRegistry.all,
        selection: AuroraInstallationSelection(distribution: .fedora, desktop: .gnome),
        flavour: .aurora, dynamicTypeSize: .accessibility2)
      defer { hosted.window.close() }
      let content = try XCTUnwrap(hosted.frames["page-content"])
      let footer = try XCTUnwrap(hosted.frames["page-footer"])
      let continueButton = try XCTUnwrap(hosted.frames["continue"])
      let distList = try XCTUnwrap(hosted.frames["distribution-list"])
      let deskList = try XCTUnwrap(hosted.frames["desktop-list"])
      XCTAssertTrue(hosted.bounds.contains(footer))
      XCTAssertTrue(hosted.bounds.contains(continueButton))
      XCTAssertLessThanOrEqual(content.maxY, footer.minY + 0.5)
      XCTAssertLessThanOrEqual(distList.maxY, footer.minY + 0.5)
      XCTAssertLessThanOrEqual(deskList.maxY, footer.minY + 0.5)
    }

    func testTheHeroFillsTheRoomAboveTheFooter() throws {
      for size in [Self.sizes[0], Self.sizes[1], CGSize(width: 1280, height: 1000)] {
        let hosted = host(
          size, [.fedora, .arch, .nixos, .debian, .omarchy],
          selection: AuroraInstallationSelection(.omarchy), flavour: .featuringOmarchy)
        defer { hosted.window.close() }
        let label = "\(size)"
        let hero = try XCTUnwrap(hosted.frames["hero"], label)
        let card = try XCTUnwrap(hosted.frames["hero-card"], label)
        let content = try XCTUnwrap(hosted.frames["page-content"], label)
        let footer = try XCTUnwrap(hosted.frames["page-footer"], label)
        XCTAssertNil(hosted.frames["choices"], label)
        XCTAssertLessThanOrEqual(hero.maxY, footer.minY + 0.5, label)
        XCTAssertGreaterThanOrEqual(card.height, Layout.heroMinHeight, label)
        XCTAssertLessThanOrEqual(card.height, Layout.heroMaxHeight + 0.5, label)
        if card.height < Layout.heroMaxHeight - 0.5 {
          XCTAssertLessThanOrEqual(footer.minY - hero.maxY, Space.l + 1, label)
        } else {
          XCTAssertEqual(
            hero.minY - content.minY, content.maxY - hero.maxY, accuracy: 1, label)
        }
      }
    }

    func testASingleTargetFlavourNeverShowsAList() throws {
      for size in [Self.sizes[0], Self.sizes[1]] {
        for list in [DistributionFixtures.fourEntries, DistributionRegistry.all] {
          let hosted = host(
            size, list, selection: AuroraInstallationSelection(.fedora), flavour: .omarchy)
          defer { hosted.window.close() }
          let label = "\(list.count) at \(size)"
          XCTAssertNil(hosted.frames["choices"], label)
          XCTAssertNil(hosted.frames["hero"], label)
          XCTAssertNil(hosted.frames["tile-0"], label)
          XCTAssertNil(hosted.frames["notice"], label)
        }
      }
      XCTAssertEqual(
        AuroraWelcomeView.shown(DistributionFixtures.twelveEntries, in: .omarchy).map(\.targetID),
        ["omarchy"])
      XCTAssertEqual(
        AuroraWelcomeView.shown(DistributionFixtures.fourEntries, in: .omarchy).map(\.targetID),
        ["omarchy"])
    }

    func testDesktopPicturesGrowWithWindowAndKeepNativeRatio() throws {
      var smallPictureWidth: CGFloat = 0
      var largePictureWidth: CGFloat = 0
      for size in Self.sizes {
        let hosted = host(size, DistributionRegistry.all)
        defer { hosted.window.close() }
        let kdePicture = try XCTUnwrap(hosted.frames["desktop-picture-kde"])
        let gnomePicture = try XCTUnwrap(hosted.frames["desktop-picture-gnome"])
        XCTAssertEqual(kdePicture.width, gnomePicture.width, accuracy: 1.0, "\(size)")
        if size == Self.sizes[0] { smallPictureWidth = kdePicture.width }
        if size == Self.sizes[2] { largePictureWidth = kdePicture.width }
      }
      XCTAssertGreaterThan(largePictureWidth, smallPictureWidth)
    }

    func testATestOnlyRegistryRendersWithoutViewChanges() throws {
      let list = DistributionFixtures.registry
      let steamOS = DistributionFixtures.steamOS
      let omarchyNext = DistributionFixtures.omarchyNext
      for size in [Self.sizes[0], Self.sizes[1]] {
        let hosted = host(size, list, selection: AuroraInstallationSelection(steamOS))
        defer { hosted.window.close() }
        let rows = try list.indices.map { try XCTUnwrap(hosted.frames["tile-\($0)"]) }
        XCTAssertEqual(Set(rows.map { $0.size.width.rounded() }).count, 1, "\(size)")
        XCTAssertNotNil(hosted.frames["desktop-gamemode"], "\(size): Game Mode row")
        XCTAssertNotNil(hosted.frames["notice"], "\(size)")

        let next = host(size, list, selection: AuroraInstallationSelection(omarchyNext))
        defer { next.window.close() }
        let cards = try ["hyprland", "niri"].map {
          try XCTUnwrap(next.frames["desktop-\($0)"], "\($0) at \(size)")
        }
        XCTAssertEqual(cards[0].width, cards[1].width, accuracy: 0.5, "\(size)")
        XCTAssertEqual(cards[0].height, cards[1].height, accuracy: 0.5, "\(size)")
      }
      var selection = AuroraInstallationSelection(steamOS)
      XCTAssertEqual(selection.profileID, "steamos-gamemode")
      selection.select(omarchyNext)
      XCTAssertEqual(selection.profileID, "omarchynext-hyprland")
      selection.desktop = AuroraDesktop(id: "niri")
      selection.select(.fedora)
      XCTAssertEqual(selection.profileID, "fedora-gnome")
      XCTAssertEqual(omarchyNext.profileIDs, ["omarchynext-hyprland", "omarchynext-niri"])
      XCTAssertEqual(
        AuroraWelcomeView.notice(for: omarchyNext).runs.compactMap(\.link),
        [URL(string: "https://omarchy.org/")!])
      XCTAssertEqual(AuroraWelcomeView.tileAccessibilityLabel(for: steamOS), "SteamOS")
      XCTAssertEqual(AuroraWelcomeView.tileAccessibilityValue(for: steamOS), "SteamOS for Aurora")
      XCTAssertFalse(DistributionRegistry.all.contains(steamOS))
      XCTAssertFalse(AuroraInstallationSelection.allProfileIDs.contains("steamos-gamemode"))
      XCTAssertThrowsError(
        try AuroraInstallationSelection(steamOS).requireMatchingProfile("steamos-gamemode"))
    }
  }
#endif
