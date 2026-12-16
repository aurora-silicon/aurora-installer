// Shared installer design tokens. Plain Swift with no imports, so the macOS
// installer (Stage 1) can compile the same file and both stages read one set
// of values. The values come from the 12-01 mockups
// (20261201-vibe-mockups/project/*.dc.html), which win over earlier tables.
// Light values are derived from the dark mockups; Ryan has not signed them off.

/// Colours, sizes, type, motion and shared words for both installer stages.
enum AuroraDesign {
  /// Which front end the installer presents: all distributions, or Omarchy only.
  enum Flavour: String, CaseIterable {
    case aurora, omarchy
  }

  /// The appearance Stage 1 ran in, passed to Stage 2 through install-config.
  enum Appearance: String, CaseIterable {
    case dark, light
  }

  /// An sRGB colour: 0xRRGGBB and an opacity.
  struct Colour: Equatable {
    let rgb: UInt32
    let alpha: Double

    init(_ rgb: UInt32, alpha: Double = 1) {
      self.rgb = rgb
      self.alpha = alpha
    }

    var red: Double { Double((rgb >> 16) & 0xFF) / 255 }
    var green: Double { Double((rgb >> 8) & 0xFF) / 255 }
    var blue: Double { Double(rgb & 0xFF) / 255 }
  }

  /// One colour per appearance.
  struct Pair: Equatable {
    let light: Colour
    let dark: Colour

    init(_ light: UInt32, _ dark: UInt32) {
      self.light = Colour(light)
      self.dark = Colour(dark)
    }

    init(light: Colour, dark: Colour) {
      self.light = light
      self.dark = dark
    }

    func colour(dark isDark: Bool) -> Colour { isDark ? dark : light }
  }

  /// Every colour a screen uses. Views never name a hex value.
  struct Palette: Equatable {
    /// Window background.
    var background: Pair
    /// Cards, sheets and info boxes.
    var surface: Pair
    /// Card and window borders.
    var border: Pair
    var text: Pair
    /// Running secondary text (mockup #9AA5B8).
    var secondaryText: Pair
    /// Labels of steps that are not current, footnotes (mockup #8592A6).
    var tertiaryText: Pair
    /// Lede paragraphs on centred pages (mockup #B8C1D1).
    var ledeText: Pair
    /// Field labels (mockup #C3CAD6).
    var fieldLabel: Pair
    var field: Pair
    var fieldBorder: Pair
    /// Primary button fill and the focused field border.
    var accent: Pair
    /// Label on an accent fill.
    var onAccent: Pair
    /// Accent used as text: links, the Omarchy wordmark's "/mac".
    var accentText: Pair
    /// The flow: done steps and the start of every gradient.
    var flowStart: Pair
    var flowMid: Pair
    var flowEnd: Pair
    /// Step bar segments not reached yet.
    var stepTrack: Pair
    /// Progress bar track.
    var progressTrack: Pair
    var secondaryFill: Pair
    var secondaryBorder: Pair
    /// Ring of a checklist row not reached yet, channel pill border.
    var pendingRing: Pair
    /// The "+" between the marks on the done page.
    var joiner: Pair
    /// Error badge: symbol, fill and border.
    var danger: Pair
    var dangerFill: Pair
    var dangerBorder: Pair
    /// Developer mode badge fill and label.
    var developer: Pair
    var onDeveloper: Pair
    /// Opacity of the soft glow at the top of the window (dark, light).
    var glowStrength: Pair
  }

  static func palette(_ flavour: Flavour) -> Palette {
    switch flavour {
    case .aurora: return aurora
    case .omarchy: return omarchy
    }
  }

  static let aurora = Palette(
    background: Pair(0xF6F7FA, 0x0E1117),
    surface: Pair(0xFFFFFF, 0x161B25),
    border: Pair(0xDDE2EA, 0x232A37),
    text: Pair(0x141A24, 0xE8ECF3),
    secondaryText: Pair(0x505B6E, 0x9AA5B8),
    tertiaryText: Pair(0x667186, 0x8592A6),
    ledeText: Pair(0x3A4456, 0xB8C1D1),
    fieldLabel: Pair(0x2F3848, 0xC3CAD6),
    field: Pair(0xFFFFFF, 0x1A202B),
    fieldBorder: Pair(0xC9D0DB, 0x2F3849),
    accent: Pair(0x2240AB, 0x3F5FD8),
    onAccent: Pair(0xFFFFFF, 0xFFFFFF),
    accentText: Pair(0x2240AB, 0x9DB0F5),
    flowStart: Pair(0xE08A2E, 0xF0A04B),
    flowMid: Pair(0xA79CCB, 0xC7BEE3),
    flowEnd: Pair(0x3F5FD8, 0x4A66E0),
    stepTrack: Pair(0xDDE2EA, 0x232A37),
    progressTrack: Pair(0xE3E7EE, 0x1F2633),
    secondaryFill: Pair(0xEEF1F6, 0x222938),
    secondaryBorder: Pair(0xD3D9E3, 0x2F3849),
    pendingRing: Pair(0xC9D0DB, 0x2A3242),
    joiner: Pair(0x98A1B0, 0x5B6577),
    danger: Pair(0xC62828, 0xFF8A80),
    dangerFill: Pair(0xFDECEC, 0x2A1A1A),
    dangerBorder: Pair(0xF3C4C4, 0x5A2E2E),
    developer: Pair(0xA35200, 0xFFB35C),
    onDeveloper: Pair(0xFFFFFF, 0x1A1208),
    glowStrength: Pair(
      light: Colour(0xFFFFFF, alpha: 0.6), dark: Colour(0xFFFFFF, alpha: 1)))

