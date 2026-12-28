import AppKit
import AuroraDesignTokens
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

  /// One colour token: either a dynamic macOS semantic system colour, an
  /// accessible foreground computed from a semantic colour, or a light/dark
  /// 0xRRGGBB pair for minimal brand accents.
  struct Pair: Sendable, Equatable {
    enum Backing: Sendable, Equatable {
      case hex(light: UInt32, dark: UInt32)
      case system(SystemColor)
      case accessibleForeground(on: SystemColor, darkHex: UInt32, lightHex: UInt32)
    }

    let backing: Backing

    init(_ light: UInt32, _ dark: UInt32) {
      backing = .hex(light: light, dark: dark)
    }
    /// The same hex value in both appearances.
    init(_ both: UInt32) { self.init(both, both) }

    init(_ pair: AuroraDesign.Pair) {
      self.init(pair.light.rgb, pair.dark.rgb)
    }

    static func system(_ token: SystemColor) -> Pair {
      Pair(backing: .system(token))
    }

    /// Picks dark or light text against the live resolved system colour so
    /// primary buttons (including Continue on Aurora pink) meet WCAG AA.
    static func accessibleForeground(
      on background: SystemColor, darkHex: UInt32 = 0x190B16, lightHex: UInt32 = 0xFFFFFF
    ) -> Pair {
      Pair(
        backing: .accessibleForeground(on: background, darkHex: darkHex, lightHex: lightHex))
    }

    private init(backing: Backing) {
      self.backing = backing
    }

    var color: Color {
      switch backing {
      case .system(let token): token.color
      case .hex, .accessibleForeground: Color(nsColor: nsColor)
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
      case .accessibleForeground(let background, let darkHex, let lightHex):
        return NSColor(name: nil) { appearance in
          var resolved = background.nsColor
          appearance.performAsCurrentDrawingAppearance {
            resolved = background.nsColor.usingColorSpace(.sRGB) ?? background.nsColor
          }
          return InstallerPalette.accessibleForegroundColor(
            on: resolved, darkHex: darkHex, lightHex: lightHex)
        }
      }
    }
  }

  /// Picks crisp white text on dark and standard macOS accents (including
  /// macOS blue `#007AFF` / `#0A84FF`, purple and red) and switches to dark
  /// text (`#190B16`) on bright accents where white drops below 3.5:1 (such as
  /// Aurora pink `#FF4FA3` -> 6.2:1 WCAG AA, yellow or green).
  static func accessibleForegroundColor(
    on background: NSColor, darkHex: UInt32 = 0x190B16, lightHex: UInt32 = 0xFFFFFF
  ) -> NSColor {
    let dark = NSColor(hex: darkHex)
    let light = NSColor(hex: lightHex)
    let lightRatio = contrastRatio(light, background)
    if lightRatio >= 3.5 { return light }
    let darkRatio = contrastRatio(dark, background)
    return darkRatio >= lightRatio ? dark : light
  }

  /// WCAG 2.1 contrast ratio between two sRGB colours.
  static func contrastRatio(_ a: NSColor, _ b: NSColor) -> Double {
    let la = relativeLuminance(a)
    let lb = relativeLuminance(b)
    return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
  }

  private static func relativeLuminance(_ color: NSColor) -> Double {
    let srgb = color.usingColorSpace(.sRGB) ?? color
    func linearize(_ channel: CGFloat) -> Double {
      let c = Double(max(0, min(1, channel)))
      return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
    }
    return 0.2126 * linearize(srgb.redComponent)
      + 0.7152 * linearize(srgb.greenComponent)
      + 0.0722 * linearize(srgb.blueComponent)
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
  /// Footer legal/trademark notice text with >= 4.5:1 WCAG AA contrast in both
  /// Light and Dark appearances against `background`.
  let footerNoteText: Pair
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
      tertiaryText: tertiaryText, footerNoteText: footerNoteText, primary: developer,
      onPrimary: onDeveloper,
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
  /// Aurora Installer palette: reads shared surface/border/background tokens
  /// directly from `AuroraDesign.aurora` (shared with Stage 2 Recovery & Stub
  /// Upgrader), while interactive controls and text follow the user's macOS
  /// system accent and appearance live.
  static let aurora = InstallerPalette(
    background: Pair(AuroraDesign.aurora.background),
    surface: Pair(AuroraDesign.aurora.surface),
    raised: Pair(AuroraDesign.aurora.secondaryFill),
    border: Pair(AuroraDesign.aurora.border),
    strongBorder: Pair(AuroraDesign.aurora.secondaryBorder),
    text: .system(.label),
    secondaryText: .system(.secondaryLabel),
    tertiaryText: .system(.tertiaryLabel),
    footerNoteText: Pair(AuroraDesign.aurora.secondaryText),
    primary: .system(.accent),
    onPrimary: .accessibleForeground(on: .accent),
    accent: .system(.accent),
    onAccent: .accessibleForeground(on: .accent),
    link: .system(.link),
    gradient: [.system(.accent), .system(.accent)],
    macOSSegment: Pair(0xDDE1EA, 0x262B36),
    macOSUsed: Pair(0xC4CAD6, 0x3A4252),
    noticeSurface: Pair(0xFFF6E8, 0x1B160F),
    noticeBorder: Pair(0xF0D4A8, 0x3D2E1B),
    noticeText: Pair(0x6B4A16, 0xE8C79A),
    danger: .system(.systemRed),
    dangerSurface: Pair(AuroraDesign.aurora.dangerFill),
    glow: [.system(.accent)],
    glowOpacity: 0.22,
    developer: .system(.systemOrange),
    onDeveloper: Pair(0xFFFFFF))

  /// Omarchy Mac flavour: reads shared surface/border/background tokens from
  /// `AuroraDesign.omarchy` (shared with Stage 2 Recovery & Stub Upgrader).
  static let omarchy = InstallerPalette(
    background: Pair(AuroraDesign.omarchy.background),
    surface: Pair(AuroraDesign.omarchy.surface),
    raised: Pair(AuroraDesign.omarchy.secondaryFill),
    border: Pair(AuroraDesign.omarchy.border),
    strongBorder: Pair(AuroraDesign.omarchy.secondaryBorder),
    text: .system(.label),
    secondaryText: .system(.secondaryLabel),
    tertiaryText: .system(.tertiaryLabel),
    footerNoteText: Pair(AuroraDesign.omarchy.secondaryText),
    primary: .system(.accent),
    onPrimary: .accessibleForeground(on: .accent),
    accent: .system(.accent),
    onAccent: .accessibleForeground(on: .accent),
    link: .system(.link),
    gradient: [Pair(0x3E7F1C, 0x6FB23F), Pair(0x6FB23F, 0xC2EE9E), Pair(0x3E7F1C, 0x6FB23F)],
    macOSSegment: Pair(0xDCE5DA, 0x1E2A23),
    macOSUsed: Pair(0xC3D0C0, 0x2E4236),
    noticeSurface: Pair(0xEEF8E6, 0x142018),
    noticeBorder: Pair(0xCFE6BD, 0x2A3F32),
    noticeText: Pair(0x2F5418, 0xC2EE9E),
    danger: .system(.systemRed),
    dangerSurface: Pair(AuroraDesign.omarchy.dangerFill),
    glow: [Pair(0x3E7F1C, 0x8BCF5A)],
    glowOpacity: 0.22,
    developer: .system(.systemOrange),
    onDeveloper: Pair(0xFFFFFF))
}
