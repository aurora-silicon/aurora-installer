import AuroraAppleInstallerTrustCore
import AuroraInstallerUXCore
import SwiftUI

/// Unified Review step ("Does this look right?") inspired directly by
/// upstream Omarchy's Field / Value summary table and native macOS design:
/// one crisp, compact summary table that fits cleanly inside 800×580,
/// 840×680, and larger windows without overflowing or clipping the footer.
///
/// - Omarchy flavour: Field / Value table only; encryption stays hidden
///   behind ⌘E (default ON, toast on toggle); no "Change" link on System.
/// - Aurora flavour: the same Field / Value table with Aurora tokens, plus
///   the fixed "Customise your install" Encryption row (default OFF) and
///   "Change" links for System and Space.
struct ReadyToInstallView<Acknowledgement: View>: View {
  let plan: PlanDisplay
  let target: DistributionDescriptor
  let selection: AuroraInstallationSelection
  let allocationBytes: UInt64
  /// Nil hides the Encryption row (a build or plan without the option).
  let encryption: Binding<Bool>?
  let encryptionEnabled: Bool
  /// Developer mode (or a plan that permits a host proxy) adds the fixed
  /// Startup security row. Not a choice here, so it has no toggle.
  var developerMode = false
  var onChangeSystem: (() -> Void)?
  var onChangeSpace: (() -> Void)?
  var strings: OmarchyStrings = .current
  @ViewBuilder var acknowledgement: () -> Acknowledgement
  @Environment(\.installerFlavour) private var flavour
  @Environment(\.colorSchemeContrast) private var contrast
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

  /// Width reserved for the left Field column in the summary table.
  @ScaledMetric(relativeTo: .body) private var fieldColumnWidth: CGFloat = 156

