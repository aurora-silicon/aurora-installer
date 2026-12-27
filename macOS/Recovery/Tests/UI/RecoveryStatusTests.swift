import Foundation
import XCTest

@testable import AuroraRecovery

final class RecoveryStatusTests: XCTestCase {
  private enum Failure: Error { case unreadable }

  private struct Fixture {
    let target: RecoveryAccountTarget
    var pointer: RecoveryAccountRecord
    let system = URL(fileURLWithPath: "/Volumes/Fixture")
    let data = "/Volumes/Fixture Data"
    let preboot = "/Volumes/Preboot"
    var saved: RecoveryAccountRecord
    var users: [[String: Any]]?
    var unavailable: Set<String> = []
    var changed = false
    var different = false
    var permissions = NSNumber(value: true)
    var unreadableToken = false
    var wrongAdmin = false
    var missingCrypto = false
    var otherUser = false
    var changedPreboot = false

    init() {
      let group = UUID().uuidString
      target = RecoveryAccountTarget(
        volumeName: "Fixture", systemUUID: UUID().uuidString, dataUUID: group, groupUUID: group,
        prebootUUID: UUID().uuidString)
      pointer = RecoveryAccountRecord(
        target: target, username: "fixture", generatedUID: UUID().uuidString, phase: "finalized")
      saved = pointer
      users = [
        [
          "APFSCryptoUserUUID": pointer.generatedUID, "VolumeOwner": true,
          "APFSCryptoUserType": "LocalOpenDirectory",
        ]
      ]
    }

    func inspect() -> RecoveryStatus {
      var reads = 0
      var prebootReads = 0
      func disk(_ query: String) throws -> [String: Any] {
        let isData = [data, target.dataUUID].contains(query)
        let id = isData ? target.dataUUID : target.prebootUUID
        let path = isData ? data : preboot
        guard [id, path].contains(query), !unavailable.contains(id) else {
          throw Failure.unreadable
        }
        if query == data { reads += 1 }
        if query == preboot { prebootReads += 1 }
        if changedPreboot && prebootReads > 1 { throw Failure.unreadable }
        return [
          "VolumeUUID": id, "APFSVolumeGroupID": target.groupUUID,
          "APFSContainerReference": changed && reads > 1 ? "changed" : "synthetic",
          "MountPoint": path, "GlobalPermissionsEnabled": permissions,
        ]
      }
      return RecoveryStatus.inspect(
        target: target, system: system, container: "synthetic", disk: disk, users: users,
        read: read,
        marker: { mount in
          XCTAssertEqual(mount.path, data)
          XCTAssertFalse(unavailable.contains(target.dataUUID))
          return .absent
        }
      )
    }

    func read(_ path: URL, _ limit: Int) throws -> Data {
      if path.path == system.path + "/" + RecoveryAccountInstaller.pointerRelativePath {
        XCTAssertEqual(limit, 65536)
        return try JSONEncoder().encode(pointer)
      }
      if path.path.hasPrefix(preboot + "/"), path.lastPathComponent != RecoveryDiskToken.fileName {
        XCTAssertFalse(unavailable.contains(target.prebootUUID))
        XCTAssertEqual(limit, 4 << 20)
        XCTAssertEqual(
          path.deletingLastPathComponent().path, preboot + "/\(target.groupUUID)/var/db")
        let value: Any
        switch path.lastPathComponent {
        case "AdminUserRecoveryInfo.plist":
          value = [
            pointer.username: [
              "GeneratedUID": wrongAdmin ? UUID().uuidString : pointer.generatedUID.lowercased()
            ]
          ]
        case "AllUsersInfo.plist":
          value = [["GeneratedUID": otherUser ? UUID().uuidString : pointer.generatedUID]]
        case "CryptoUserInfo.plist":
          if missingCrypto { throw Failure.unreadable }
          value = [pointer.generatedUID: ["ShortName": pointer.username]]
        default:
          XCTFail("Unexpected Preboot read")
          throw Failure.unreadable
        }
        return try PropertyListSerialization.data(
          fromPropertyList: value, format: .binary, options: 0)
      }
      XCTAssertFalse(unavailable.contains(target.dataUUID))
      XCTAssertTrue(permissions.boolValue)
      if path.path == data + "/" + RecoveryAccountInstaller.stateRelativePath {
        XCTAssertEqual(limit, 65536)
        return try JSONEncoder().encode(saved)
      }
      XCTAssertFalse(unavailable.contains(target.prebootUUID))
      XCTAssertEqual(limit, 1 << 20)
      if unreadableToken { throw Failure.unreadable }
      let original =
        path.path == data + "/private/var/db/dslocal/nodes/Default/secureaccesstoken.plist"
      XCTAssertTrue(
        original || path.path == preboot + "/\(target.groupUUID)/var/db/secureaccesstoken.plist")
      return try PropertyListSerialization.data(
        fromPropertyList: ["SecureAccessToken": Data([original || !different ? 1 : 2])],
        format: original ? .binary : .xml, options: 0)
    }