  static let omarchy = Palette(
    background: Pair(0xF4F8F3, 0x0F1814),
    surface: Pair(0xFFFFFF, 0x13201A),
    border: Pair(0xD5E2D7, 0x1F2D25),
    text: Pair(0x142019, 0xE3ECE5),
    secondaryText: Pair(0x4C6052, 0x94A69A),
    tertiaryText: Pair(0x617466, 0x7E9184),
    ledeText: Pair(0x34463A, 0xB6C4BA),
    fieldLabel: Pair(0x2B3A30, 0xC9D6CD),
    field: Pair(0xFFFFFF, 0x13201A),
    fieldBorder: Pair(0xC3D3C6, 0x2C4235),
    accent: Pair(0x8BCF5A, 0x8BCF5A),
    onAccent: Pair(0x0F1814, 0x0F1814),
    accentText: Pair(0x3F7A1F, 0x9BDB6A),
    flowStart: Pair(0x6FB23F, 0x8BCF5A),
    flowMid: Pair(0x9BDB6A, 0xC2EE9E),
    flowEnd: Pair(0x4E8F2A, 0x6FB23F),
    stepTrack: Pair(0xD5E2D7, 0x1F2D25),
    progressTrack: Pair(0xDDE8DF, 0x1F2D25),
    secondaryFill: Pair(0xECF3EC, 0x17241D),
    secondaryBorder: Pair(0xC3D3C6, 0x2C4235),
    pendingRing: Pair(0xC3D3C6, 0x22332A),
    joiner: Pair(0x8FA095, 0x5B6577),
    danger: Pair(0xC62828, 0xFF8A80),
    dangerFill: Pair(0xFDECEC, 0x2A1A1A),
    dangerBorder: Pair(0xF3C4C4, 0x5A2E2E),
    developer: Pair(0xA35200, 0xFFB35C),
    onDeveloper: Pair(0xFFFFFF, 0x1A1208),
    glowStrength: Pair(
      light: Colour(0xFFFFFF, alpha: 0.6), dark: Colour(0xFFFFFF, alpha: 1)))

  /// Spacing scale (points).
  enum Space {
    static let xxs: Double = 2
    static let xs: Double = 4
    static let s: Double = 8
    static let m: Double = 12
    static let l: Double = 16
    static let xl: Double = 24
    static let xxl: Double = 32
    /// Window side margin; masthead, content and footer share it.
    static let margin: Double = 40
    /// Window top to the masthead row.
    static let mastheadTop: Double = 40
    /// Masthead to the step bar.
    static let stepBarTop: Double = 18
    /// Step bar segment to its label, and between segments.
    static let stepGap: Double = 6
    /// Field label to field.
    static let labelGap: Double = 6
  }

  /// Fixed sizes (points).
  enum Size {
    static let windowWidth: Double = 840
    static let windowHeight: Double = 680
    static let windowMinWidth: Double = 800
    static let windowMinHeight: Double = 580
    /// Widest running text.
    static let textWidth: Double = 520
    /// Widest field.
    static let fieldWidth: Double = 380
    static let fieldHeight: Double = 42
    static let mastheadHeight: Double = 36
    static let mastheadMark: Double = 34
    static let omarchyMastheadMark: Double = 36
    static let machineGlyphWidth: Double = 30
    static let machineGlyphHeight: Double = 22
    static let stepBarHeight: Double = 4
    static let progressHeight: Double = 8
    static let checklistDot: Double = 16
    static let checklistRing: Double = 2
    static let buttonHeight: Double = 38
    static let buttonMinWidth: Double = 92
    static let primaryPadding: Double = 24
    static let secondaryPadding: Double = 18
    static let doneMark: Double = 64
    static let doneCardWidth: Double = 220
    static let doneSymbol: Double = 20
    static let issueBadge: Double = 44
    static let sheetWidth: Double = 440
    static let wideSheetWidth: Double = 520
  }

