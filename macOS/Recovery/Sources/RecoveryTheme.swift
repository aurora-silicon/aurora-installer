import AppKit

/// The installer's buttons, drawn from the flavour palette as in the mockups:
/// a filled accent primary with a soft glow, an outlined secondary, and a
/// link. They stay `NSButton`s, so titles, key equivalents, enabling, focus
/// and accessibility behave as AppKit's own.
class RecoveryStyledButton: NSButton {
  enum Role { case primary, secondary, link }

  let role: Role
  private var hovering = false {
    didSet { if hovering != oldValue { restyle() } }
  }
  private var trackingArea: NSTrackingArea?

  init(role: Role, title: String, target: AnyObject?, action: Selector?) {
    self.role = role
    super.init(frame: .zero)
    self.title = title
    self.target = target
    self.action = action
    isBordered = false
    setButtonType(.momentaryChange)
    wantsLayer = true
    focusRingType = .exterior
    translatesAutoresizingMaskIntoConstraints = false
    let style: AuroraDesign.TextStyle
    switch role {
    case .primary:
      style = AuroraDesign.Typography.primaryButton
      contentTintColor = AuroraStyle.color(\.onAccent)
    case .secondary:
      style = AuroraDesign.Typography.secondaryButton
      contentTintColor = AuroraStyle.color(\.text)
    case .link:
      style = AuroraDesign.Typography.link
      contentTintColor = AuroraStyle.color(\.accentText)
    }
    font = AuroraStyle.font(style)
    restyle()
  }

  required init?(coder: NSCoder) { fatalError("Use the programmatic initializer") }

  override var intrinsicContentSize: NSSize {
    let text = (title as NSString).size(withAttributes: [.font: font ?? AuroraTheme.body])
    let padding: Double
    switch role {
    case .primary: padding = AuroraDesign.Size.primaryPadding
    case .secondary: padding = AuroraDesign.Size.secondaryPadding
    case .link: padding = AuroraDesign.Space.xs
    }
    let width = ceil(text.width) + CGFloat(padding * 2)
    return NSSize(
      width: role == .link ? width : max(CGFloat(AuroraDesign.Size.buttonMinWidth), width),
      height: AuroraTheme.buttonHeight)
  }

  override var title: String {
    didSet { invalidateIntrinsicContentSize() }
  }

  override var isEnabled: Bool {
    didSet { restyle() }
  }

  override var isHighlighted: Bool {
    didSet { restyle() }
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    restyle()
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let trackingArea { removeTrackingArea(trackingArea) }
    let area = NSTrackingArea(
      rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
      owner: self, userInfo: nil)
    addTrackingArea(area)
    trackingArea = area
  }

  override func mouseEntered(with event: NSEvent) { hovering = true }
  override func mouseExited(with event: NSEvent) { hovering = false }

  override func drawFocusRingMask() {
    let radius = CGFloat(AuroraDesign.Radius.control)
    NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
  }

  override var focusRingMaskBounds: NSRect { bounds }

  /// Layer colours don't follow the appearance by themselves, so this runs on
  /// every appearance or state change.
  private func restyle() {
    guard let layer else { return }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    defer { CATransaction.commit() }
    let appearance = effectiveAppearance
    layer.cornerRadius = CGFloat(AuroraDesign.Radius.control)
    layer.masksToBounds = false
    alphaValue = isEnabled ? 1 : CGFloat(AuroraDesign.Motion.disabledOpacity)
    func shade(_ token: KeyPath<AuroraDesign.Palette, AuroraDesign.Pair>) -> CGColor {
      var color = AuroraStyle.nsColor(
        AuroraStyle.palette[keyPath: token].colour(dark: AuroraStyle.isDark(appearance)))
      if isEnabled && isHighlighted {
        color =
          color.blended(withFraction: CGFloat(AuroraDesign.Motion.pressDarken), of: .black)
          ?? color
      } else if isEnabled && hovering {
        color =
          color.blended(withFraction: CGFloat(AuroraDesign.Motion.hoverLighten), of: .white)
          ?? color
      }
      return color.cgColor
    }
    switch role {
    case .primary:
      layer.backgroundColor = shade(\.accent)
      layer.borderWidth = 0
      layer.shadowColor = AuroraStyle.cgColor(\.accent, in: appearance)
      layer.shadowOpacity = isEnabled ? Float(AuroraDesign.Motion.primaryGlowOpacity) : 0
      layer.shadowRadius = CGFloat(AuroraDesign.Motion.primaryGlowRadius)
      layer.shadowOffset = CGSize(width: 0, height: -AuroraDesign.Motion.primaryGlowOffset)
    case .secondary:
      layer.backgroundColor = shade(\.secondaryFill)
      layer.borderWidth = 1
      layer.borderColor = AuroraStyle.cgColor(\.secondaryBorder, in: appearance)
      layer.shadowOpacity = 0
    case .link:
      layer.backgroundColor = nil
      layer.borderWidth = 0
      layer.shadowOpacity = 0
    }
  }
}

/// A step's primary action: accent-filled, the window's default button.
final class RecoveryPrimaryButton: RecoveryStyledButton {
  init(title: String, target: AnyObject?, action: Selector?) {
    super.init(role: .primary, title: title, target: target, action: action)
  }

  required init?(coder: NSCoder) { fatalError("Use the programmatic initializer") }
}

/// The same shape and height as RecoveryPrimaryButton, outlined, without the
/// default (Return) emphasis, so paired buttons match.
final class RecoverySecondaryButton: RecoveryStyledButton {
  init(title: String, target: AnyObject?, action: Selector?) {
    super.init(role: .secondary, title: title, target: target, action: action)
  }

  required init?(coder: NSCoder) { fatalError("Use the programmatic initializer") }
}

/// A link-style action in the accent text colour.
final class RecoveryTextButton: RecoveryStyledButton {
  init(title: String, target: AnyObject?, action: Selector?) {
    super.init(role: .link, title: title, target: target, action: action)
  }

  required init?(coder: NSCoder) { fatalError("Use the programmatic initializer") }
}

/// The error mark of the message pattern: a symbol in a tinted rounded square.
final class RecoveryIssueBadge: AuroraLayerView {
  private let image = NSImageView()

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    let side = CGFloat(AuroraDesign.Size.issueBadge)
    image.translatesAutoresizingMaskIntoConstraints = false
    image.image = AuroraStyle.symbol("exclamationmark.circle", label: "Problem")
    image.contentTintColor = AuroraStyle.color(\.danger)
    image.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 20, weight: .semibold)
    // A system without the symbol shows a plain "!" in its place.
    let mark: NSView
    if image.image != nil {
      mark = image
    } else {
      mark = AuroraStyle.label(
        "!", AuroraDesign.TextStyle(size: 20, weight: .bold), color: AuroraStyle.color(\.danger),
        alignment: .center)
    }
    addSubview(mark)
    NSLayoutConstraint.activate([
      widthAnchor.constraint(equalToConstant: side),
      heightAnchor.constraint(equalToConstant: side),
      mark.centerXAnchor.constraint(equalTo: centerXAnchor),
      mark.centerYAnchor.constraint(equalTo: centerYAnchor),
    ])
    setAccessibilityElement(false)
  }

  required init?(coder: NSCoder) { fatalError("Use the programmatic initializer") }

  override func paint(_ layer: CALayer) {
    layer.cornerRadius = CGFloat(AuroraDesign.Radius.card)
    layer.backgroundColor = cg(\.dangerFill)
    layer.borderWidth = 1
    layer.borderColor = cg(\.dangerBorder)
  }
}
