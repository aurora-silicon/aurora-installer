#if os(macOS)
  import Foundation
  import XCTest

  @testable import AuroraAppleInstallerTrustCore

  final class AuthenticatedEngineXPCSubmitterTests: XCTestCase {
    /// A service nobody registered must fail the ping within the timeout,
    /// never hang: that is the whole point of pinging before submitting.
    func testPingFailsFastForAMissingService() async throws {
      let submitter = try AuthenticatedEngineXPCSubmitter(
        machServiceName: "invalid.aurora.installer.test.absent",
        helperCodeSigningRequirement:
          #"identifier "invalid.aurora.installer.helper""#
      )
      let started = Date()
      do {
        try await submitter.ping(timeout: .seconds(3))
        XCTFail("ping to an absent service must throw")
      } catch let error as EngineXPCSubmissionError {
        XCTAssertTrue(
          [.connectionFailed, .helperUnresponsive].contains(error),
          "unexpected \(error)"
        )
      }
      XCTAssertLessThan(Date().timeIntervalSince(started), 6)
    }

    /// A helper that is absent, or too old to know the call, reports no
    /// version instead of hanging or throwing.
    func testHelperVersionIsNilForAMissingService() async throws {
      let submitter = try AuthenticatedEngineXPCSubmitter(
        machServiceName: "invalid.aurora.installer.test.absent",
        helperCodeSigningRequirement:
          #"identifier "invalid.aurora.installer.helper""#
      )
      let started = Date()
      let version = await submitter.helperVersion(timeout: .seconds(2))
      XCTAssertNil(version)
      XCTAssertLessThan(Date().timeIntervalSince(started), 5)
    }

    /// Third review: a removal that never reached the helper must not look
    /// like a reply lost after sending, which would hold the person in review.
    func testARemovalThatCannotBeSentIsNotSubmitted() async throws {
      let submitter = try AuthenticatedEngineXPCSubmitter(
        machServiceName: "invalid.aurora.installer.test.absent",
        helperCodeSigningRequirement:
          #"identifier "invalid.aurora.installer.helper""#
      )
      do {
        _ = try await submitter.removal()
        XCTFail("a removal to an absent helper must throw")
      } catch let error as EngineXPCSubmissionError {
        XCTAssertEqual(error, .notSubmitted)
      }
    }

    func testValidServiceAndRequirementAreAcceptedWithoutRegistration() throws {
      XCTAssertNoThrow(
        try AuthenticatedEngineXPCSubmitter(
          machServiceName: "invalid.aurora.installer.helper",
          helperCodeSigningRequirement:
            #"identifier "invalid.aurora.installer.helper""#
        )
      )
    }

    func testMalformedServiceNameIsRejected() {
      XCTAssertThrowsError(
        try AuthenticatedEngineXPCSubmitter(
          machServiceName: "../helper",
          helperCodeSigningRequirement:
            #"identifier "invalid.aurora.installer.helper""#
        )
      ) {
        XCTAssertEqual(
          $0 as? EngineXPCSubmissionError,
          .invalidMachServiceName
        )
      }
    }

    func testMalformedRequirementIsRejectedBeforeXPCUse() {
      XCTAssertThrowsError(
        try AuthenticatedEngineXPCSubmitter(
          machServiceName: "invalid.aurora.installer.helper",
          helperCodeSigningRequirement: "("
        )
      ) {
        XCTAssertEqual(
          $0 as? EngineXPCSubmissionError,
          .invalidCodeSigningRequirement
        )
      }
    }

    func testRecoveryAuthorizationFailureCrossesXPCAsTypedSafeError() {
      let serviceError = EngineXPCErrorBridge.serviceError(
        for: NativeInstallerExecutionError.recoveryAuthorizationFailed
      )

      XCTAssertEqual(
        EngineXPCErrorBridge.submissionError(serviceError),
        .recoveryAuthorizationFailed
      )
      XCTAssertTrue(serviceError.userInfo.isEmpty)
      XCTAssertTrue(
        RecoveryAuthorizationRetryPolicy.isEligible(
          after: EngineXPCSubmissionError.recoveryAuthorizationFailed
        )
      )
      XCTAssertFalse(
        RecoveryAuthorizationRetryPolicy.isEligible(
          after: EngineXPCSubmissionError.helperRejected(
            domain: "example",
            code: 1
          )
        )
      )
    }

    func testCancellationErrorCrossesXPCBridge() {
      let serviceError = EngineXPCErrorBridge.serviceError(for: CancellationError())
      XCTAssertTrue(EngineXPCErrorBridge.isCancelled(serviceError))
      XCTAssertFalse(
        EngineXPCErrorBridge.isCancelled(
          EngineXPCErrorBridge.serviceError(
            for: NativeInstallerExecutionError.recoveryAuthorizationFailed)))
    }

    func testCancellableReplyInvalidatesAndResumesExactlyOnceAcrossRaces() async throws {
      final class Counter: @unchecked Sendable {
        let lock = NSLock()
        var invalidations = 0
        func increment() { lock.withLock { invalidations += 1 } }
        var count: Int { lock.withLock { invalidations } }
      }

      // 1. Cancel before attach immediately resumes with CancellationError.
      let beforeCounter = Counter()
      let before = EngineXPCCancellableReply(invalidate: { beforeCounter.increment() })
      before.cancel()
      do {
        _ = try await withCheckedThrowingContinuation { continuation in
          XCTAssertFalse(before.attach(continuation))
        }
        XCTFail("Expected CancellationError")
      } catch is CancellationError {}
      // Subsequent reply or error after cancel is a safe no-op.
      before.resume(returning: Data("late".utf8))
      before.resume(throwing: EngineXPCSubmissionError.connectionFailed)
      XCTAssertGreaterThanOrEqual(beforeCounter.count, 1)

      // 2. Cancel after attach invalidates and ignores late reply/error.
      let afterCounter = Counter()
      let after = EngineXPCCancellableReply(invalidate: { afterCounter.increment() })
      do {
        _ = try await withCheckedThrowingContinuation { continuation in
          XCTAssertTrue(after.attach(continuation))
          after.cancel()
          after.resume(throwing: EngineXPCSubmissionError.connectionFailed)
          after.resume(returning: Data("late".utf8))
        }
        XCTFail("Expected CancellationError")
      } catch is CancellationError {}
      XCTAssertEqual(afterCounter.count, 1)

      // 3. Normal reply before cancel returns data and late cancel is a no-op.
      let replyCounter = Counter()
      let normal = EngineXPCCancellableReply(invalidate: { replyCounter.increment() })
      let expected = Data("transcript".utf8)
      let received = try await withCheckedThrowingContinuation { continuation in
        XCTAssertTrue(normal.attach(continuation))
        normal.resume(returning: expected)
        normal.cancel()
        normal.resume(throwing: EngineXPCSubmissionError.connectionFailed)
      }
      XCTAssertEqual(received, expected)
      XCTAssertEqual(replyCounter.count, 1)
    }
  }
#endif
