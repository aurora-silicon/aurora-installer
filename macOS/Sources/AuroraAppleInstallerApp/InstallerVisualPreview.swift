#if DEBUG
  import AuroraAppleInstallerTrustCore
  import AuroraInstallerUXCore
  import SwiftUI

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
        } else if screen == "recovery" {
          RecoveryHandoffView(volumeName: "Aurora Fedora Remix", device: .simulation)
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
            } else if screen.hasPrefix("allocation") {
              HStack(spacing: Space.l) {
                if screen == "allocation-checking" {
                  Button("Stop checking", action: {}).auroraSecondaryButton()
                }
                Button("Install Aurora", action: {}).auroraPrimaryButton()
                  .disabled(screen != "allocation-ready").keyboardShortcut(.defaultAction)
              }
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
      case "prefetch":
        DiskSplitPanel(plan: plan, editable: false, isBusy: false, onSizeChosen: { _ in })
        PrefetchStrip(state: .downloading(completed: 1_520_000_000, total: 4_280_000_000))
      case "allocation", "allocation-free", "allocation-other", "allocation-checking",
        "allocation-editing", "allocation-ready":
        DiskSplitPanel(
          plan: plan, editable: plan.isResizable, isBusy: screen == "allocation-checking",
          pendingAllocationBytes: screen == "allocation-checking" ? 160_000_000_000 : nil,
          onSizeChosen: { allocation = $0 },
          opensSizePromptForPreview: screen == "allocation-editing")
        EncryptDiskToggle(isOn: true, enabled: true, onChange: { _ in })
        Toggle(
          PlainLanguage.planAcknowledgement(resizesMacOS: plan.allocationSource != .freeExtent),
          isOn: .constant(screen == "allocation-ready")
        )
        .toggleStyle(.checkbox).controlSize(.regular).font(InstallerTheme.body)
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
      default:
        ContentUnavailableView("Unknown visual preview", systemImage: "questionmark")
      }
    }
  }
#endif
