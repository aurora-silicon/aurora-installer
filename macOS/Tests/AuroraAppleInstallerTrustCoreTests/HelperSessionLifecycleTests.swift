#if os(macOS)
  import Foundation
  import XCTest

  @testable import AuroraAppleInstallerTrustCore

  final class HelperSessionLifecycleTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
      root = FileManager.default.temporaryDirectory
        .appendingPathComponent("session-helper-tests-\(UUID())", isDirectory: true)
      try FileManager.default.createDirectory(
        at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }

    override func tearDownWithError() throws {
      try? FileManager.default.removeItem(at: root)
    }

    func testSessionHelperHandlesMultipleSequentialRemovalsWithoutRetiring() async throws {
      let uninstaller = SessionRecordingUninstaller()
      let disk = FakeRemovalDisk()
      let service = ClosedEngineHelperServer(
        workingDirectory: root, executor: SessionUnusedExecutor(),
        credentialValidator: SessionAcceptingCredentials(), removalDisks: disk,
        removalAdminValidator: { _ in },
        sessionAdminValidator: { $0 == Data(repeating: 0xAB, count: 32) },
        selfUninstaller: uninstaller)
      let endpoint = ClosedEngineXPCServiceEndpoint(server: service, version: "29")

      let firstScan = try await service.removal(
        ticketID: nil, confirmation: "", authorization: nil)
      let firstTicket = try XCTUnwrap(firstScan.ticket)
      let firstReply = try await callRemovalAuthorized(
        endpoint: endpoint, ticket: firstTicket, externalForm: Data(repeating: 0xAB, count: 32))
      XCTAssertTrue(firstReply.completed, firstReply.message)
      XCTAssertEqual(uninstaller.calls, 0, "first removal must keep the helper alive")
      XCTAssertFalse(service.isRetiring)

      let firstPhase = await withCheckedContinuation { c in
        endpoint.removalStatus(ticket: firstTicket.id.uuidString) { c.resume(returning: $0) }
      }
      XCTAssertEqual(firstPhase, "complete")

      // A second installation or partition row can be erased in the same open
      // app session without restarting the helper or prompting for a password.
      let fresh = RemovalFixtures.converged()
      disk.state = fresh
      disk.files = RemovalFixtures.files(for: RemovalFixtures.convergedInstall, in: fresh)
      let secondScan = try await service.removal(
        ticketID: nil, confirmation: "", authorization: nil)
      let secondTicket = try XCTUnwrap(secondScan.ticket)
      let secondReply = try await callRemovalAuthorized(
        endpoint: endpoint, ticket: secondTicket, externalForm: Data(repeating: 0xAB, count: 32))
      XCTAssertTrue(secondReply.completed, secondReply.message)
      XCTAssertEqual(uninstaller.calls, 0, "second removal must still keep the helper alive")

      let retired = await withCheckedContinuation { c in
        endpoint.retireIfIdle { c.resume(returning: $0) }
      }
      XCTAssertTrue(retired)
      XCTAssertEqual(uninstaller.calls, 1)
    }

    func testRemovalAuthorizedRejectsInvalidExternalFormWithoutTouchingDisk() async throws {
      let disk = FakeRemovalDisk()
      let service = ClosedEngineHelperServer(
        workingDirectory: root, executor: SessionUnusedExecutor(),
        credentialValidator: SessionAcceptingCredentials(), removalDisks: disk,
        removalAdminValidator: { _ in },
        sessionAdminValidator: { $0 == Data(repeating: 0xAB, count: 32) })
      let scan = try await service.removal(ticketID: nil, confirmation: "", authorization: nil)
      let ticket = try XCTUnwrap(scan.ticket)

      let zeroForm = Data(repeating: 0x00, count: 32)
      let reply = try await service.removalAuthorized(
        ticketID: ticket.id, confirmation: ticket.confirmation,
        authorizationExternalForm: zeroForm)
      XCTAssertFalse(reply.completed)
      XCTAssertTrue(reply.message.contains("Administrator authorization"), reply.message)
      XCTAssertTrue(disk.operations.isEmpty, "rejected external form must not mutate disk")
      XCTAssertFalse(SessionAuthorization.verifyAdmin(externalForm: Data()))
      XCTAssertFalse(SessionAuthorization.verifyAdmin(externalForm: zeroForm))
    }

    func testRemovalAuthorizedRefusesPlanRequiringStartupDiskChange() async throws {
      let disk = FakeRemovalDisk()
      disk.startupState = .other("Aurora")
      let service = ClosedEngineHelperServer(
        workingDirectory: root, executor: SessionUnusedExecutor(),
        credentialValidator: SessionAcceptingCredentials(), removalDisks: disk,
        removalAdminValidator: { _ in }, sessionAdminValidator: { _ in true })
      let scan = try await service.removal(ticketID: nil, confirmation: "", authorization: nil)
      let ticket = try XCTUnwrap(scan.ticket)
      XCTAssertNotNil(ticket.startupDisk)

      let reply = try await service.removalAuthorized(
        ticketID: ticket.id, confirmation: ticket.confirmation,
        authorizationExternalForm: Data(repeating: 0xAB, count: 32))
      XCTAssertFalse(reply.completed)
      XCTAssertTrue(reply.message.contains("startup disk"), reply.message)
      XCTAssertTrue(
        disk.operations.isEmpty,
        "startup disk change requires owner credentials and must never run via external form")
    }

    func testEraseAuthorizedRejectsInvalidPartitionUUIDAndEmptyTicket() async throws {
      let disk = FakeRemovalDisk()
      let service = ClosedEngineHelperServer(
        workingDirectory: root, executor: SessionUnusedExecutor(),
        credentialValidator: SessionAcceptingCredentials(), removalDisks: disk,
        removalAdminValidator: { _ in }, sessionAdminValidator: { _ in true })
      let endpoint = ClosedEngineXPCServiceEndpoint(server: service, version: "29")

      let badPartitionData: Data = try await withCheckedThrowingContinuation { continuation in
        endpoint.eraseAuthorized(
          partition: "not-a-uuid", ticket: UUID().uuidString,
          confirmation: AuroraRemovalTicket.confirmation,
          authorizationExternalForm: Data(repeating: 0xAB, count: 32)
        ) { data, error in
          if let error {
            continuation.resume(throwing: error)
          } else if let data {
            continuation.resume(returning: data)
          } else {
            continuation.resume(throwing: ClosedEngineHelperError.invalidOperation)
          }
        }
      }
      let badPartitionReply = try JSONDecoder().decode(
        AuroraRemovalReply.self, from: badPartitionData)
      XCTAssertFalse(badPartitionReply.completed)
      XCTAssertEqual(badPartitionReply.message, RemovalText.eraseTargetGone)

      let badTicketData: Data = try await withCheckedThrowingContinuation { continuation in
        endpoint.eraseAuthorized(
          partition: UUID().uuidString, ticket: "",
          confirmation: AuroraRemovalTicket.confirmation,
          authorizationExternalForm: Data(repeating: 0xAB, count: 32)
        ) { data, error in
          if let error {
            continuation.resume(throwing: error)
          } else if let data {
            continuation.resume(returning: data)
          } else {
            continuation.resume(throwing: ClosedEngineHelperError.invalidOperation)
          }
        }
      }
      let badTicketReply = try JSONDecoder().decode(AuroraRemovalReply.self, from: badTicketData)
      XCTAssertFalse(badTicketReply.completed)
      XCTAssertTrue(disk.operations.isEmpty)
    }

    func testSessionLeaseCrashDisconnectRetiresIdleHelperAfterGrace() async throws {
      let uninstaller = SessionRecordingUninstaller()
      let service = ClosedEngineHelperServer(
        workingDirectory: root, executor: SessionUnusedExecutor(),
        credentialValidator: SessionAcceptingCredentials(), removalDisks: FakeRemovalDisk(),
        removalAdminValidator: { _ in }, selfUninstaller: uninstaller)
      let lifecycle = HelperSessionLifecycle(
        disconnectGrace: .milliseconds(60),
        onIdleRetire: { [weak service] in
          guard let service else { return false }
          return await service.retireIfIdle()
        })
      service.attachSessionLifecycle(lifecycle)

      let listener = NSXPCListener.anonymous()
      let delegate = AnonymousSessionDelegate(server: service)
      listener.delegate = delegate
      listener.resume()
      defer { listener.invalidate() }

      let endpoint = SendableListenerEndpoint(listener.endpoint)
      let lease = HelperSessionLease {
        let connection = NSXPCConnection(listenerEndpoint: endpoint.value)
        connection.remoteObjectInterface = NSXPCInterface(with: ClosedEngineXPCService.self)
        return connection
      }

      let acquired = await lease.acquire()
      XCTAssertTrue(acquired)
      XCTAssertTrue(lifecycle.hasActiveSessions)
      XCTAssertEqual(uninstaller.calls, 0)

      // Drop the connection abruptly without calling retireIfIdle (simulating app crash).
      lease.invalidate()
      for _ in 0..<100 where uninstaller.calls == 0 {
        try await Task.sleep(for: .milliseconds(15))
      }
      XCTAssertEqual(uninstaller.calls, 1)
      XCTAssertTrue(service.isRetiring)
    }

    func testSessionLeaseBlockingQuitTeardownRetiresHelper() async throws {
      let uninstaller = SessionRecordingUninstaller()
      let service = ClosedEngineHelperServer(
        workingDirectory: root, executor: SessionUnusedExecutor(),
        credentialValidator: SessionAcceptingCredentials(), removalDisks: FakeRemovalDisk(),
        removalAdminValidator: { _ in }, selfUninstaller: uninstaller)
      let lifecycle = HelperSessionLifecycle(
        disconnectGrace: .seconds(10),
        onIdleRetire: { [weak service] in
          guard let service else { return false }
          return await service.retireIfIdle()
        })
      service.attachSessionLifecycle(lifecycle)

      let listener = NSXPCListener.anonymous()
      let delegate = AnonymousSessionDelegate(server: service)
      listener.delegate = delegate
      listener.resume()
      defer { listener.invalidate() }

      let endpoint = SendableListenerEndpoint(listener.endpoint)
      let lease = HelperSessionLease {
        let connection = NSXPCConnection(listenerEndpoint: endpoint.value)
        connection.remoteObjectInterface = NSXPCInterface(with: ClosedEngineXPCService.self)
        return connection
      }

      let acquired = await lease.acquire()
      XCTAssertTrue(acquired)
      let retired = await Task.detached {
        lease.releaseAndRetireIfIdleBlocking(timeout: 2.0)
      }.value
      XCTAssertTrue(retired)
      XCTAssertEqual(uninstaller.calls, 1)
      XCTAssertFalse(lease.isActive)
    }

    func testSessionLeaseReconnectCancelsPendingDisconnectRetirement() async throws {
      let uninstaller = SessionRecordingUninstaller()
      let service = ClosedEngineHelperServer(
        workingDirectory: root, executor: SessionUnusedExecutor(),
        credentialValidator: SessionAcceptingCredentials(), removalDisks: FakeRemovalDisk(),
        removalAdminValidator: { _ in }, selfUninstaller: uninstaller)
      let lifecycle = HelperSessionLifecycle(
        disconnectGrace: .milliseconds(150),
        onIdleRetire: { [weak service] in
          guard let service else { return false }
          return await service.retireIfIdle()
        })
      service.attachSessionLifecycle(lifecycle)

      let listener = NSXPCListener.anonymous()
      let delegate = AnonymousSessionDelegate(server: service)
      listener.delegate = delegate
      listener.resume()
      defer { listener.invalidate() }

      let endpoint = SendableListenerEndpoint(listener.endpoint)
      let makeLease: () -> HelperSessionLease = {
        HelperSessionLease {
          let connection = NSXPCConnection(listenerEndpoint: endpoint.value)
          connection.remoteObjectInterface = NSXPCInterface(with: ClosedEngineXPCService.self)
          return connection
        }
      }

      let first = makeLease()
      let firstAcquired = await first.acquire()
      XCTAssertTrue(firstAcquired)
      first.invalidate()
      try await Task.sleep(for: .milliseconds(25))

      let second = makeLease()
      let secondAcquired = await second.acquire()
      XCTAssertTrue(secondAcquired)
      try await Task.sleep(for: .milliseconds(220))
      XCTAssertEqual(uninstaller.calls, 0, "reconnecting within grace keeps the helper alive")
      XCTAssertFalse(service.isRetiring)

      let retired = await second.releaseAndRetireIfIdle()
      XCTAssertTrue(retired)
      XCTAssertEqual(uninstaller.calls, 1)
    }

    func testRetireIfIdleRefusesWhileWorkReplacementOrJobIsActive() async throws {
      let uninstaller = SessionRecordingUninstaller()
      let service = ClosedEngineHelperServer(
        workingDirectory: root, executor: SessionUnusedExecutor(),
        credentialValidator: SessionAcceptingCredentials(), removalDisks: FakeRemovalDisk(),
        removalAdminValidator: { _ in }, selfUninstaller: uninstaller)

      try service.work.beginJob()
      let whileWorking = await service.retireIfIdle()
      XCTAssertFalse(whileWorking)
      XCTAssertEqual(uninstaller.calls, 0)
      XCTAssertFalse(service.isRetiring)
      service.work.endJob()

      let replacementToken = "other-build-replacing"
      XCTAssertTrue(service.work.beginReplacement(token: replacementToken))
      let whileReplacing = await service.retireIfIdle()
      XCTAssertFalse(whileReplacing)
      XCTAssertEqual(uninstaller.calls, 0)
      service.work.cancelReplacement(token: replacementToken)

      // Start a persistent installation job (simulating background install after quit).
      let ticket = try InstallerJobTicket(
        bindingDigest: "sha256:" + String(repeating: "a", count: 64),
        selection: AuroraInstallationSelection())
      let conf = try InstallConf(encrypt: false, lane: "rc")
      let start = InstallerJobStartRequest(
        ticket: ticket, operation: EngineHandoffOperation.install.rawValue,
        installConf: conf.serializedData)
      XCTAssertTrue(try service.jobs.begin(start, initiatingUID: 501))
      XCTAssertTrue(service.jobs.hasUnfinishedWork)

      let whileJobRunning = await service.retireIfIdle()
      XCTAssertFalse(whileJobRunning)
      XCTAssertEqual(uninstaller.calls, 0)

      service.finishRegisteredJob(
        ticket.identifier, result: .failure(ClosedEngineHelperError.invalidMachineOwnerCredentials))
      XCTAssertFalse(service.jobs.hasUnfinishedWork)

      let afterJobEnded = await service.retireIfIdle()
      XCTAssertTrue(afterJobEnded)
      XCTAssertEqual(uninstaller.calls, 1)
    }

    func testDisconnectWhileBusyRetiresWhenTheGateIsReleased() async throws {
      let uninstaller = SessionRecordingUninstaller()
      let service = ClosedEngineHelperServer(
        workingDirectory: root, executor: SessionUnusedExecutor(),
        credentialValidator: SessionAcceptingCredentials(), removalDisks: FakeRemovalDisk(),
        removalAdminValidator: { _ in }, selfUninstaller: uninstaller)
      let lifecycle = HelperSessionLifecycle(disconnectGrace: .zero) { [weak service] in
        guard let service else { return false }
        return await service.retireIfIdle()
      }
      service.attachSessionLifecycle(lifecycle)
      let id = UUID()
      XCTAssertTrue(lifecycle.register(session: id))
      try service.work.beginJob()
      lifecycle.unregister(session: id, scheduleGrace: false)
      let busy = await service.retireIfIdle()
      XCTAssertFalse(busy)
      XCTAssertEqual(uninstaller.calls, 0)
      service.work.endJob()
      for _ in 0..<100 where uninstaller.calls == 0 {
        try await Task.sleep(for: .milliseconds(15))
      }
      XCTAssertEqual(uninstaller.calls, 1)
    }

    func testCrashedReplacementStopsHoldingTheHelperAtExpiry() async throws {
      let work = HelperWorkState(replacementLapse: 0.05)
      let retired = expectation(description: "retirement after replacement expires")
      let lifecycle = HelperSessionLifecycle(disconnectGrace: .zero) {
        XCTAssertTrue(work.isIdle)
        retired.fulfill()
        return true
      }
      work.attach(lifecycle)
      let id = UUID()
      XCTAssertTrue(lifecycle.register(session: id))
      let token = UUID().uuidString
      XCTAssertTrue(work.beginReplacement(token: token))
      work.watchReplacement(token: token)
      lifecycle.unregister(session: id, scheduleGrace: false)
      await fulfillment(of: [retired], timeout: 2)
    }

    func testFinishRacingRetirementIsRemembered() async throws {
      let retired = expectation(description: "retire when the reservation is released")
      let lifecycle = HelperSessionLifecycle(disconnectGrace: .zero) {
        retired.fulfill()
        return true
      }
      let id = UUID()
      XCTAssertTrue(lifecycle.register(session: id))
      lifecycle.unregister(session: id, scheduleGrace: false)
      XCTAssertTrue(lifecycle.tryBeginRetirement())
      lifecycle.scheduleRetireIfDetached()
      lifecycle.cancelRetirement()
      await fulfillment(of: [retired], timeout: 2)
    }

    func testOrphanWatchdogRetiresIdleHelperWhenNoSessionAttaches() async throws {
      let uninstaller = SessionRecordingUninstaller()
      let service = ClosedEngineHelperServer(
        workingDirectory: root, executor: SessionUnusedExecutor(),
        credentialValidator: SessionAcceptingCredentials(), removalDisks: FakeRemovalDisk(),
        removalAdminValidator: { _ in }, selfUninstaller: uninstaller)
      let lifecycle = HelperSessionLifecycle(
        disconnectGrace: .seconds(10),
        orphanTimeout: .milliseconds(60),
        onIdleRetire: { [weak service] in
          guard let service else { return false }
          return await service.retireIfIdle()
        })
      service.attachSessionLifecycle(lifecycle)
      lifecycle.startOrphanWatchdog()

      for _ in 0..<100 where uninstaller.calls == 0 {
        try await Task.sleep(for: .milliseconds(15))
      }
      XCTAssertEqual(uninstaller.calls, 1)
    }

    func testActiveSessionAndRetirementAreMutuallyExclusive() async throws {
      let uninstaller = SessionRecordingUninstaller()
      let service = ClosedEngineHelperServer(
        workingDirectory: root, executor: SessionUnusedExecutor(),
        credentialValidator: SessionAcceptingCredentials(), removalDisks: FakeRemovalDisk(),
        removalAdminValidator: { _ in }, selfUninstaller: uninstaller)
      let lifecycle = HelperSessionLifecycle(
        disconnectGrace: .seconds(10),
        onIdleRetire: { [weak service] in
          guard let service else { return false }
          return await service.retireIfIdle()
        })
      service.attachSessionLifecycle(lifecycle)

      let first = ClosedEngineXPCServiceEndpoint(server: service, version: "29")
      let second = ClosedEngineXPCServiceEndpoint(server: service, version: "29")
      let firstHeld = await withCheckedContinuation { c in
        first.holdSession { c.resume(returning: $0) }
      }
      let secondHeld = await withCheckedContinuation { c in
        second.holdSession { c.resume(returning: $0) }
      }
      XCTAssertTrue(firstHeld)
      XCTAssertTrue(secondHeld)
      XCTAssertEqual(lifecycle.activeSessionCount, 2)

      // Direct server retirement must refuse while any session is active.
      let directRetire = await service.retireIfIdle()
      XCTAssertFalse(directRetire)
      XCTAssertEqual(uninstaller.calls, 0)

      let firstRetire = await withCheckedContinuation { c in
        first.retireIfIdle { c.resume(returning: $0) }
      }
      XCTAssertFalse(firstRetire)
      XCTAssertEqual(uninstaller.calls, 0)
      XCTAssertEqual(lifecycle.activeSessionCount, 1)

      let secondRetire = await withCheckedContinuation { c in
        second.retireIfIdle { c.resume(returning: $0) }
      }
      XCTAssertTrue(secondRetire)
      XCTAssertEqual(uninstaller.calls, 1)

      // Once retirement has begun, new sessions must be refused.
      let third = ClosedEngineXPCServiceEndpoint(server: service, version: "29")
      let thirdHeld = await withCheckedContinuation { c in
        third.holdSession { c.resume(returning: $0) }
      }
      XCTAssertFalse(thirdHeld)
    }

    func testSessionLauncherNeverUsesAnOwnerPasswordToStartLaunchd() async throws {
      let launcher = SessionHelperLauncher(helperRequirement: { "unused" })
      let owner = try MachineOwnerAuthorization(username: "owner", password: Data("test".utf8))
      let result = await launcher.blessSilently(with: owner) {
        XCTFail("No launch should be attempted")
        return false
      }
      XCTAssertEqual(result, .refused)
    }

    func testSessionAuthorizationResetIsIdempotent() {
      let session = SessionAuthorization()
      session.reset()
      session.reset()
    }

    // MARK: Helpers

    private func callRemovalAuthorized(
      endpoint: ClosedEngineXPCServiceEndpoint,
      ticket: AuroraRemovalTicket,
      externalForm: Data
    ) async throws -> AuroraRemovalReply {
      let data: Data = try await withCheckedThrowingContinuation { continuation in
        endpoint.removalAuthorized(
          ticket: ticket.id.uuidString, confirmation: ticket.confirmation,
          authorizationExternalForm: externalForm
        ) { response, error in
          if let error {
            continuation.resume(throwing: error)
          } else if let response {
            continuation.resume(returning: response)
          } else {
            continuation.resume(throwing: ClosedEngineHelperError.invalidOperation)
          }
        }
      }
      return try JSONDecoder().decode(AuroraRemovalReply.self, from: data)
    }
  }

  private final class SendableListenerEndpoint: @unchecked Sendable {
    let value: NSXPCListenerEndpoint
    init(_ value: NSXPCListenerEndpoint) { self.value = value }
  }

  private final class AnonymousSessionDelegate:
    NSObject, NSXPCListenerDelegate, @unchecked Sendable
  {
    private let server: ClosedEngineHelperServer

    init(server: ClosedEngineHelperServer) { self.server = server }

    func listener(
      _ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection
    ) -> Bool {
      connection.exportedInterface = NSXPCInterface(with: ClosedEngineXPCService.self)
      let endpoint = ClosedEngineXPCServiceEndpoint(
        server: server, version: "29", sessionLifecycle: server.sessionLifecycle)
      connection.exportedObject = endpoint
      connection.invalidationHandler = { endpoint.handleConnectionInvalidated() }
      connection.activate()
      return true
    }
  }

  private final class SessionRecordingUninstaller: HelperSelfUninstalling, @unchecked Sendable {
    let shouldRetire = true
    private let lock = NSLock()
    private var count = 0
    var calls: Int { lock.withLock { count } }
    func uninstallAfterRemoval() { lock.withLock { count += 1 } }
  }

  private struct SessionAcceptingCredentials: MachineOwnerCredentialValidating {
    func validate(_ authorization: MachineOwnerAuthorization) throws {}
  }

  private struct SessionUnusedExecutor: ImportedEngineHandoffExecuting {
    func execute(
      _ package: ImportedEngineHandoffPackage, authorization: MachineOwnerAuthorization,
      operation: EngineHandoffOperation
    ) async throws -> Data {
      XCTFail("Unexpected install execution")
      throw ClosedEngineHelperError.invalidOperation
    }
  }
#endif
