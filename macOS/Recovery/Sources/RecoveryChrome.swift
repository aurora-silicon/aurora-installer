import AppKit

// The window chrome and page parts shared by every screen, after the 12-01
// mockups: backdrop glow, masthead, step bar, progress bar, checklist rows,
// fields and info cards. Colours resolve per appearance in `paint(_:)`.

/// The window background with the soft flavour glow at its top.
final class RecoveryBackdrop: AuroraLayerView {
  private let glow = CAGradientLayer()
  /// The done page's larger, brighter glow.
  var celebrating = false { didSet { needsDisplay = true } }

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    translatesAutoresizingMaskIntoConstraints = true
    glow.type = .radial
    glow.startPoint = CGPoint(x: 0.5, y: 0.5)
    glow.endPoint = CGPoint(x: 1, y: 1)
    layer?.addSublayer(glow)
  }

  required init?(coder: NSCoder) { fatalError("Use the programmatic initializer") }

  override func paint(_ layer: CALayer) {
    layer.backgroundColor = cg(\.background)
    let strength = AuroraStyle.palette.glowStrength.colour(
      dark: AuroraStyle.isDark(effectiveAppearance)
    ).alpha
    // Mockup: an ellipse 640 x 320 whose centre sits 20 pt above the window
    // (Stage 1), or 800 x 380 and brighter on the done page.
    let size = celebrating ? CGSize(width: 800, height: 380) : CGSize(width: 640, height: 320)
    let overhang: CGFloat = celebrating ? 120 : 180
    glow.frame = CGRect(
      x: (bounds.width - size.width) / 2, y: bounds.height + overhang - size.height,
      width: size.width, height: size.height)
    let (first, second) = celebrating ? (0.22, 0.12) : (0.12, 0.08)
    glow.colors = [
      cg(\.flowStart, alpha: first * strength), cg(\.flowEnd, alpha: second * strength),
      cg(\.background, alpha: 0),
    ]
    glow.locations = [0, 0.5, 1]
  }
}

/// A brand or system mark: the image when there is one, else a monogram.
enum RecoveryMark {
  static func view(_ image: NSImage?, monogram: String, side: Double, label: String) -> NSView {
    let view: NSView
    if let image {
      let imageView = NSImageView()
      imageView.image = image
      imageView.imageScaling = .scaleProportionallyUpOrDown
      view = imageView
    } else {
      view = RecoveryMonogram(text: monogram, side: side)
    }
    view.translatesAutoresizingMaskIntoConstraints = false
    view.setAccessibilityElement(false)
    view.toolTip = nil
    view.setAccessibilityLabel(label)
    NSLayoutConstraint.activate([
      view.widthAnchor.constraint(equalToConstant: CGFloat(side)),
      view.heightAnchor.constraint(equalToConstant: CGFloat(side)),
    ])
    return view
  }

  /// One or two letters for a system without a bundled logo.
  static func monogram(_ name: String) -> String {
    let words = name.split(separator: " ").filter { $0.first?.isLetter == true }
    let letters = words.prefix(2).compactMap { $0.first.map(String.init) }.joined()
    return letters.isEmpty ? "?" : letters.uppercased()
  }
}

/// A rounded square holding a monogram, for marks without a bundled logo.
final class RecoveryMonogram: AuroraLayerView {
  private let side: Double

  init(text: String, side: Double) {
    self.side = side
    super.init(frame: .zero)
    let label = AuroraStyle.label(
      text, AuroraDesign.TextStyle(size: side * 0.4, weight: .semibold),
      color: AuroraTheme.text, alignment: .center)
    addSubview(label)
    NSLayoutConstraint.activate([
      label.centerXAnchor.constraint(equalTo: centerXAnchor),
      label.centerYAnchor.constraint(equalTo: centerYAnchor),
    ])
  }

  required init?(coder: NSCoder) { fatalError("Use the programmatic initializer") }

  override func paint(_ layer: CALayer) {
    layer.cornerRadius = CGFloat(side * 0.22)
    layer.backgroundColor = cg(\.surface)
    layer.borderWidth = 1
    layer.borderColor = cg(\.border)
  }
}

