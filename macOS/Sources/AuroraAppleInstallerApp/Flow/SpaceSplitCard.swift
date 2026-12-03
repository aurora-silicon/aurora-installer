import AppKit
import AuroraInstallerUXCore
import SwiftUI

/// The Space screen's one card: what macOS keeps and what the new system
/// gets in two big numbers, the Light, Balanced and Half presets between
/// them on the numbers' centre line (mockup Space), an exact-size edit pencil,
/// and the disk as a compact bar whose boundary is the handle. Drag the
/// boundary, click a preset, type an exact size, or focus the bar and press
/// the arrow keys. The size is checked (`onSizeChosen`) when a drag ends.
struct SpaceSplitCard: View {
  let plan: PlanDisplay
  let targetName: String
  let isBusy: Bool
  var pendingAllocationBytes: UInt64? = nil
  let onSizeChosen: (UInt64) -> Void
  var onEditingChange: (Bool) -> Void = { _ in }
  var opensSizePromptForPreview = false

  @Environment(\.installerFlavour) private var flavour
  /// The size under the finger, before it is checked.
  @State private var draggedBytes: UInt64?
  @State private var sizeInput = DiskSizeInput()
  @State private var showsSizePrompt = false

  private nonisolated static let gigabyte: Double = 1_000_000_000

  private var shownBytes: UInt64 { draggedBytes ?? pendingAllocationBytes ?? plan.auroraBytes }
  private var macOSBytes: UInt64 { plan.macOSBytes(for: shownBytes) }
  private var otherBytes: UInt64 { plan.otherAllocatedBytes(for: shownBytes) }
  private var unallocatedBytes: UInt64 { plan.unallocatedBytes(for: shownBytes) }
  private var activePreset: Preset? { Self.selectedPreset(for: shownBytes, in: plan) }

  var body: some View {
    InstallerCard {
      VStack(alignment: .leading, spacing: Space.l) {
        if plan.allocationSource != .macOSResize {
          Text(plan.targetDescription)
            .font(InstallerTheme.caption)
            .foregroundStyle(flavour.palette.secondaryText.color)
        }
        HStack(alignment: .spaceFigureLine, spacing: Space.l) {
          figure("macOS keeps", bytes: macOSBytes, accent: false, alignment: .leading)
          Spacer(minLength: Space.m)
          if plan.isResizable {
            presets
              .alignmentGuide(.spaceFigureLine) { $0[VerticalAlignment.center] }
            Spacer(minLength: Space.m)
          }
          figure("\(targetName) gets", bytes: shownBytes, accent: true, alignment: .trailing)
        }
        SpaceSplitBar(
          macOSBytes: macOSBytes, macOSUsedBytes: macOSUsedBytes,
          otherBytes: otherBytes, unallocatedBytes: unallocatedBytes,
          newBytes: shownBytes, targetName: targetName, isResizable: plan.isResizable,
          macOSSpaceCaution: plan.macOSSpaceCaution(for: shownBytes),
          onDrag: { fraction in drag(to: fraction) },
          onDragEnd: { commit() },
          onStep: { direction in step(direction) }
        )
        if let fixedNote = Self.fixedFreeSpaceNote(
          for: plan, targetName: targetName, shownBytes: shownBytes, macOSBytes: macOSBytes)
        {
          Text(fixedNote)
            .font(InstallerTheme.caption)
            .foregroundStyle(flavour.palette.secondaryText.color)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("plan-fixed-extent")
        }
        if isBusy {
          HStack(spacing: Space.xs) {
            NativeSpinner().controlSize(.small)
            Text("Checking available space…")
              .font(InstallerTheme.caption)
              .foregroundStyle(flavour.palette.secondaryText.color)
          }
        }
        ForEach(plan.spaceCautions(for: shownBytes), id: \.self) { caution in
          CautionCallout(text: caution)
        }
      }
    }
    .sheet(
      isPresented: $showsSizePrompt,
      onDismiss: {
        if sizeInput.isEditing { cancelSizeEdit() }
      }
    ) {
      DiskSizePrompt(
        input: $sizeInput, targetName: targetName,
        minimumBytes: plan.minimumBytes, maximumBytes: plan.maximumBytes,
        onApply: applySizeEdit, onCancel: cancelSizeEdit)
    }
    .onChange(of: plan.auroraBytes) { _, _ in draggedBytes = nil }
    .onAppear {
      #if DEBUG
        if opensSizePromptForPreview { beginSizeEdit() }
      #endif
    }
  }

  /// What macOS already holds: the part of its share the bar draws darker.
  private var macOSUsedBytes: UInt64 {
    guard let free = plan.macOSFreeBeforeAllocationBytes else { return 0 }
    return plan.baselineMacOSBytes > free ? plan.baselineMacOSBytes - free : 0
  }

