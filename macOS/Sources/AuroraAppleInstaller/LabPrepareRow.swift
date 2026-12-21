#if os(macOS)
  import Darwin
  import Foundation

  /// Lab only, never merged: runs the real plan, handoff, import and native
  /// executor in one root process, without the app's window or launchd job.
  /// It never changes the startup disk: `select` is left out.
  public enum LabPrepareRow {
    struct Failure: Error { let message: String }

    private struct NoSelect: NativeRecoveryHandoffOperating {
      let live = NativeRecoveryHandoffPlatform()
      func prepare(
        package: ImportedEngineHandoffPackage, snapshot: NativeRecoveryJournalSnapshot,
        authorization: MachineOwnerAuthorization, requirement: String, fullReadback: Bool
      ) async throws -> NativePreparedRecoveryHandoff {
        try await live.prepare(
          package: package, snapshot: snapshot, authorization: authorization,
          requirement: requirement, fullReadback: fullReadback)
      }
      func select(
        _ target: NativePreparedRecoveryHandoff, authorization: MachineOwnerAuthorization
      ) throws { LabPrepareRow.say("startup disk left alone") }
    }

    /// Fails root.img once, after it has written this much. boot.img is
    /// smaller, so it finishes first or is stopped by the failure.
    private static let failAfter: UInt64 = 3 << 30

    private static func executor(failRoot: Bool) -> NativeInstallerExecutor {
      var images = NativePayloadImagesPreparer()
      if failRoot {
        let live = NativeRawImagePlatform.live
        images.platform.writer.writeChunk = { descriptor, data, offset in
          if offset >= failAfter { throw NativeRawImageError.flushFailed }
          try live.writeChunk(descriptor, data, offset)
        }
      }
      return NativeInstallerExecutor(
        effectiveUserID: { geteuid() },
        restoreImageRequirement: RestoreImageHelper.requirement(
          environment: ProcessInfo.processInfo.environment),
        apfsPreparer: NativeAPFSPreparer(admitRestore: { _ in }),
        payloadImagesPreparer: images,
        nativeHandoff: NativeRecoveryHandoffExecutor(platform: NoSelect(), owner: 0))
    }

    private struct Submitter: EngineHandoffSubmitting {
      let work: URL
      let failRootOnce: Bool

      func submit(
        _ handoff: PreparedEngineHandoff, authorization: MachineOwnerAuthorization,
        operation: EngineHandoffOperation
      ) async throws -> Data {
        let directory = open(handoff.packageURL.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard directory >= 0 else { throw Failure(message: "cannot open the handoff") }
        let handle = FileHandle(fileDescriptor: directory, closeOnDealloc: true)
        let package = try EngineHandoffPackageImporter().prepare(from: handle, in: work)
        if failRootOnce {
          do {
            _ = try await run(package, authorization, .install, failRoot: true, name: "failed")
            throw Failure(message: "the injected failure did not stop the installation")
          } catch let error as NativeInstallerExecutionError {
            LabPrepareRow.say("injected failure: \(error)")
          }
          return try await run(
            package, authorization, .retryRecoveryAuthorization, failRoot: false, name: "retry")
        }
        return try await run(package, authorization, .install, failRoot: false, name: "install")
      }

      private func run(
        _ package: ImportedEngineHandoffPackage, _ authorization: MachineOwnerAuthorization,
        _ operation: EngineHandoffOperation, failRoot: Bool, name: String
      ) async throws -> Data {
        try await InstallerTimingRecorder.attempt(name) {
          defer {
            if let timing = InstallerTimingRecorder.current {
              LabPrepareRow.say(timing.phaseSummaryLine(end: InstallerTimingRecorder.now()) ?? "")
              LabPrepareRow.say(timing.summary)
            }
          }
          return try await LabPrepareRow.executor(failRoot: failRoot).execute(
            package, authorization: authorization, operation: operation)
        }
      }
    }

    static func say(_ text: String) { FileHandle.standardError.write(Data((text + "\n").utf8)) }

    /// `row --app APP --profile ID --channel C --work DIR --user NAME
    ///  --source disk0sN --plan-only 0|1 --fail-root-once 0|1`, password on
    /// standard input. Only the named macOS container may shrink.
    public static func run(arguments: [String]) async throws {
      var options = [String: String]()
      var rest = arguments.makeIterator()
      while let key = rest.next(), let value = rest.next() { options[key] = value }
      func need(_ key: String) throws -> String {
        guard let value = options["--" + key] else { throw Failure(message: "missing --\(key)") }
        return value
      }
      guard geteuid() == 0 else { throw Failure(message: "run as root") }
      umask(0o077)
      let app = URL(fileURLWithPath: try need("app"))
      let work = URL(fileURLWithPath: try need("work"))
      let profile = try need("profile")
      let source = try need("source")
      guard let channel = ReleaseChannel(rawValue: try need("channel")) else {
        throw Failure(message: "unknown channel")
      }
      var password = FileHandle.standardInput.readDataToEndOfFile()
      if password.last == 10 { password.removeLast() }
      let owner = try MachineOwnerAuthorization(username: try need("user"), password: password)
      let folders = ["staging", "handoff", "helper"].map { work.appendingPathComponent($0) }
      for folder in folders {
        try FileManager.default.createDirectory(
          at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
      }
      let configuration = try InstallerReleaseConfigurationLocator().load(
        from: app.appendingPathComponent("Contents/Resources/Release/Profiles/\(profile)"))
      let host = try AppleSiliconHostInspector().inspect()
      let now = Date()
      let release = try await InstallerReleaseAssetCoordinator().prepareRelease(
        InstallerReleasePreparationRequest(
          host: host, configuration: configuration, channel: channel, validationTime: now,
          stagingDirectory: folders[0]))
      let assets = release.assets
      say("payload \(assets.payload.artifact.expectedDigest)")
      let inspection = try await NativeInstallerInspector().inspect(
        host: host, metadata: assets.metadata)
      guard let inventory = inspection.validated.inventory else {
        throw Failure(message: "this Mac is not supported")
      }
      let size = assets.payload.artifact.expectedSizeBytes
      let choice = try InstallerAllocationRecommendation(
        inventory: inventory, targetBytes: 0,
        reservedBytes: assets.planningReserveBytes(payloadBytesOnDisk: size),
        target: .shrink(sourceIdentifier: source))
      let prepared = try await InstallerPlanPreparationCoordinator().prepareExecution(
        InstallerPlanPreparationRequest(
          host: host, release: release, configuration: configuration,
          inspectionTranscript: inspection.transcript, candidate: choice.candidate,
          requestedLengthBytes: choice.minimumBytes, validationTime: now))
      let plan = prepared.review.plan
      say(
        "plan \(plan.candidateKind) \(plan.sourceIdentifier) offset \(plan.offsetBytes) "
          + "length \(plan.lengthBytes)")
      guard plan.candidateKind == "resize", plan.sourceIdentifier == source else {
        throw Failure(message: "the plan is not a shrink of \(source)")
      }
      if try need("plan-only") != "0" { return }
      let approval = try prepared.review.approve(
        confirming: InstallerOwnerPlanConfirmation(
          bindingDigest: prepared.review.identity.bindingDigest, planDigest: plan.planDigest,
          deviceIdentifier: plan.deviceIdentifier, storeIdentifier: plan.storeIdentifier,
          sourceIdentifier: plan.sourceIdentifier, offsetBytes: plan.offsetBytes,
          lengthBytes: plan.lengthBytes, requiredHumanSteps: plan.requiredHumanSteps))
      let process = ClosedEngineHandoffProcess(
        assets: assets, handoffDirectory: folders[1],
        submitter: Submitter(work: folders[2], failRootOnce: try need("fail-root-once") != "0"),
        authorization: owner, restoreImage: RestoreImageHelper.bundledURL(in: app),
        recoveryTemplate: app.appendingPathComponent(
          "Contents/Resources/RecoveryTemplate/" + InstallerProductIdentity.recoveryAppBundleName))
      _ = try await InstallerExecutionCoordinator().execute(
        prepared, approval: approval, process: process)
      say("PREPARE COMPLETE")
    }
  }
#endif