/// The release channel in a capsule beside the product name.
final class RecoveryChannelPill: AuroraLayerView {
  init(_ text: String) {
    super.init(frame: .zero)
    let label = AuroraStyle.label(
      text, AuroraDesign.Typography.pill, color: AuroraTheme.secondaryText)
    label.maximumNumberOfLines = 1
    label.setContentCompressionResistancePriority(.required, for: .horizontal)
    addSubview(label)
    NSLayoutConstraint.activate([
      label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
      label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
      label.topAnchor.constraint(equalTo: topAnchor, constant: 3),
      label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -3),
    ])
    setAccessibilityElement(true)
    setAccessibilityRole(.staticText)
    setAccessibilityLabel(text + " channel")
    label.setAccessibilityElement(false)
  }

  required init?(coder: NSCoder) { fatalError("Use the programmatic initializer") }

  override func paint(_ layer: CALayer) {
    layer.cornerRadius = bounds.height / 2
    layer.borderWidth = 1
    layer.borderColor = cg(\.pendingRing)
  }
}

/// The outline of this Mac: a laptop, or a display on a stand.
final class RecoveryMachineGlyph: NSView {
  private let laptop: Bool

  init(laptop: Bool) {
    self.laptop = laptop
    super.init(frame: .zero)
    translatesAutoresizingMaskIntoConstraints = false
    setAccessibilityElement(false)
    NSLayoutConstraint.activate([
      widthAnchor.constraint(equalToConstant: CGFloat(AuroraDesign.Size.machineGlyphWidth)),
      heightAnchor.constraint(equalToConstant: CGFloat(AuroraDesign.Size.machineGlyphHeight)),
    ])
  }

  required init?(coder: NSCoder) { fatalError("Use the programmatic initializer") }

  override var isFlipped: Bool { true }

  override func draw(_ dirtyRect: NSRect) {
    // The mockups' 30 x 22 outline, drawn in the text colour.
    AuroraTheme.text.setStroke()
    let screen = NSBezierPath(
      roundedRect: laptop
        ? NSRect(x: 5, y: 2, width: 20, height: 14) : NSRect(x: 3, y: 1, width: 24, height: 15),
      xRadius: 1.6, yRadius: 1.6)
    screen.lineWidth = 1.5
    screen.stroke()
    let base = NSBezierPath()
    base.lineWidth = 1.5
    base.lineJoinStyle = .round
    if laptop {
      base.move(to: NSPoint(x: 1.5, y: 18.5))
      base.line(to: NSPoint(x: 28.5, y: 18.5))
      base.line(to: NSPoint(x: 27.3, y: 20.1))
      base.line(to: NSPoint(x: 2.7, y: 20.1))
      base.close()
    } else {
      base.move(to: NSPoint(x: 15, y: 16))
      base.line(to: NSPoint(x: 15, y: 20))
      base.move(to: NSPoint(x: 10, y: 20.5))
      base.line(to: NSPoint(x: 20, y: 20.5))
    }
    base.stroke()
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsDisplay = true
  }
}

