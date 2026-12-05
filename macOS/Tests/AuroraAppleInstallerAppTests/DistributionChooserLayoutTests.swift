#if os(macOS)
  import AppKit
  import AuroraAppleInstallerTrustCore
  import SwiftUI
  import XCTest
  @testable import AuroraAppleInstallerApp

  @MainActor
  final class DistributionChooserLayoutTests: XCTestCase {
    private typealias Layout = DistributionChooserLayout

    /// The window's minimum and default content sizes.
    private static let sizes = [CGSize(width: 800, height: 580), CGSize(width: 840, height: 680)]
    /// Today's four, plus Omarchy, plus repeats to stand in for SteamOS and
    /// later distributions. Repeats share a name, which is all layout needs.
    private static let lists: [[AuroraDistribution]] = [
      [.fedora, .arch, .nixos, .debian],
      [.fedora, .arch, .nixos, .debian, .omarchy],
      [.fedora, .arch, .nixos, .debian, .omarchy, .fedora, .arch, .nixos],
    ]

    @MainActor private final class Hosted {
      let window: NSWindow
      let view: NSView
      var frames: [String: CGRect] = [:]
      var bounds: CGRect { view.bounds }

      init(
        size: CGSize, distributions: [AuroraDistribution], selection: AuroraInstallationSelection
      ) {
        window = NSWindow(
          contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless],
          backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
        let box = FrameBox()
        let hosting = NSHostingView(
          rootView: AuroraWelcomeView(
            selection: .constant(selection), device: .simulation,
            distributions: distributions, onContinue: {},
            onLayoutFrame: { id, frame in box.frames[id] = frame }
          )
          .environment(\.colorScheme, .light))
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
      _ size: CGSize, _ distributions: [AuroraDistribution],
      selection: AuroraInstallationSelection = AuroraInstallationSelection()
    ) -> Hosted {
      Hosted(size: size, distributions: distributions, selection: selection)
    }

    func testTilesAreEqualFixedSizeAndWrapFourToARow() throws {
      for size in Self.sizes {
        for list in Self.lists {
          let hosted = host(size, list)
          defer { hosted.window.close() }
          let label = "\(list.count) at \(size)"
          let tiles = try list.indices.map {
            try XCTUnwrap(hosted.frames["tile-\($0)"], "\(label): tile \($0) not laid out")
          }
          for tile in tiles {
            XCTAssertEqual(tile.width, Layout.tileWidth, accuracy: 0.5, label)
            XCTAssertEqual(tile.height, Layout.tileHeight, accuracy: 0.5, label)
          }
          // Row by row: four across, the rest on the next row, left-aligned.
          let rows = Dictionary(grouping: tiles.indices) { $0 / Layout.tilesPerRow }
          XCTAssertEqual(rows.count, (list.count + Layout.tilesPerRow - 1) / Layout.tilesPerRow)
          for (_, row) in rows {
            let tops = Set(row.map { tiles[$0].minY.rounded() })
            XCTAssertEqual(tops.count, 1, "\(label): a row's tiles share their top")
          }
          if tiles.count > Layout.tilesPerRow {
            XCTAssertEqual(tiles[0].minX, tiles[Layout.tilesPerRow].minX, accuracy: 0.5, label)
          }
          // Four tiles fill the column but never pass the window's edge.
          XCTAssertLessThanOrEqual(tiles[min(3, tiles.count - 1)].maxX, size.width, label)
        }
      }
    }

    func testEveryTileTitleFitsItsTileWithoutTruncation() throws {
      // Body text in the medium weight, as InstallerTheme.label sets it.
      let font = NSFont.systemFont(ofSize: NSFont.systemFontSize, weight: .medium)
      for distribution in AuroraDistribution.allCases {
        let width = (distribution.shortTitle as NSString).size(withAttributes: [.font: font]).width
        XCTAssertLessThanOrEqual(width, Layout.tileTextWidth, distribution.shortTitle)
      }
      for size in Self.sizes {
        let list = Self.lists[2]
        let hosted = host(size, list)
        defer { hosted.window.close() }
        for index in list.indices {
          let tile = try XCTUnwrap(hosted.frames["tile-\(index)"])
          // The title is laid out at its ideal width, so it can only fit or
          // overflow the tile, never be cut short.
          let title = try XCTUnwrap(hosted.frames["tile-title-\(index)"])
          XCTAssertTrue(
            tile.insetBy(dx: Space.s - 0.5, dy: 0).contains(title),
            "\(list[index].shortTitle) \(title) outside \(tile) at \(size)")
        }
      }
    }

    func testNoticeAndContinueStayInTheWindow() throws {
      for size in Self.sizes {
        for list in Self.lists {
          for distribution in Set(list) {
            let hosted = host(
              size, list, selection: AuroraInstallationSelection(distribution: distribution))
            defer { hosted.window.close() }
            let label = "\(distribution) of \(list.count) at \(size)"
            let continueButton = try XCTUnwrap(hosted.frames["continue"], label)
            let notice = try XCTUnwrap(hosted.frames["notice"], label)
            let choices = try XCTUnwrap(hosted.frames["choices"], label)
            XCTAssertGreaterThanOrEqual(continueButton.height, 28, label)
            XCTAssertTrue(hosted.bounds.contains(continueButton), "\(label): \(continueButton)")
            XCTAssertTrue(hosted.bounds.contains(notice), "\(label): \(notice)")
            XCTAssertLessThanOrEqual(choices.maxY, notice.minY + 0.5, label)
            XCTAssertLessThanOrEqual(notice.maxY, continueButton.minY, label)
          }
        }
      }
    }

    func testTheNoticeFollowsTheChoicesWhenTheyFit() throws {
      // At the default size four distributions need no scrolling, and the
      // notice sits right under the desktops with no blank band between.
      let hosted = host(Self.sizes[1], Self.lists[0])
      defer { hosted.window.close() }
      let choices = try XCTUnwrap(hosted.frames["choices"])
      let notice = try XCTUnwrap(hosted.frames["notice"])
      let lastDesktop = try XCTUnwrap(hosted.frames["desktop-minimal"])
      XCTAssertLessThanOrEqual(lastDesktop.maxY, choices.maxY, "the desktops are not cut off")
      XCTAssertLessThanOrEqual(notice.minY - lastDesktop.maxY, Space.xl + 0.5)
    }

    func testOneDesktopIsARowNotALoneCard() throws {
      let hosted = host(
        Self.sizes[0], Self.lists[1], selection: AuroraInstallationSelection(distribution: .omarchy)
      )
      defer { hosted.window.close() }
      let row = try XCTUnwrap(hosted.frames["desktop-only"])
      XCTAssertLessThan(row.height, Layout.tileHeight)
      XCTAssertNil(hosted.frames["desktop-hyprland"])
    }

    func testDesktopCardsShareOneSize() throws {
      for size in Self.sizes {
        let hosted = host(size, Self.lists[0])
        defer { hosted.window.close() }
        let cards = try AuroraDistribution.fedora.availableDesktops.map {
          try XCTUnwrap(hosted.frames["desktop-\($0.rawValue)"], "\($0) at \(size)")
        }
        for card in cards {
          XCTAssertEqual(card.size.width, cards[0].size.width, accuracy: 0.5)
          XCTAssertEqual(card.size.height, cards[0].size.height, accuracy: 0.5)
        }
      }
    }
  }
#endif
