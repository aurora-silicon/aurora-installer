import AuroraAppleInstallerTrustCore
import SwiftUI

struct AuroraRecoverySourceView: View {
  let onReady: () -> Void
  @State private var choices: [AuroraRecoveryChoice] = []
  @State private var skipped = 0
  @State private var selected: String = ""
  @State private var failure: String?
  @State private var busy = false

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      Label("macOS Recovery", systemImage: "externaldrive").foregroundStyle(.secondary)
      Text("Keep macOS and install Aurora").font(.largeTitle.bold())
      Text(
        "Choose the internal macOS installation whose owner will approve the installation. You’ll review the space before anything is resized."
      )
      if !choices.isEmpty {
        Picker("macOS disk", selection: $selected) {
          Text("Choose a disk").tag("")
          ForEach(choices) { choice in Text(choice.name).tag(choice.id) }
        }
        .pickerStyle(.menu)
        if skipped > 0 {
          Text(
            "System volumes unavailable or unsuitable: \(skipped). If your macOS disk is missing, unlock it and check again."
          )
          .foregroundStyle(.secondary)
        }
      }
      Text(
        "Connect to Wi-Fi or Ethernet and check the date. If FileVault is on, unlock and mount the Data volume in Disk Utility."
      )
      Text(
        "Follow Apple’s prompts for Activation Lock. You’ll still need a volume owner’s short name and password. Free up space in macOS first if needed. If you stop, downloads can take up several GB on the disk you choose."
      )
      .foregroundStyle(.secondary)
      if let failure {
        Label(failure, systemImage: "exclamationmark.triangle").foregroundStyle(.primary)
      }
      HStack {
        Button("Check again") { Task { await refresh() } }
          .auroraSecondaryButton()
        if busy { ProgressView().controlSize(.small) }
        Spacer()
        Button("Continue") {
          guard let choice = choices.first(where: { $0.id == selected }) else { return }
          busy = true
          Task {
            defer { busy = false }
            do {
              try await Task.detached { try AuroraRecoveryInstall.select(choice) }.value
              onReady()
            } catch { show(error) }
          }
        }.auroraPrimaryButton().keyboardShortcut(.defaultAction).disabled(selected.isEmpty)
      }
    }
    .frame(maxWidth: 540)
    .padding(32)
    .disabled(busy)
    .task { await refresh() }
  }

  private func show(_ error: any Error) {
    failure = (error as? AuroraRecoveryError ?? .changed).localizedDescription
  }

  private func refresh() async {
    busy = true
    failure = nil
    selected = ""
    choices = []
    defer { busy = false }
    do {
      let result = try await Task.detached { try AuroraRecoveryInstall.choices() }.value
      choices = result.available
      skipped = result.skipped
    } catch { show(error) }
  }
}