/// Mark, product name, channel; this Mac's name and chip at the trailing edge.
final class RecoveryMasthead: NSView {
  init(
    flavour: AuroraDesign.Flavour, product: String, mark: NSImage?, channel: String?,
    machine: (name: String, chip: String)
  ) {
    super.init(frame: .zero)
    translatesAutoresizingMaskIntoConstraints = false

    let side =
      flavour == .omarchy
      ? AuroraDesign.Size.omarchyMastheadMark : AuroraDesign.Size.mastheadMark
    let markView = RecoveryMark.view(
      mark, monogram: RecoveryMark.monogram(product), side: side, label: product)
    let name: NSTextField
    switch flavour {
    case .aurora:
      name = AuroraStyle.label(
        product, AuroraDesign.Typography.mastheadTitle, color: AuroraTheme.text)
    case .omarchy:
      let (word, suffix) = AuroraDesign.Copy.omarchyWordmark
      let style = AuroraDesign.Typography.omarchyWordmark
      let text = NSMutableAttributedString(
        attributedString: AuroraStyle.text(word, style, color: AuroraTheme.text))
      text.append(AuroraStyle.text(suffix, style, color: AuroraTheme.link))
      name = NSTextField(labelWithAttributedString: text)
      name.translatesAutoresizingMaskIntoConstraints = false
      name.setAccessibilityLabel(product)
    }
    name.maximumNumberOfLines = 1
    name.setContentCompressionResistancePriority(.required, for: .horizontal)
    let brand = NSStackView(views: [markView, name])
    brand.orientation = .horizontal
    brand.alignment = .centerY
    brand.spacing = CGFloat(AuroraDesign.Space.m)
    if let channel { brand.addArrangedSubview(RecoveryChannelPill(channel)) }
    brand.translatesAutoresizingMaskIntoConstraints = false
    brand.setHuggingPriority(.required, for: .horizontal)
    addSubview(brand)

    let machineName = AuroraStyle.label(
      machine.name, AuroraDesign.Typography.machineName, color: AuroraTheme.text)
    let chip = AuroraStyle.label(
      machine.chip, AuroraDesign.Typography.machineChip, color: AuroraTheme.secondaryText)
    for label in [machineName, chip] {
      label.maximumNumberOfLines = 1
      label.lineBreakMode = .byTruncatingMiddle
      label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
      label.toolTip = label.stringValue
    }
    let lines = NSStackView(views: [machineName, chip])
    lines.orientation = .vertical
    lines.alignment = .leading
    lines.spacing = 1
    let glyph = RecoveryMachineGlyph(laptop: machine.name.hasPrefix("MacBook"))
    let device = NSStackView(views: [glyph, lines])
    device.orientation = .horizontal
    device.alignment = .centerY
    device.spacing = 10
    device.translatesAutoresizingMaskIntoConstraints = false
    device.setAccessibilityElement(true)
    device.setAccessibilityRole(.staticText)
    device.setAccessibilityLabel(machine.name + ", " + machine.chip)
    addSubview(device)

    NSLayoutConstraint.activate([
      heightAnchor.constraint(equalToConstant: CGFloat(AuroraDesign.Size.mastheadHeight)),
      brand.leadingAnchor.constraint(equalTo: leadingAnchor),
      brand.centerYAnchor.constraint(equalTo: centerYAnchor),
      device.trailingAnchor.constraint(equalTo: trailingAnchor),
      device.centerYAnchor.constraint(equalTo: centerYAnchor),
      device.leadingAnchor.constraint(
        greaterThanOrEqualTo: brand.trailingAnchor, constant: CGFloat(AuroraDesign.Space.l)),
    ])
  }

  required init?(coder: NSCoder) { fatalError("Use the programmatic initializer") }
}

/// One segment of the step bar: done, current (the flow gradient) or ahead.
final class RecoveryStepSegment: AuroraLayerView {
  enum State { case done, current, ahead }
  private let state: State
  private let radius: Double
  private let gradient = CAGradientLayer()

  init(_ state: State, radius: Double) {
    self.state = state
    self.radius = radius
    super.init(frame: .zero)
    gradient.startPoint = CGPoint(x: 0, y: 0.5)
    gradient.endPoint = CGPoint(x: 1, y: 0.5)
    layer?.addSublayer(gradient)
    heightAnchor.constraint(equalToConstant: CGFloat(AuroraDesign.Size.stepBarHeight)).isActive =
      true
  }

  required init?(coder: NSCoder) { fatalError("Use the programmatic initializer") }

  override func paint(_ layer: CALayer) {
    layer.cornerRadius = CGFloat(radius)
    layer.masksToBounds = true
    gradient.frame = layer.bounds
    switch state {
    case .done:
      layer.backgroundColor = cg(\.flowStart)
      gradient.isHidden = true
    case .current:
      layer.backgroundColor = nil
      gradient.isHidden = false
      gradient.colors = [cg(\.flowStart), cg(\.flowMid), cg(\.flowEnd)]
    case .ahead:
      layer.backgroundColor = cg(\.stepTrack)
      gradient.isHidden = true
    }
  }
}

