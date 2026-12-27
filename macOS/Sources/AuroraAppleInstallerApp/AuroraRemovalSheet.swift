import AppKit
import AuroraAppleInstallerTrustCore
import AuroraInstallerUXCore
import SwiftUI

struct AuroraRemovalSheet: View {
  let isSimulation: Bool
  let onBusyChanged: (Bool) -> Void
  let onClose: () -> Void
  let onRequiresReview: () -> Void
  let simulationScenario: String?
  /// Set when Erase was chosen for one row of the Partitions screen: the
  /// service plans to erase that row and leave its space unallocated, and
  /// only a ticket for exactly its partitions is shown.
  let eraseTarget: DiskLayoutDisplay.EraseTarget?
  /// Give to macOS on the Partitions screen: only the free space directly
  /// after macOS, and only a ticket that deletes nothing is shown.
  let returnsSpace: Bool

  @State private var ticket: AuroraRemovalTicket?
  @State private var spaceReview: AuroraRemovalTicket?
  @State private var phrase = ""
  @State private var username = NSUserName()
  @State private var password = ""
  @State private var busy = false
  @State private var authorizing = false
  @State private var submitted = false
  @State private var completed = false
  @State private var message = "Looking for Aurora on this Mac…"
  @State private var actionError: String?
  @State private var client: AuthenticatedEngineXPCSubmitter?
  /// No helper is running yet: macOS's standard administrator dialog starts it
  /// once for this installer session.
  @State private var needsHelperStart = false
  /// The person switched the helper off; approving turns it back on.
  @State private var reenablingHelper = false
  @State private var showsApproval = false
  @State private var reviewHeight: CGFloat = 1
  @State private var footerHeight: CGFloat = 0
  @State private var measuredHeightCap: CGFloat?
  @Environment(\.installerFlavour) private var flavour
  private var fixedHeightCap: CGFloat?
  private var preloaded = false
  private var forceAccountFieldsForPreview = false
  private var onControlFrame: ((String, CGRect) -> Void)?
  #if DEBUG || AURORA_PLAYGROUND
    @State private var scenario = RemovalPreviewScenario.success
  #endif

  init(
    isSimulation: Bool, onBusyChanged: @escaping (Bool) -> Void,
    onClose: @escaping () -> Void, onRequiresReview: @escaping () -> Void,
    simulationScenario: String? = nil, eraseTarget: DiskLayoutDisplay.EraseTarget? = nil,
    returnsSpace: Bool = false
  ) {
    self.isSimulation = isSimulation
    self.simulationScenario = simulationScenario
    self.eraseTarget = eraseTarget
    self.returnsSpace = returnsSpace
    #if DEBUG || AURORA_PLAYGROUND
      if let simulationScenario, let selected = RemovalPreviewScenario(rawValue: simulationScenario)
      {
        _scenario = State(initialValue: selected)
      }
    #endif
    self.onBusyChanged = onBusyChanged
    self.onClose = onClose
    self.onRequiresReview = onRequiresReview
    _measuredHeightCap = State(
      initialValue: NSApp?.mainWindow.flatMap(RemovalSheetLayout.heightCap(for:)))
  }

  #if DEBUG || AURORA_PLAYGROUND
    init(
      previewScenario: RemovalPreviewScenario, heightCap: CGFloat?,
      showsAccountFields: Bool = false, showsApproval: Bool = false,
      onControlFrame: ((String, CGRect) -> Void)? = nil
    ) {
      self.init(
        isSimulation: !showsAccountFields, onBusyChanged: { _ in }, onClose: {},
        onRequiresReview: {})
      let (ticket, message) = previewScenario.previewTicket
      _scenario = State(initialValue: previewScenario)
      _ticket = State(initialValue: ticket)
      _message = State(initialValue: message)
      fixedHeightCap = heightCap
      preloaded = true
      forceAccountFieldsForPreview = showsAccountFields
      self.onControlFrame = onControlFrame
      _showsApproval = State(initialValue: showsApproval)

    }
  #endif

  /// Changing the startup disk (`bless --setBoot --stdinpass`) requires local
  /// owner credentials; all other erases use macOS's session authorization.
  private var requiresMachineOwnerCredentials: Bool {
    guard !isSimulation else { return false }
    return forceAccountFieldsForPreview || ticket?.startupDisk != nil
  }

  private var canRemove: Bool {
    ticket != nil && showsApproval && !busy && !submitted && phrase == ticket?.confirmation
      && (!requiresMachineOwnerCredentials || (!username.isEmpty && !password.isEmpty))
  }