    func unfinished(journal: Bool = false) -> Bool {
      let context = RecoveryAccountInstaller.Context(
        target: target, system: system, data: URL(fileURLWithPath: data),
        preboot: URL(fileURLWithPath: preboot))
      return RecoveryAccountInstaller.needsFinish(
        saved, in: context, hasJournal: { _ in journal }, read: read)
    }

    func canResume(journal: Bool = false) throws -> Bool {
      try RecoveryAccountInstaller.matchesPendingOwner(
        pointer: pointer, saved: saved, needsFinish: { unfinished(journal: journal) },
        interrupted: { journal }, liveUsers: { users ?? [] })
    }
  }

  func testFinalOwnerCheckRequiresOneUnambiguousMatch() throws {
    let fixture = Fixture()
    let yes = try XCTUnwrap(fixture.users?.first)
    let id = fixture.saved.generatedUID.lowercased()
    let no: [String: Any] = ["APFSCryptoUserUUID": id, "VolumeOwner": false]
    let other: [String: Any] = ["APFSCryptoUserUUID": UUID().uuidString, "VolumeOwner": true]
    func confirmed(_ users: [[String: Any]]) throws -> Bool {
      try RecoveryAccountInstaller.confirmedVolumeOwner(fixture.saved, in: users)
    }
    XCTAssertTrue(try confirmed([other, yes]))
    XCTAssertFalse(try confirmed([no, other]))
    XCTAssertFalse(try confirmed([other]))
    XCTAssertThrowsError(try confirmed([yes, yes]))
    XCTAssertThrowsError(try confirmed([no, yes]))
    XCTAssertThrowsError(try confirmed([yes, no]))
    XCTAssertThrowsError(try confirmed([["APFSCryptoUserUUID": id], yes]))
    XCTAssertThrowsError(try confirmed([["APFSCryptoUserUUID": id, "VolumeOwner": 1]]))
  }

  func testResumeAcrossAccountAndPublicationInterruptions() {
    var f = Fixture()
    for phase in ["allocating", "creating", "prepared", "awaiting-ownership"] {
      f.pointer.phase = phase
      f.saved.phase = phase
      f.users?[0]["VolumeOwner"] = false
      XCTAssertTrue(f.unfinished())
      XCTAssertFalse(try f.canResume())
      f.users?[0]["VolumeOwner"] = true
      XCTAssertEqual(try f.canResume(), ["prepared", "awaiting-ownership"].contains(phase))
    }
    f = Fixture()
    XCTAssertFalse(f.unfinished())
    XCTAssertFalse(try f.canResume())
    XCTAssertTrue(try f.canResume(journal: true))
    f.pointer.phase = "awaiting-ownership"
    XCTAssertFalse(try f.canResume())
    XCTAssertTrue(try f.canResume(journal: true))
    f.pointer.generatedUID = UUID().uuidString
    XCTAssertFalse(try f.canResume(journal: true))
    for missing in [
      \Fixture.wrongAdmin, \.otherUser, \.missingCrypto, \.different, \.unreadableToken,
    ] {
      f = Fixture()
      f[keyPath: missing] = true
      XCTAssertTrue(f.unfinished())
      XCTAssertTrue(try f.canResume())
      f.users?[0]["VolumeOwner"] = NSNumber(value: 1)
      XCTAssertThrowsError(try f.canResume())
      f.users?[0]["VolumeOwner"] = true
      f.saved.generatedUID = UUID().uuidString
      XCTAssertFalse(try f.canResume())
    }
  }

  func testMacFinishRequiresTheSameOwnerPasswordAndReadback() throws {
    var f = Fixture()
    f.saved.phase = "awaiting-ownership"
    let approved = f.saved
    var finished = approved
    finished.phase = "finalized"
    var attempts = 0
    var writes = 0
    func run(_ observed: RecoveryAccountRecord?, valid: Bool, verified: Bool = true) throws
      -> RecoveryAccountRecord
    {
      try RecoveryAccountInstaller.finishOwnedAccount(
        approved, observed: observed,
        authenticate: {
          attempts += 1
          return valid
        },
        finish: {
          writes += 1
          return finished
        }, verified: { _ in verified })
    }
    XCTAssertThrowsError(try run(nil, valid: true))
    XCTAssertThrowsError(try run(Fixture().saved, valid: true))
    XCTAssertEqual(attempts, 0)
    for _ in 0..<3 {
      XCTAssertThrowsError(try run(approved, valid: false)) {
        XCTAssertEqual($0.localizedDescription, RecoveryAccountInstaller.passwordRejected)
      }
    }
    XCTAssertEqual(writes, 0)
    XCTAssertThrowsError(try run(approved, valid: true, verified: false))
    XCTAssertEqual(try run(approved, valid: true), finished)
    finished.phase = "prepared"
    XCTAssertThrowsError(try run(approved, valid: true))
    finished.phase = "finalized"
    finished.generatedUID = UUID().uuidString
    XCTAssertThrowsError(try run(approved, valid: true))
  }

