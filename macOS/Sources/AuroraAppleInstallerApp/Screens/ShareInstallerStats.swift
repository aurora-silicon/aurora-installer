import SwiftUI

struct ShareInstallerStats: View {
  let report: InstallerTelemetry

  private enum Status: String {
    case ready = "Share stats…"
    case sending = "Sending…"
    case sent = "Stats sent"
    case failed = "Send failed"
  }

  @State private var status = Status.ready
  @State private var confirming = false

  var body: some View {
    Button(status.rawValue) { confirming = true }
      .buttonStyle(.link)
      .disabled(status != .ready)
      .sheet(isPresented: $confirming) {
        ConfirmationSheet(
          title: "Share installation stats?",
          message: """
            Help Aurora Silicon count which profiles reach Recovery setup. Send one report to telemetry.aurorasilicon.org with your profile (\(report.profile)) and stage (recovery_handoff).

            The report excludes device identifiers, account details and logs. Cloudflare handles the connection and can see your IP address. Sharing is optional and won’t affect setup.
            """,
          action: "Send once", cancelByDefault: true,
          onConfirm: {
            guard status == .ready else { return }
            status = .sending
            confirming = false
            Task { status = await report.send() ? .sent : .failed }
          },
          onCancel: { confirming = false })
      }
  }
}
