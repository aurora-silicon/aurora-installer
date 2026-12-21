import AuroraInstallerUXCore
import SwiftUI

/// The choice to share, on Ready to install. Off until the person turns it on.
struct InstallStatsChoice {
  let isOn: Binding<Bool>
  let enabled: Bool
  let preview: String
  /// The chosen system's name; nil when it sends no first-boot report.
  let system: String?
}

struct InstallStatsRow: View {
  let choice: InstallStatsChoice
  @State private var showsReport = false

  var body: some View {
    HStack(spacing: Space.m) {
      Text(PlainLanguage.installStatsTitle)
        .font(Font.body.weight(.semibold))
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityHidden(true)
      Button(PlainLanguage.installStatsShow) { showsReport = true }
        .buttonStyle(InstallerLinkButtonStyle())
      Spacer(minLength: 0)
      Toggle(PlainLanguage.installStatsTitle, isOn: choice.isOn)
        .labelsHidden()
        .toggleStyle(.switch)
        .disabled(!choice.enabled)
    }
    .sheet(isPresented: $showsReport) {
      InstallStatsSheet(preview: choice.preview, system: choice.system) { showsReport = false }
    }
  }
}

/// The exact report, before anything is installed or sent.
struct InstallStatsSheet: View {
  let preview: String
  let system: String?
  let onDone: () -> Void
  @Environment(\.installerFlavour) private var flavour

  var body: some View {
    VStack(alignment: .leading, spacing: Space.m) {
      Text(PlainLanguage.installStatsSheetTitle)
        .font(InstallerTheme.sheetTitle)
        .accessibilityAddTraits(.isHeader)
      Text(PlainLanguage.installStatsSheetBody)
        .foregroundStyle(flavour.palette.secondaryText.color)
        .fixedSize(horizontal: false, vertical: true)
      Text(preview)
        .font(.system(.callout, design: .monospaced))
        .textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(Space.m)
        .background(
          RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(flavour.palette.surface.color)
        )
        .overlay(
          RoundedRectangle(cornerRadius: 8, style: .continuous)
            .strokeBorder(flavour.palette.border.color))
      if let system {
        Text(PlainLanguage.installStatsFirstBoot(system))
          .foregroundStyle(flavour.palette.secondaryText.color)
          .fixedSize(horizontal: false, vertical: true)
      }
      Text(PlainLanguage.installStatsNever)
        .foregroundStyle(flavour.palette.secondaryText.color)
        .fixedSize(horizontal: false, vertical: true)
      HStack {
        Link(
          PlainLanguage.installStatsPrivacyLink,
          destination: URL(string: PlainLanguage.installStatsPrivacyURL)!
        )
        .foregroundStyle(flavour.palette.link.color)
        Spacer()
        Button(PlainLanguage.installStatsDone, action: onDone)
          .auroraPrimaryButton(size: .large)
          .keyboardShortcut(.defaultAction)
      }
    }
    .font(InstallerTheme.body)
    .padding(Space.xxl)
    .frame(width: 560)
    .auroraTypography()
    .foregroundStyle(flavour.palette.text.color)
    .background(flavour.palette.background.color)
    .onExitCommand(perform: onDone)
  }
}
