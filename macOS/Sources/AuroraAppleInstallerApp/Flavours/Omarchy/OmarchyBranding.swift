import AppKit
import SwiftUI

/// The Omarchy flavour's small brand pieces: the product mark, the credit
/// footer with its "Powered by Aurora" mark, About's "Built on Aurora" card
/// and the Command-E encryption toast.
enum OmarchyResources {
  /// Where the flavour's own files sit in the app's resources.
  static let subdirectory = "Flavours/Omarchy"

  /// The Omarchy Mac icon on Osaka Jade, 512 px.
  @MainActor static var icon: NSImage? {
    InstallerResources.png("OmarchyIcon-512", in: subdirectory).flatMap(NSImage.init(contentsOf:))
  }

  /// Aurora's mark, from the app's own resources.
  @MainActor static var auroraLogo: NSImage? {
    InstallerResources.png("AuroraLogo").flatMap(NSImage.init(contentsOf:))
  }
}

// MARK: - Product mark

/// The masthead's mark: the Omarchy icon and "omarchy/mac" in the mono face.
struct OmarchyProductMark: View {
  var iconSize: CGFloat = 36
  var fontSize: CGFloat = 16
  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    HStack(spacing: 12) {
      if let icon = OmarchyResources.icon {
        Image(nsImage: icon).resizable().interpolation(.high)
          .frame(width: iconSize, height: iconSize)
          .accessibilityHidden(true)
      }
      let accent = colorScheme == .dark ? OmarchyPalette.jade : OmarchyPalette.jadeInk
      Text("omarchy\(Text("/mac").foregroundStyle(accent))")
        .font(.system(size: fontSize, weight: .bold, design: .monospaced))
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("Omarchy Mac")
  }
}

// MARK: - Credit footer

/// "Made with ♥ by Omarchy Team M & The Community", Omarchy Mac's own
/// credit, over a small "Powered by Aurora" mark. On every screen's footer.
struct OmarchyCredit: View {
  /// Opens About (the mark links there in the mockups); nil: not a button.
  var onAurora: (() -> Void)? = nil

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text(
        "Made with \(Text("♥").foregroundStyle(OmarchyPalette.heart)) by Omarchy Team M & The Community"
      )
      .font(.system(size: 12))
      .foregroundStyle(.secondary)
      .accessibilityLabel("Made with love by Omarchy Team M and The Community")
      PoweredByAurora(action: onAurora)
    }
  }
}

/// The light Aurora callback: a 14 pt Aurora mark and "Powered by Aurora".
struct PoweredByAurora: View {
  var action: (() -> Void)? = nil

  var body: some View {
    if let action {
      Button(action: action) { label }
        .buttonStyle(.plain)
        .help("About Omarchy Mac Installer")
        .pointerStyle(.link)
    } else {
      label
    }
  }

  private var label: some View {
    HStack(spacing: 6) {
      if let logo = OmarchyResources.auroraLogo {
        Image(nsImage: logo).resizable().interpolation(.high)
          .frame(width: 14, height: 14)
          .opacity(0.85)
          .accessibilityHidden(true)
      }
      Text("Powered by Aurora")
    }
    .font(.system(size: 11))
    .foregroundStyle(.tertiary)
  }
}

// MARK: - About card

/// About's "Built on Aurora" card: the Aurora mark, one line on what Aurora
/// is, and a link to aurorasilicon.org.
struct BuiltOnAuroraCard: View {
  var website = URL(string: "https://aurorasilicon.org")!
  @Environment(\.colorScheme) private var colorScheme

  private var accent: Color {
    colorScheme == .dark ? OmarchyPalette.jade : OmarchyPalette.jadeInk
  }

  var body: some View {
    HStack(spacing: 12) {
      if let logo = OmarchyResources.auroraLogo {
        Image(nsImage: logo).resizable().interpolation(.high)
          .frame(width: 30, height: 30)
          .accessibilityHidden(true)
      }
      VStack(alignment: .leading, spacing: 2) {
        Text("Built on Aurora").font(.system(size: 13, weight: .semibold))
        Text("The Linux-on-Apple-silicon platform underneath.")
          .font(.system(size: 12))
          .foregroundStyle(accent)
          .fixedSize(horizontal: false, vertical: true)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      Link(website.host() ?? "aurorasilicon.org", destination: website)
        .font(.system(size: 12, weight: .semibold))
        .tint(accent)
    }
    .padding(.horizontal, 14).padding(.vertical, 12)
    .background(
      RoundedRectangle(cornerRadius: 10, style: .continuous)
        .fill(colorScheme == .dark ? OmarchyPalette.ink : Color(nsColor: .controlBackgroundColor))
    )
    .overlay(
      RoundedRectangle(cornerRadius: 10, style: .continuous)
        .strokeBorder(
          colorScheme == .dark ? OmarchyPalette.line : Color(nsColor: .separatorColor))
    )
    .accessibilityElement(children: .combine)
  }
}

// MARK: - Encryption toast

/// The confirmation Command-E shows in the Omarchy flavour, which keeps its
/// encryption option off screen: "Encryption on" or "Encryption off".
struct EncryptionToast: View {
  let isOn: Bool

