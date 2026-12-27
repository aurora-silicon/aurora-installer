import Foundation

/// The first owner of a fresh whole-disk startup container after macOS is
/// gone. Apple documents no supported way to create the first APFS volume
/// owner, or the first Secure Token, of a new volume group outside macOS
/// Setup Assistant and without an existing owner's authorization. Creating a
/// local administrator in the Data volume does not grant APFS ownership, so
/// this path fails closed and names the blocker instead of guessing.
///
/// The pure part classifies what a disk reading and `diskutil apfs listUsers
/// -plist` say (`Tests/FreshFirstOwnerCheck.swift`).

struct FreshFirstOwnerUser: Equatable {
  let uuid: String
  let type: String
  let volumeOwner: Bool

  /// True for an APFS volume owner, the only kind of account that can
  /// authorize a group's boot-policy or Secure Token changes.
  var isOwner: Bool { volumeOwner }
}

enum FreshFirstOwnerDecision: Equatable {
  /// No owner exists and macOS is gone: the first-owner enrollment this
  /// task investigated has no documented native mechanism to run.
  case blockedNoOwnerWithoutMacOS
  /// macOS is still installed; a first owner is created by the normal
  /// installer / Setup Assistant flow, not by this whole-disk path.
  case blockedUseNormalInstaller
  /// At least one APFS volume owner exists: use the existing-owner flow.
  case existingOwnerAvailable([String])
  /// A malformed/unreadable users listing cannot prove anything; fail closed.
  case blockedUnreadableOwners
}

enum FreshFirstOwner {
  static let noMechanismMessage =
    "No APFS volume owner exists on this Aurora startup container and macOS is gone. "
    + "Apple documents no native mechanism to create a Mac’s first APFS volume owner or first "
    + "Secure Token without an existing owner or Setup Assistant; a local account in the Data "
    + "volume cannot grant APFS ownership. No account was created and nothing was changed. "
    + "Restore macOS or wait for a hardware-qualified first-owner flow."
  static let normalInstallerMessage =
    "macOS is still installed on this Mac. Use the normal installer and its recovery-account "
    + "authorization; the first-owner whole-disk flow is only for a Mac whose macOS is gone. "
    + "Nothing was changed."
  static let unreadableMessage =
    "The APFS users of the startup container couldn’t be read, so whether an owner exists is "
    + "unknown. Nothing was changed."

  /// Parses `diskutil apfs listUsers -plist`. A missing Users array is no
  /// users; a malformed entry refuses rather than reading as an ownerless
  /// volume.
  static func parseUsers(_ listing: [String: Any]) throws -> [FreshFirstOwnerUser] {
    guard let raw = listing["Users"] else { return [] }
    guard let users = raw as? [[String: Any]], users.count <= 64 else {
      throw FreshStartupRefusal(message: unreadableMessage)
    }
    let parsed = try users.map { user -> FreshFirstOwnerUser in
      guard let uuid = user["APFSCryptoUserUUID"] as? String,
        let id = UUID(uuidString: uuid), id.uuidString == uuid.uppercased()
      else {
        throw FreshStartupRefusal(message: unreadableMessage)
      }
      let owner: Bool
      if let value = user["VolumeOwner"] as? Bool {
        owner = value
      } else if let value = user["VolumeOwner"] as? NSNumber {
        owner = value.boolValue
      } else {
        throw FreshStartupRefusal(message: unreadableMessage)
      }
      return FreshFirstOwnerUser(
        uuid: id.uuidString, type: user["APFSCryptoUserType"] as? String ?? "",
        volumeOwner: owner)
    }
    guard Set(parsed.map(\.uuid)).count == parsed.count else {
      throw FreshStartupRefusal(message: unreadableMessage)
    }
    return parsed
  }

  /// Classifies the owner state. Anything other than a well-formed listing
  /// showing at least one APFS volume owner fails closed.
  static func decide(
    macOSPresent: Bool, startupContainerFound: Bool, users: [FreshFirstOwnerUser]?
  ) -> FreshFirstOwnerDecision {
    guard startupContainerFound else { return .blockedUnreadableOwners }
    guard let users else { return .blockedUnreadableOwners }
    let owners = users.filter(\.isOwner).map(\.uuid).sorted()
    if !owners.isEmpty { return .existingOwnerAvailable(owners) }
    return macOSPresent ? .blockedUseNormalInstaller : .blockedNoOwnerWithoutMacOS
  }

  static func message(_ decision: FreshFirstOwnerDecision) -> String {
    switch decision {
    case .blockedNoOwnerWithoutMacOS: return noMechanismMessage
    case .blockedUseNormalInstaller: return normalInstallerMessage
    case .blockedUnreadableOwners: return unreadableMessage
    case .existingOwnerAvailable(let owners):
      return
        "This startup container already has APFS volume owner(s): \(owners.joined(separator: ", ")). Use the existing Recovery account flow; no first owner is created here."
    }
  }
}