  private func figure(
    _ title: String, bytes: UInt64, accent: Bool, alignment: HorizontalAlignment
  ) -> some View {
    VStack(alignment: alignment, spacing: Space.xxs) {
      SectionLabel(text: title)
      HStack(alignment: .center, spacing: Space.xs) {
        if accent && plan.isResizable {
          Button(action: beginSizeEdit) {
            Image(systemName: "pencil")
              .font(Font.body.weight(.medium))
              .frame(width: 24, height: 24)
          }
          .buttonStyle(.plain)
          .foregroundStyle(flavour.palette.secondaryText.color)
          .accessibilityLabel("Enter exact size for \(targetName)")
          .help("Enter exact size")
        }
        Text(PlainLanguage.bytes(bytes))
          .font(.system(.largeTitle, design: .rounded).weight(.bold))
          .monospacedDigit()
          .contentTransition(.numericText())
          .foregroundStyle(accent ? flavour.palette.accent.color : flavour.palette.text.color)
          .lineLimit(1)
          .minimumScaleFactor(0.6)
      }
      .alignmentGuide(.spaceFigureLine) { $0[VerticalAlignment.center] }
    }
    .accessibilityElement(children: .combine)
  }

  private func beginSizeEdit() {
    guard plan.isResizable else { return }
    sizeInput.begin(
      bytes: shownBytes, minimum: plan.minimumBytes, maximum: plan.maximumBytes)
    onEditingChange(true)
    showsSizePrompt = true
  }

  private func applySizeEdit() {
    guard let chosen = sizeInput.apply() else { return }
    showsSizePrompt = false
    onEditingChange(false)
    choose(chosen)
  }

  private func cancelSizeEdit() {
    sizeInput.cancel()
    showsSizePrompt = false
    onEditingChange(false)
  }

  // MARK: Presets

  enum Preset: String, CaseIterable, Identifiable {
    case light = "Light"
    case balanced = "Balanced"
    case half = "Half"
    var id: String { rawValue }
  }

  private var presets: some View {
    HStack(spacing: Space.xs) {
      ForEach(Preset.allCases) { preset in
        PresetChip(title: preset.rawValue, selected: activePreset == preset) {
          choose(bytes(for: preset))
        }
      }
    }
    .disabled(!plan.isResizable)
  }

  /// Light: the least the system needs. Balanced: the installer's own
  /// recommendation, else a third of the disk. Half: half of the disk.
  func bytes(for preset: Preset) -> UInt64 {
    Self.bytes(for: preset, in: plan)
  }

  nonisolated static func bytes(for preset: Preset, in plan: PlanDisplay) -> UInt64 {
    let total = Double(plan.diskTotalBytes)
    let wanted: Double =
      switch preset {
      case .light: Double(plan.minimumBytes)
      case .balanced: plan.recommendedAuroraBytes.map { Double($0) } ?? total / 3
      case .half: total / 2
      }
    return clamp(wanted, in: plan)
  }

  /// At most one preset matches the displayed whole-GB size, so tight disks
  /// never highlight two presets at once and aligned recommendations still
  /// highlight Balanced.
  nonisolated static func selectedPreset(for shownBytes: UInt64, in plan: PlanDisplay) -> Preset? {
    let shownGB = UInt64((Double(shownBytes) / gigabyte).rounded())
    return Preset.allCases.first { preset in
      let presetGB = UInt64((Double(bytes(for: preset, in: plan)) / gigabyte).rounded())
      return presetGB == shownGB
    }
  }

  nonisolated static func clamp(_ bytes: Double, in plan: PlanDisplay) -> UInt64 {
    let rounded = (bytes / gigabyte).rounded() * gigabyte
    return min(plan.maximumBytes, max(plan.minimumBytes, UInt64(max(0, rounded))))
  }

  nonisolated static func draggedAllocationBytes(
    fraction: Double, in plan: PlanDisplay
  ) -> UInt64 {
    let total = Double(max(1, plan.diskTotalBytes))
    return clamp(total * (1 - min(1, max(0, fraction))), in: plan)
  }

  /// Target-named read-only reassurance shown only for fixed free-space extents
  /// (never for a tight `.macOSResize` or `.otherContainerResize` where
  /// `minimumBytes == maximumBytes`, which still shrinks its source container).
  nonisolated static func fixedFreeSpaceNote(
    for plan: PlanDisplay, targetName: String, shownBytes: UInt64, macOSBytes: UInt64
  ) -> String? {
    guard plan.allocationSource == .freeExtent, !plan.isResizable else { return nil }
    return
      "\(targetName) uses all \(PlainLanguage.bytes(shownBytes)) of this free space. "
      + "macOS stays \(PlainLanguage.bytes(macOSBytes)) and isn’t changed."
  }

  // MARK: Changes