  var body: some View {
    VStack(alignment: .leading, spacing: Space.s) {
      summaryTable
      approvalNotice
      acknowledgement()
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  /// Compact Omarchy-style Field / Value review table.
  private var summaryTable: some View {
    InstallerCard(padding: 0) {
      VStack(alignment: .leading, spacing: 0) {
        // Table column header (Field | Value), matching upstream Omarchy.
        HStack(spacing: Space.m) {
          Text(strings.summaryField.uppercased())
            .frame(width: fieldColumnWidth, alignment: .leading)
          Text(strings.summaryValue.uppercased())
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(
          flavour.stepBarStyle == .numberedMono
            ? .system(.caption2, design: .monospaced).weight(.semibold)
            : .caption2.weight(.semibold)
        )
        .tracking(0.6)
        .foregroundStyle(flavour.palette.secondaryText.color)
        .padding(.horizontal, Space.l)
        .padding(.vertical, Space.xs + 2)
        .background(
          flavour.palette.raised.color.opacity(reduceTransparency ? 1 : 0.45)
        )
        .accessibilityHidden(true)

        Divider()

        tableRow(
          field: "System",
          change: flavour.allowsDistributionPicker ? onChangeSystem : nil
        ) {
          HStack(spacing: Space.s) {
            TargetLogo(target: target, size: 22)
            Text(systemValue)
              .font(Font.body.weight(.semibold))
              .lineLimit(1)
              .truncationMode(.tail)
          }
        }

        Divider()

        tableRow(field: "Space", change: onChangeSpace) {
          Text("\(PlainLanguage.bytes(allocationBytes)) for \(target.shortTitle)")
            .font(Font.body.weight(.semibold))
            .monospacedDigit()
            .lineLimit(1)
        }

        Divider()

        tableRow(field: "macOS keeps", change: nil) {
          Text(PlainLanguage.bytes(plan.macOSBytes(for: allocationBytes)))
            .font(Font.body.weight(.semibold))
            .monospacedDigit()
            .lineLimit(1)
        }

        Divider()

        tableRow(field: "Startup", change: nil) {
          Text("One restart to finish · macOS stays in Startup Options")
            .font(InstallerTheme.detail)
            .foregroundStyle(flavour.palette.secondaryText.color)
            .fixedSize(horizontal: false, vertical: true)
        }

        if Self.showsStartupSecurity(developerMode: developerMode) {
          Divider()
          startupSecurityRow
        }

        if flavour.showsVisibleEncryptionOption, let encryption {
          Divider()
          VStack(alignment: .leading, spacing: Space.xs) {
            SectionLabel(text: "Customise your install", accent: true)
            OptionToggleRow(
              title: "Encrypt \(target.shortTitle)",
              detail: encryption.wrappedValue ? "On" : "Off",
              isOn: encryption
            )
            .disabled(!encryptionEnabled)
          }
          .padding(.horizontal, Space.l)
          .padding(.vertical, Space.s)
        }
      }
    }
    .foregroundStyle(flavour.palette.text.color)
  }

  private var systemValue: String {
    if target.supportsDesktop, let desktop = selection.effectiveDesktop {
      return "\(target.shortTitle) · \(desktop.title)"
    }
    return target.shortTitle
  }

  /// Whether the summary carries the Startup security row.
  static func showsStartupSecurity(developerMode: Bool) -> Bool { developerMode }

  /// Developer mode's startup policy, in the developer colour.
  private var startupSecurityRow: some View {
    HStack(alignment: .firstTextBaseline, spacing: Space.m) {
      HStack(spacing: Space.xs) {
        Image(systemName: "hammer.fill").imageScale(.small)
          .foregroundStyle(flavour.palette.developer.color).accessibilityHidden(true)
        Text(PlainLanguage.developerStartupSecurityTitle)
          .font(InstallerTheme.detail)
          .foregroundStyle(flavour.palette.secondaryText.color)
      }
      .frame(width: fieldColumnWidth, alignment: .leading)

      VStack(alignment: .leading, spacing: 2) {
        Text(PlainLanguage.developerStartupSecurityValue)
          .font(Font.callout.weight(.semibold))
          .fixedSize(horizontal: false, vertical: true)
        Text(PlainLanguage.developerStartupSecurityCaption)
          .font(InstallerTheme.caption)
          .foregroundStyle(flavour.palette.secondaryText.color)
          .fixedSize(horizontal: false, vertical: true)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .padding(.horizontal, Space.l)
    .padding(.vertical, Space.xs + 2)
    .background(flavour.palette.developer.color.opacity(contrast == .increased ? 0.16 : 0.08))
    .accessibilityElement(children: .combine)
  }

  private func tableRow<Content: View>(
    field: String, change: (() -> Void)?, @ViewBuilder _ content: () -> Content
  ) -> some View {
    HStack(alignment: .center, spacing: Space.m) {
      Text(field)
        .font(InstallerTheme.detail)
        .foregroundStyle(flavour.palette.secondaryText.color)
        .frame(width: fieldColumnWidth, alignment: .leading)
      content()
        .frame(maxWidth: .infinity, alignment: .leading)
      if let change {
        Button("Change", action: change)
          .buttonStyle(InstallerLinkButtonStyle())
          .accessibilityLabel("Change \(field)")
      }
    }
    .padding(.horizontal, Space.l)
    .padding(.vertical, Space.s)
    .accessibilityElement(children: change == nil ? .combine : .contain)
  }

  private var approvalNotice: some View {
    HStack(spacing: Space.s) {
      Image(systemName: "key.fill")
        .imageScale(.small)
        .foregroundStyle(flavour.palette.noticeText.color)
        .accessibilityHidden(true)
      Text("You’ll need your Mac login password once, to approve the startup change.")
        .font(InstallerTheme.caption)
        .foregroundStyle(flavour.palette.noticeText.color)
        .fixedSize(horizontal: false, vertical: true)
    }
    .padding(.horizontal, Space.m)
    .padding(.vertical, Space.s)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(
      RoundedRectangle(cornerRadius: 8, style: .continuous)
        .fill(flavour.palette.noticeSurface.color)
    )
    .overlay(
      RoundedRectangle(cornerRadius: 8, style: .continuous)
        .strokeBorder(
          flavour.palette.noticeBorder.color, lineWidth: contrast == .increased ? 1.5 : 1)
    )
    .accessibilityElement(children: .combine)
  }
}

/// The Startup security statement as one line, for any flow that skips Ready
/// to install: its Space screen shows it while Developer mode is on.
struct DeveloperStartupSecurityLine: View {
  @Environment(\.installerFlavour) private var flavour

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: Space.s) {
      Image(systemName: "hammer.fill").imageScale(.small)
        .foregroundStyle(flavour.palette.developer.color).accessibilityHidden(true)
      Text(PlainLanguage.developerStartupSecurityLine).font(InstallerTheme.caption)
        .foregroundStyle(flavour.palette.text.color)
        .fixedSize(horizontal: false, vertical: true)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .accessibilityElement(children: .combine)
  }
}
