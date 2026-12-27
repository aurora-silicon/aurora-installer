#if os(macOS)
  import Foundation
  import Observation
  import RecoveryAccountCore

  /// The only service for this process. It has no Mach port or launchd job.
  final class AuroraRecoverySession: Sendable {
    let choice: AuroraRecoveryChoice
    let directory: URL
    let environment: [String: String]
    let server: ClosedEngineHelperServer
    let endpoint: ClosedEngineXPCServiceEndpoint
    let owner: AuroraRecoveryOwner

    init(choice: AuroraRecoveryChoice, directory: URL, environment: [String: String]) {
      self.choice = choice
      self.directory = directory
      self.environment = environment
      let validator = AuroraRecoveryOwner(choice: choice, directory: directory)
      owner = validator
      let engine = NativeInstallerExecutor(
        restoreImageRequirement: RestoreImageHelper.requirement(environment: environment))
      let service = ClosedEngineHelperServer(
        workingDirectory: directory, executor: engine, credentialValidator: validator)
      server = service
      endpoint = ClosedEngineXPCServiceEndpoint(
        server: service, mayRetirePackageApps: false, initiatingUID: 0)
    }

    // After a restart, the macOS partition may already end at the approved
    // offset. Only the original, complete journal can prove this is a retry.
    // NativeAPFSExecution.resume independently verifies the live stub and all
    // recorded volumes before continuing. An interrupted shrink alone refuses.
    func checkedResume(_ package: ImportedEngineHandoffPackage, plan: ValidatedEnginePlan) throws
      -> Bool
    {
      guard plan.candidateKind == "resize", plan.offsetBytes == choice.source.partition.end
      else { return false }
      guard
        let url = EngineJournalLocator.journalURL(
          workingDirectory: directory, bindingDigest: package.bindingDigest)
      else { throw AuroraRecoveryError.changed }
      let file = try NativeInstallJournalFile(url: url, package: package)
      let transcript = try file.readJournal()
      try NativeInstallAdmission.check(
        package: package, journal: transcript,
        collect: { throw AuroraRecoveryError.changed }, readEvidence: file.readEvidence)
      guard try AppleInstallerTrustCore().validateEngineTranscript(transcript).plan == plan
      else { throw AuroraRecoveryError.changed }
      return true
    }

    func admit(_ package: ImportedEngineHandoffPackage, configuration: InstallConf?) throws {
      guard configuration?.bootMode == .dualBoot, package.installationIntent == .fresh,
        package.customStage1URL == nil, package.customStage2URL == nil,
        package.stubOverride == nil, package.developerInstallMode == nil,
        package.developerStubName == nil, package.deferredPayload == nil
      else { throw ClosedEngineHelperError.invalidOperation }
      let plan = try EngineHandoffPackageImporter().executionPlan(package)
      guard choice.source.admits(plan.candidateKind, source: plan.sourceIdentifier),
        try choice.workspace(create: false) == directory
      else { throw AuroraRecoveryError.changed }
      try choice.checked(NativeHandoffEnvironment.live.snapshot())
    }
  }

  final class AuroraRecoveryOwner: MachineOwnerCredentialValidating, @unchecked Sendable {
    let choice: AuroraRecoveryChoice
    let directory: URL
    private let lock = NSLock()
    private var verified: (account: String, guid: String)?

    init(choice: AuroraRecoveryChoice, directory: URL) {
      self.choice = choice
      self.directory = directory
    }

    func identity(_ account: String) throws -> String {
      try lock.withLock {
        guard let verified, verified.account == account else { throw AuroraRecoveryError.owner }
        return verified.guid
      }
    }

    func validate(_ authorization: MachineOwnerAuthorization) throws {
      lock.withLock { verified = nil }
      guard try choice.workspace(create: false) == directory else {
        throw AuroraRecoveryError.changed
      }
      let live = NativeHandoffEnvironment.live
      try choice.checked(live.snapshot())
      let mounts = NativeHandoffMounts(live)
      defer { withExtendedLifetime(mounts) {} }
      let source = choice.source
      let url = try mounts.mounted(choice.preboot, uuid: source.preboot.uuid, sourcePreboot: true)
      let tree = try NativeHandoffFileTree(
        url, protected: true, owner: 0, volumeRoot: true, volumeDevice: choice.preboot,
        verifyMount: live.verifyMount)
      let guid = try source.requireOwner(
        account: authorization.username,
        administrators: tree.sourceOwnerMetadata(groupUUID: source.group),
        users: live.plist(["apfs", "listUsers", source.data.uuid, "-plist"]))
      var secret = authorization.password
      secret.append(10)
      defer { secret.resetBytes(in: 0..<secret.count) }
      let result = try AccountNativeCommand.run(
        "/usr/sbin/diskutil",
        [
          "apfs", "unlockVolume", source.data.uuid, "-user", guid, "-verify", "-stdinpassphrase",
        ], input: secret)
      guard result.status == 0,
        String(decoding: result.output, as: UTF8.self).contains("Passphrase valid")
      else { throw AuroraRecoveryError.owner }
      try choice.checked(live.snapshot())
      lock.withLock { verified = (authorization.username, guid) }
    }
  }