  private func drag(to fraction: Double) {
    onEditingChange(true)
    draggedBytes = Self.draggedAllocationBytes(fraction: fraction, in: plan)
  }

  private func commit() {
    onEditingChange(false)
    guard let chosen = draggedBytes else { return }
    choose(chosen)
  }

  private func step(_ direction: Int) {
    // Five gigabytes per press. The boundary moves with the arrow, so right
    // gives macOS more and the new system less.
    let current = Double(shownBytes)
    let next = Self.clamp(current - Double(direction) * Self.gigabyte * 5, in: plan)
    choose(next)
  }

  private func choose(_ bytes: UInt64) {
    draggedBytes = nil
    if bytes != plan.auroraBytes || pendingAllocationBytes != nil { onSizeChosen(bytes) }
  }
}

/// The disk bar: macOS (with used space drawn darker), optional Other/Free
/// storage when present, and the new system (the brand gradient under a slowly
/// moving hatch). When resizable, the boundary is a draggable handle with grip
/// dots, resize cursor on hover, and arrow keys when focused; fixed free-space
/// plans render read-only with no grip handle.
struct SpaceSplitBar: View {
  let macOSBytes: UInt64
  let macOSUsedBytes: UInt64
  var otherBytes: UInt64 = 0
  var unallocatedBytes: UInt64 = 0
  let newBytes: UInt64
  let targetName: String
  var isResizable: Bool = true
  var macOSSpaceCaution: String? = nil
  /// The boundary's position, 0 at the left edge and 1 at the right.
  let onDrag: (Double) -> Void
  let onDragEnd: () -> Void
  /// -1 for left, 1 for right.
  let onStep: (Int) -> Void

  @Environment(\.installerFlavour) private var flavour
  @Environment(\.isEnabled) private var isEnabled
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var hovered = false
  @FocusState private var focused: Bool

  /// Compact split-bar height matching the signed-off Space mockup.
  static let height: CGFloat = 56
  private static let handleWidth: CGFloat = 14

  private var total: Double {
    Double(max(1, macOSBytes + otherBytes + unallocatedBytes + newBytes))
  }

  private var accessibilitySummary: String {
    var parts = [
      "macOS \(PlainLanguage.bytes(macOSBytes))",
      "\(targetName) \(PlainLanguage.bytes(newBytes))",
    ]
    if otherBytes > 0 { parts.append("Other \(PlainLanguage.bytes(otherBytes))") }
    if unallocatedBytes > 0 { parts.append("Free \(PlainLanguage.bytes(unallocatedBytes))") }
    var text = parts.joined(separator: ", ")
    if let macOSSpaceCaution { text += ". \(macOSSpaceCaution)" }
    return text
  }