/// The four installer steps; Stage 2 is the last one.
final class RecoveryStepBar: NSView {
  init(flavour: AuroraDesign.Flavour, current: Int) {
    super.init(frame: .zero)
    translatesAutoresizingMaskIntoConstraints = false
    let row = NSStackView()
    row.orientation = .horizontal
    row.distribution = .fillEqually
    row.spacing = CGFloat(AuroraDesign.Space.stepGap)
    row.translatesAutoresizingMaskIntoConstraints = false
    let steps = AuroraDesign.Copy.steps(flavour)
    for index in steps.indices {
      let state: RecoveryStepSegment.State =
        index < current ? .done : index == current ? .current : .ahead
      let segment = RecoveryStepSegment(
        state,
        radius: flavour == .omarchy ? AuroraDesign.Radius.omarchyBar : AuroraDesign.Radius.bar)
      let label = AuroraStyle.label(
        AuroraDesign.Copy.stepLabel(flavour, index: index),
        flavour == .omarchy
          ? AuroraDesign.Typography.omarchyStepLabel : AuroraDesign.Typography.stepLabel,
        color: index == current ? AuroraTheme.text : AuroraTheme.tertiaryText)
      label.maximumNumberOfLines = 1
      label.setAccessibilityElement(false)
      let column = NSStackView(views: [segment, label])
      column.orientation = .vertical
      column.alignment = .leading
      column.spacing = CGFloat(AuroraDesign.Space.stepGap)
      segment.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
      row.addArrangedSubview(column)
    }
    addSubview(row)
    NSLayoutConstraint.activate([
      row.leadingAnchor.constraint(equalTo: leadingAnchor),
      row.trailingAnchor.constraint(equalTo: trailingAnchor),
      row.topAnchor.constraint(equalTo: topAnchor),
      row.bottomAnchor.constraint(equalTo: bottomAnchor),
    ])
    setAccessibilityElement(true)
    setAccessibilityRole(.staticText)
    setAccessibilityLabel(AuroraDesign.Copy.stepAccessibility(flavour, index: current))
  }

  required init?(coder: NSCoder) { fatalError("Use the programmatic initializer") }
}

/// The finishing bar: the flow gradient fills the done part and drifts along
/// it while work runs. Reduce Motion keeps it still.
final class RecoveryProgressBar: AuroraLayerView {
  var fraction: Double = 0 {
    didSet {
      guard fraction != oldValue else { return }
      needsDisplay = true
      setAccessibilityValue(String(Int((min(max(fraction, 0), 1) * 100).rounded())) + "%")
    }
  }
  private let fill = CALayer()
  private let flow = CAGradientLayer()
  // Double, not CGFloat: a stored CGFloat's field record refers to CGFloat's
  // type descriptor in the Swift CoreFoundation overlay, which the macOS 13.5
  // Recovery stub lacks (build-app.sh's link check).
  private var shimmerWidth: Double = 0
  private var motionObserver: NSObjectProtocol?

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    fill.masksToBounds = true
    flow.startPoint = CGPoint(x: 0, y: 0.5)
    flow.endPoint = CGPoint(x: 1, y: 0.5)
    fill.addSublayer(flow)
    layer?.addSublayer(fill)
    heightAnchor.constraint(equalToConstant: CGFloat(AuroraDesign.Size.progressHeight)).isActive =
      true
    setAccessibilityElement(true)
    setAccessibilityRole(.progressIndicator)
    setAccessibilityValue("0%")
    motionObserver = NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil,
      queue: .main
    ) { [weak self] _ in self?.needsDisplay = true }
  }

  required init?(coder: NSCoder) { fatalError("Use the programmatic initializer") }

  deinit {
    if let motionObserver { NSWorkspace.shared.notificationCenter.removeObserver(motionObserver) }
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    needsDisplay = true
  }

  override func paint(_ layer: CALayer) {
    let height = bounds.height
    let width = bounds.width
    layer.cornerRadius = height / 2
    layer.masksToBounds = true
    layer.backgroundColor = cg(\.progressTrack)
    let done = width * CGFloat(min(max(fraction, 0), 1))
    fill.frame = CGRect(x: 0, y: 0, width: done, height: height)
    fill.cornerRadius = height / 2
    // Two periods of the flow, each as wide as the bar, so sliding one period
    // to the right repeats seamlessly.
    flow.frame = CGRect(x: 0, y: 0, width: width * 2, height: height)
    let start = cg(\.flowStart)
    let mid = cg(\.flowMid)
    let end = cg(\.flowEnd)
    flow.colors = [start, mid, end, start, mid, end, start]
    let moving = !AuroraStyle.reduceMotion && window != nil && fraction > 0 && fraction < 1
    if moving && (flow.animation(forKey: "shimmer") == nil || shimmerWidth != Double(width)) {
      let shimmer = CABasicAnimation(keyPath: "transform.translation.x")
      // NSNumber from Double: boxing a CGFloat into Any needs CGFloat's type
      // metadata, which lives in the Swift CoreFoundation overlay that the
      // macOS 13.5 Recovery stub lacks (build-app.sh's link check).
      shimmer.fromValue = NSNumber(value: -Double(width))
      shimmer.toValue = NSNumber(value: 0.0)
      shimmer.duration = AuroraDesign.Motion.shimmerPeriod
      shimmer.repeatCount = .infinity
      shimmer.timingFunction = CAMediaTimingFunction(name: .linear)
      flow.add(shimmer, forKey: "shimmer")
      shimmerWidth = Double(width)
    } else if !moving {
      flow.removeAnimation(forKey: "shimmer")
    }
  }
}

