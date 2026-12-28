#if os(macOS) && DEBUG
  import AppKit
  import AuroraAppleInstallerTrustCore
  import SwiftUI
  import XCTest
  @testable import AuroraAppleInstallerApp

  /// Automated UI layout linter for the 4.3 F1 first page (SwiftUI counterpart
  /// of `layout-lint.py`): measures real hosted frames across 800x580, 840x680
  /// and 1080x760, with 4, 6, 9 and 12 entries, English and long text strings,
  /// in both light and dark appearances.
  ///
  /// Asserts:
  /// - Equal margins around desktop pictures (top == left == right within 1 pt
  ///   for side-by-side cards, top == left within 1 pt for horizontal rows).
  /// - Desktop screenshots keep their natural pixel aspect ratio (never
  ///   cropped or distorted).
  /// - Nothing is clipped or extends outside its card, pane or window.
  /// - Neighbours stay flush: side-by-side cards share top, width and height;
  ///   distribution rows share left edge, width and height; left and right
  ///   columns share top and bottom edges.
  /// - Desktop focus rings have >= 3 pt room inside the desktop scroll view.
  /// - Primary button foreground (`Continue`) meets WCAG AA on Aurora pink.
  @MainActor
  final class FirstPageLayoutLinterTests: XCTestCase {
    private static let tolerance: CGFloat = 1.0
    private static let sizes: [CGSize] = [
      CGSize(width: 800, height: 580),
      CGSize(width: 840, height: 680),
      CGSize(width: 1080, height: 760),
    ]

    /// Long-text fixture (German-length desktop and distribution labels) to
    /// verify zero overflow or clipping with longer strings.
    private static let longTextDistribution = DistributionDescriptor(
      distribution: AuroraDistribution(id: "long-text-lint"),
      title: "Aurora Long-Text Layout Verification Distribution",
      shortTitle: "Arch Linux ARM",
      desktops: [
        DesktopDescriptor(
          .kde, title: "KDE Plasma", blurb: "Vertraut und vielseitig anpassbar",
          screenshot: "KDE-Desktop", illustration: .panel),
        DesktopDescriptor(
          .gnome, title: "GNOME", blurb: "Aufgeräumt und klar gestaltet",
          screenshot: "GNOME-Desktop", illustration: .topBar),
        DesktopDescriptor(
          .minimal, title: "Minimal (Kommandozeile)",
          blurb: "Leichtgewichtige Shell, ohne Desktop", illustration: .shell),
      ],
      defaultDesktop: .gnome,
      noticeMarkdown:
        "Aurora Long-Text Layout Verification Distribution is a layout test fixture and is not "
        + "provided or endorsed by any upstream project.",
      availability: .developerOnly)

    @MainActor private final class FrameBox {
      var frames: [String: CGRect] = [:]
    }

    private func host(
      size: CGSize, distributions: [DistributionDescriptor],
      selection: AuroraInstallationSelection, dark: Bool
    ) -> (window: NSWindow, frames: [String: CGRect], bounds: CGRect) {
      let macOS = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      InstallerResources.debugDirectories = [
        macOS.appendingPathComponent("Resources"),
        macOS.appendingPathComponent("Design/Assets"),
      ]
      let window = NSWindow(
        contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless],
        backing: .buffered, defer: false)
      window.isReleasedWhenClosed = false
      let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
      window.appearance = appearance

      let box = FrameBox()
      let root = AuroraWelcomeView(
        selection: .constant(selection), device: .simulation, channel: .testing,
        distributions: distributions, onContinue: {},
        onLayoutFrame: { id, frame in box.frames[id] = frame }
      )
      .environment(\.colorScheme, dark ? .dark : .light)
      .environment(\.installerFlavour, .aurora)
      .frame(width: size.width, height: size.height)

      let hosting = NSHostingView(rootView: root)
      hosting.sizingOptions = []
      hosting.appearance = appearance
      hosting.frame = CGRect(origin: .zero, size: size)
      window.contentView = hosting
      for _ in 0..<10 {
        hosting.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.015))
      }
      return (window, box.frames, hosting.bounds)
    }

    private func naturalAspectRatio(for desktop: DesktopDescriptor) -> CGFloat {
      if let name = desktop.screenshot,
        let url = InstallerResources.png(name),
        let image = NSImage(contentsOf: url),
        image.size.height > 0
      {
        return image.size.width / image.size.height
      }
      return DistributionChooserLayout.style.desktopFrameAspectRatio
    }

    func testFirstPageLayoutLinterMatrix() throws {
      let entryLists: [(String, [DistributionDescriptor], AuroraInstallationSelection)] = [
        ("4-en", DistributionFixtures.fourEntries, AuroraInstallationSelection(.fedora)),
        ("6-en", DistributionRegistry.all, AuroraInstallationSelection(.fedora)),
        ("9-en", DistributionFixtures.nineEntries, AuroraInstallationSelection(.fedora)),
        ("12-en", DistributionFixtures.twelveEntries, AuroraInstallationSelection(.fedora)),
        (
          "6-long",
          [Self.longTextDistribution, .arch, .nixos, .debian, .ubuntu],
          AuroraInstallationSelection(Self.longTextDistribution)
        ),
      ]

      for (listName, list, selection) in entryLists {
        let selectedDescriptor =
          list.first { $0.distribution == selection.distribution } ?? .fedora
        let listed = AuroraWelcomeView.listDistributions(list, in: .aurora)
        let rowCount = listed.count + InstallerFlavour.aurora.externalTargets.count

        for size in Self.sizes {
          for dark in [false, true] {
            let ctx =
              "\(listName) \(dark ? "dark" : "light") \(Int(size.width))x\(Int(size.height))"
            let hosted = host(
              size: size, distributions: list, selection: selection, dark: dark)
            defer { hosted.window.close() }
            let frames = hosted.frames

            let choices = try XCTUnwrap(frames["choices"], ctx)
            let distList = try XCTUnwrap(frames["distribution-list"], ctx)
            let deskList = try XCTUnwrap(frames["desktop-list"], ctx)
            let deskScroll = try XCTUnwrap(frames["desktop-scroll"], ctx)
            let footer = try XCTUnwrap(frames["page-footer"], ctx)
            let content = try XCTUnwrap(frames["page-content"], ctx)
            let continueButton = try XCTUnwrap(frames["continue"], ctx)
            let notice = try XCTUnwrap(frames["notice"], ctx)

            // 1. Nothing outside window or behind footer.
            XCTAssertTrue(
              hosted.bounds.insetBy(dx: -Self.tolerance, dy: -Self.tolerance).contains(choices),
              "\(ctx): choices outside window")
            XCTAssertTrue(
              hosted.bounds.insetBy(dx: -Self.tolerance, dy: -Self.tolerance).contains(footer),
              "\(ctx): footer outside window")
            XCTAssertTrue(
              hosted.bounds.insetBy(dx: -Self.tolerance, dy: -Self.tolerance)
                .contains(continueButton),
              "\(ctx): continue outside window")
            XCTAssertTrue(
              hosted.bounds.insetBy(dx: -Self.tolerance, dy: -Self.tolerance).contains(notice),
              "\(ctx): notice outside window")
            XCTAssertLessThanOrEqual(content.maxY, footer.minY + Self.tolerance, ctx)
            XCTAssertLessThanOrEqual(notice.maxX, continueButton.minX + Self.tolerance, ctx)

            // 2. Distribution rows share left edge, width and height.
            let rows = try (0..<rowCount).map {
              try XCTUnwrap(frames["tile-\($0)"], "\(ctx): tile-\($0)")
            }
            for index in rows.indices {
              XCTAssertEqual(rows[index].minX, rows[0].minX, accuracy: Self.tolerance, ctx)
              XCTAssertEqual(rows[index].width, rows[0].width, accuracy: Self.tolerance, ctx)
              XCTAssertEqual(rows[index].height, rows[0].height, accuracy: Self.tolerance, ctx)
              let title = try XCTUnwrap(frames["tile-title-\(index)"], "\(ctx): title-\(index)")
              XCTAssertTrue(
                rows[index].insetBy(dx: -Self.tolerance, dy: -Self.tolerance).contains(title),
                "\(ctx): title-\(index) clipped outside row")
            }

            // 3. Side-by-side graphical cards + slim shell row checks.
            let kdeCard = try XCTUnwrap(frames["desktop-kde"], ctx)
            let gnomeCard = try XCTUnwrap(frames["desktop-gnome"], ctx)
            let minimalCard = try XCTUnwrap(frames["desktop-minimal"], ctx)

            // Neighbours in a row share top, height and width.
            XCTAssertEqual(kdeCard.minY, gnomeCard.minY, accuracy: Self.tolerance, ctx)
            XCTAssertEqual(kdeCard.height, gnomeCard.height, accuracy: Self.tolerance, ctx)
            XCTAssertEqual(kdeCard.width, gnomeCard.width, accuracy: Self.tolerance, ctx)

            // Columns share top and bottom edges flush.
            XCTAssertEqual(distList.minY, kdeCard.minY, accuracy: Self.tolerance, ctx)
            XCTAssertEqual(distList.maxY, minimalCard.maxY, accuracy: Self.tolerance, ctx)
            XCTAssertEqual(gnomeCard.maxX, choices.maxX, accuracy: Self.tolerance, ctx)
            XCTAssertEqual(minimalCard.maxX, choices.maxX, accuracy: Self.tolerance, ctx)
            XCTAssertEqual(minimalCard.minX, kdeCard.minX, accuracy: Self.tolerance, ctx)
            XCTAssertEqual(deskList.minY, distList.minY, accuracy: Self.tolerance, ctx)

            // 4. Every desktop picture has equal margins and native aspect ratio.
            for desktop in selectedDescriptor.desktops {
              let id = desktop.desktop.rawValue
              let card = try XCTUnwrap(frames["desktop-\(id)"], "\(ctx): card \(id)")
              let picture = try XCTUnwrap(frames["desktop-picture-\(id)"], "\(ctx): pic \(id)")
              let blurb = try XCTUnwrap(frames["desktop-blurb-\(id)"], "\(ctx): blurb \(id)")

              XCTAssertTrue(
                card.insetBy(dx: -Self.tolerance, dy: -Self.tolerance).contains(picture),
                "\(ctx): picture \(id) sticks out of card")
              XCTAssertTrue(
                card.insetBy(dx: -Self.tolerance, dy: -Self.tolerance).contains(blurb),
                "\(ctx): blurb \(id) sticks out of card")
              XCTAssertLessThanOrEqual(card.maxY, footer.minY + Self.tolerance, ctx)

              // Focus ring clearance on all four edges inside desktop-scroll.
              XCTAssertGreaterThanOrEqual(card.minX - deskScroll.minX, 3.0, "\(ctx): \(id) left")
              XCTAssertGreaterThanOrEqual(deskScroll.maxX - card.maxX, 3.0, "\(ctx): \(id) right")
              XCTAssertGreaterThanOrEqual(card.minY - deskScroll.minY, 3.0, "\(ctx): \(id) top")
              XCTAssertGreaterThanOrEqual(
                deskScroll.maxY - card.maxY, 3.0, "\(ctx): \(id) bottom")

              let topMargin = picture.minY - card.minY
              let leftMargin = picture.minX - card.minX
              let rightMargin = card.maxX - picture.maxX
              if desktop.illustration == .shell {
                // Horizontal shell row: capped at KDE/GNOME picture height,
                // symmetrically centred vertically, leading edge aligned.
                let bottomMargin = card.maxY - picture.maxY
                let kdePic = try XCTUnwrap(frames["desktop-picture-kde"], ctx)
                let gnomePic = try XCTUnwrap(frames["desktop-picture-gnome"], ctx)
                XCTAssertLessThanOrEqual(
                  picture.height, min(kdePic.height, gnomePic.height) + Self.tolerance,
                  "\(ctx): shell preview taller than graphical desktops (\(picture.height) > \(min(kdePic.height, gnomePic.height)))"
                )
                XCTAssertEqual(
                  leftMargin, DistributionChooserLayout.style.desktopCardPadding,
                  accuracy: Self.tolerance,
                  "\(ctx): shell left margin \(leftMargin) != \(DistributionChooserLayout.style.desktopCardPadding)"
                )
                XCTAssertEqual(
                  topMargin, bottomMargin, accuracy: Self.tolerance,
                  "\(ctx): shell vertical margins uneven top=\(topMargin) bottom=\(bottomMargin)")
                XCTAssertGreaterThanOrEqual(
                  topMargin, DistributionChooserLayout.style.desktopCardPadding - Self.tolerance,
                  "\(ctx): shell top margin \(topMargin) < padding")
              } else {
                // Vertical card: top, left and right margins match within 1 pt.
                let margins = [topMargin, leftMargin, rightMargin]
                XCTAssertLessThanOrEqual(
                  (margins.max() ?? 0) - (margins.min() ?? 0), Self.tolerance,
                  "\(ctx): uneven \(id) margins top=\(topMargin) left=\(leftMargin) right=\(rightMargin)"
                )
              }

              // Proportions unchanged (never cropped or distorted).
              let natural = naturalAspectRatio(for: desktop)
              let rendered = picture.width / max(picture.height, 1)
              XCTAssertEqual(
                natural / rendered, 1.0, accuracy: 0.02,
                "\(ctx): \(id) picture cropped or distorted (natural \(natural) vs rendered \(rendered))"
              )
            }

            // 5. No dead empty area inside graphical cards below their caption:
            //    empty space below the last content of a card must be at most
            //    its bottom margin plus 4 pt (fails on stretched cards).
            let bottomMarginLimit = DistributionChooserLayout.style.desktopCardPadding + 4.0
            let kdeBlurb = try XCTUnwrap(frames["desktop-blurb-kde"], ctx)
            let gnomeBlurb = try XCTUnwrap(frames["desktop-blurb-gnome"], ctx)
            let kdeBottomGap = kdeCard.maxY - kdeBlurb.maxY
            let gnomeBottomGap = gnomeCard.maxY - gnomeBlurb.maxY
            XCTAssertLessThanOrEqual(
              min(kdeBottomGap, gnomeBottomGap), bottomMarginLimit,
              "\(ctx): graphical row has empty band below caption (kde=\(kdeBottomGap) pt, gnome=\(gnomeBottomGap) pt > \(bottomMarginLimit) pt)"
            )
            if listName != "6-long" {
              XCTAssertLessThanOrEqual(
                kdeBottomGap, bottomMarginLimit,
                "\(ctx): kde card empty space below text \(kdeBottomGap) pt > \(bottomMarginLimit) pt"
              )
              XCTAssertLessThanOrEqual(
                gnomeBottomGap, bottomMarginLimit,
                "\(ctx): gnome card empty space below text \(gnomeBottomGap) pt > \(bottomMarginLimit) pt"
              )
            } else {
              XCTAssertLessThanOrEqual(
                max(kdeBottomGap, gnomeBottomGap),
                DistributionChooserLayout.style.desktopCardPadding + 20.0,
                "\(ctx): long-text graphical card bottom gap \(max(kdeBottomGap, gnomeBottomGap)) pt"
              )
            }
          }
        }
      }
    }

    func testContinueButtonContrastMeetsWCAGAAOnAuroraPink() {
      let pink = NSColor(hex: 0xFF4FA3)
      let chosen = InstallerPalette.accessibleForegroundColor(on: pink)
      let expectedDark = NSColor(hex: 0x190B16)
      let ratio = InstallerPalette.contrastRatio(chosen, pink)
      XCTAssertGreaterThanOrEqual(ratio, 4.5, "Continue on Aurora pink must meet WCAG AA")
      let chosenSRGB = chosen.usingColorSpace(.sRGB)!
      let expectedSRGB = expectedDark.usingColorSpace(.sRGB)!
      XCTAssertEqual(chosenSRGB.redComponent, expectedSRGB.redComponent, accuracy: 0.01)
      XCTAssertEqual(chosenSRGB.greenComponent, expectedSRGB.greenComponent, accuracy: 0.01)
      XCTAssertEqual(chosenSRGB.blueComponent, expectedSRGB.blueComponent, accuracy: 0.01)

      // Standard macOS accents (light and dark system blue) keep crisp white text.
      for macBlue in [NSColor(hex: 0x007AFF), NSColor(hex: 0x0A84FF)] {
        let onBlue = InstallerPalette.accessibleForegroundColor(on: macBlue)
        XCTAssertGreaterThan(onBlue.usingColorSpace(.sRGB)!.redComponent, 0.95)
      }

      // Dark accent (e.g. deep indigo) still receives crisp white text.
      let deepIndigo = NSColor(hex: 0x2240AB)
      let onDark = InstallerPalette.accessibleForegroundColor(on: deepIndigo)
      XCTAssertGreaterThanOrEqual(InstallerPalette.contrastRatio(onDark, deepIndigo), 4.5)
      XCTAssertGreaterThan(onDark.usingColorSpace(.sRGB)!.redComponent, 0.95)
    }

    func testFooterTrademarkNoticeMeetsWCAGAAContrastInLightAndDark() {
      for (name, palette) in [("aurora", InstallerPalette.aurora), ("omarchy", .omarchy)] {
        for appearanceName in [NSAppearance.Name.aqua, .darkAqua] {
          let appearance = NSAppearance(named: appearanceName)!
          var fg = palette.footerNoteText.nsColor
          var bg = palette.background.nsColor
          appearance.performAsCurrentDrawingAppearance {
            fg = palette.footerNoteText.nsColor.usingColorSpace(.sRGB) ?? fg
            bg = palette.background.nsColor.usingColorSpace(.sRGB) ?? bg
          }
          let ratio = InstallerPalette.contrastRatio(fg, bg)
          XCTAssertGreaterThanOrEqual(
            ratio, 4.5,
            "\(name) \(appearanceName.rawValue) footer trademark text contrast \(ratio) < 4.5")
        }
      }
    }
  }
#endif