  var body: some View {
    GeometryReader { proxy in
      let width = proxy.size.width
      let macOSWidth = max(0, width * Double(macOSBytes) / total)
      let otherWidth = max(0, width * Double(otherBytes) / total)
      let freeWidth = max(0, width * Double(unallocatedBytes) / total)
      let newWidth = max(0, width - macOSWidth - otherWidth - freeWidth)
      let split = max(0, min(width, width - newWidth))
      ZStack(alignment: .leading) {
        HStack(spacing: 0) {
          macOSPart(width: macOSWidth)
          if otherBytes > 0 {
            middlePart(title: "Other", width: otherWidth, fill: flavour.palette.raised.color)
          }
          if unallocatedBytes > 0 {
            middlePart(title: "Free", width: freeWidth, fill: flavour.palette.background.color)
          }
          newPart(width: newWidth)
        }
        if isResizable {
          handle
            .offset(x: split - Self.handleWidth / 2)
            .gesture(
              DragGesture(minimumDistance: 0, coordinateSpace: .named("space-bar"))
                .onChanged { value in onDrag(Double(value.location.x / max(1, width))) }
                .onEnded { _ in onDragEnd() }
            )
        } else {
          Rectangle()
            .fill(flavour.palette.background.color)
            .frame(width: 2)
            .frame(maxHeight: .infinity)
            .offset(x: max(0, split - 1))
            .accessibilityHidden(true)
        }
      }
    }
    .coordinateSpace(.named("space-bar"))
    .frame(height: Self.height)
    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    .focusable(isResizable, interactions: .activate)
    .focused($focused)
    .focusEffectDisabled()
    .overlay(
      RoundedRectangle(cornerRadius: 12, style: .continuous)
        .strokeBorder(Color(nsColor: .keyboardFocusIndicatorColor), lineWidth: 3)
        .padding(-3)
        .opacity(isResizable && focused ? 1 : 0)
    )
    .onMoveCommand { direction in
      guard isResizable else { return }
      switch direction {
      case .left: onStep(-1)
      case .right: onStep(1)
      default: break
      }
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("Space for \(targetName)")
    .accessibilityValue(accessibilitySummary)
    .modifier(ResizableAccessibilityAction(isResizable: isResizable, onStep: onStep))
  }

  private func macOSPart(width: CGFloat) -> some View {
    let used = Double(macOSUsedBytes) / max(1, Double(macOSBytes))
    return ZStack(alignment: .leading) {
      Rectangle().fill(flavour.palette.macOSSegment.color)
      Rectangle().fill(flavour.palette.macOSUsed.color)
        .frame(width: width * min(1, max(0, used)))
      Text("macOS")
        .font(Font.callout.weight(.semibold))
        .foregroundStyle(flavour.palette.text.color)
        .lineLimit(1)
        .padding(.leading, Space.m)
        .opacity(width > 90 ? 1 : 0)
    }
    .frame(width: width)
  }

  private func middlePart(title: String, width: CGFloat, fill: Color) -> some View {
    ZStack {
      Rectangle().fill(fill)
      Text(title)
        .font(Font.callout.weight(.medium))
        .foregroundStyle(flavour.palette.secondaryText.color)
        .lineLimit(1)
        .opacity(width > 68 ? 1 : 0)
    }
    .frame(width: width)
    .overlay(alignment: .leading) {
      Rectangle().fill(flavour.palette.border.color).frame(width: 1)
    }
  }

  private var newPartTextColor: Color {
    if flavour.id == .omarchy {
      return colorScheme == .dark ? Color.black.opacity(0.85) : .white
    }
    return flavour.palette.onPrimary.color
  }

  private func newPart(width: CGFloat) -> some View {
    let minLabelWidth = max(72, CGFloat(targetName.count) * 8 + Space.l + Space.m)
    return ZStack(alignment: .trailing) {
      LinearGradient(
        colors: flavour.palette.gradientColors, startPoint: .leading, endPoint: .trailing)
      MovingHatch(animated: !reduceMotion)
      Text(targetName)
        .font(Font.callout.weight(.semibold))
        .foregroundStyle(newPartTextColor)
        .lineLimit(1)
        .padding(.trailing, Space.l)
        .opacity(width > minLabelWidth ? 1 : 0)
    }
    .frame(width: width)
  }

  private var handle: some View {
    ZStack {
      Rectangle()
        .fill(flavour.palette.background.color)
        .frame(width: Self.handleWidth)
        .shadow(
          color: flavour.palette.accent.color.opacity(hovered || focused ? 0.8 : 0),
          radius: 8)
      VStack(spacing: 3) {
        ForEach(0..<3, id: \.self) { _ in
          Circle().fill(flavour.palette.secondaryText.color).frame(width: 3, height: 3)
        }
      }
    }
    .frame(width: Self.handleWidth)
    .frame(maxHeight: .infinity)
    .contentShape(Rectangle().inset(by: -6))
    .onHover { inside in
      hovered = inside && isEnabled
      if hovered { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
    }
    .animation(.easeOut(duration: InstallerMotion.fast), value: hovered)
  }
}

/// Diagonal stripes that drift slowly to show the space is new. Still with
/// Reduce Motion.
struct MovingHatch: View {
  var animated: Bool

  var body: some View {
    TimelineView(.animation(minimumInterval: 1 / 30, paused: !animated)) { context in
      let phase =
        animated
        ? context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 2) / 2
        : 0
      Canvas { graphics, size in
        let spacing: CGFloat = 14
        let shift = CGFloat(phase) * spacing
        var path = Path()
        var x = -size.height + shift
        while x < size.width + size.height {
          path.move(to: CGPoint(x: x, y: size.height))
          path.addLine(to: CGPoint(x: x + size.height, y: 0))
          x += spacing
        }
        graphics.stroke(path, with: .color(.white.opacity(0.22)), lineWidth: 3)
      }
    }
    .allowsHitTesting(false)
    .accessibilityHidden(true)
  }
}

private struct ResizableAccessibilityAction: ViewModifier {
  let isResizable: Bool
  let onStep: (Int) -> Void

  @ViewBuilder
  func body(content: Content) -> some View {
    if isResizable {
      content.accessibilityAdjustableAction { direction in
        switch direction {
        case .increment: onStep(-1)
        case .decrement: onStep(1)
        @unknown default: break
        }
      }
    } else {
      content
    }
  }
}

extension VerticalAlignment {
  /// The Space card's number row: the big numbers' centres and the preset
  /// chips' centre share one line.
  fileprivate enum SpaceFigureLine: AlignmentID {
    static func defaultValue(in context: ViewDimensions) -> CGFloat {
      context[VerticalAlignment.center]
    }
  }
  fileprivate static var spaceFigureLine: VerticalAlignment {
    VerticalAlignment(SpaceFigureLine.self)
  }
}