/// A finishing step: done (filled dot), current (ring) or not reached yet.
final class RecoveryChecklistRow: NSStackView {
  enum State { case done, current, ahead }

  private let dot = Dot()
  private let label: NSTextField

  var state: State = .ahead {
    didSet { if state != oldValue { apply() } }
  }

  init(_ text: String, state: State) {
    label = AuroraStyle.label(text, AuroraDesign.Typography.checklist, color: AuroraTheme.text)
    self.state = state
    super.init(frame: .zero)
    orientation = .horizontal
    alignment = .centerY
    spacing = 10
    translatesAutoresizingMaskIntoConstraints = false
    addArrangedSubview(dot)
    addArrangedSubview(label)
    apply()
  }

  required init?(coder: NSCoder) { fatalError("Use the programmatic initializer") }

  private func apply() {
    dot.state = state
    switch state {
    case .done:
      label.font = AuroraStyle.font(AuroraDesign.Typography.checklist)
      label.textColor = AuroraTheme.secondaryText
      label.setAccessibilityValue("Done")
    case .current:
      label.font = AuroraStyle.font(AuroraDesign.Typography.checklistCurrent)
      label.textColor = AuroraTheme.text
      label.setAccessibilityValue("In progress")
    case .ahead:
      label.font = AuroraStyle.font(AuroraDesign.Typography.checklist)
      label.textColor = AuroraTheme.tertiaryText
      label.setAccessibilityValue("Not started")
    }
  }

  final class Dot: AuroraLayerView {
    var state: State = .ahead { didSet { needsDisplay = true } }

    override init(frame frameRect: NSRect) {
      super.init(frame: frameRect)
      let side = CGFloat(AuroraDesign.Size.checklistDot)
      NSLayoutConstraint.activate([
        widthAnchor.constraint(equalToConstant: side),
        heightAnchor.constraint(equalToConstant: side),
      ])
      setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError("Use the programmatic initializer") }

    override func paint(_ layer: CALayer) {
      layer.cornerRadius = CGFloat(AuroraDesign.Size.checklistDot / 2)
      switch state {
      case .done:
        layer.backgroundColor = cg(\.flowStart)
        layer.borderWidth = 0
      case .current:
        layer.backgroundColor = nil
        layer.borderWidth = CGFloat(AuroraDesign.Size.checklistRing)
        layer.borderColor = cg(\.flowMid)
      case .ahead:
        layer.backgroundColor = nil
        layer.borderWidth = CGFloat(AuroraDesign.Size.checklistRing)
        layer.borderColor = cg(\.pendingRing)
      }
    }
  }
}

/// A text field in the mockups' style: a rounded box whose border takes the
/// accent while the field is being edited. The field itself stays an
/// ordinary (or secure) `NSTextField`.
final class RecoveryFieldBox: AuroraLayerView {
  let field: NSTextField
  private var editing = false
  private var enabled = true
  private var updateObserver: NSObjectProtocol?