#endif

#if os(macOS)
  /// A successful launch is not proof of enrollment. Keep just the child and
  /// its exit state until the next handoff, never the startup authorization.
  @MainActor
  @Observable
  public final class AuroraRecoveryFinisher {
    public enum Status: Sendable { case running, closed, failed }
    public private(set) var status: Status = .running
    private let process: Process

    nonisolated init(_ process: Process) throws {
      self.process = process
      process.terminationHandler = { [weak self] child in
        let clean = child.terminationReason == .exit && child.terminationStatus == 0
        Task { @MainActor [weak self] in self?.status = clean ? .closed : .failed }
      }
      do {
        try process.run()
      } catch {
        throw AccountSetupFailure("Couldn’t open Finish Installation. Check the startup disk.")
      }
    }
  }

  extension AuroraRecoveryInstall {
    /// Pairing is independent of being root or setting the next startup disk.
    public static func finish(_ target: RecoveryAccountTarget) throws -> AuroraRecoveryFinisher? {
      let session = try requireSession()
      try RecoveryAccountHandoff.requireStartupSelection(for: target)
      guard
        let report = try? AccountNativeCommand.checked(
          "/usr/bin/bputil", ["-d", "-v", target.groupUUID]),
        EnrollmentGate.paired(
          policy: String(decoding: report, as: UTF8.self), group: target.groupUUID)
      else { return nil }
      let info = try AccountNativeCommand.disk(target.systemUUID)
      guard (info["VolumeUUID"] as? String)?.uppercased() == target.systemUUID,
        (info["APFSVolumeGroupID"] as? String)?.uppercased() == target.groupUUID,
        let mount = info["MountPoint"] as? String,
        let device = info["DeviceIdentifier"] as? String,
        NativeInspectionCommands.identifier(device),
        let requirement = NativeRecoveryTemplate.requirement(environment: session.environment)
      else { throw AuroraRecoveryError.changed }
      let system = URL(fileURLWithPath: mount, isDirectory: true)
      guard system.deletingLastPathComponent().path == "/Volumes" else {
        throw AuroraRecoveryError.changed
      }
      let tree = try NativeHandoffFileTree(
        system, protected: true, owner: 0,
        volumeRoot: true, volumeDevice: device, verifyMount: NativeHandoffFileTree.verifyVolumeRoot)
      defer { withExtendedLifetime(tree) {} }
      let app = system.appendingPathComponent("Aurora Installer.app")
      let executable = app.appendingPathComponent(PublishedContractNames.recoveryExecutablePath)
      guard executable.resolvingSymlinksInPath().path == executable.path else {
        throw AuroraRecoveryError.trust
      }
      try NativeRecoveryTemplate.verify(app, requirement: requirement)
      let process = Process()
      process.executableURL = executable
      process.standardInput = FileHandle.nullDevice
      process.standardOutput = FileHandle.nullDevice
      process.standardError = FileHandle.nullDevice
      return try AuroraRecoveryFinisher(process)
    }
  }
#endif
