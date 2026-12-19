import Foundation

@main struct Check {
  static var failures = 0
  static func check(_ condition: Bool, _ what: String, line: Int = #line) {
    if !condition {
      failures += 1
      print("FAIL line \(line): \(what)")
    }
  }

  static func main() {
    let none = FreshFirstOwner.decide(
      macOSPresent: false, startupContainerFound: true, users: [])
    check(none == .blockedNoOwnerWithoutMacOS, "macOS gone, no users is blocked")
    check(
      FreshFirstOwner.message(none).contains("no native mechanism")
        && FreshFirstOwner.message(none).contains("nothing was changed"),
      "blocker names the missing native mechanism")
    let localOnly = FreshFirstOwnerUser(
      uuid: "11111111-1111-4111-8111-111111111111", type: "LocalOpenDirectory", volumeOwner: false)
    check(
      FreshFirstOwner.decide(
        macOSPresent: false, startupContainerFound: true, users: [localOnly])
        == .blockedNoOwnerWithoutMacOS,
      "a local account alone cannot satisfy first-owner enrollment")
    check(
      FreshFirstOwner.decide(
        macOSPresent: true, startupContainerFound: true, users: []) == .blockedUseNormalInstaller,
      "macOS present uses the normal installer")
    let owner = FreshFirstOwnerUser(
      uuid: "22222222-2222-4222-8222-222222222222", type: "LocalOpenDirectory", volumeOwner: true)
    check(
      FreshFirstOwner.decide(
        macOSPresent: false, startupContainerFound: true, users: [localOnly, owner])
        == .existingOwnerAvailable([owner.uuid]),
      "an existing volume owner is classified")
    check(
      FreshFirstOwner.decide(
        macOSPresent: false, startupContainerFound: true, users: nil)
        == .blockedUnreadableOwners,
      "unread owners fail closed")
    check(
      FreshFirstOwner.decide(
        macOSPresent: false, startupContainerFound: false, users: [])
        == .blockedUnreadableOwners,
      "missing startup container fails closed")

    let listing: [String: Any] = [
      "Users": [
        [
          "APFSCryptoUserUUID": owner.uuid, "APFSCryptoUserType": "LocalOpenDirectory",
          "VolumeOwner": true,
        ],
        [
          "APFSCryptoUserUUID": localOnly.uuid, "APFSCryptoUserType": "LocalOpenDirectory",
          "VolumeOwner": false,
        ],
      ]
    ]
    do {
      let parsed = try FreshFirstOwner.parseUsers(listing)
      check(parsed.count == 2 && parsed[0].uuid == owner.uuid && parsed[0].isOwner, "parse users")
      check(try FreshFirstOwner.parseUsers([:]).isEmpty, "missing Users is no users")
    } catch {
      check(false, "parse users threw \(error)")
    }
    for bad: [String: Any] in [
      ["Users": "nope"],
      ["Users": [["APFSCryptoUserUUID": "not-a-uuid", "VolumeOwner": true]]],
      ["Users": [["APFSCryptoUserUUID": owner.uuid]]],
    ] {
      do {
        _ = try FreshFirstOwner.parseUsers(bad)
        check(false, "malformed users were accepted: \(bad)")
      } catch let refusal as FreshStartupRefusal {
        check(refusal.message == FreshFirstOwner.unreadableMessage, "malformed users refusal")
      } catch {
        check(false, "malformed users wrong error \(error)")
      }
    }
    if failures > 0 {
      print("fresh-first-owner: \(failures) failure(s)")
      exit(1)
    }
    print("fresh-first-owner: all checks passed")
  }
}