  var body: some View {
    VStack(spacing: 0) {
      ScrollView {
        reviewContent
          .padding(.bottom, Space.l)
          .fixedSize(horizontal: false, vertical: true)
          .onGeometryChange(for: CGFloat.self) {
            $0.size.height
          } action: {
            reviewHeight = $0
          }
      }
      .frame(
        height: RemovalSheetLayout.bodyHeight(
          content: reviewHeight, footer: footerHeight, cap: heightCap))
      footer
        .onGeometryChange(for: CGFloat.self) {
          $0.size.height
        } action: {
          footerHeight = $0
        }
    }
    .frame(width: 600)
    .coordinateSpace(.named(RemovalSheetLayout.coordinateSpace))
    .auroraTypography()
    .foregroundStyle(flavour.palette.text.color)
    .background(flavour.palette.background.color)
    .background {
      if fixedHeightCap == nil {
        RemovalSheetHeightCapReader { measuredHeightCap = $0 }
      }
    }
    .interactiveDismissDisabled(busy)
    .task { if !preloaded { await prepare() } }
    .onDisappear { password = "" }
    .onChange(of: busy) { _, value in onBusyChanged(value) }
    .onChange(of: simulationScenario) { _, value in
      #if DEBUG || AURORA_PLAYGROUND
        if !busy, let value, let selected = RemovalPreviewScenario(rawValue: value) {
          scenario = selected
          Task { await prepare() }
        }
      #endif
    }
  }

  private var heightCap: CGFloat {
    fixedHeightCap ?? measuredHeightCap ?? RemovalSheetLayout.fallbackHeightCap()
  }

