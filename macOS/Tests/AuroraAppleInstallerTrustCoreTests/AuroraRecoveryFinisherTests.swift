#if os(macOS)
  import Foundation
  import XCTest
  @testable import AuroraAppleInstallerTrustCore

  @MainActor
  final class AuroraRecoveryFinisherTests: XCTestCase {
    private func waitForExit(_ finisher: AuroraRecoveryFinisher) async throws {
      for _ in 0..<500 {
        if finisher.status != .running { return }
        try await Task.sleep(for: .milliseconds(10))
      }
      XCTFail("The finisher did not report its exit.")
    }

    func testFinisherStaysRunningUntilItsWindowCloses() async throws {
      let input = Pipe()
      let process = Process()
      process.executableURL = URL(fileURLWithPath: "/bin/cat")
      process.standardInput = input
      process.standardOutput = FileHandle.nullDevice
      let finisher = try AuroraRecoveryFinisher(process)
      XCTAssertTrue(process.isRunning)
      XCTAssertEqual(finisher.status, .running)
      try input.fileHandleForWriting.close()
      try await waitForExit(finisher)
      XCTAssertEqual(finisher.status, .closed)
    }

    func testImmediateExitIsObservedEvenWhenLaunchSucceeds() async throws {
      for (tool, expected) in [
        ("true", AuroraRecoveryFinisher.Status.closed), ("false", .failed),
      ] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/" + tool)
        let finisher = try AuroraRecoveryFinisher(process)
        try await waitForExit(finisher)
        XCTAssertEqual(finisher.status, expected)
      }
    }

    func testFailedLaunchDoesNotReturnARunningFinisher() {
      let process = Process()
      process.executableURL = URL(fileURLWithPath: "/usr/bin/" + UUID().uuidString)
      XCTAssertThrowsError(try AuroraRecoveryFinisher(process)) { error in
        XCTAssertTrue(error.localizedDescription.contains("Finish Installation"))
      }
    }
  }
#endif
