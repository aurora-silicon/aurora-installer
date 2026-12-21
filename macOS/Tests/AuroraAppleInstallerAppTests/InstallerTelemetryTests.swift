import Foundation
import XCTest

@testable import AuroraAppleInstallerApp

final class InstallerTelemetryTests: XCTestCase {
  func testUnknownProfileIsRejected() {
    XCTAssertNil(InstallerTelemetry(profile: "arbitrary input", allowedProfiles: ["fedora-gnome"]))
  }

  func testReportContainsOnlyProfileAndHandoffStage() throws {
    let report = try XCTUnwrap(
      InstallerTelemetry(profile: "fedora-gnome", allowedProfiles: ["fedora-gnome"]))
    let request = try report.request()
    XCTAssertEqual(request.url?.absoluteString, "https://telemetry.aurorasilicon.org/v1/events")
    XCTAssertEqual(request.httpMethod, "POST")
    XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
    let body = try JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody))
    XCTAssertEqual(
      body as? NSDictionary,
      [
        "type": "installer",
        "schema_version": 1,
        "data": ["profile": "fedora-gnome", "stage": "recovery_handoff"],
      ] as NSDictionary)
  }
}
