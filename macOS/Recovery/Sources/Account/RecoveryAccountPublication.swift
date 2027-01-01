import Darwin
import Foundation

/// The account identity that Recovery can read. No metadata check proves a
/// successful sign-in. A live owner and an authorized user are separate checks.
struct RecoveryAccountPublication {
  enum Finding: String { case confirmed, unconfirmed, unavailable }
  enum SetupMarker: String { case present, absent, unavailable }

  /// A separate observation about macOS setup. Aurora never manufactures
  /// this marker and it cannot vouch for a Recovery user.
  static func setupMarker(data: URL) -> SetupMarker {
    let directory = data.appendingPathComponent("private/var/db")
    let fd = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
    guard fd >= 0 else { return .unavailable }
    defer { close(fd) }
    var info = stat()
    guard fstatat(fd, ".AppleSetupDone", &info, AT_SYMLINK_NOFOLLOW) == 0 else {
      return errno == ENOENT ? .absent : .unavailable
    }
    return info.st_mode & S_IFMT == S_IFREG ? .present : .unavailable
  }

  private(set) var admin = Finding.unavailable
  private(set) var allUsers = Finding.unavailable
  private(set) var cryptoUsers = Finding.unavailable

  var complete: Bool {
    admin == .confirmed && allUsers == .confirmed && cryptoUsers == .confirmed
  }

  /// An update can exit successfully without publishing this particular user.
  /// In either failure case the caller's transaction must still roll back.
  static func verify(
    preboot: URL, record: RecoveryAccountRecord, read: (URL, Int) throws -> Data,
    update: () throws -> Void
  ) throws {
    do {
      try update()
    } catch {
      throw AccountSetupFailure(
        "Couldn’t update the recovery user in Preboot. Keep macOS. Enter your recovery password again and click Continue to retry."
      )
    }
    guard Self(preboot: preboot, record: record, read: read).complete else {
      throw AccountSetupFailure(
        "Couldn’t confirm the recovery user in Preboot. Keep macOS. Enter your recovery password again and click Continue to retry."
      )
    }
  }

  /// Use the same identity checks as finalization. A missing or unreadable
  /// file is not evidence that a different user has been published.
  init(
    preboot: URL, record: RecoveryAccountRecord, read: (URL, Int) throws -> Data
  ) {
    let metadata = preboot.appendingPathComponent(record.target.groupUUID + "/var/db")
    func plist(_ name: String) -> Any? {
      guard let bytes = try? read(metadata.appendingPathComponent(name), 4 << 20) else {
        return nil
      }
      return try? PropertyListSerialization.propertyList(from: bytes, format: nil)
    }
    if let admins = plist("AdminUserRecoveryInfo.plist") as? [String: Any] {
      let entry = admins[record.username] as? [String: Any]
      admin =
        (entry?["GeneratedUID"] as? String)?.uppercased() == record.generatedUID
        ? .confirmed : .unconfirmed
    }
    func membership(_ name: String) -> Finding {
      guard let value = plist(name), value is [String: Any] || value is [Any] else {
        return .unavailable
      }
      return RecoveryAccountInstaller.containsUUID(value, record.generatedUID)
        ? .confirmed : .unconfirmed
    }
    allUsers = membership("AllUsersInfo.plist")
    cryptoUsers = membership("CryptoUserInfo.plist")
  }
}
