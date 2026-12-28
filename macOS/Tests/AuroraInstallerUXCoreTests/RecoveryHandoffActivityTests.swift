#if os(macOS)
  import Foundation
  import XCTest
  @testable import AuroraAppleInstallerTrustCore
  @testable import AuroraInstallerUXCore

  @MainActor
  final class RecoveryHandoffActivityTests: XCTestCase {
    func testOnlyOneWindowCanPrepareAndRefusalAllowsRetry() throws {
      let activity = RecoveryHandoffActivity()
      try activity.begin()
      XCTAssertThrowsError(try activity.begin())
      XCTAssertTrue(activity.isBusy)
      activity.endPreparation(with: nil)
      XCTAssertFalse(activity.isBusy)
      try activity.begin()
      activity.endPreparation(with: nil)
    }

    func testAnotherWindowWaitsForTheChildEvenAfterPreparationReturns() async throws {
      let activity = RecoveryHandoffActivity()
      let pipe = Pipe()
      let process = Process()
      process.executableURL = URL(fileURLWithPath: "/bin/cat")
      process.standardInput = pipe
      process.standardOutput = FileHandle.nullDevice
      try activity.begin()
      activity.endPreparation(with: try AuroraRecoveryFinisher(process))
      XCTAssertThrowsError(try activity.begin())
      XCTAssertTrue(activity.isBusy)
      try pipe.fileHandleForWriting.close()
      for _ in 0..<500 where activity.isBusy {
        try await Task.sleep(for: .milliseconds(10))
      }
      XCTAssertFalse(activity.isBusy)
      try activity.begin()
      activity.endPreparation(with: nil)
    }
  }
#endif