  func testUpdateRequiresFreshMatchingReadback() {
    var f = Fixture()
    let preboot = URL(fileURLWithPath: f.preboot)
    func verify(_ action: () throws -> Void) throws {
      try RecoveryAccountPublication.verify(
        preboot: preboot, record: f.saved, read: { try f.read($0, $1) }, update: action)
    }
    XCTAssertThrowsError(try verify { throw AccountSetupFailure(f.saved.generatedUID) }) {
      XCTAssertFalse($0.localizedDescription.contains(f.saved.generatedUID))
      XCTAssertTrue($0.localizedDescription.contains("Keep macOS"))
    }
    f.wrongAdmin = true
    XCTAssertThrowsError(try verify {})
    f.missingCrypto = true
    XCTAssertThrowsError(try verify { f.wrongAdmin = false })
    XCTAssertNoThrow(try verify { f.missingCrypto = false })
  }

  func testIndependentEvidence() {
    var f = Fixture()
    let status = f.inspect()
    XCTAssertEqual(status.systemPhase, .finalized)
    XCTAssertEqual(status.setupMarker, .absent)
    XCTAssertEqual(status.admin, .confirmed)
    XCTAssertEqual(status.allUsers, .confirmed)
    XCTAssertEqual(status.cryptoUsers, .confirmed)
    XCTAssertEqual(status.account, .confirmed)
    XCTAssertEqual(status.token, .match)
    XCTAssertEqual(status.owner, .confirmed)
    XCTAssertEqual(status.keys, .noneRecognized)
    XCTAssertFalse(MacOSRemoval.isEnabled)
    f.saved.phase = "prepared"
    f.different = true
    let stale = f.inspect()
    XCTAssertEqual(stale.account, .unconfirmed)
    XCTAssertEqual(stale.token, .different)
    XCTAssertEqual(stale.owner, .confirmed)
    for value in [
      f.pointer.generatedUID, f.pointer.username, f.target.dataUUID, f.data, "SecureAccessToken",
    ] {
      XCTAssertFalse(stale.report.contains(value))
    }
    XCTAssertTrue(stale.report.contains("Keep macOS"))
  }

  func testAuthorizedBeforePublication() {
    var f = Fixture()
    for phase in ["prepared", "awaiting-ownership"] {
      f.pointer.phase = phase
      f.saved.phase = phase
      f.wrongAdmin = true
      f.missingCrypto = true
      f.otherUser = true
      let status = f.inspect()
      XCTAssertEqual(status.owner, .confirmed)
      XCTAssertEqual(status.systemPhase, .pending)
      XCTAssertEqual(status.account, .unconfirmed)
      XCTAssertEqual(status.admin, .unconfirmed)
      XCTAssertEqual(status.allUsers, .unconfirmed)
      XCTAssertEqual(status.cryptoUsers, .unavailable)
      XCTAssertFalse(status.report.contains(f.pointer.username))
      XCTAssertFalse(status.report.contains(f.pointer.generatedUID))
    }
  }

  func testPrebootIsIndependentOfDataAndFinalization() {
    var f = Fixture()
    f.wrongAdmin = true
    XCTAssertEqual(f.inspect().account, .confirmed)
    XCTAssertEqual(f.inspect().admin, .unconfirmed)
    f.unavailable.insert(f.target.dataUUID)
    let locked = f.inspect()
    XCTAssertEqual(locked.admin, .unconfirmed)
    XCTAssertEqual(locked.cryptoUsers, .confirmed)
    XCTAssertEqual(locked.account, .unavailable)
    XCTAssertEqual(locked.setupMarker, .unavailable)
    XCTAssertEqual(locked.token, .unavailable)
    f.changedPreboot = true
    XCTAssertEqual(f.inspect().admin, .unavailable)
    XCTAssertEqual(f.inspect().owner, .unavailable)
  }

