import AuroraAppleInstallerTrustCore
import AuroraInstallerUXCore
import Foundation

/// The app's one way to check and install its privileged helper, shared by
/// the install flow and the removal sheet. It keeps no credential.
enum InstallerHelperSetup {
  /// Whether this build declares its helper and so can start it. Builds
  /// signed ad hoc leave it out and rely on the installer package instead.
  static let canInstall = SessionHelperLauncher.isDeclared()

  private static let provisioner = InstallerHelperProvisioner(
    probe: SystemInstallerHelperProbe(submitter: submitter),
    blesser: canInstall
      ? SessionHelperLauncher(helperRequirement: helperRequirement)
      : UnavailableInstallerHelperBlesser(),
    credentialValidator: OpenDirectoryMachineOwnerCredentialValidator(),
    administrators: OpenDirectoryAdministratorMembership(),
    bundledHelperVersion: InstallerHelperProvisioner.bundledHelperVersion(),
    housekeeping: SystemInstallerHelperHousekeeping(submitter: submitter)
  )

  static var display: HelperDisplay {
    if AuroraRecoveryInstall.isActive {
      return HelperDisplay(
        status: AuroraRecoveryInstall.isReady ? .current : .missing, canInstall: false)
    }
    return HelperDisplay(status: provisioner.registrationStatus, canInstall: canInstall)
  }

  /// Asks the helper itself, so a switched-off helper shows as `.disabled`.
  static func probeDisplay() async -> HelperDisplay {
    if AuroraRecoveryInstall.isActive { return display }
    return HelperDisplay(status: await provisioner.probeStatus(), canInstall: canInstall)
  }

  @Sendable static func configuration() throws -> InstallerReleaseConfiguration {
    try InstallerReleaseConfigurationLocator().loadFromMainBundle()
  }

  /// The signature the helper's root-owned copy must carry: the one the app
  /// holds it to over XPC.
  @Sendable static func helperRequirement() throws -> String {
    try configuration().helperCodeSigningRequirement
  }

  /// A connection to the helper from the bundled release configuration.
  @Sendable static func submitter() throws -> AuthenticatedEngineXPCSubmitter {
    let configuration = try Self.configuration()
    return try AuthenticatedEngineXPCSubmitter(
      machServiceName: configuration.helperMachServiceName,
      helperCodeSigningRequirement: configuration.helperCodeSigningRequirement
    )
  }

  private static let sessionLeaseLock = NSLock()
  nonisolated(unsafe) private static var sessionLease: HelperSessionLease?

  private static func currentOrCreateLease() -> HelperSessionLease? {
    sessionLeaseLock.withLock {
      if let sessionLease { return sessionLease }
      guard let configuration = try? Self.configuration(),
        let created = try? HelperSessionLease(
          machServiceName: configuration.helperMachServiceName,
          helperCodeSigningRequirement: configuration.helperCodeSigningRequirement)
      else { return nil }
      sessionLease = created
      return created
    }
  }

  /// Holds a process-lifetime XPC session lease on the running helper so it
  /// stays alive across operations while the app is open and retires if the
  /// app crashes.
  static func ensureSessionLease() async throws {
    if AuroraRecoveryInstall.isActive {
      guard AuroraRecoveryInstall.isReady else { throw InstallerHelperSetupError.unavailable }
      return
    }
    guard await currentOrCreateLease()?.acquire() == true else {
      throw InstallerHelperSetupError.unavailable
    }
  }

  /// Revokes cached macOS session authorization rights and retires the session
  /// helper when idle on normal app termination. Package-installed helpers on
  /// ad hoc builds are left registered.
  static func retireSessionOnQuit() {
    guard !AuroraRecoveryInstall.isActive else { return }
    SessionAuthorization.shared.reset()
    let existing = sessionLeaseLock.withLock { () -> HelperSessionLease? in
      defer { sessionLease = nil }
      return sessionLease
    }
    guard let existing else { return }
    if canInstall {
      existing.releaseAndRetireIfIdleBlocking(timeout: 0.5)
    } else {
      existing.invalidate()
    }
  }

  /// Makes the helper ready for the action just authorized. Throws
  /// `EngineXPCSubmissionError.machineOwnerCredentialsRejected` for wrong
  /// credentials and `InstallerHelperSetupError` for everything else.
  static func ensure(
    _ authorization: MachineOwnerAuthorization, reenablingSwitchedOff: Bool = false
  ) async throws {
    if AuroraRecoveryInstall.isActive {
      guard AuroraRecoveryInstall.isReady else { throw InstallerHelperSetupError.unavailable }
      return
    }
    // This credential belongs to the owner-only operation. Never use it to
    // obtain launchd rights, even when installation is the first action.
    do {
      try OpenDirectoryMachineOwnerCredentialValidator().validate(authorization)
    } catch {
      throw EngineXPCSubmissionError.machineOwnerCredentialsRejected
    }
    try await ensureWithSystemDialog(reenablingSwitchedOff: reenablingSwitchedOff)
  }

  /// Makes the helper ready using macOS's standard administrator dialog so the
  /// app never prompts for or holds raw passwords.
  static func ensureWithSystemDialog(reenablingSwitchedOff: Bool = false) async throws {
    if AuroraRecoveryInstall.isActive {
      guard AuroraRecoveryInstall.isReady else { throw InstallerHelperSetupError.unavailable }
      return
    }
    try await mapOutcome(
      await provisioner.ensureCurrentWithDialog(reenablingSwitchedOff: reenablingSwitchedOff))
  }

  private static func mapOutcome(_ outcome: InstallerHelperProvisioningOutcome) async throws {
    switch outcome {
    case .alreadyCurrent, .installedSilently, .installedWithDialog:
      try await ensureSessionLease()
      return
    case .credentialsRejected:
      throw EngineXPCSubmissionError.machineOwnerCredentialsRejected
    case .notAdministrator:
      throw InstallerHelperSetupError.notAdministrator
    case .cancelled:
      throw InstallerHelperSetupError.cancelled
    case .disabled:
      throw InstallerHelperSetupError.switchedOff
    case .busy:
      throw InstallerHelperSetupError.busy
    case .unavailable:
      throw InstallerHelperSetupError.unavailable
    case .failed(let message):
      throw InstallerHelperSetupError.failed(message)
    }
  }
}
