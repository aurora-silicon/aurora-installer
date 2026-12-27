#if DEBUG
  import AuroraAppleInstallerTrustCore
  import AuroraInstallerUXCore
  import SwiftUI

  /// Debug-only invented distributions (no foreign logos) for previewing 4, 6,
  /// 9 and 12 entries in the F1 chooser without leaking into release builds.
  enum ChooserPreviewFixtures {
    static let kestrel = DistributionDescriptor(
      distribution: AuroraDistribution(id: "kestrel-preview"),
      title: "Aurora Kestrel",
      shortTitle: "Kestrel",
      desktops: [
        DesktopDescriptor(
          AuroraDesktop(id: "kestrel-desktop"),
          title: "Kestrel",
          blurb: "Single-desktop system",
          illustration: .panel)
      ],
      noticeMarkdown: "Aurora Kestrel is a preview entry for layout review.",
      availability: .developerOnly)

    static let extraEntries: [DistributionDescriptor] = [
      DistributionDescriptor(
        distribution: AuroraDistribution(id: "solstice-preview"),
        title: "Aurora Solstice",
        shortTitle: "Solstice",
        desktops: [.kde, .gnome, .minimal],
        noticeMarkdown: "Aurora Solstice is a preview entry for layout review.",
        availability: .developerOnly),
      DistributionDescriptor(
        distribution: AuroraDistribution(id: "northstar-preview"),
        title: "Aurora Northstar",
        shortTitle: "Northstar",
        desktops: [.gnome, .minimal],
        noticeMarkdown: "Aurora Northstar is a preview entry for layout review.",
        availability: .developerOnly),
      DistributionDescriptor(
        distribution: AuroraDistribution(id: "cascade-preview"),
        title: "Aurora Cascade",
        shortTitle: "Cascade",
        desktops: [.kde, .minimal],
        noticeMarkdown: "Aurora Cascade is a preview entry for layout review.",
        availability: .developerOnly),
      DistributionDescriptor(
        distribution: AuroraDistribution(id: "boreal-preview"),
        title: "Aurora Boreal",
        shortTitle: "Boreal",
        desktops: [.kde, .gnome, .minimal],
        noticeMarkdown: "Aurora Boreal is a preview entry for layout review.",
        availability: .developerOnly),
      kestrel,
      DistributionDescriptor(
        distribution: AuroraDistribution(id: "tundra-preview"),
        title: "Aurora Tundra",
        shortTitle: "Tundra",
        desktops: [.gnome],
        noticeMarkdown: "Aurora Tundra is a preview entry for layout review.",
        availability: .developerOnly),
    ]

    /// Four total entries (3 installable + Omarchy link).
    static var fourEntries: [DistributionDescriptor] {
      Array(InstallerFlavour.aurora.offered(from: DistributionRegistry.installable).prefix(3))
    }

    /// Nine total entries (5 installable + 3 invented + Omarchy link).
    static var nineEntries: [DistributionDescriptor] {
      InstallerFlavour.aurora.offered(from: DistributionRegistry.installable)
        + Array(extraEntries.prefix(3))
    }

    /// Twelve total entries (5 installable + 6 invented + Omarchy link).
    static var twelveEntries: [DistributionDescriptor] {
      InstallerFlavour.aurora.offered(from: DistributionRegistry.installable) + extraEntries
    }
  }

  /// Component render fixtures only. This view creates no installer environment,
  /// credentials, helper connection, downloads or disk operations.
  struct InstallerVisualPreview: View {
    let screen: String
    @State private var allocation: UInt64 = 128_000_000_000

    private var plan: PlanDisplay {
      let source: PlanAllocationSource =
        screen == "allocation-other"
        ? .otherContainerResize
        : (screen == "allocation-free" ? .freeExtent : .macOSResize)
      let macOS: UInt64 = source == .macOSResize ? 400_000_000_000 : 256_000_000_000
      let other: UInt64 = source == .otherContainerResize ? 208_000_000_000 : 64_000_000_000
      // A free extent is fixed: Aurora takes all of it, with nothing to drag.
      let free: UInt64 = 192_000_000_000
      return PlanDisplay(
        diskTotalBytes: 512_000_000_000, auroraBytes: source == .freeExtent ? free : allocation,
        bindingDigest: String(repeating: "a", count: 64), isResizable: source != .freeExtent,
        minimumBytes: source == .freeExtent ? free : 32_000_000_000,
        maximumBytes: source == .otherContainerResize ? 160_000_000_000 : free,
        targetDescription: source == .otherContainerResize
          ? "Internal storage · Resize Work"
          : (source == .freeExtent
            ? "Internal storage · Use free space" : "Internal storage · Resize macOS"),
        fixedMacOSBytes: source == .macOSResize ? nil : macOS,
        allocationSource: source, baselineMacOSBytes: macOS, otherAllocatedBytes: other)
    }

    var body: some View {
      Group {
        if screen == "chooser" {
          AuroraWelcomeView(
            selection: .constant(AuroraInstallationSelection()), device: .simulation, onContinue: {}
          )
        } else if screen == "chooser-12" {
          AuroraWelcomeView(
            selection: .constant(AuroraInstallationSelection()), device: .simulation,
            distributions: ChooserPreviewFixtures.twelveEntries, onContinue: {})
        } else if screen == "recovery" {
          RecoveryHandoffView(volumeName: "Aurora Fedora Remix", device: .simulation)
        } else if screen.hasPrefix("allocation") || screen == "prefetch" {
          let targetName =
            InstallerFlavour.current.id == .omarchy ? "Omarchy" : "Fedora Remix"
          InstallerPage(
            header: InstallerPageHeader(device: .simulation, channel: .testing),
            step: .space, title: "How much space for \(targetName)?"
          ) {
            VStack(alignment: .leading, spacing: Space.l) {
              SpaceSplitCard(
                plan: plan, targetName: targetName,
                pendingAllocationBytes: screen == "allocation-checking" ? 160_000_000_000 : nil,
                onSizeChosen: { allocation = $0 },
                opensSizePromptForPreview: screen == "allocation-editing")
              if screen == "prefetch" {
                PrefetchStrip(
                  state: .downloading(
                    completed: 1_520_000_000, total: 4_280_000_000, metered: false))
              }
            }
          } note: {
            if screen == "allocation-checking" {
              HStack(spacing: Space.xs) {
                NativeSpinner().controlSize(.small)
                Text("Checking available space…")
              }
              .foregroundStyle(InstallerTheme.secondaryText)
            }
          } actions: {
            if screen == "allocation-checking" {
              Button("Stop checking", action: {}).auroraSecondaryButton()
            } else {
              Button("Back", action: {}).auroraSecondaryButton()
            }
            Button("Continue", action: {}).auroraPrimaryButton()
              .disabled(screen == "allocation-checking")
              .keyboardShortcut(.defaultAction)
          }
        } else {
          InstallerPageLayout(
            showsFooter: screen != "loading",
            contentAlignment: ["loading", "preparing", "download", "existing"].contains(screen)
              ? .center : .top
          ) {
            InstallerMasthead(distribution: .fedora, device: .simulation)
          } content: {
            VStack(alignment: .leading, spacing: Space.l) {
              stage
            }
          } actions: {
            if screen == "existing" {
              Button("Erase Linux…", role: .destructive, action: {}).auroraSecondaryButton()
            } else {
              Text("Keep this Mac open and plugged in.")
                .font(InstallerTheme.detail).foregroundStyle(.secondary)
            }
          }
        }
      }
      .foregroundStyle(InstallerTheme.text).background(InstallerTheme.window)
    }

    @ViewBuilder private var stage: some View {
      switch screen {
      case "existing":
        ExistingInstallationContent()
      case "loading":
        PreparationStatusPanel()
      case "preparing":
        DownloadPanel(update: AssetProgressUpdate(stage: .planning))
      case "download":
        DownloadPanel(
          update: AssetProgressUpdate(
            stage: .downloading,
            rows: [
              AssetProgressRow(
                role: "payload", fileName: "fedora-kde.zip", bytesCompleted: 1_520_000_000,
                totalBytes: 4_280_000_000, phase: .downloading)
            ]))
      case "install":
        InstallPanel(
          progress: InstallProgressDisplay(
            phaseTitle: "Writing boot files…", stepIndex: 3, stepFractions: [1, 1, 1, 0, 0],
            stepLabels: PlainLanguage.installSteps,
            feed: [], degraded: false, startedAt: Date().addingTimeInterval(-83)))
      case "install-resize":
        InstallPanel(
          progress: InstallProgressDisplay(
            phaseTitle: "Preparing disk space…", stepIndex: 2, stepFractions: [1, 1, 0, 0, 0],
            stepLabels: PlainLanguage.installSteps,
            feed: [], degraded: false, startedAt: Date().addingTimeInterval(-41),
            statusDetail: "Shrinking macOS container (12%)…", makingRoomStartedAt: Date()))
      default:
        ContentUnavailableView("Unknown visual preview", systemImage: "questionmark")
      }
    }
  }
#endif
