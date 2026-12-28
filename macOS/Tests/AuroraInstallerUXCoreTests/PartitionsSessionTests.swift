#if os(macOS)
  import AuroraAppleInstallerTrustCore
  import XCTest

  @testable import AuroraInstallerUXCore

  @MainActor
  final class PartitionsSessionTests: XCTestCase {
    private func environment(_ layout: DiskLayoutDisplay?) -> MockInstallerEnvironment {
      let environment = MockInstallerEnvironment()
      environment.host = HostDisplay(
        chipAndSpace: MockInstallerEnvironment.supportedHost.chipAndSpace, supported: true,
        diskLayout: layout)
      return environment
    }

    private func partitions(_ session: InstallerSession) -> DiskLayoutDisplay? {
      if case .partitions(_, let layout) = session.phase { layout } else { nil }
    }

    func testAComplexDiskShowsPartitionsBeforeAnythingIsFetched() async {
      let layout = LayoutFixture.mixed().display()
      let environment = environment(layout)
      let session = InstallerSession(environment: environment)
      await session.inspect()
      XCTAssertEqual(partitions(session), layout)
      XCTAssertEqual(session.modelSupported, true)
      XCTAssertEqual(environment.prepareCount, 0)
      XCTAssertTrue(session.canChoosePartitionAction)
      // The single-macOS actions are no-ops here.
      await session.continueToPlan()
      XCTAssertEqual(environment.prepareCount, 0)
    }

    func testASingleMacOSKeepsTodaysFlow() async {
      var disk = LayoutFixture()
      disk.add(.macOS, "Macintosh HD", 400 * LayoutFixture.gb, free: 200 * LayoutFixture.gb)
      let environment = environment(disk.display())
      let session = InstallerSession(environment: environment)
      await session.inspect()
      guard case .welcome = session.phase else {
        return XCTFail("Expected the usual flow, got \(session.phase)")
      }
      await session.continueToPlan()
      XCTAssertEqual(environment.prepareCount, 1)
      XCTAssertTrue(environment.targets.isEmpty)
    }

    func testChosenFreeSpaceIsPlannedAloneAndKeptAcrossSizeChanges() async throws {
      let layout = LayoutFixture.mixed().display()
      let environment = environment(layout)
      let session = InstallerSession(environment: environment)
      await session.inspect()
      let option = try XCTUnwrap(layout.options.first { $0.kind == .freeSpace })
      await session.install(into: option.target)
      session.continueToPlanReview()
      guard case .planReview = session.phase else {
        return XCTFail("Expected the size screen, got \(session.phase)")
      }
      await session.replan(auroraBytes: 30_000_000_000)
      XCTAssertEqual(environment.targets, [option.target, option.target])
      XCTAssertEqual(environment.lastAuroraBytes, 30_000_000_000)
      // Then the usual Install → password flow.
      session.setAcknowledged(true)
      session.approve()
      session.presentInstallCredentials()
      XCTAssertNotNil(session.credentialSheet.context)
    }

    /// A restart cut an installation short: one button starts over and opens
    /// the Erase review for exactly what that installation left.
    func testAnInterruptedInstallationIsRemovedByOneButton() async throws {
      let layout = LayoutFixture.mixed().display()
      let row = try XCTUnwrap(layout.rows.first { $0.name == "Aurora Alarm" })
      let left = try XCTUnwrap(row.eraseTarget)
      func interrupted(_ space: Range<UInt64>?) async -> (
        MockInstallerEnvironment, InstallerSession
      ) {
        let environment = self.environment(layout)
        environment.pendingInstallation = true
        environment.resumeError = InstallerJobError.interrupted
        environment.startOverAvailable = true
        environment.unfinishedSpace = space
        let session = InstallerSession(environment: environment)
        await session.inspect()
        environment.resumeError = nil
        return (environment, session)
      }
      let start = left.offsetBytes
      let (environment, session) = await interrupted(start..<(start + left.bytes))
      XCTAssertTrue(session.canRemoveUnfinishedInstallation)
      XCTAssertEqual(environment.startOverCount, 0)
      let target = await session.removeUnfinishedInstallation()
      XCTAssertEqual(target, left)
      XCTAssertEqual(environment.startOverCount, 1)
      XCTAssertEqual(partitions(session), layout)

      // Another start, or partitions beyond the approved space, are not its own.
      for space in [(start + 4096)..<(start + left.bytes), start..<(start + left.bytes - 4096)] {
        let (_, session) = await interrupted(space)
        let target = await session.removeUnfinishedInstallation()
        XCTAssertNil(target)
        XCTAssertEqual(partitions(session), layout)
      }
      // Without a known space only Start over is offered.
      let (untouched, other) = await interrupted(nil)
      XCTAssertTrue(other.canStartOver)
      XCTAssertNil(other.recoveryStartOverWarning)
      XCTAssertFalse(other.canRemoveUnfinishedInstallation)
      let none = await other.removeUnfinishedInstallation()
      XCTAssertNil(none)
      XCTAssertEqual(untouched.startOverCount, 0)
    }

    /// J413: the helper could continue the job, and that hid the only way to
    /// remove what it had left.
    func testRemovalIsOfferedBesideTryAgain() async throws {
      let layout = LayoutFixture.mixed().display()
      let left = try XCTUnwrap(layout.rows.first { $0.name == "Aurora Alarm" }?.eraseTarget)
      let environment = self.environment(layout)
      environment.pendingInstallation = true
      environment.pendingRecoveryFailure = .engineFailed(
        EngineFailureNotice(
          reason: .earlierInstallationPresent, exitStatus: 1, diskUnchanged: false,
          summary: "This disk still holds an earlier install of this release."))
      environment.startOverAvailable = true
      environment.unfinishedSpace = left.offsetBytes..<(left.offsetBytes + left.bytes)
      let session = InstallerSession(environment: environment)
      await session.inspect()
      environment.pendingRecoveryFailure = nil
      XCTAssertTrue(session.canRemoveUnfinishedInstallation)
      guard case .failed(let failure) = session.phase else {
        return XCTFail("Expected the failure page")
      }
      XCTAssertFalse(failure.retryRecoveryAvailable)
      let target = await session.removeUnfinishedInstallation()
      XCTAssertEqual(target, left)
    }

    /// J413: another installation still waited for its last step in Recovery,
    /// and its page came instead of the list with what the cut one had left.
    func testRemovalOpensTheReviewBesideAnInstallationThatWaitsForRecovery() async throws {
      let layout = LayoutFixture.mixed().display()
      let left = try XCTUnwrap(layout.rows.first { $0.name == "Aurora Alarm" }?.eraseTarget)
      let environment = self.environment(layout)
      environment.hasCompletedInstallation = true
      environment.pendingInstallation = true
      environment.resumeError = InstallerJobError.interrupted
      environment.startOverAvailable = true
      environment.unfinishedSpace = left.offsetBytes..<(left.offsetBytes + left.bytes)
      let session = InstallerSession(environment: environment)
      await session.inspect()
      environment.resumeError = nil
      let target = await session.removeUnfinishedInstallation()
      XCTAssertEqual(target, left)
      XCTAssertEqual(partitions(session), layout)
      XCTAssertNil(session.recoveryAccount)
      // The waiting installation still comes first the next time.
      await session.inspect()
      XCTAssertNotNil(session.recoveryAccount?.target)
    }

    func testRecoveryKeepsFreshInstallOptionsWithoutDesktopActions() async throws {
      let layout = LayoutFixture.mixed().display()
      let environment = environment(layout)
      let session = InstallerSession(environment: environment, allowsDiskManagement: false)
      await session.inspect()
      XCTAssertEqual(partitions(session), layout)
      XCTAssertTrue(session.canChoosePartitionAction)
      XCTAssertFalse(session.openStartupDisk())
      let row = try XCTUnwrap(layout.rows.first { $0.reset?.isAvailable == true })
      XCTAssertFalse(session.canReset(row.id))
      XCTAssertFalse(session.canUpdateBootLoader(row.id))
      await session.reset(row.id)
      await session.updateBootLoader(row.id)
      XCTAssertEqual(environment.preservedPrepareCount, 0)
      XCTAssertEqual(partitions(session), layout)
      let free = try XCTUnwrap(layout.preselectedOption)
      await session.install(into: free.target)
      XCTAssertEqual(environment.targets, [free.target])
    }

    func testUnavailableRemovalDoesNotSetAsideTheInterruptedJob() async throws {
      let layout = LayoutFixture.mixed().display()
      let left = try XCTUnwrap(layout.rows.first { $0.name == "Aurora Alarm" }?.eraseTarget)
      let environment = environment(layout)
      environment.pendingInstallation = true
      environment.resumeError = InstallerJobError.interrupted
      environment.startOverAvailable = true
      environment.unfinishedSpace = left.offsetBytes..<(left.offsetBytes + left.bytes)
      let session = InstallerSession(environment: environment, allowsDiskManagement: false)
      await session.inspect()
      XCTAssertTrue(session.canStartOver)
      XCTAssertEqual(session.recoveryStartOverWarning, PlainLanguage.recoveryStartOverWarning)
      XCTAssertFalse(session.canRemoveUnfinishedInstallation)
      let target = await session.removeUnfinishedInstallation()
      XCTAssertNil(target)
      XCTAssertEqual(environment.startOverCount, 0)
      XCTAssertTrue(session.canStartOver)
    }

    func testRecoveryExplainsStartOverBesideTryAgain() async throws {
      let environment = environment(LayoutFixture.mixed().display())
      environment.pendingInstallation = true
      environment.resumeError = InstallerJobError.interrupted
      environment.retryAfterFailure = true
      environment.startOverAvailable = true
      let session = InstallerSession(environment: environment, allowsDiskManagement: false)
      XCTAssertNil(session.recoveryStartOverWarning)
      await session.inspect()
      guard case .failed(let failure) = session.phase else { return XCTFail("Expected a failure") }
      XCTAssertTrue(failure.retryRecoveryAvailable)
      XCTAssertTrue(session.canStartOver)
      let warning = try XCTUnwrap(session.recoveryStartOverWarning)
      XCTAssertTrue(warning.contains("partitions"))
      XCTAssertTrue(warning.contains("restart in macOS"))
      XCTAssertEqual(environment.startOverCount, 0)
    }

    func testRecoveryLeavesTheHandoffOnlyForAnAvailableInstallOption() async {
      let disk = LayoutFixture.mixed()
      let full = disk.display(freeSpace: [], shrinkable: [:])
      for layout in [nil, full, disk.display()] {
        let environment = environment(layout)
        environment.host = HostDisplay(
          chipAndSpace: MockInstallerEnvironment.supportedHost.chipAndSpace, supported: true,
          existingInstalls: [
            ExistingInstallDisplay(sourceIdentifier: "disk0s3", sizeDescription: "80 GB")
          ], diskLayout: layout)
        let session = InstallerSession(environment: environment, allowsDiskManagement: false)
        await session.inspect()
        XCTAssertNotNil(session.recoveryAccount?.target)
        XCTAssertFalse(session.canPreparePreservedReinstall)
        await session.reinstallPreservingStage1()
        XCTAssertEqual(environment.preservedPrepareCount, 0)
        let canInstall = layout?.options.isEmpty == false
        XCTAssertEqual(session.canShowExistingInstallOptions, canInstall)
        session.showExistingInstallOptions()
        XCTAssertEqual(session.recoveryAccount?.target == nil, canInstall)
        XCTAssertEqual(partitions(session), canInstall ? layout : nil)
      }
    }

    func testOnlyTheScreensOwnOptionsAndResettableRowsAreAccepted() async {
      let environment = environment(LayoutFixture.mixed().display())
      let session = InstallerSession(environment: environment)
      await session.inspect()
      await session.install(into: .freeSpace(offsetBytes: 12_345))
      await session.install(into: .shrink(sourceIdentifier: "disk0s5"))
      XCTAssertEqual(environment.prepareCount, 0)
      // Asahi has no Reset.
      XCTAssertFalse(session.canReset("disk0s5"))
      await session.reset("disk0s5")
      XCTAssertEqual(environment.preservedPrepareCount, 0)
      XCTAssertNotNil(partitions(session))
    }

    func testResetActsOnTheChosenInstallationOnly() async {
      let environment = environment(LayoutFixture.mixed().display())
      let session = InstallerSession(environment: environment)
      await session.inspect()
      XCTAssertTrue(session.canReset("disk0s4"))
      await session.reset("disk0s4")
      XCTAssertEqual(environment.preservedSources, ["disk0s4"])
      XCTAssertEqual(environment.prepareCount, 0)
      session.continueToPlanReview()
      guard case .planReview(let plan, _) = session.phase else {
        return XCTFail("Expected the reset review, got \(session.phase)")
      }
      XCTAssertTrue(plan.preservesStage1)
    }

    func testThePlanScreenCanGoBackToPartitionsBeforeAnythingRuns() async throws {
      let layout = LayoutFixture.mixed().display()
      let environment = environment(layout)
      let session = InstallerSession(environment: environment)
      await session.inspect()
      let shrink = try XCTUnwrap(layout.options.first { $0.kind == .shrink })
      await session.install(into: shrink.target)
      session.continueToPlanReview()
      XCTAssertTrue(session.canReturnToPartitions)
      session.setAcknowledged(true)
      session.approve()
      XCTAssertTrue(environment.hasApprovedPlan)
      session.returnToPartitions()
      XCTAssertEqual(partitions(session), layout)
      XCTAssertFalse(environment.hasApprovedPlan)
      XCTAssertFalse(session.canReturnToPartitions)
      // A later choice plans afresh, for its own target only.
      let free = try XCTUnwrap(layout.options.first { $0.kind == .freeSpace })
      await session.install(into: free.target)
      XCTAssertEqual(environment.targets, [shrink.target, free.target])
    }

    func testCancellingTheFirstPreparationReturnsToPartitions() async throws {
      let layout = LayoutFixture.mixed().display()
      let environment = environment(layout)
      let gate = OperationGate()
      environment.prepareGate = gate
      let session = InstallerSession(environment: environment)
      await session.inspect()
      let option = try XCTUnwrap(layout.options.first)
      let preparing = Task { await session.install(into: option.target) }
      await gate.waitUntilEntered()
      session.cancelPlanPreparation()
      await gate.release()
      await preparing.value
      XCTAssertEqual(partitions(session), layout)
    }

    func testAnUnfinishedRecoveryStepStillComesFirst() async {
      let layout = LayoutFixture.mixed().display()
      let environment = environment(layout)
      environment.hasCompletedInstallation = true
      let session = InstallerSession(environment: environment)
      await session.inspect()
      XCTAssertNotNil(session.recoveryAccount?.target)
      guard case .existingInstallRefused = session.phase else {
        return XCTFail("Expected the Recovery handoff first, got \(session.phase)")
      }
      session.showExistingInstallOptions()
      XCTAssertEqual(partitions(session), nil)
      // With an existing installation listed, its options are the Partitions screen.
      environment.host = HostDisplay(
        chipAndSpace: MockInstallerEnvironment.supportedHost.chipAndSpace, supported: true,
        existingInstalls: [
          ExistingInstallDisplay(sourceIdentifier: "disk0s3", sizeDescription: "80 GB")
        ],
        diskLayout: layout)
      await session.inspect()
      session.showExistingInstallOptions()
      XCTAssertEqual(partitions(session), layout)
      // J413: a second installation on the disk took the way out away.
      environment.host = HostDisplay(
        chipAndSpace: MockInstallerEnvironment.supportedHost.chipAndSpace, supported: true,
        existingInstalls: [
          ExistingInstallDisplay(sourceIdentifier: "disk0s3", sizeDescription: "80 GB"),
          ExistingInstallDisplay(sourceIdentifier: "disk0s4", sizeDescription: "48 GB"),
        ],
        diskLayout: layout)
      await session.inspect()
      XCTAssertTrue(session.canShowExistingInstallOptions)
      session.showExistingInstallOptions()
      XCTAssertEqual(partitions(session), layout)
      XCTAssertFalse(session.canShowExistingInstallOptions)
    }

    func testAnUnsupportedOrBlockedMacNeverShowsPartitions() async {
      let environment = environment(LayoutFixture.mixed().display())
      environment.installationBlocked = true
      let session = InstallerSession(environment: environment)
      await session.inspect()
      XCTAssertNil(partitions(session))
      XCTAssertFalse(session.canChoosePartitionAction)
    }
  }
#endif
