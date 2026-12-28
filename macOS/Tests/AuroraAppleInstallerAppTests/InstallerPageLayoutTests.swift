#if os(macOS)
  import AppKit
  import AuroraAppleInstallerTrustCore
  import AuroraInstallerUXCore
  import SwiftUI
  import XCTest
  @testable import AuroraAppleInstallerApp

  @MainActor
  final class InstallerPageLayoutTests: XCTestCase {
    private func containsPageScroll(_ view: NSView) -> Bool {
      view is NSScrollView || view.subviews.contains(where: containsPageScroll)
    }

    func testInstallerPageHasNoScrollContainerAtBothSupportedHeights() {
      for height: CGFloat in [580, 680] {
        let root = InstallerPageLayout {
          InstallerMasthead(device: .simulation)
        } content: {
          VStack(spacing: 20) {
            Text("Choose space for Aurora")
            DiskBar(
              macOSBytes: 272_000_000_000, auroraBytes: 128_000_000_000,
              unallocatedBytes: 48_000_000_000, otherAllocatedBytes: 64_000_000_000)
          }
        } actions: {
          Button("Install Aurora", action: {})
        }
        let view = NSHostingView(rootView: root)
        view.frame = CGRect(x: 0, y: 0, width: 840, height: height)
        view.layoutSubtreeIfNeeded()
        XCTAssertFalse(containsPageScroll(view))
      }
    }

    /// Frames read from GeometryReader during layout, in the page's space.
    @MainActor final class Frames {
      var values: [String: CGRect] = [:]
      func record(_ name: String, _ frame: CGRect) { values[name] = frame }
      subscript(_ name: String) -> CGRect { values[name] ?? .null }
    }

    private func laidOut<V: View>(_ root: V, width: CGFloat, height: CGFloat) -> NSHostingView<V> {
      let view = NSHostingView(rootView: root)
      let window = NSWindow(
        contentRect: CGRect(x: 0, y: 0, width: width, height: height), styleMask: [.borderless],
        backing: .buffered, defer: false)
      window.contentView = view
      view.frame = CGRect(x: 0, y: 0, width: width, height: height)
      view.layoutSubtreeIfNeeded()
      return view
    }

    private func size<V: View>(_ root: V) -> CGSize {
      NSHostingView(rootView: root).fittingSize
    }

    /// Developer mode's badge sits inline beside the channel pill on the
    /// masthead's single row without wrapping or colliding with content below.
    func testDeveloperModeBadgeSitsUnderTheTitleAtEveryTitleLength() {
      let column = InstallerPageLayout<EmptyView, EmptyView, EmptyView>.columnWidth
      let badge = size(DeveloperModeBadge(onTurnOff: {}).fixedSize())
      XCTAssertLessThan(badge.width, column)
      for distribution in AuroraDistribution.allCases {
        for channel: ReleaseChannel? in [nil, .testing] {
          let plain = size(
            InstallerMasthead(distribution: distribution, device: .simulation, channel: channel)
              .frame(width: column))
          let badged = size(
            InstallerMasthead(distribution: distribution, device: .simulation, channel: channel)
              .environment(\.developerModeTurnOff, {})
              .frame(width: column))
          XCTAssertEqual(badged.height, plain.height, accuracy: 2, "\(distribution.title)")

          let frames = Frames()
          let page = InstallerPageLayout {
            InstallerMasthead(distribution: distribution, device: .simulation, channel: channel)
              .background(
                GeometryReader { proxy in
                  let _ = frames.record("masthead", proxy.frame(in: .named("page")))
                  Color.clear
                })
          } content: {
            Text("Choose space for Aurora").font(InstallerTheme.title)
              .background(
                GeometryReader { proxy in
                  let _ = frames.record("content", proxy.frame(in: .named("page")))
                  Color.clear
                })
          } actions: {
            Button("Install Aurora", action: {})
          }
          .environment(\.developerModeTurnOff, {})
          .coordinateSpace(.named("page"))
          _ = laidOut(page, width: 800, height: 580)
          XCTAssertEqual(frames["masthead"].height, badged.height, accuracy: 1)
          XCTAssertGreaterThanOrEqual(
            frames["content"].minY, frames["masthead"].maxY, "\(distribution.title)")
        }
      }
    }

    /// A failure is one group in the middle of the page: as much room above
    /// it as below, and its actions in one row, at the smallest,
    /// default and a large window.
    func testAFailurePageIsCentredWithItsButtonUnderTheText() {
      let failure = FailureDisplay(
        headline: PlainLanguage.stubOverrideRefusedHeadline,
        plainDetail:
          "macOS stub 27.2 is not one this Mac’s policy knows. Choose one of: macOS 13.5 (22G74). The disk wasn’t changed.",
        technicalDetail: "stub-override: unknown", remedy: PlainLanguage.stubOverrideRefusedRemedy)
      XCTAssertEqual(OnePageInstallerView.contentAlignment(for: .failed(failure)), .center)
      XCTAssertTrue(OnePageInstallerView.showsActionsInline(for: .failed(failure)))
      for (width, height): (CGFloat, CGFloat) in [(800, 580), (840, 680), (1200, 900)] {
        let frames = Frames()
        let page = InstallerPageLayout(showsFooter: false, contentAlignment: .center) {
          InstallerMasthead(distribution: .debian, device: .simulation)
            .background(
              GeometryReader { proxy in
                let _ = frames.record("masthead", proxy.frame(in: .named("page")))
                Color.clear
              })
        } content: {
          InstallerMessage(
            symbol: "xmark.octagon.fill", tint: InstallerTheme.danger,
            headline: failure.headline, lines: PlainLanguage.messageLines(failure.plainDetail),
            remedy: PlainLanguage.messageLines(failure.remedy ?? ""),
            technical: failure.technicalDetail
          ) {
            EmptyView()
          } actions: {
            Button("Choose a system", action: {}).auroraSecondaryButton()
              .background(
                GeometryReader { proxy in
                  let _ = frames.record("choose", proxy.frame(in: .named("page")))
                  Color.clear
                })
            Button(PlainLanguage.checkAgain, action: {}).auroraSecondaryButton()
              .background(
                GeometryReader { proxy in
                  let _ = frames.record("button", proxy.frame(in: .named("page")))
                  Color.clear
                })
          }
          .background(
            GeometryReader { proxy in
              let _ = frames.record("message", proxy.frame(in: .named("page")))
              Color.clear
            })
        } actions: {
          EmptyView()
        }
        .coordinateSpace(.named("page"))
        _ = laidOut(page, width: width, height: height)
        let message = frames["message"]
        let above = message.minY - frames["masthead"].maxY
        let below = height - message.maxY
        XCTAssertEqual(above, below, accuracy: Space.xl, "\(width)x\(height)")
        let choose = frames["choose"]
        let check = frames["button"]
        let details = size(Button("Details…", action: {}).auroraSecondaryButton())
        XCTAssertEqual(choose.midY, check.midY, accuracy: 1)
        XCTAssertEqual(choose.height, details.height, accuracy: 1)
        XCTAssertEqual(check.height, details.height, accuracy: 1)
        XCTAssertEqual(check.minX - choose.maxX, Space.m, accuracy: 1)
        // The row is centred. Its leading control must take up exactly
        // as much space as the full-size Details button plus one gap.
        let leadingEdge = message.midX * 2 - check.maxX
        XCTAssertEqual(choose.minX - leadingEdge, details.width + Space.m, accuracy: 2)
        XCTAssertGreaterThanOrEqual(leadingEdge, message.minX)
        XCTAssertLessThanOrEqual(check.maxX, message.maxX)
      }
    }

    func testRecoveryMessageScrollsToItsButtonsOnlyWhenTall() throws {
      func scrollView(_ root: NSView) -> NSScrollView? {
        if let scroll = root as? NSScrollView { return scroll }
        for child in root.subviews {
          if let scroll = scrollView(child) { return scroll }
        }
        return nil
      }
      for recovery in [false, true] {
        for tall in [false, true] {
          let page = InstallerPage(
            header: InstallerPageHeader(device: .simulation), centersContent: true
          ) {
            InstallerMessage(
              symbol: "xmark.octagon.fill", headline: "The download stopped",
              lines: ["Check your internet connection."],
              remedy: ["Save the details before leaving Recovery."]
            ) {
              if tall {
                CautionCallout(text: PlainLanguage.unfinishedCanStartOver)
                CautionCallout(text: PlainLanguage.startOverFailed)
                // Force overflow independently of the system text size.
                Color.clear.frame(height: 480)
              }
            } actions: {
              Button("Details", action: {}).auroraSecondaryButton()
            }
            .scrollingInRecovery(recovery)
          } actions: {
            EmptyView()
          }
          let host = laidOut(page, width: 800, height: 580)
          let found = scrollView(host)
          guard recovery else {
            XCTAssertNil(found)
            continue
          }
          let scroll = try XCTUnwrap(found)
          scroll.scrollerStyle = .legacy
          host.layoutSubtreeIfNeeded()
          let document = try XCTUnwrap(scroll.documentView)
          let visible = scroll.documentVisibleRect
          let pageWidth = InstallerPage<EmptyView, EmptyView, EmptyView>.maxColumnWidth
          let margin = InstallerPage<EmptyView, EmptyView, EmptyView>.margin
          XCTAssertGreaterThanOrEqual(visible.width, min(pageWidth, 800 - 2 * margin) - 1)
          XCTAssertGreaterThan(visible.height, 0)
          if tall {
            XCTAssertGreaterThan(document.bounds.height, visible.height)
            let end = document.isFlipped ? document.bounds.maxY - 1 : document.bounds.minY
            let last = CGRect(x: document.bounds.midX, y: end, width: 1, height: 1)
            document.scrollToVisible(last)
            XCTAssertTrue(scroll.documentVisibleRect.intersects(last))
          } else {
            XCTAssertEqual(document.bounds.height, visible.height, accuracy: 1)
          }
        }
      }
    }

    func testRepeatedDetailsLeaveNoButtonOrEmptySpace() {
      let reason = "Start this installer from macOS on your Mac’s internal storage."
      let button = Button(PlainLanguage.checkAgain, action: {}).auroraSecondaryButton()
      let row = InstallerActionRow(technical: reason, visible: [reason]) { button }
      XCTAssertEqual(size(row), size(button))
    }

    /// Short pages sit in the middle with their buttons under them; pages
    /// with a disk layout or a list of steps keep reading from the top.
    func testShortPagesAreCentredAndLongPagesReadFromTheTop() {
      let failure = FailureDisplay(headline: "Couldn’t check this Mac", plainDetail: "Try again.")
      let done = CompletionDisplay(
        nextAction: .continueInstallation, headline: "Done", subheadline: "Quit the installer.",
        verified: [], handoff: nil)
      let installing = InstallerSessionPhase.installing(
        InstallProgressDisplay(
          phaseTitle: "Writing boot files…", stepIndex: 0, stepFractions: [0],
          stepLabels: ["Write"], feed: [], degraded: false, startedAt: Date()))
      for phase: InstallerSessionPhase in [
        .inspecting, installing, .unsupported(failure), .failed(failure), .done(done),
      ] {
        XCTAssertEqual(OnePageInstallerView.contentAlignment(for: phase), .center, "\(phase)")
      }
      for phase: InstallerSessionPhase in [.unsupported(failure), .failed(failure), .done(done)] {
        XCTAssertTrue(OnePageInstallerView.showsActionsInline(for: phase), "\(phase)")
      }
      XCTAssertFalse(OnePageInstallerView.showsActionsInline(for: installing))
      XCTAssertFalse(OnePageInstallerView.showsActionsInline(for: .inspecting))
    }

    func testSizePromptUsesAnExplicitApplyAndPreservesTheExactExistingSize() {
      var input = DiskSizeInput()
      let exact: UInt64 = 128_123_456_789
      input.begin(bytes: exact, minimum: 32_000_000_000, maximum: 192_000_000_000)
      XCTAssertEqual(input.text, "128")
      XCTAssertEqual(input.requestedBytes, exact)
      input.text = "193"
      XCTAssertNil(input.requestedBytes)
      XCTAssertNotNil(input.validationMessage)
      input.cancel()
      XCTAssertFalse(input.isEditing)
      XCTAssertEqual(input.text, "128")
    }
  }
#endif