  private var reviewContent: some View {
    VStack(alignment: .leading, spacing: Space.m) {
      Text(heading)
        .font(InstallerTheme.sheetTitle)
        .accessibilityAddTraits(.isHeader)
      Text(displayedMessage)
        .font(InstallerTheme.body).fixedSize(horizontal: false, vertical: true)
        .accessibilityIdentifier("removal-message")
      if let ticket, !submitted, !showsApproval {
        VStack(spacing: Space.s) {
          if ticket.kind == .eraseToFreeSpace {
            summaryRow(
              "Free space after", value: PlainLanguage.bytes(ticket.freedBytes ?? 0))
            summaryRow("macOS", value: "Not resized")
          } else {
            summaryRow("Space given back to macOS", value: PlainLanguage.bytes(ticket.reclaimBytes))
            summaryRow("macOS afterward", value: PlainLanguage.bytes(ticket.macOSBytesAfter))
          }
        }
        if let step = ticket.startupDisk {
          VStack(alignment: .leading, spacing: Space.xs) {
            Text(step.title)
              .font(InstallerTheme.heading)
              .accessibilityAddTraits(.isHeader)
            Text(step.detail).font(InstallerTheme.body).fixedSize(horizontal: false, vertical: true)
          }.accessibilityIdentifier("removal-startup-disk")
        }
        if !ticket.deletions.isEmpty {
          planSection("Will be erased", items: ticket.deletions)
            .reportsFrame("removal-deletions", to: onControlFrame)
        }
        planSection("Kept", items: ticket.kept)
          .reportsFrame("removal-kept", to: onControlFrame)
        ForEach(Array(ticket.notes.enumerated()), id: \.offset) { _, note in
          Text(note).font(InstallerTheme.body).fixedSize(horizontal: false, vertical: true)
        }
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding([.horizontal, .top], 26)
  }

  private var footer: some View {
    VStack(alignment: .leading, spacing: Space.l) {
      if let ticket, !submitted, showsApproval {
        Text(
          ticket.kind == .freeSpace
            ? "Your macOS files stay as they are."
            : "Everything in these partitions is permanently deleted. Files in the macOS you’re running stay as they are."
        )
        .font(InstallerTheme.body).fixedSize(horizontal: false, vertical: true)
        if let actionError {
          Text(actionError).font(InstallerTheme.body)
            .foregroundStyle(flavour.palette.danger.color)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("removal-action-error")
        }
        VStack(alignment: .leading, spacing: Space.s) {
          Text("To confirm, type:")
            .foregroundStyle(flavour.palette.secondaryText.color)
          Text(ticket.confirmation)
            .font(InstallerTheme.heading)
            .textSelection(.enabled)
          TextField(
            "Confirmation phrase",
            text: Binding(
              get: { phrase },
              set: {
                phrase = $0
                actionError = nil
              })
          )
          .textFieldStyle(.roundedBorder)
          .autocorrectionDisabled()
          .accessibilityLabel("Confirmation phrase")
          .accessibilityIdentifier("removal-confirmation")
          .reportsFrame("removal-confirmation", to: onControlFrame)
        }
        .font(InstallerTheme.body)
        if requiresMachineOwnerCredentials {
          accountFields
        }
      }
      if busy {
        HStack(spacing: Space.s) {
          NativeSpinner().controlSize(.small)
            .accessibilityHidden(true)
          Text(progressText)
            .font(InstallerTheme.detail)
        }
        .foregroundStyle(flavour.palette.secondaryText.color)
        .accessibilityElement(children: .combine)
      }
      HStack(spacing: Space.m) {
        Spacer()
        Button(submitted || ticket == nil ? "Close" : "Cancel") {
          password = ""
          onClose()
        }
        .auroraSecondaryButton(size: .large)
        .keyboardShortcut(.cancelAction)
        .disabled(busy)
        if completed, ticket?.kind == .eraseToFreeSpace, let review = spaceReview {
          Button(PlainLanguage.returnSpaceButton) {
            ticket = review
            spaceReview = nil
            completed = false
            submitted = false
            showsApproval = false
            phrase = ""
            password = ""
            actionError = nil
            message = "Return the amount just erased to macOS. Nothing else will be deleted."
          }
          .auroraPrimaryButton(size: .large)
          .disabled(busy)
          .accessibilityIdentifier("return-erased-space")
        }
        if needsHelperStart && ticket == nil && !isSimulation {
          if reenablingHelper {
            Button(PlainLanguage.openLoginItems) {
              NSWorkspace.shared.open(PlainLanguage.loginItemsSettingsURL)
            }
            .auroraSecondaryButton(size: .large)
          }
          Button(continueTitle) { Task { await setUpHelperThenScan() } }
            .auroraPrimaryButton(size: .large)
            .keyboardShortcut(.defaultAction)
            .disabled(busy)
        }
        if ticket != nil, !submitted, !showsApproval {
          Button("Continue") { showsApproval = true }
            .auroraPrimaryButton(size: .large).disabled(busy).keyboardShortcut(.defaultAction)
            .reportsFrame("removal-continue", to: onControlFrame)
        }
        if let ticket, !submitted, showsApproval {
          Button("Back") {
            showsApproval = false
            phrase = ""
            password = ""
          }.auroraSecondaryButton(size: .large).disabled(busy)
          Button(ticket.kind == .freeSpace ? "Return Space" : "Erase Linux", role: .destructive) {
            Task { await remove() }
          }
          .auroraDangerButton(size: .large)
          .disabled(!canRemove)
          .accessibilityIdentifier("remove-aurora")
          .reportsFrame("remove-aurora", to: onControlFrame)
        }
      }
      .padding(.top, Space.xs)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.horizontal, Space.xl)
    .padding(.top, Space.l)
    .padding(.bottom, Space.xl)
  }

  private var continueTitle: String {
    reenablingHelper ? PlainLanguage.removalTurnOnAndContinue : PlainLanguage.removalContinue
  }

  private var progressText: String {
    if submitted {
      return ticket?.kind == .freeSpace
        ? "Keep your Mac on until macOS has its space back."
        : "Keep your Mac on until removal finishes."
    }
    if authorizing { return "Waiting for administrator approval…" }
    return needsHelperStart ? "Setting up the removal service…" : "Reading the disk layout…"
  }

  private var accountFields: some View {
    VStack(alignment: .leading, spacing: Space.s) {
      Text("macOS administrator").foregroundStyle(InstallerTheme.secondaryText)
      TextField(
        "User name",
        text: Binding(
          get: { username },
          set: {
            username = $0
            actionError = nil
          })
      )
      .textFieldStyle(.roundedBorder)
      .textContentType(.username)
      .autocorrectionDisabled()
      SecureField(
        "Password",
        text: Binding(
          get: { password },
          set: {
            password = $0
            actionError = nil
          })
      )
      .textFieldStyle(.roundedBorder)
      .textContentType(.password)
      .privacySensitive()
    }
    .font(InstallerTheme.body)
  }

  private var displayedMessage: String {
    let detail = ticket != nil && !submitted && !showsApproval ? reviewSummary : message
    // This sheet switches from an erase to a separate resize only after
    // confirmed deletion. Keep that outcome visible if the resize fails.
    guard ticket?.kind == .freeSpace, !completed else { return detail }
    return PlainLanguage.spaceReturnMessage(detail, afterErase: eraseTarget != nil)
  }

  private var reviewSummary: String {
    switch ticket?.kind {
    case .freeSpace: "Give the free space back to macOS."
    case .eraseToFreeSpace:
      "Erase “\(eraseTarget?.name ?? "these partitions")” and leave its space free."
    default: "Erase Linux and give its space back to macOS."
    }
  }

  private var heading: String {
    if showsApproval && !submitted {
      return ticket?.kind == .freeSpace ? "Return the space?" : "Erase for good?"
    }
    if returnsSpace || ticket?.kind == .freeSpace {
      return completed ? "Space returned" : "Return free space"
    }
    if let eraseTarget { return completed ? "Erased" : "Erase \(eraseTarget.name)" }
    return completed ? "Linux removed" : "Erase Linux"
  }

  private func planSection(_ title: String, items: [AuroraRemovalItem]) -> some View {
    VStack(alignment: .leading, spacing: Space.xs) {
      Text(title)
        .foregroundStyle(flavour.palette.secondaryText.color)
        .accessibilityAddTraits(.isHeader)
      ForEach(Array(items.enumerated()), id: \.offset) { _, item in
        HStack(alignment: .firstTextBaseline) {
          VStack(alignment: .leading, spacing: Space.xxs) {
            Text(item.title).fixedSize(horizontal: false, vertical: true)
          }
          Spacer()
          Text(PlainLanguage.bytes(item.bytes)).fontWeight(.medium).monospacedDigit()
        }
        .accessibilityElement(children: .combine)
      }
    }
    .font(InstallerTheme.body)
  }

  private func summaryRow(_ label: String, value: String) -> some View {
    HStack {
      Text(label).foregroundStyle(flavour.palette.secondaryText.color)
      Spacer()
      Text(value).fontWeight(.medium).monospacedDigit()
    }
    .font(InstallerTheme.body)
    .accessibilityElement(children: .combine)
  }

  /// - Parameter helperJustStarted: true right after the helper was started
  ///   for this session via macOS's standard administrator dialog.
  @MainActor private func prepare(helperJustStarted: Bool = false) async {
    guard !busy else { return }
    busy = true
    defer { busy = false }
    ticket = nil
    spaceReview = nil
    showsApproval = false
    phrase = ""
    password = ""
    submitted = false
    completed = false
    message =
      returnsSpace
      ? PlainLanguage.returnSpaceChecking
      : (eraseTarget == nil
        ? "Checking for an existing Aurora installation…" : "Checking the partitions to erase…")
    #if DEBUG || AURORA_PLAYGROUND
      if isSimulation {
        try? await Task.sleep(for: .milliseconds(350))
        if let eraseTarget {
          (ticket, message) = RemovalPreviewScenario.eraseTicket(eraseTarget)
          return
        }
        if returnsSpace {
          (ticket, message) = RemovalPreviewScenario.freeSpace.previewTicket
          return
        }
        if scenario == .none || scenario == .ambiguous || scenario == .helperUnavailable {
          message = scenario.message
        } else {
          (ticket, message) = scenario.previewTicket
        }
        return
      }
    #endif
    if !helperJustStarted {
      // An unreadable model counts as blocked: nothing privileged is set up
      // without knowing the Mac is one the installer allows.
      let blocked = (try? AppleSiliconHostInspector().isBlockedModel()) ?? true
      switch RemovalHelperStart(
        helper: await InstallerHelperSetup.probeDisplay(), blockedModel: blocked)
      {
      case .blockedModel:
        message = PlainLanguage.removalBlockedModel
        return
      case .busy:
        message = PlainLanguage.removalServiceBusy
        return
      case .scan:
        do {
          try await InstallerHelperSetup.ensureSessionLease()
        } catch {
          message = PlainLanguage.removalServiceNotResponding
          return
        }
      case .credentialsFirst:
        needsHelperStart = true
        message = PlainLanguage.removalCredentialsFirst
        return
      case .switchedOff:
        needsHelperStart = true
        reenablingHelper = true
        message = PlainLanguage.removalSwitchedOff
        return
      case .unavailable:
        message = PlainLanguage.removalServiceMissing
        return
      }
    }
    do {
      let submitter = try InstallerHelperSetup.submitter()
      client = submitter
      let reply = try await submitter.removal(
        erasing: eraseTarget?.anchorUUID, returningSpace: returnsSpace)
      if let eraseTarget, let found = reply.ticket, !found.erases(exactly: eraseTarget.memberUUIDs)
      {
        // The scan would erase other partitions than the row shows, or can't
        // say which: never show a ticket for something the person didn't choose.
        ticket = nil
        message = PlainLanguage.removalTargetMismatch
      } else if returnsSpace, let found = reply.ticket,
        found.kind != .freeSpace || !found.deletions.isEmpty
      {
        ticket = nil
        message = PlainLanguage.removalTargetMismatch
      } else {
        ticket = reply.ticket
        message = reply.message
      }
    } catch {
      message =
        InstallerHelperSetup.canInstall
        ? PlainLanguage.removalServiceNotResponding : PlainLanguage.removalServiceMissing
    }
    if ticket == nil {
      password = ""
    }
  }

  /// Starts the helper once for this session via macOS's standard administrator
  /// dialog, then scans as usual.
  @MainActor private func setUpHelperThenScan() async {
    guard needsHelperStart, !busy else { return }
    busy = true
    message = "Setting up the removal service…"
    do {
      try await InstallerHelperSetup.ensureWithSystemDialog(
        reenablingSwitchedOff: reenablingHelper)
    } catch {
      busy = false
      message = PlainLanguage.removalHelperSetupMessage(for: error)
      return
    }
    busy = false
    needsHelperStart = false
    reenablingHelper = false
    await prepare(helperJustStarted: true)
  }

  @MainActor private func remove() async {
    guard canRemove, let ticket else { return }
    actionError = nil
    let ownerAuthorization: MachineOwnerAuthorization?
    let externalAuthorization: Data?
    if isSimulation {
      ownerAuthorization = nil
      externalAuthorization = nil
    } else if ticket.startupDisk != nil {
      do {
        ownerAuthorization = try MachineOwnerAuthorization(
          username: username, password: Data(password.utf8))
        externalAuthorization = nil
      } catch {
        message = "Enter a macOS administrator name and password."
        actionError = message
        return
      }
      password = ""
    } else {
      ownerAuthorization = nil
      authorizing = true
      busy = true
      let authResult = await Task.detached {
        SessionAuthorization.shared.authorizeAdminExternalForm(allowingDialog: true)
      }.value
      authorizing = false
      busy = false
      switch authResult {
      case .authorized(let form):
        externalAuthorization = form
      case .cancelled:
        actionError =
          ticket.kind == .freeSpace
          ? "Administrator approval was cancelled. macOS wasn’t resized."
          : PlainLanguage.removalAuthorizationCancelled
        return
      case .refused, .failed:
        actionError =
          ticket.kind == .freeSpace
          ? "Administrator approval was refused. macOS wasn’t resized."
          : PlainLanguage.removalAuthorizationRefused
        return
      }
    }
    busy = true
    submitted = true
    if ticket.kind == .eraseToFreeSpace {
      message =
        ticket.startupDisk == nil
        ? "Erasing the partitions…"
        : "Setting macOS as the startup disk, then erasing the partitions…"
    } else if ticket.kind == .freeSpace {
      message = "Giving the free space back to macOS…"
    } else {
      message =
        ticket.startupDisk == nil
        ? "Erasing Aurora, then giving its space back to macOS…"
        : "Setting macOS as the startup disk, erasing Aurora, then giving its space back to macOS…"
    }
    defer { busy = false }
    #if DEBUG || AURORA_PLAYGROUND
      if isSimulation {
        try? await Task.sleep(for: .seconds(2))
        if scenario == .disconnected {
          connectionLost()
          return
        }
        if ticket.kind == .eraseToFreeSpace {
          completed = true
          message =
            "“\(eraseTarget?.name ?? "The partitions")” was erased. Its space is now free to install into."
          return
        }
        if ticket.kind == .freeSpace, returnsSpace {
          completed = true
          message = PlainLanguage.removalCompletedWithoutReply(freeSpace: true)
          return
        }
        completed = [.success, .asahi, .freeSpace, .startupDisk].contains(scenario)
        if [.interrupted, .reclaimFailed, .disconnected].contains(scenario) { onRequiresReview() }
        message = scenario.message
        return
      }
    #endif
    guard let client else {
      submissionFailed(ticket)
      return
    }
    let erasing = ticket.kind == .eraseToFreeSpace ? eraseTarget?.anchorUUID : nil
    do {
      let reply: AuroraRemovalReply
      if let externalAuthorization {
        reply = try await client.removalAuthorized(
          ticket: ticket, confirmation: phrase,
          authorizationExternalForm: externalAuthorization, erasing: erasing)
      } else {
        reply = try await client.removal(
          ticket: ticket, confirmation: phrase, authorization: ownerAuthorization,
          erasing: erasing)
      }
      completed = reply.completed
      if completed, !reply.requiresReview, ticket.kind == .eraseToFreeSpace,
        let review = reply.spaceReview
      {
        guard review.returnsOnlySpaceErased(by: ticket) else {
          message =
            "Erase finished. The proposed resize didn’t match the erased partitions, so macOS wasn’t resized. Check the partitions again."
          return
        }
        spaceReview = review
        message =
          reply.message
          + " You can give \(PlainLanguage.bytes(review.reclaimBytes)) back to macOS or leave it free."
      } else {
        message = reply.message
      }
      if reply.requiresReview { onRequiresReview() }
    } catch EngineXPCSubmissionError.notSubmitted {
      // Never sent, so nothing started and nothing needs review.
      submissionFailed(ticket)
    } catch {
      if await client.removalStatus(ticketID: ticket.id) == "complete" {
        completed = true
        message =
          ticket.kind == .eraseToFreeSpace
          ? "“\(eraseTarget?.name ?? "The partitions")” was erased. Its space is now free to install into."
          : PlainLanguage.removalCompletedWithoutReply(freeSpace: ticket.kind == .freeSpace)
        return
      }
      let outcome = RemovalConnectionLoss(
        helperRetired: await RemovalOutcomeProbe.helperRetired(),
        macOSContainerBytes: RemovalOutcomeProbe.macOSContainerBytes(),
        macOSBytesAfter: ticket.macOSBytesAfter, reclaimBytes: ticket.reclaimBytes)
      switch outcome {
      case .completed:
        completed = true
        message = PlainLanguage.removalCompletedWithoutReply(freeSpace: ticket.kind == .freeSpace)
      case .unknown:
        connectionLost()
      }
    }
  }

  private func submissionFailed(_ ticket: AuroraRemovalTicket) {
    submitted = false
    if ticket.kind == .freeSpace {
      message = reviewSummary
      actionError = PlainLanguage.resizeNotStarted
    } else {
      message = PlainLanguage.removalNotStarted
      actionError = message
    }
  }

  private func connectionLost() {
    onRequiresReview()
    message =
      ticket?.kind == .freeSpace
      ? PlainLanguage.resizeUnconfirmed
      : "Lost the connection to the removal service. Removal may still be running. Don’t start removal again, and don’t turn off this Mac. Check the removal record before you continue."
  }
}

enum RemovalSheetLayout {
  static let coordinateSpace = "removal-sheet"
  static let screenMargin: CGFloat = 16
  static let minimumHeightCap: CGFloat = 360

  /// A sheet hangs from just below its parent window's title bar, so it can
  /// only grow down to the bottom of the parent screen's visible frame.
  static func heightCap(
    parentFrame: CGRect, titleBarHeight: CGFloat, visibleFrame: CGRect
  ) -> CGFloat {
    let available =
      min(parentFrame.maxY - titleBarHeight, visibleFrame.maxY) - visibleFrame.minY - screenMargin
    return min(max(available, minimumHeightCap), visibleFrame.height).rounded(.down)
  }

  static func bodyHeight(content: CGFloat, footer: CGFloat, cap: CGFloat) -> CGFloat {
    max(min(content, cap - footer), 0)
  }

  @MainActor static func fallbackHeightCap() -> CGFloat {
    guard let visibleFrame = NSScreen.main?.visibleFrame else { return .greatestFiniteMagnitude }
    return max(visibleFrame.height - screenMargin, minimumHeightCap)
  }

  @MainActor static func heightCap(for parent: NSWindow) -> CGFloat? {
    guard let screen = parent.screen ?? NSScreen.main else { return nil }
    return heightCap(
      parentFrame: parent.frame,
      titleBarHeight: parent.frame.height - parent.contentLayoutRect.height,
      visibleFrame: screen.visibleFrame)
  }
}

extension View {
  fileprivate func reportsFrame(_ id: String, to report: ((String, CGRect) -> Void)?) -> some View {
    onGeometryChange(for: CGRect.self) {
      $0.frame(in: .named(RemovalSheetLayout.coordinateSpace))
    } action: {
      report?(id, $0)
    }
  }
}

private struct RemovalSheetHeightCapReader: NSViewRepresentable {
  let onChange: (CGFloat) -> Void

  func makeNSView(context: Context) -> ReaderView {
    let view = ReaderView()
    view.onChange = onChange
    return view
  }

  func updateNSView(_ view: ReaderView, context: Context) {
    view.onChange = onChange
  }

  final class ReaderView: NSView {
    var onChange: ((CGFloat) -> Void)?
    private var lastCap: CGFloat?

    // Selector observers are removed automatically when the view is freed.
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      let center = NotificationCenter.default
      center.removeObserver(self)
      guard window != nil else { return }
      for name in [
        NSWindow.didMoveNotification, NSWindow.didResizeNotification,
        NSWindow.didChangeScreenNotification, NSWindow.didBecomeKeyNotification,
        NSApplication.didChangeScreenParametersNotification,
      ] {
        center.addObserver(self, selector: #selector(changed(_:)), name: name, object: nil)
      }
      DispatchQueue.main.async { [weak self] in self?.update() }
    }

    @objc private func changed(_ note: Notification) {
      guard let changed = note.object as? NSWindow else { return update() }
      if changed === window || changed === window?.sheetParent { update() }
    }

    private func update() {
      guard let parent = window?.sheetParent ?? NSApp?.mainWindow, parent !== window,
        let cap = RemovalSheetLayout.heightCap(for: parent), cap != lastCap
      else { return }
      lastCap = cap
      onChange?(cap)
    }
  }
}

#if DEBUG || AURORA_PLAYGROUND
  enum RemovalPreviewScenario: String, CaseIterable {
    case success = "Complete removal"
    case asahi = "Older Linux installation"
    case startupDisk = "Starts up from Aurora"
    case startupFailed = "Startup disk not changed"
    case freeSpace = "Free space only"
    case none = "No installation"
    case ambiguous = "Unfamiliar or partial layout"
    case helperUnavailable = "Helper unavailable"
    case credentials = "Incorrect password"
    case changed = "Disk changed since confirmation"
    case interrupted = "Deletion interrupted"
    case reclaimFailed = "macOS resize failed"
    case disconnected = "Connection lost"

    /// Each preview is one consistent disk: members sit between macOS and
    /// Recovery, so macOS after removal is macOS plus everything removed.
    /// `success` is the M1 Pro lab Mac's converged install (2026-09-28).
    var previewTicket: (AuroraRemovalTicket, String) {
      func kept(macOS: UInt64, after: UInt64, recovery: String) -> [AuroraRemovalItem] {
        [
          AuroraRemovalItem(
            title: "macOS “Macintosh HD”",
            detail: "disk0s2 · grows to \(String(format: "%.1f GB", Double(after) / 1e9))",
            bytes: macOS),
          AuroraRemovalItem(
            title: "Apple system container", detail: "disk0s1", bytes: 524_288_000),
          AuroraRemovalItem(title: "Apple Recovery", detail: recovery, bytes: 5_368_664_064),
        ]
      }
      func ticket(
        kind: AuroraRemovalKind = .installation, macOS: UInt64, deletions: [AuroraRemovalItem],
        free: UInt64 = 0, recovery: String, notes: [String] = [],
        startupDisk: AuroraRemovalItem? = nil
      ) -> AuroraRemovalTicket {
        let reclaim = deletions.reduce(free) { $0 + $1.bytes }
        return AuroraRemovalTicket(
          id: UUID(), kind: kind, reclaimBytes: reclaim, macOSBytesAfter: macOS + reclaim,
          deletions: deletions,
          kept: kept(macOS: macOS, after: macOS + reclaim, recovery: recovery),
          notes: notes, startupDisk: startupDisk)
      }
      switch self {
      case .freeSpace:
        return (
          ticket(
            kind: .freeSpace, macOS: 461_600_000_000, deletions: [], free: 32_800_505_856,
            recovery: "disk0s6",
            notes: [
              "macOS takes all the unallocated space directly after it, whatever put it there."
            ]),
          "No installation found, but 32.8 GB after macOS is free. macOS can take it back. Nothing is deleted."
        )
      case .asahi:
        return (
          ticket(
            macOS: 461_600_000_000,
            deletions: [
              AuroraRemovalItem(
                title: "Startup container “Arch Linux ARM”", detail: "disk0s3 · APFS",
                bytes: 2_499_805_184),
              AuroraRemovalItem(
                title: "EFI partition “EFI - ARCH”", detail: "disk0s4", bytes: 524_288_000),
              AuroraRemovalItem(
                title: "Linux partition", detail: "disk0s5", bytes: 29_776_412_672),
            ], recovery: "disk0s6"),
          "Found “Arch Linux ARM”. Removal permanently deletes it and everything in it, then gives its space back to macOS."
        )
      default:
        let startsUpFromAurora = [.startupDisk, .startupFailed].contains(self)
        return (
          ticket(
            macOS: 678_662_672_384,
            deletions: [
              AuroraRemovalItem(
                title: "Startup container “Aurora”", detail: "disk0s3 · APFS",
                bytes: 2_499_805_184),
              AuroraRemovalItem(
                title: "EFI partition “EFI - OMARC”", detail: "disk0s4", bytes: 524_288_000),
              AuroraRemovalItem(title: "Linux partition", detail: "disk0s5", bytes: 2_147_483_648),
              AuroraRemovalItem(
                title: "Linux partition", detail: "disk0s6", bytes: 310_828_335_104),
            ], recovery: "disk0s7",
            startupDisk: startsUpFromAurora
              ? AuroraRemovalItem(
                title: "Set macOS “Macintosh HD” as the startup disk",
                detail: "Your Mac starts up from “Aurora” now", bytes: 0) : nil),
          startsUpFromAurora
            ? "Found “Aurora”. Removal sets macOS as the startup disk, then permanently deletes “Aurora” and everything in it, and gives its space back to macOS."
            : "Found “Aurora”. Removal permanently deletes it and everything in it, then gives its space back to macOS."
        )
      }
    }

    var message: String {
      switch self {
      case .success:
        "“Aurora” and its data have been removed. The freed space is now part of macOS."
      case .asahi:
        "“Arch Linux ARM” and its data have been removed. The freed space is now part of macOS."
      case .freeSpace: "The free space is now part of macOS."
      case .startupDisk:
        "“Aurora” and its data have been removed. The freed space is now part of macOS."
      case .startupFailed:
        "macOS didn’t set “Macintosh HD” as the startup disk. It reported: “Failed to authenticate owner”. Nothing was deleted."
      case .none:
        "No installation made with Aurora or the Asahi installer was found, and there’s no free space after macOS. The disk wasn’t changed."
      case .ambiguous:
        "Found disk0s4 (EFI partition, “EFI - ARCH”, 524.3 MB); disk0s5 (Linux partition, 29.8 GB) without a startup container. This looks like a partly removed installation and needs a manual check. Nothing was changed."
      case .helperUnavailable:
        PlainLanguage.removalServiceNotResponding
      case .credentials:
        "The macOS account or password was not accepted. No disk changes were made."
      case .changed:
        "The disk layout changed since you reviewed it. No disk changes were made. Close this window and review removal again."
      case .interrupted:
        "Removal stopped, and some Aurora data may already be deleted. Don’t start removal again; the removal record was kept for recovery."
      case .reclaimFailed:
        "Aurora was removed, but the installer couldn’t confirm its space went back to macOS. The space may still be unallocated. Don’t start removal again; the removal record was kept for recovery."
      case .disconnected:
        "Lost the connection to the removal service. Removal may still be running. Don’t start removal again, and don’t turn off this Mac. Check the removal record before you continue."
      }
    }
  }

  extension RemovalPreviewScenario {
    /// The simulation's erase review: exactly the row's partitions, left as
    /// free space, as the removal service would plan it.
    static func eraseTicket(_ target: DiskLayoutDisplay.EraseTarget) -> (
      AuroraRemovalTicket, String
    ) {
      let ticket = AuroraRemovalTicket(
        id: UUID(), kind: .eraseToFreeSpace, reclaimBytes: 0, macOSBytesAfter: 0,
        deletions: [
          AuroraRemovalItem(
            title: target.name,
            detail: target.memberUUIDs.count == 1
              ? "1 partition" : "\(target.memberUUIDs.count) partitions", bytes: target.bytes)
        ],
        notes: [
          "Its \(PlainLanguage.bytes(target.freedBytes)) is left free. macOS isn’t resized."
        ], erasedPartitionUUIDs: target.memberUUIDs, freedBytes: target.freedBytes)
      return (
        ticket,
        "Erase permanently deletes “\(target.name)” and everything stored in it. Its space becomes \(PlainLanguage.bytes(target.freedBytes)) of unallocated free space that you can install into. macOS isn’t resized."
      )
    }
  }
#endif
