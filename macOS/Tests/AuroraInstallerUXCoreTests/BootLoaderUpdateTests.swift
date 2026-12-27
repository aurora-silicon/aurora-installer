#if os(macOS)
  import AuroraAppleInstallerTrustCore
  import Foundation
  import XCTest

  @testable import AuroraInstallerUXCore

  @MainActor
  final class BootLoaderUpdateTests: XCTestCase {
    private struct UnexpectedPhase: Error {}

    private func environment(_ layout: DiskLayoutDisplay) -> MockInstallerEnvironment {
      let environment = MockInstallerEnvironment()
      environment.host = HostDisplay(
        chipAndSpace: MockInstallerEnvironment.supportedHost.chipAndSpace, supported: true,
        diskLayout: layout)
      return environment
    }

    private static let staged = CompletionDisplay(
      nextAction: .enterRecovery, headline: PlainLanguage.bootLoaderUpdateHeadline,
      subheadline: PlainLanguage.bootLoaderShutdownBody, verified: [],
      handoff: HandoffDisplay(
        headline: PlainLanguage.bootLoaderUpdateHeadline,
        steps: PlainLanguage.bootLoaderUpdateRecoverySteps()))

    private func reviewed(_ session: InstallerSession, row: String) async throws -> PlanDisplay {
      await session.updateBootLoader(row)
      session.continueToPlanReview()
      guard case .planReview(let plan, _) = session.phase else {
        XCTFail("Expected the update review, got \(session.phase)")
        throw UnexpectedPhase()
      }
      return plan
    }

    func testUpdateIsOfferedOnlyWhereResetIsAndUsesThatInstallationsPlan() async throws {
      let layout = LayoutFixture.mixed().display()
      let environment = environment(layout)
      let session = InstallerSession(environment: environment)
      await session.inspect()
      // An installation recognition doesn't fully confirm gets no update.
      XCTAssertFalse(session.canUpdateBootLoader("disk0s5"))
      await session.updateBootLoader("disk0s5")
      XCTAssertEqual(environment.preservedPrepareCount, 0)
      XCTAssertTrue(session.canUpdateBootLoader("disk0s4"))
      let plan = try await reviewed(session, row: "disk0s4")
      XCTAssertEqual(environment.preservedSources, ["disk0s4"])
      XCTAssertTrue(plan.updatesBootLoader)
      XCTAssertTrue(plan.preservesStage1)
      XCTAssertTrue(session.updatingBootLoader)
      // Back on Partitions, Reset is Reset again.
      session.returnToPartitions()
      XCTAssertFalse(session.updatingBootLoader)
      await session.reset("disk0s4")
      session.continueToPlanReview()
      guard case .planReview(let reset, _) = session.phase else {
        return XCTFail("Expected the reset review, got \(session.phase)")
      }
      XCTAssertFalse(reset.updatesBootLoader)
    }

    func testAnApprovedUpdateGoesToRecoveryWithoutTheAccountHandoff() async throws {
      let layout = LayoutFixture.mixed().display()
      let environment = environment(layout)
      environment.executeResults = [.success(Self.staged)]
      let session = InstallerSession(environment: environment)
      await session.inspect()
      _ = try await reviewed(session, row: "disk0s4")
      session.setAcknowledged(true)
      session.approve()
      session.presentInstallCredentials()
      XCTAssertEqual(session.credentialSheet.context?.kind, .updateBootLoader)
      let lookups = environment.accountCalls.filter { $0 == "inspect" }.count
      await session.submit(
        try MachineOwnerAuthorization(username: "owner", password: Data("pw".utf8)))
      XCTAssertEqual(environment.lastOperation, .updateBootLoader)
      guard case .awaitingRecovery(let handoff) = session.phase else {
        return XCTFail("Expected the Recovery steps, got \(session.phase)")
      }
      XCTAssertEqual(handoff.headline, PlainLanguage.bootLoaderUpdateHeadline)
      let name = try XCTUnwrap(layout.row("disk0s4")?.name)
      XCTAssertTrue(handoff.steps.last?.detail?.contains(name) == true, "\(handoff.steps)")
      XCTAssertNil(session.recoveryAccount)
      XCTAssertEqual(
        environment.accountCalls.filter { $0 == "inspect" }.count, lookups,
        "an update looks for no recovery account")
      XCTAssertEqual(session.journal.stepLabels, PlainLanguage.bootLoaderUpdateSteps)
    }

    func testAnUnchangedBootLoaderEndsWithoutRecovery() async throws {
      let environment = environment(LayoutFixture.mixed().display())
      environment.payloadPrefetchRequired = true
      environment.localBootLoaderCheck = true
      environment.executeResults = [
        .success(
          CompletionDisplay(
            nextAction: .continueInstallation,
            headline: PlainLanguage.bootLoaderUpToDateHeadline,
            subheadline: PlainLanguage.bootLoaderUpToDateMessage, verified: [], handoff: nil))
      ]
      let session = InstallerSession(environment: environment)
      await session.inspect()
      _ = try await reviewed(session, row: "disk0s4")
      session.setAcknowledged(true)
      session.approve()
      session.presentInstallCredentials()
      await session.submit(
        try MachineOwnerAuthorization(username: "owner", password: Data("pw".utf8)))
      guard case .done(let completion) = session.phase else {
        return XCTFail("Expected the up-to-date screen, got \(session.phase)")
      }
      XCTAssertEqual(completion.headline, PlainLanguage.bootLoaderUpToDateHeadline)
      XCTAssertEqual(environment.prefetchStartCount, 0)
      XCTAssertEqual(environment.prefetchWaitCount, 0)
      XCTAssertFalse(session.restartInstalledSystem())
    }

    func testARejectedPasswordReopensTheSheetForTheUpdate() async throws {
      let environment = environment(LayoutFixture.mixed().display())
      environment.executeResults = [
        .failure(EngineXPCSubmissionError.machineOwnerCredentialsRejected)
      ]
      let session = InstallerSession(environment: environment)
      await session.inspect()
      _ = try await reviewed(session, row: "disk0s4")
      session.setAcknowledged(true)
      session.approve()
      session.presentInstallCredentials()
      await session.submit(
        try MachineOwnerAuthorization(username: "owner", password: Data("wrong".utf8)))
      let context = try XCTUnwrap(session.credentialSheet.context)
      XCTAssertEqual(context.kind, .updateBootLoader)
      XCTAssertEqual(context.error, .credentialsRejected)
    }

    func testAnEarlierInstallationsResetPointsToTheUpdate() throws {
      let display = PlainLanguage.engineFailure(
        EngineFailureNotice(
          reason: .reinstallRequired, exitStatus: 1, diskUnchanged: true,
          summary: "This installation's boot loader is from an earlier Aurora installer."),
        technicalDetail: "detail")
      XCTAssertEqual(display.headline, "Update this installation’s boot loader first")
      let remedy = try XCTUnwrap(display.remedy)
      XCTAssertTrue(remedy.hasPrefix(PlainLanguage.bootLoaderUpdateRemedy), remedy)
      XCTAssertTrue(remedy.contains("Update Boot Loader…"), remedy)
    }

    func testAStoppedUpdateSaysWhatChanged() throws {
      for unchanged in [true, false] {
        let display = PlainLanguage.engineFailure(
          EngineFailureNotice(
            reason: .bootLoaderUpdateRefused, exitStatus: 1, diskUnchanged: unchanged,
            summary: "The EFI partition has no m1n1/boot-ctxr.bin yet."),
          technicalDetail: "detail")
        XCTAssertEqual(display.headline, "The boot loader wasn’t updated")
        XCTAssertTrue(display.plainDetail.hasPrefix("The EFI partition has no"))
        XCTAssertEqual(display.plainDetail.contains("The disk wasn’t changed."), unchanged)
        XCTAssertEqual(display.plainDetail.contains("Recovery files may have"), !unchanged)
        XCTAssertFalse(display.replanAvailable)
      }
    }

    func testFallbackDownloadShowsStatusDetailAndCanCancelCleanlyToPlanReview() async throws {
      let environment = environment(LayoutFixture.mixed().display())
      environment.payloadPrefetchRequired = true
      environment.localBootLoaderCheck = true
      let detailText = "Downloading OS image (256 MB of 1.8 GB)…"
      final class CancelFlag: @unchecked Sendable {
        let lock = NSLock()
        var cancelled = false
        func markCancelled() { lock.withLock { cancelled = true } }
        var isCancelled: Bool { lock.withLock { cancelled } }
      }
      let cancelFlag = CancelFlag()
      let staged = Self.staged
      environment.executeHandler = { operation, _, statusDetail in
        XCTAssertEqual(operation, .updateBootLoader)
        statusDetail(detailText)
        do {
          try await Task.sleep(for: .seconds(10))
          return staged
        } catch is CancellationError {
          statusDetail(nil)
          cancelFlag.markCancelled()
          throw CancellationError()
        }
      }

      let session = InstallerSession(environment: environment)
      await session.inspect()
      let plan = try await reviewed(session, row: "disk0s4")
      session.setAcknowledged(true)
      session.approve()
      session.presentInstallCredentials()
      let authorization = try MachineOwnerAuthorization(
        username: "owner", password: Data("pw".utf8))
      let running = Task { await session.submit(authorization) }

      // Wait until the handler has emitted statusDetail and the MainActor hop landed.
      let deadline = Date().addingTimeInterval(5)
      while Date() < deadline {
        if case .installing(let progress) = session.phase, progress.statusDetail == detailText {
          break
        }
        await Task.yield()
      }
      guard case .installing(let progress) = session.phase else {
        return XCTFail("Expected installing phase, got \(session.phase)")
      }
      XCTAssertEqual(progress.statusDetail, detailText)
      XCTAssertTrue(session.canCancelBootLoaderUpdate)

      session.cancelBootLoaderUpdate()
      XCTAssertFalse(session.canCancelBootLoaderUpdate)
      await running.value
      XCTAssertTrue(cancelFlag.isCancelled)

      guard case .planReview(let returnedPlan, let acknowledged) = session.phase else {
        return XCTFail("Expected clean return to planReview, got \(session.phase)")
      }
      XCTAssertEqual(returnedPlan, plan)
      XCTAssertFalse(acknowledged)
      XCTAssertFalse(session.hasExecutionStarted)
      XCTAssertFalse(session.isExecuting)
      XCTAssertFalse(environment.hasApprovedPlan)
      XCTAssertTrue(session.canReturnToPartitions)

      // The person can re-acknowledge and start the update again after cancelling.
      environment.executeHandler = nil
      environment.executeResults = [.success(Self.staged)]
      session.setAcknowledged(true)
      session.approve()
      session.presentInstallCredentials()
      await session.submit(authorization)
      guard case .awaitingRecovery = session.phase else {
        return XCTFail("Expected Recovery handoff after retry, got \(session.phase)")
      }
    }

    func testCancelIsDisabledOnceDiskMutationStartsAndUpdateFinishes() async throws {
      let environment = environment(LayoutFixture.mixed().display())
      environment.payloadPrefetchRequired = true
      environment.localBootLoaderCheck = true
      let writeGate = OperationGate()
      final class CancellationTracker: @unchecked Sendable {
        let lock = NSLock()
        var wasCancelled = false
        func markCancelled() { lock.withLock { wasCancelled = true } }
        var cancelled: Bool { lock.withLock { wasCancelled } }
      }
      let tracker = CancellationTracker()
      let staged = Self.staged
      environment.executeHandler = { _, preparation, statusDetail in
        statusDetail("Downloading OS image (1.8 GB of 1.8 GB)…")
        statusDetail(nil)
        preparation(NativeStage1UpdatePhase.diskMutationStep)
        await writeGate.wait()
        if Task.isCancelled { tracker.markCancelled() }
        return staged
      }

      let session = InstallerSession(environment: environment)
      await session.inspect()
      _ = try await reviewed(session, row: "disk0s4")
      session.setAcknowledged(true)
      session.approve()
      session.presentInstallCredentials()
      let authorization = try MachineOwnerAuthorization(
        username: "owner", password: Data("pw".utf8))
      let running = Task { await session.submit(authorization) }

      await writeGate.waitUntilEntered()
      // Wait for MainActor to process the diskMutationStep update.
      let deadline = Date().addingTimeInterval(5)
      while session.canCancelBootLoaderUpdate && Date() < deadline {
        await Task.yield()
      }
      XCTAssertFalse(session.canCancelBootLoaderUpdate)

      // Calling cancelBootLoaderUpdate after disk mutation starts is a no-op.
      session.cancelBootLoaderUpdate()
      await writeGate.release()
      await running.value

      XCTAssertFalse(tracker.cancelled)
      guard case .awaitingRecovery = session.phase else {
        return XCTFail("Expected Recovery handoff after protected write, got \(session.phase)")
      }
    }
  }
#endif