  init(_ field: NSTextField, width: Double = AuroraDesign.Size.fieldWidth) {
    self.field = field
    super.init(frame: .zero)
    field.isBezeled = false
    field.isBordered = false
    field.drawsBackground = false
    field.focusRingType = .none
    field.font = AuroraStyle.font(AuroraDesign.Typography.field)
    field.textColor = AuroraTheme.text
    field.usesSingleLineMode = true
    field.cell?.isScrollable = true
    field.cell?.wraps = false
    field.translatesAutoresizingMaskIntoConstraints = false
    addSubview(field)
    let inset = CGFloat(AuroraDesign.Space.m + 2)
    NSLayoutConstraint.activate([
      widthAnchor.constraint(equalToConstant: CGFloat(width)),
      heightAnchor.constraint(equalToConstant: CGFloat(AuroraDesign.Size.fieldHeight)),
      field.leadingAnchor.constraint(equalTo: leadingAnchor, constant: inset),
      field.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -inset),
      field.centerYAnchor.constraint(equalTo: centerYAnchor),
    ])
  }

  required init?(coder: NSCoder) { fatalError("Use the programmatic initializer") }

  deinit {
    if let updateObserver { NotificationCenter.default.removeObserver(updateObserver) }
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if let updateObserver { NotificationCenter.default.removeObserver(updateObserver) }
    updateObserver = nil
    guard let window else { return }
    // Follows focus and enabling without the controller telling it.
    updateObserver = NotificationCenter.default.addObserver(
      forName: NSWindow.didUpdateNotification, object: window, queue: .main
    ) { [weak self] _ in self?.track() }
    track()
  }

  private func track() {
    let nowEditing = field.currentEditor() != nil
    let nowEnabled = field.isEnabled
    guard nowEditing != editing || nowEnabled != enabled else { return }
    editing = nowEditing
    enabled = nowEnabled
    alphaValue = enabled ? 1 : CGFloat(AuroraDesign.Motion.disabledOpacity)
    needsDisplay = true
  }

  override func mouseDown(with event: NSEvent) {
    if field.isEnabled { window?.makeFirstResponder(field) }
  }

  override func paint(_ layer: CALayer) {
    layer.cornerRadius = CGFloat(AuroraDesign.Radius.control)
    layer.backgroundColor = cg(\.field)
    layer.borderWidth = 1.5
    layer.borderColor = editing ? cg(\.accent) : cg(\.fieldBorder)
  }
}

/// A small card on the done page: a caption and a value.
final class RecoveryInfoCard: AuroraLayerView {
  init(caption: String, value: String, mark: NSView? = nil) {
    super.init(frame: .zero)
    let top = AuroraStyle.label(
      caption, AuroraDesign.Typography.detail, color: AuroraTheme.secondaryText)
    let bottom = AuroraStyle.label(
      value, AuroraDesign.Typography.cardValue, color: AuroraTheme.text)
    bottom.maximumNumberOfLines = 1
    bottom.lineBreakMode = .byTruncatingTail
    let valueRow = NSStackView(views: [mark, bottom].compactMap { $0 })
    valueRow.orientation = .horizontal
    valueRow.alignment = .centerY
    valueRow.spacing = CGFloat(AuroraDesign.Space.s)
    let stack = NSStackView(views: [top, valueRow])
    stack.orientation = .vertical
    stack.alignment = .leading
    stack.spacing = CGFloat(AuroraDesign.Space.xs)
    stack.translatesAutoresizingMaskIntoConstraints = false
    addSubview(stack)
    NSLayoutConstraint.activate([
      widthAnchor.constraint(equalToConstant: CGFloat(AuroraDesign.Size.doneCardWidth)),
      stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18),
      stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -18),
      stack.topAnchor.constraint(equalTo: topAnchor, constant: 14),
      stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -14),
    ])
    setAccessibilityElement(true)
    setAccessibilityRole(.staticText)
    setAccessibilityLabel(caption + ": " + value)
  }

  required init?(coder: NSCoder) { fatalError("Use the programmatic initializer") }

  override func paint(_ layer: CALayer) {
    layer.cornerRadius = CGFloat(AuroraDesign.Radius.card)
    layer.backgroundColor = cg(\.surface)
    layer.borderWidth = 1
    layer.borderColor = cg(\.border)
  }
}
