import AuroraAppleInstallerTrustCore
import XCTest

@testable import AuroraAppleInstallerApp

final class MacNamesTests: XCTestCase {
  func testMacOSNamesBecomeInstallConfValues() {
    let names = MacNames(localHostName: "Bobs-MacBook-Pro-2", timeZone: "Europe/Brussels")
    XCTAssertEqual(names.hostname, "bobs-macbook-pro-2")
    XCTAssertEqual(names.timeZone, "Europe/Brussels")
  }

  func testNamesInstallConfCannotCarryAreLeftOut() {
    for name in [nil, "", "Bob's Mac", "mac.local", "-"] {
      XCTAssertNil(MacNames(localHostName: name, timeZone: "UTC").hostname)
    }
    XCTAssertNil(MacNames(localHostName: "mac", timeZone: "").timeZone)
  }

  func testThisMacsTimeZoneCanBeCarried() {
    XCTAssertEqual(MacNames.current().timeZone, TimeZone.current.identifier)
  }

  func testOnlyADistributionThatReadsThemGetsTheNamesAndNeverAReset() {
    let mac = MacNames(localHostName: "Mac", timeZone: "Europe/Brussels")
    let nothing = MacNames(localHostName: nil, timeZone: "")
    for descriptor in DistributionRegistry.all {
      XCTAssertEqual(
        MacNames.handedOver(to: descriptor, isReset: false, current: { mac }),
        descriptor.distribution == .steamos ? mac : nothing, descriptor.id)
      XCTAssertEqual(
        MacNames.handedOver(to: descriptor, isReset: true, current: { mac }), nothing,
        descriptor.id)
    }
    XCTAssertEqual(MacNames.handedOver(to: nil, isReset: false, current: { mac }), nothing)
  }
}
