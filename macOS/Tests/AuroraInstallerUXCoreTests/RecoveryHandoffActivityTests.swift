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
      weak var handle: AuroraRecoveryFinisher?
      do {
        let finisher = try AuroraRecoveryFinisher(process)
        handle = finisher
        activity.endPreparation(with: finisher)
      }
      XCTAssertNotNil(handle)
      XCTAssertThrowsError(try activity.begin())
      XCTAssertTrue(activity.isBusy)
      try pipe.fileHandleForWriting.close()
      for _ in 0..<500 {
        if handle == nil { break }
        try await Task.sleep(for: .milliseconds(10))
      }
      XCTAssertNil(handle)
      XCTAssertFalse(activity.isBusy)
      try activity.begin()
      activity.endPreparation(with: nil)
    }
  }
#endif
