import AppKit
import AuroraAppleInstallerTrustCore
import AuroraInstallerUXCore
import SwiftUI

struct RecoveryHandoffView: View {
  let volumeName: String
  var session: InstallerSession? = nil
  var selection = AuroraInstallationSelection()
  var device: MacHeaderDisplay = .unknown
  var onReinstall: (() -> Void)? = nil
  @State private var busy = false
  @State private var failure: String?
  /// A declined shutdown is an instruction, not a failure: a caption.
  @State private var shutdownNote: String?
  @State private var showingShutdownConfirmation = false
  @State private var showingShutdownPreview = false
  @State private var showingFailure = false
  @State private var showingDetails = false
  @State private var shutdownConfirmed = false
  private var guide: MacPowerButtonGuide {
    let restoredGuide = session?.powerButtonGuide ?? .generic
    return restoredGuide == .generic ? device.powerButtonGuide : restoredGuide
  }

  private var displayVolumeName: String {
    if let resolved = session?.recoveryAccount?.target?.volumeName, !resolved.isEmpty {
      return resolved
    }
    return volumeName
  }

  private var displayTargetDetail: String? {
    session?.recoveryTargetDetail
  }

  private let prepareTitle = "Prepare and Shut Down…"

  private var handoffSteps: [RecoveryStep] {
    let target = PlainLanguage.recoveryTargetLabel(
      volumeName: "“\(displayVolumeName)”", targetDetail: displayTargetDetail)
    return [
      RecoveryStep(
        number: 1, title: "Click Prepare and Shut Down", detail: "Save your work first."),
      RecoveryStep(number: 2, title: "Hold the power button", detail: guide.holdInstruction),
      RecoveryStep(
        number: 3, title: "Finish installation",
        detail: "Choose \(target), then Finish Installation."),
      RecoveryStep(
        number: 4, title: "Sign in to Recovery",
        detail: "If Recovery asks for a disk, choose macOS, then enter the Mac owner’s password."),
    ]
  }

  var body: some View {
    InstallerPageLayout {
      InstallerMasthead(distribution: selection.distribution, device: device)
    } content: {
      VStack(alignment: .leading, spacing: Space.l) {
        Text("Finish setup in Recovery").font(InstallerTheme.title)
        HStack(spacing: Space.xl) {
          if let name = guide.assetName,
            let url = Bundle.main.url(forResource: name, withExtension: "png"),
            let image = NSImage(contentsOf: url)
          {
            Image(nsImage: image)
              .resizable().interpolation(.high).scaledToFit()
              .frame(width: 242, height: 160)
              .accessibilityLabel(guide.location)
          } else {
            VStack(spacing: Space.m) {
              Image(systemName: "power").font(.system(size: 64, weight: .light))
                .accessibilityHidden(true)
              Text(guide.location).font(InstallerTheme.detail).multilineTextAlignment(.center)
            }.frame(width: 242, height: 160)
          }
          VStack(alignment: .leading, spacing: Space.s) {
            ForEach(handoffSteps) { step in
              RecoveryStepRow(step: step)
            }
          }
          .frame(maxWidth: .infinity, alignment: .leading)
        }
        CautionCallout(text: "Don’t restart normally yet. Unfinished setup can cause a boot loop.")
        Text("You’ll create your recovery account in Recovery.")
          .font(InstallerTheme.detail).foregroundStyle(InstallerTheme.secondaryText)
      }.font(InstallerTheme.body)
    } actions: {
      VStack(alignment: .trailing, spacing: Space.xs) {
        HStack(spacing: Space.m) {
          if let session, session.canShareInstallStats,
            let report = InstallerTelemetry(
              profile: selection.profileID,
              allowedProfiles: AuroraInstallationSelection.allProfileIDs)
          {
            ShareInstallerStats(report: report).disabled(busy)
            Spacer(minLength: 0)
          }
          if let onReinstall {
            Button("Reset or Erase…", action: onReinstall)
              .auroraSecondaryButton()
              .disabled(busy)
          }
          NativeSpinner().controlSize(.small)
            .frame(width: 16, height: 16).opacity(busy ? 1 : 0)
            .accessibilityHidden(!busy).accessibilityLabel("Preparing to shut down")
          // Return opens the confirmation; the sheet guards the shutdown.
          Button(prepareTitle) { showingShutdownConfirmation = true }
            .auroraPrimaryButton().keyboardShortcut(.defaultAction).disabled(busy)
        }
        if let shutdownNote {
          Text(shutdownNote)
            .font(InstallerTheme.detail).foregroundStyle(InstallerTheme.secondaryText)
            .multilineTextAlignment(.trailing)
            .fixedSize(horizontal: false, vertical: true)
        }
      }
    }
    .foregroundStyle(InstallerTheme.text)
    // The Shut Down confirmation a boot loader update uses too, its action
    // naming the preparation it also runs. The request starts once the sheet
    // is gone, so a following alert can present.
    .sheet(
      isPresented: $showingShutdownConfirmation,
      onDismiss: {
        guard shutdownConfirmed else { return }
        shutdownConfirmed = false
        shutDown()
      }
    ) {
      ConfirmationSheet.shutDown(
        volumeName: displayVolumeName,
        targetDetail: displayTargetDetail,
        action: PlainLanguage.prepareAndShutDownConfirmationAction,
        onConfirm: {
          shutdownConfirmed = true
          showingShutdownConfirmation = false
        },
        onCancel: { showingShutdownConfirmation = false })
    }
    .alert("Shutdown skipped", isPresented: $showingShutdownPreview) {
      Button("OK", role: .cancel) {}
    } message: {
      Text("The installed app shuts down here.\nThis simulation keeps your Mac running.")
    }
    .alert("Couldn’t prepare to shut down", isPresented: $showingFailure) {
      Button("Show Details") { showingDetails = true }
      Button("Close", role: .cancel) {}
    } message: {
      Text("Don’t shut down yet.\nThe startup setup needs a fix first.")
    }
    .sheet(isPresented: $showingDetails) {
      InstallerDetailsSheet(title: "Details", text: failure ?? "") { showingDetails = false }
    }
  }

  static let declinedShutdownNote =
    "Your Mac didn’t shut down.\nSave your work, then choose Apple menu → Shut Down."

  private func shutDown() {
    guard let session else {
      showingShutdownPreview = true
      return
    }
    busy = true
    failure = nil
    shutdownNote = nil
    Task { @MainActor in
      defer { busy = false }
      do {
        let accepted = try await session.prepareRecoveryHandoffAndShutdown()
        if !accepted {
          shutdownNote = Self.declinedShutdownNote
        }
      } catch {
        failure = error.localizedDescription
        showingFailure = true
      }
    }
  }
}