  enum Radius {
    static let window: Double = 14
    static let card: Double = 12
    static let control: Double = 10
    static let bar: Double = 4
    static let omarchyBar: Double = 2
  }

  enum Weight: Equatable {
    case regular, medium, semibold, bold
  }

  /// A text style: size, weight, whether it is monospaced, letter spacing.
  struct TextStyle: Equatable {
    let size: Double
    let weight: Weight
    var monospaced = false
    /// Extra space between letters, in points (the mockups' em values × size).
    var tracking: Double = 0
  }

  enum Typography {
    static let pageTitle = TextStyle(size: 24, weight: .bold, tracking: -0.48)
    static let doneTitle = TextStyle(size: 34, weight: .bold, tracking: -0.68)
    static let sheetTitle = TextStyle(size: 17, weight: .semibold)
    static let mastheadTitle = TextStyle(size: 17, weight: .semibold)
    static let omarchyWordmark = TextStyle(size: 16, weight: .bold, monospaced: true)
    static let lede = TextStyle(size: 15, weight: .regular)
    static let body = TextStyle(size: 14, weight: .regular)
    static let emphasis = TextStyle(size: 14, weight: .semibold)
    static let fieldLabel = TextStyle(size: 13, weight: .medium)
    static let field = TextStyle(size: 15, weight: .regular)
    static let checklist = TextStyle(size: 13, weight: .regular)
    static let checklistCurrent = TextStyle(size: 13, weight: .medium)
    static let detail = TextStyle(size: 12, weight: .regular)
    static let stepLabel = TextStyle(size: 12, weight: .medium)
    static let omarchyStepLabel = TextStyle(size: 11, weight: .regular, monospaced: true)
    static let pill = TextStyle(size: 12, weight: .medium)
    static let machineName = TextStyle(size: 13, weight: .semibold)
    static let machineChip = TextStyle(size: 12, weight: .regular)
    static let cardValue = TextStyle(size: 15, weight: .semibold)
    static let primaryButton = TextStyle(size: 14, weight: .bold)
    static let secondaryButton = TextStyle(size: 14, weight: .medium)
    static let link = TextStyle(size: 13, weight: .medium)
    static let joiner = TextStyle(size: 26, weight: .regular)
    static let technical = TextStyle(size: 11, weight: .regular, monospaced: true)
  }

  /// Durations in seconds; one easing curve.
  enum Motion {
    static let fast = 0.12
    static let standard = 0.2
    static let pageFade = 0.22
    static let celebrate = 0.6
    static let shimmerPeriod = 2.4
    /// Cubic Bézier control points (0.2, 0, 0, 1).
    static let easing: (Double, Double, Double, Double) = (0.2, 0, 0, 1)
    static let hoverLighten = 0.08
    static let pressDarken = 0.10
    static let disabledOpacity = 0.45
    static let primaryGlowOpacity = 0.35
    static let primaryGlowRadius = 10.0
    static let primaryGlowOffset = 6.0
  }

  /// Words both stages share.
  enum Copy {
    /// The four steps, in order. Stage 2 is always on the last one.
    static func steps(_ flavour: Flavour) -> [String] {
      switch flavour {
      case .aurora: return ["Choose", "Space", "Install", "Finish"]
      case .omarchy: return ["Welcome", "Space", "Install", "Finish"]
      }
    }

    /// How the step bar writes a step: Omarchy numbers them in lower case.
    static func stepLabel(_ flavour: Flavour, index: Int) -> String {
      let name = steps(flavour)[index]
      switch flavour {
      case .aurora: return name
      case .omarchy:
        return (index < 9 ? "0" : "") + String(index + 1) + " " + name.lowercased()
      }
    }

    /// What VoiceOver reads for the step bar.
    static func stepAccessibility(_ flavour: Flavour, index: Int) -> String {
      let all = steps(flavour)
      return "Step \(index + 1) of \(all.count), \(all[index])"
    }

    static func productName(_ flavour: Flavour) -> String {
      switch flavour {
      case .aurora: return "Aurora Installer"
      case .omarchy: return "Omarchy Mac Installer"
      }
    }

    /// The Omarchy masthead wordmark: name, then the accent suffix.
    static let omarchyWordmark = ("omarchy", "/mac")

    /// What gets installed when install-config doesn't name it.
    static func defaultSystemName(_ flavour: Flavour) -> String {
      switch flavour {
      case .aurora: return "Aurora"
      case .omarchy: return "Omarchy"
      }
    }

    /// The channel pill's text, or nil for the stable channel.
    static func channelLabel(_ channel: String?) -> String? {
      guard let channel, !channel.isEmpty, channel.lowercased() != "stable" else { return nil }
      return channel.prefix(1).uppercased() + channel.dropFirst().lowercased()
    }
  }
}
