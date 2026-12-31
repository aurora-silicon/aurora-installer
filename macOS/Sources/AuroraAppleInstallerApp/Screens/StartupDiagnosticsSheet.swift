import AuroraAppleInstallerTrustCore
import AuroraInstallerUXCore
import SwiftUI

struct StartupDiagnosticsSheet: View {
  let session: InstallerSession
  let row: DiskLayoutDisplay.Row?
  let name: String
  @Environment(\.dismiss) private var dismiss
  @State var report: StartupDiagnostics? = nil
  @State private var problem: String?
  @State private var reenable = false
  @State private var needsRecheck = false
  @State private var operation: Task<Void, Never>?
  private var checking: Bool { operation != nil }

  var body: some View {
    VStack(alignment: .leading, spacing: Space.m) {
      Text("Check startup").font(.title2.bold())
      Text(name).font(InstallerTheme.label).textSelection(.enabled)
      if checking {
        HStack {
          ProgressView().controlSize(.small)
          Text("Checking this installation…")
        }
      } else if let report {
        StartupResults(report: report, inHandoff: row == nil, needsRecheck: needsRecheck)
      } else {
        if session.canDiagnoseStartup(rowID: row?.id) {
          Text(
            "The installation service checks the partitions, startup disk and Recovery records. macOS may ask for approval. This check won’t change the startup disk or shut down your Mac."
          )
        } else {
          Text("The installer can’t identify this startup volume for a check.")
        }
        if let row {
          Text(PartitionRowMenu.startupHelp(for: row)).font(InstallerTheme.detail)
        }
      }
      if let problem {
        Label(problem, systemImage: "exclamationmark.triangle")
          .foregroundStyle(.secondary)
      }
      Divider()
      HStack {
        Button("Startup Disk Settings…") {
          report = nil
          problem =
            session.openStartupDisk() ? nil : "Open System Settings → General → Startup Disk."
        }
        Spacer()
        Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
        if let row, let report, report.canResume, !needsRecheck {
          Button(reenable ? "Turn On and Continue…" : "Finish Setup…") {
            run(resume: (row.id, report))
          }
          .buttonStyle(.borderedProminent)
          .keyboardShortcut(.defaultAction)
        } else if checking || session.canDiagnoseStartup(rowID: row?.id) {
          Button(reenable ? "Turn On and Check…" : (report == nil ? "Check…" : "Check Again")) {
            run()
          }
          .keyboardShortcut(.defaultAction)
        }
      }
      .disabled(checking)
    }
    .font(InstallerTheme.body)
    .fixedSize(horizontal: false, vertical: true)
    .padding(Space.xl)
    .frame(width: 520)
    .interactiveDismissDisabled(checking)
    .onDisappear { operation?.cancel() }
  }

  private func run(resume: (String, StartupDiagnostics)? = nil) {
    guard !checking else { return }
    problem = nil
    operation = Task {
      defer { operation = nil }
      do {
        if let (id, result) = resume {
          try await session.resumeStartup(
            rowID: id, report: result, reenablingSwitchedOff: reenable)
          dismiss()
        } else {
          report = try await session.diagnoseStartup(
            rowID: row?.id, reenablingSwitchedOff: reenable)
          needsRecheck = false
          reenable = false
        }
      } catch is CancellationError {
        return
      } catch InstallerHelperSetupError.switchedOff {
        reenable = true
        problem = PlainLanguage.authorizeHelperSwitchedOff
      } catch InstallerHelperSetupError.cancelled {
        problem = "Check cancelled. You can try again."
      } catch InstallerHelperSetupError.busy {
        problem = PlainLanguage.authorizeHelperBusy
      } catch InstallerJobError.identityMismatch {
        needsRecheck = true
        problem =
          "The installer couldn’t match this volume to one current installation record. Check the disk again before continuing. Don’t reset Linux to fix startup."
      } catch {
        problem =
          "The installation service couldn’t verify startup. Try again with the latest installer. If this continues, open Window → \(InstallerLogWindow.title)."
      }
    }
  }
}

struct StartupResults: View {
  let report: StartupDiagnostics
  let inHandoff: Bool
  let needsRecheck: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: Space.m) {
      GroupBox {
        VStack(spacing: Space.s) {
          row("Installation", "Live partitions match")
          Divider()
          row("Startup disk", Self.selection(report.selection))
          Divider()
          row("Recovery", Self.recovery(report.recovery))
        }.padding(Space.s)
      }
      if needsRecheck {
        Text("Previous result. Check again before continuing.")
      } else {
        Text(Self.guidance(report, inHandoff: inHandoff))
      }
      Text("These checks can’t confirm the current boot policy or whether Linux started.")
        .font(InstallerTheme.detail).foregroundStyle(.secondary)
    }
    .textSelection(.enabled)
  }

  private func row(_ label: String, _ value: String) -> some View {
    HStack(alignment: .firstTextBaseline) {
      Text(label).foregroundStyle(.secondary)
      Spacer(minLength: Space.m)
      Text(value).font(InstallerTheme.label).multilineTextAlignment(.trailing)
    }
    .accessibilityElement(children: .combine)
  }

  static func selection(_ status: StartupDiagnostics.Selection) -> String {
    switch status {
    case .selected: "This installation"
    case .different: "Another system"
    case .unknown: "Couldn’t verify"
    }
  }

  static func recovery(_ status: StartupDiagnostics.Recovery) -> String {
    switch status {
    case .launcherWaiting: "Finish Installation is active"
    case .accountPending: "Account setup pending"
    case .installedReceipt: "Installation recorded"
    case .disabledWithoutReceipt: "Launcher disabled, setup unverified"
    case .unknown: "Couldn’t verify"
    }
  }

  static func guidance(_ report: StartupDiagnostics, inHandoff: Bool) -> String {
    if report.requiresInstallationChoice {
      return
        "Several installations may need attention. Open Recovery for the one you want to finish."
    }
    if report.canResume {
      let next =
        inHandoff
        ? "Close this window and choose Shut Down."
        : "Choose Finish Setup to review the Recovery steps."
      if report.selection == .different {
        return next
          + " If another disk is still selected, the installer will ask for your macOS password before switching disks and shutting down."
      }
      return next + " The installer checks the startup disk again before shutdown."
    }
    if report.recovery == .disabledWithoutReceipt {
      return
        "Finish Installation is disabled, but the installer couldn’t confirm that setup finished. Don’t reset Linux. Ask for help with the last screen you saw."
    }
    if report.recovery == .installedReceipt {
      if report.selection == .different {
        return
          "To start Linux by default, open Startup Disk Settings and select this installation if you can identify it."
      }
      if report.selection == .selected {
        return
          "This disk is already selected. If startup still fails, note the last screen you see and share it with support. Reset erases Linux."
      }
      return "Check which system is selected in Startup Disk Settings before restarting."
    }
    return
      "Recovery couldn’t be verified. Keep your installation and ask for help with the last screen you saw. Reset erases Linux."
  }
}