  func testUnavailableMountsAndChangedBinding() {
    var f = Fixture()
    f.permissions = NSNumber(value: 1)
    XCTAssertEqual(f.inspect().account, .unavailable)
    XCTAssertEqual(f.inspect().token, .unavailable)
    f.permissions = NSNumber(value: true)
    f.unavailable.insert(f.target.prebootUUID)
    XCTAssertEqual(f.inspect().admin, .unavailable)
    XCTAssertEqual(f.inspect().account, .confirmed)
    XCTAssertEqual(f.inspect().token, .unavailable)
    f.unavailable.insert(f.target.dataUUID)
    XCTAssertEqual(f.inspect().account, .unavailable)
    XCTAssertEqual(f.inspect().owner, .confirmed)
    f.unavailable.removeAll()
    f.permissions = NSNumber(value: false)
    XCTAssertEqual(f.inspect().token, .unavailable)
    f.permissions = true
    f.changed = true
    let changed = f.inspect()
    XCTAssertEqual(changed.account, .unavailable)
    XCTAssertEqual(changed.token, .unavailable)
    XCTAssertEqual(changed.owner, .unavailable)
    XCTAssertEqual(changed.keys, .unavailable)
  }

  func testPairingRequiresOneMatchingGroup() {
    let group = UUID().uuidString
    let other = UUID().uuidString
    let heading = "Operating on Volume Group UUID \(group.lowercased())"
    let policy = "Volume Group UUID (vuid): \(group)"
    let paired = "Current OS environment: One True RecoveryOS\nOS Pairing Status: Paired"
    let accepted = " \(heading)\r\nOS Type: macOS\r\n\(paired)\r\n\(policy)\t"
    XCTAssertTrue(RecoveryStatus.paired(policy: accepted, group: group))
    XCTAssertFalse(RecoveryStatus.paired(policy: accepted, group: other))
    for bad in [
      "\(paired)\n\(heading)", "\(paired)\n\(policy)",
      "\(accepted)\n\(policy)", "\(accepted)\n\(heading)",
      "\(accepted)\nVolume Group UUID (vuid): \(other)",
      "\(accepted)\nOperating on Volume Group UUID \(other)",
      "\(accepted)\nVolume Group UUID (vuid):", "\(accepted)\nPairing: Paired",
      "\(paired)\n\(heading)\nVolume Group UUID (vuid): \(other)",
      "\(paired)\nOperating on Volume Group UUID \(other)\n\(policy)",
      "Current OS environment: One True RecoveryOS\nNote: Paired\n\(heading)\n\(policy)",
    ] {
      XCTAssertFalse(RecoveryStatus.paired(policy: bad, group: group))
    }
  }

  func testKeysAndOwnerAreSeparate() {
    var f = Fixture()
    f.users?[0]["VolumeOwner"] = NSNumber(value: 1)
    XCTAssertEqual(f.inspect().owner, .unavailable)
    f.users?[0]["VolumeOwner"] = false
    XCTAssertEqual(f.inspect().owner, .unconfirmed)
    f.users?[0]["VolumeOwner"] = true
    XCTAssertEqual(f.inspect().owner, .confirmed)
    func user(_ type: String) -> [String: Any] {
      ["APFSCryptoUserUUID": UUID().uuidString, "APFSCryptoUserType": type]
    }
    for kind in MacOSRemoval.recoveryKeyUserTypes {
      f.users = [user(kind)]
      XCTAssertEqual(f.inspect().keys, kind.hasPrefix("Personal") ? .personal : .iCloud)
      XCTAssertEqual(f.inspect().owner, .unconfirmed)
    }
    let personal = user("PersonalRecovery")
    f.users = [personal, user("iCloud Recovery")]
    XCTAssertEqual(f.inspect().keys, .both)
    f.users = [personal, personal]
    XCTAssertEqual(f.inspect().keys, .unavailable)
    f.users = [personal, [:]]
    XCTAssertEqual(f.inspect().keys, .unavailable)
    f.users = nil
    XCTAssertEqual(f.inspect().owner, .unavailable)
    XCTAssertEqual(f.inspect().keys, .unavailable)
  }

  func testStaleOrUnreadableRecords() {
    var f = Fixture()
    f.saved.generatedUID = UUID().uuidString
    XCTAssertEqual(f.inspect().account, .unconfirmed)
    f.saved.schema = 0
    f.unreadableToken = true
    let incomplete = f.inspect()
    XCTAssertEqual(incomplete.account, .unavailable)
    XCTAssertEqual(incomplete.token, .unavailable)
    XCTAssertEqual(incomplete.owner, .confirmed)
    f.users?[0]["APFSCryptoUserType"] = "PersonalRecovery"
    XCTAssertEqual(f.inspect().owner, .unconfirmed)
    XCTAssertEqual(f.inspect().keys, .personal)
  }
}
