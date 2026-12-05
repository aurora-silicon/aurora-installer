import AppKit
import SwiftUI

/// A flavour's colours. Interactive controls, text, surfaces and separators
/// resolve through macOS semantic system colours (`NSColor.controlAccentColor`,
/// `labelColor`, `windowBackgroundColor`, `separatorColor`), so both flavours
/// follow macOS Light/Dark appearance, Increase Contrast and the user's system
/// accent colour live. Fixed brand hex pairs stay minimal (e.g. brand glows
/// and Omarchy's Osaka Jade brand accent).
struct InstallerPalette: Sendable, Equatable {
  enum SystemColor: Sendable, Equatable {
    case accent
    case link
    case windowBackground
    case controlBackground
    case unemphasizedControl
    case separator
    case grid
    case label
    case secondaryLabel
    case tertiaryLabel
    case systemRed
    case systemOrange

    var nsColor: NSColor {
      switch self {
      case .accent: .controlAccentColor
      case .link: .linkColor
      case .windowBackground: .windowBackgroundColor
      case .controlBackground: .controlBackgroundColor
      case .unemphasizedControl: .unemphasizedSelectedContentBackgroundColor
      case .separator: .separatorColor
      case .grid: .gridColor
      case .label: .labelColor
      case .secondaryLabel: .secondaryLabelColor
      case .tertiaryLabel: .tertiaryLabelColor
      case .systemRed: .systemRed
      case .systemOrange: .systemOrange
      }
    }

    var color: Color {
      switch self {
      case .accent: .accentColor
      default: Color(nsColor: nsColor)
      }
    }
  }

  /// One colour token: either a dynamic macOS semantic system colour or a
  /// light/dark 0xRRGGBB pair for minimal brand accents.
  struct Pair: Sendable, Equatable {
    enum Backing: Sendable, Equatable {
      case hex(light: UInt32, dark: UInt32)
      case system(SystemColor)
    }

    let backing: Backing

    init(_ light: UInt32, _ dark: UInt32) {
      backing = .hex(light: light, dark: dark)
    }
    /// The same hex value in both appearances.
    init(_ both: UInt32) { self.init(both, both) }

    static func system(_ token: SystemColor) -> Pair {
      Pair(backing: .system(token))
    }

    private init(backing: Backing) {
      self.backing = backing
    }

    var isSystemAccent: Bool { backing == .system(.accent) }

    var color: Color {
      switch backing {
      case .system(let token): token.color
      case .hex: Color(nsColor: nsColor)
      }
    }

    var nsColor: NSColor {
      switch backing {
      case .system(let token):
        return token.nsColor
      case .hex(let light, let dark):
        return NSColor(name: nil) { appearance in
          let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
          return NSColor(hex: isDark ? dark : light)
        }
      }
    }
  }

  /// The window.
  let background: Pair
  /// Cards, tiles, the summary and the disk card.
  let surface: Pair
  /// Secondary buttons, chips, a pressed tile.
  let raised: Pair
  /// Card and tile edges, the empty step bar.
  let border: Pair
  /// Secondary button edges, an idle chip.
  let strongBorder: Pair
  let text: Pair
  let secondaryText: Pair
  /// Captions and footers.
  let tertiaryText: Pair
  /// The default button's fill and its label.
  let primary: Pair
  let onPrimary: Pair
  /// Selection, the new system's size, step numbers, the section label.
  let accent: Pair
  /// Text on an accent fill (the Recommended tag).
  let onAccent: Pair
  /// Change, Back to …, Report on GitHub.
  let link: Pair
  /// The progress and disk-bar gradient. Two or more stops.
  let gradient: [Pair]
  /// macOS's part of the disk bar, and the space macOS already uses in it.
  let macOSSegment: Pair
  let macOSUsed: Pair
  /// The callout that says the password is needed once.
  let noticeSurface: Pair
  let noticeBorder: Pair
  let noticeText: Pair
  let danger: Pair
  let dangerSurface: Pair
  /// The soft glow at the top of the window; `glowOpacity` sets its strength.
  let glow: [Pair]
  let glowOpacity: Double
  /// Developer mode's colour, in place of the primary, accent and link
  /// colours on every control while it is on, and the text on it.
  let developer: Pair
  let onDeveloper: Pair

