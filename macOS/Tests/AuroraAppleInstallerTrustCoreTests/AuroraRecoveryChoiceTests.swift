#if os(macOS)
  import Foundation
  import XCTest
  @testable import AuroraAppleInstallerTrustCore

  final class AuroraRecoveryChoiceTests: XCTestCase {
    private func inventory(_ identifiers: [String]) -> [String: Any] {
      let volumes = identifiers.map {
        ["DeviceIdentifier": $0, "Roles": ["System"]] as [String: Any]
      }
      return ["Containers": [["Volumes": volumes]]]
    }

    func testEmptyOrUnsuitableListDoesNotDiagnoseFileVault() {
      for list in [inventory([]), inventory(["disk3s2"])] {
        XCTAssertThrowsError(
          try AuroraRecoveryInstall.choices(in: list) { _ in throw AuroraRecoveryError.changed }
        ) { XCTAssertEqual($0 as? AuroraRecoveryError, .noSource) }
      }
    }

    func testUnreadableOrAmbiguousListFailsBeforeSelection() {
      let lists: [[String: Any]?] = [
        nil, [:], ["Containers": [["Volumes": "unreadable"]]],
        ["Containers": [["Volumes": [["Roles": ["System"]]]]]],
        inventory(["disk3s2", "disk3s2"]), inventory((0..<65).map { "disk3s\($0)" }),
      ]
      for list in lists {
        XCTAssertThrowsError(
          try AuroraRecoveryInstall.choices(in: list) { _ in
            XCTFail("Unexpected inspection")
            throw AuroraRecoveryError.changed
          }
        ) { XCTAssertEqual($0 as? AuroraRecoveryError, .diskList) }
      }
    }

    func testPartialListRetainsUsableDiskButDuplicateGroupRefuses() throws {
      let group = UUID().uuidString
      let partition = WholeDiskPartition(
        identifier: "disk0s2", uuid: UUID().uuidString, type: "Apple_APFS", offset: 4096, size: 8192
      )
      let volumes = ["System", "Data", "Recovery", "Preboot", "Update"].map {
        WholeDiskVolume(
          uuid: UUID().uuidString, name: "Test", roles: [$0],
          group: ["System", "Data"].contains($0) ? group : nil)
      }
      let container = WholeDiskContainer(
        uuid: UUID().uuidString, reference: "disk3", storeUUID: partition.uuid, volumes: volumes)
      let choice = AuroraRecoveryChoice(
        name: "Test", source: try XCTUnwrap(AuroraRecoverySource(container, on: partition)),
        system: "disk3s2", data: "disk3s1", preboot: "disk3s3", version: "27.2")
      let list = inventory(["disk5s2", "disk3s2"])
      let result = try AuroraRecoveryInstall.choices(in: list) { device in
        guard device == choice.system else { throw AuroraRecoveryError.changed }
        return choice
      }
      XCTAssertEqual(result.available.map(\.id), [group])
      XCTAssertEqual(result.skipped, 1)
      XCTAssertThrowsError(try AuroraRecoveryInstall.choices(in: list) { _ in choice }) {
        XCTAssertEqual($0 as? AuroraRecoveryError, .diskList)
      }
    }

    func testReadOnlyDataVolumeIsNotAnUnlockPrompt() throws {
      let mount = "/Volumes/Test"
      var info: [String: Any] = ["MountPoint": mount, "ReadOnlyVolume": true]
      XCTAssertThrowsError(try AuroraRecoveryChoice.dataMountPoint(info)) {
        XCTAssertEqual($0 as? AuroraRecoveryError, .storage)
      }
      info["Locked"] = true
      XCTAssertThrowsError(try AuroraRecoveryChoice.dataMountPoint(info)) {
        XCTAssertEqual($0 as? AuroraRecoveryError, .locked)
      }
      info["Locked"] = false
      info["ReadOnlyVolume"] = false
      XCTAssertEqual(try AuroraRecoveryChoice.dataMountPoint(info), mount)
    }
  }
#endif