  static func message(isOn: Bool) -> String { isOn ? "Encryption on" : "Encryption off" }

  var body: some View {
    HStack(spacing: 8) {
      Image(systemName: isOn ? "lock.fill" : "lock.open")
        .foregroundStyle(isOn ? OmarchyPalette.jade : OmarchyPalette.secondaryText)
        .accessibilityHidden(true)
      Text(Self.message(isOn: isOn))
        .foregroundStyle(OmarchyPalette.text)
    }
    .font(.system(size: 12, weight: .semibold, design: .monospaced))
    .padding(.horizontal, 14).padding(.vertical, 8)
    .background(Capsule().fill(OmarchyPalette.panel))
    .overlay(Capsule().strokeBorder(isOn ? OmarchyPalette.jade.opacity(0.6) : OmarchyPalette.line))
    .shadow(color: .black.opacity(0.4), radius: 14, y: 6)
    .accessibilityElement(children: .combine)
  }
}

extension View {
  /// Command-E turns `isOn` over and shows `EncryptionToast` at the bottom
  /// for 1.6 s, announced to VoiceOver. Nothing else on screen moves.
  func omarchyEncryptionShortcut(isOn: Binding<Bool>, key: Character = "e") -> some View {
    modifier(EncryptionShortcut(isOn: isOn, key: key))
  }
}

private struct EncryptionShortcut: ViewModifier {
  @Binding var isOn: Bool
  let key: Character
  @State private var shown: Bool?
  @State private var serial = 0
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  func body(content: Content) -> some View {
    content
      .background {
        Button("Toggle Encryption") {
          isOn.toggle()
          shown = isOn
          serial += 1
        }
        .keyboardShortcut(KeyEquivalent(key), modifiers: .command)
        .opacity(0)
        .frame(width: 0, height: 0)
        .accessibilityHidden(true)
      }
      .overlay(alignment: .bottom) {
        if let shown {
          EncryptionToast(isOn: shown)
            .padding(.bottom, 84)
            .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 8)))
            .task(id: serial) {
              AccessibilityNotification.Announcement(EncryptionToast.message(isOn: shown)).post()
              try? await Task.sleep(for: .seconds(1.6))
              guard !Task.isCancelled else { return }
              self.shown = nil
            }
        }
      }
      .animation(.easeOut(duration: 0.2), value: shown)
  }
}

// MARK: - Previews

struct OmarchyBrandingPreviews: PreviewProvider {
  private struct EncryptionToastDemo: View {
    @State private var encrypted = true

    var body: some View {
      VStack(spacing: 16) {
        EncryptionToast(isOn: true)
        EncryptionToast(isOn: false)
        Text("Press Command-E").foregroundStyle(OmarchyPalette.secondaryText)
      }
      .frame(width: 480, height: 320)
      .background(OmarchyPalette.ink)
      .omarchyEncryptionShortcut(isOn: $encrypted)
    }
  }

  static var previews: some View {
    Group {
      OmarchyCredit(onAurora: {})
        .padding(30)
        .frame(width: 480, alignment: .leading)
        .background(OmarchyPalette.ink)
        .environment(\.colorScheme, .dark)
        .previewDisplayName("Credit footer")

      OmarchyProductMark()
        .foregroundStyle(OmarchyPalette.text)
        .padding(30)
        .background(OmarchyPalette.ink)
        .environment(\.colorScheme, .dark)
        .previewDisplayName("Product mark")

      BuiltOnAuroraCard()
        .foregroundStyle(OmarchyPalette.text)
        .padding(24)
        .frame(width: 480)
        .background(OmarchyPalette.panel)
        .environment(\.colorScheme, .dark)
        .previewDisplayName("Built on Aurora")

      EncryptionToastDemo()
        .previewDisplayName("Encryption toast, Command-E")
    }
  }
}