  var gradientColors: [Color] { gradient.map(\.color) }
}

extension InstallerPalette {
  /// The same palette with Developer mode's colour as the primary, accent
  /// and link colour, so every control says the mode at a glance.
  var developerMode: InstallerPalette {
    InstallerPalette(
      background: background, surface: surface, raised: raised, border: border,
      strongBorder: strongBorder, text: text, secondaryText: secondaryText,
      tertiaryText: tertiaryText, primary: developer, onPrimary: onDeveloper,
      accent: developer, onAccent: onDeveloper, link: developer, gradient: gradient,
      macOSSegment: macOSSegment, macOSUsed: macOSUsed, noticeSurface: noticeSurface,
      noticeBorder: noticeBorder, noticeText: noticeText, danger: danger,
      dangerSurface: dangerSurface, glow: glow, glowOpacity: glowOpacity, developer: developer,
      onDeveloper: onDeveloper)
  }
}

extension NSColor {
  convenience init(hex: UInt32, alpha: CGFloat = 1) {
    self.init(
      srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
      blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
  }
}

extension InstallerPalette {
  /// Native macOS semantic palette for Aurora Installer: follows Light/Dark
  /// appearance and the user's macOS system accent colour live.
  static let aurora = InstallerPalette(
    background: .system(.windowBackground),
    surface: .system(.controlBackground),
    raised: .system(.unemphasizedControl),
    border: .system(.separator),
    strongBorder: .system(.grid),
    text: .system(.label),
    secondaryText: .system(.secondaryLabel),
    tertiaryText: .system(.tertiaryLabel),
    primary: .system(.accent),
    onPrimary: Pair(0xFFFFFF),
    accent: .system(.accent),
    onAccent: Pair(0xFFFFFF),
    link: .system(.link),
    gradient: [.system(.accent), .system(.accent)],
    macOSSegment: Pair(0xDDE1EA, 0x2B3240),
    macOSUsed: Pair(0xC4CAD6, 0x3E4757),
    noticeSurface: Pair(0xFFF5E6, 0x1E1A14),
    noticeBorder: Pair(0xF2D7AE, 0x3A2E1F),
    noticeText: Pair(0x6B4A16, 0xE8C79A),
    danger: .system(.systemRed),
    dangerSurface: Pair(0xFDECEA, 0x2A1A1A),
    glow: [Pair(0xF0A04B), .system(.accent)],
    glowOpacity: 0.10,
    developer: .system(.systemOrange),
    onDeveloper: Pair(0xFFFFFF))

  /// Omarchy Mac flavour: follows macOS Light/Dark appearance, semantic
  /// surfaces/labels, and the user's macOS accent colour on standard controls,
  /// keeping Osaka Jade (#8BCF5A) only for minimal Omarchy brand accents.
  static let omarchy = InstallerPalette(
    background: .system(.windowBackground),
    surface: .system(.controlBackground),
    raised: .system(.unemphasizedControl),
    border: .system(.separator),
    strongBorder: .system(.grid),
    text: .system(.label),
    secondaryText: .system(.secondaryLabel),
    tertiaryText: .system(.tertiaryLabel),
    primary: .system(.accent),
    onPrimary: Pair(0xFFFFFF),
    accent: .system(.accent),
    onAccent: Pair(0xFFFFFF),
    link: .system(.link),
    gradient: [Pair(0x3E7F1C, 0x6FB23F), Pair(0x6FB23F, 0xC2EE9E), Pair(0x3E7F1C, 0x6FB23F)],
    macOSSegment: Pair(0xDCE5DA, 0x1F2D25),
    macOSUsed: Pair(0xC3D0C0, 0x2E4236),
    noticeSurface: Pair(0xEEF8E6, 0x16241B),
    noticeBorder: Pair(0xCFE6BD, 0x2C4235),
    noticeText: Pair(0x2F5418, 0xC2EE9E),
    danger: .system(.systemRed),
    dangerSurface: Pair(0xFCEBEE, 0x2A161B),
    glow: [Pair(0x3E7F1C, 0x8BCF5A), Pair(0x2C4235)],
    glowOpacity: 0.10,
    developer: .system(.systemOrange),
    onDeveloper: Pair(0xFFFFFF))
}
