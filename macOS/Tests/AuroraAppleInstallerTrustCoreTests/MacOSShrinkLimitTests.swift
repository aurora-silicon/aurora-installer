#if os(macOS)
  import Foundation
  import XCTest

  @testable import AuroraAppleInstallerTrustCore

  final class MacOSShrinkLimitTests: XCTestCase {
    private let size: UInt64 = 1_995_218_165_760
    private let free: UInt64 = 110_500_000_000
    private let install: UInt64 = 9_000_000_000

    /// A 2 TB disk with 110 GB free where macOS reports its whole size as the
    /// smallest: freeing the 9 GB of the ordinary message would change nothing.
    func testACutOffMinimumGivesAnEstimateInsteadOfTheOrdinaryShortfall() throws {
      let error = explain(storage(minimum: size))
      guard case .macOSCannotShrink(let freeBytes, let estimate) = error else {
        return XCTFail("Expected macOSCannotShrink, got \(error)")
      }
      XCTAssertEqual(freeBytes, free)
      XCTAssertGreaterThan(estimate, 50_000_000_000)
      XCTAssertLessThan(estimate, 60_000_000_000)
      // Once that much is free, the estimated minimum leaves the install size.
      let used = size - free - estimate
      let minimum = used / 100 * 108 + MacOSShrinkLimit.preferredExtraBytes
      XCTAssertGreaterThanOrEqual(size - minimum, install)
    }

    func testTheReserveRaisesTheEstimate() {
      guard case .macOSCannotShrink(_, let plain) = explain(storage(minimum: size)),
        case .macOSCannotShrink(_, let reserved) = explain(
          storage(minimum: size), reserved: 10_000_000_000)
      else { return XCTFail("Expected estimates") }
      XCTAssertGreaterThan(reserved, plain)
    }

    func testAMinimumBelowTheSizeKeepsTheExactShortfall() {
      XCTAssertEqual(explain(storage(minimum: size - 4_096)), refusal)
    }

    func testALargerExactShortfallStays() {
      let large = InstallerAllocationRecommendationError.insufficientSpace(
        requiredBytes: 90_000_000_000, availableBytes: 0)
      XCTAssertEqual(explain(storage(minimum: size), error: large), large)
    }

    func testOtherSpaceAndOtherErrorsStay() {
      let full = storage(minimum: size)
      let macOS = candidate("resize", "disk0s2")
      for candidates in [
        [candidate("resize", "disk0s4")], [candidate("free", "disk0")],
        [macOS, candidate("free", "disk0")], [],
      ] {
        XCTAssertEqual(explain(full, candidates: candidates), refusal)
      }
      for error: InstallerAllocationRecommendationError in [
        .noEligibleCandidate, .snapshotConstrained(.timeMachine),
      ] {
        XCTAssertEqual(explain(full, error: error), error)
      }
      // Only the space the person chose counts.
      guard
        case .macOSCannotShrink = explain(
          full, candidates: [macOS, candidate("free", "disk0")],
          target: .shrink(sourceIdentifier: "disk0s2"))
      else { return XCTFail("Expected macOSCannotShrink") }
    }

    func testAContainerSmallerThanTheInstallationDoesNotUnderflow() {
      let small = APFSStorageInspection(
        containerIdentifier: "disk3", physicalStoreIdentifier: "disk0s2", isInternal: true,
        containerSizeBytes: 12_000_000_000, containerFreeBytes: 0,
        minimumPreferredSizeBytes: 12_000_000_000)
      XCTAssertEqual(explain(small), refusal)
    }

    private var refusal: InstallerAllocationRecommendationError {
      .insufficientSpace(requiredBytes: install, availableBytes: 0)
    }

    private func explain(
      _ storage: APFSStorageInspection, error: InstallerAllocationRecommendationError? = nil,
      candidates: [ValidatedEngineCandidate]? = nil, target: InstallerPlanTarget? = nil,
      reserved: UInt64 = 0
    ) -> InstallerAllocationRecommendationError {
      MacOSShrinkLimit.explaining(
        error ?? refusal,
        inventory: ValidatedEngineInventory(
          layoutDigest: "sha256:" + String(repeating: "a", count: 64),
          systemStoreIdentifier: "disk0",
          candidates: candidates ?? [candidate("resize", "disk0s2")]),
        target: target, storage: storage, reservedBytes: reserved)
    }

    private func storage(minimum: UInt64) -> APFSStorageInspection {
      APFSStorageInspection(
        containerIdentifier: "disk3", physicalStoreIdentifier: "disk0s2", isInternal: true,
        containerSizeBytes: size, containerFreeBytes: free, minimumPreferredSizeBytes: minimum)
    }

    private func candidate(_ kind: String, _ source: String) -> ValidatedEngineCandidate {
      ValidatedEngineCandidate(
        kind: kind, sourceIdentifier: source, offsetBytes: 0, lengthBytes: size,
        minimumInstallBytes: install, minimumContainerBytes: size, identityDigest: nil,
        recommendedInstallBytes: nil)
    }
  }
#endif
