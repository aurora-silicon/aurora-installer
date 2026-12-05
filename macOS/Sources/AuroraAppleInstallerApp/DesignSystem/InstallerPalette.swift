import AppKit
import SwiftUI

/// A flavour's colours, each a light and a dark value. Components read them
/// from `\.installerFlavour`; nothing else in the app names a hex value.
struct InstallerPalette: Sendable, Equatable {
  /// One colour in the light and the dark appearance, as 0xRRGGBB.
  struct Pair: Sendable, Equatable {
    let light: UInt32
    let dark: UInt32
    init(_ light: UInt32, _ dark: UInt32) {
      self.light = light
      self.dark = dark
    }
    /// The same value in both appearances.
    init(_ both: UInt32) { self.init(both, both) }

    var color: Color { Color(nsColor: nsColor) }
    var nsColor: NSColor {
      let light = light
      let dark = dark
      return NSColor(name: nil) { appearance in
        let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        return NSColor(hex: isDark ? dark : light)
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
  /// The brand gradient: the step bar's current step, the new system's part
  /// of the disk bar, the progress fill. Two or more stops.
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
  /// The Aurora logo's colours: orange #F0A04B to lavender #C7BEE3 to blue
  /// #4A66E0, on the mockups' night background. The light values keep the
  /// same hues at readable contrast on white.
  static let aurora = InstallerPalette(
    background: Pair(0xF6F7FB, 0x0E1117),
    surface: Pair(0xFFFFFF, 0x161B25),
    raised: Pair(0xEDEFF5, 0x222938),
    border: Pair(0xE1E5EE, 0x232A37),
    strongBorder: Pair(0xD3D8E3, 0x2F3849),
    text: Pair(0x12151C, 0xE8ECF3),
    secondaryText: Pair(0x4E586A, 0x9AA5B8),
    tertiaryText: Pair(0x6A7487, 0x8592A6),
    primary: Pair(0x3F5FD8, 0x3F5FD8),
    onPrimary: Pair(0xFFFFFF),
    accent: Pair(0xB8681A, 0xF0A04B),
    onAccent: Pair(0xFFFFFF, 0x1A1208),
    link: Pair(0x3451C4, 0x9DB0F5),
    gradient: [Pair(0xF0A04B), Pair(0xC7BEE3), Pair(0x4A66E0)],
    macOSSegment: Pair(0xDDE1EA, 0x2B3240),
    macOSUsed: Pair(0xC4CAD6, 0x3E4757),
    noticeSurface: Pair(0xFFF5E6, 0x1E1A14),
    noticeBorder: Pair(0xF2D7AE, 0x3A2E1F),
    noticeText: Pair(0x6B4A16, 0xE8C79A),
    danger: Pair(0xC9302C, 0xFF8A80),
    dangerSurface: Pair(0xFDECEA, 0x2A1A1A),
    glow: [Pair(0xF0A04B), Pair(0x3F5FD8)],
    glowOpacity: 0.14,
    developer: Pair(0xA35200, 0xFFB35C),
    onDeveloper: Pair(0xFFFFFF, 0x1A1208))

  /// Omarchy's Osaka Jade: green #8BCF5A on #0F1814.
  static let omarchy = InstallerPalette(
    background: Pair(0xF4F8F3, 0x0F1814),
    surface: Pair(0xFFFFFF, 0x142019),
    raised: Pair(0xE8F0E6, 0x1F2D25),
    border: Pair(0xD9E5D6, 0x1F2D25),
    strongBorder: Pair(0xC6D6C2, 0x2E4236),
    text: Pair(0x101A14, 0xE3ECE5),
    secondaryText: Pair(0x4A5E51, 0x94A69A),
    tertiaryText: Pair(0x5F7366, 0x7E9184),
    primary: Pair(0x3E7F1C, 0x8BCF5A),
    onPrimary: Pair(0xFFFFFF, 0x0F1814),
    accent: Pair(0x3E7F1C, 0x8BCF5A),
    onAccent: Pair(0xFFFFFF, 0x0F1814),
    link: Pair(0x2F6A12, 0xC2EE9E),
    gradient: [Pair(0x6FB23F), Pair(0xC2EE9E), Pair(0x6FB23F)],
    macOSSegment: Pair(0xDCE5DA, 0x1F2D25),
    macOSUsed: Pair(0xC3D0C0, 0x2E4236),
    noticeSurface: Pair(0xEEF8E6, 0x16241B),
    noticeBorder: Pair(0xCFE6BD, 0x2C4235),
    noticeText: Pair(0x2F5418, 0xC2EE9E),
    danger: Pair(0xC2334F, 0xF7768E),
    dangerSurface: Pair(0xFCEBEE, 0x2A161B),
    glow: [Pair(0x8BCF5A), Pair(0x2C4235)],
    glowOpacity: 0.12,
    developer: Pair(0x8A5A00, 0xE0AF68),
    onDeveloper: Pair(0xFFFFFF, 0x0F1814))
}
