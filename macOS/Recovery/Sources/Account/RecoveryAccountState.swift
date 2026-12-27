import Foundation

#if canImport(Darwin)
  import Darwin
#else
  import Glibc
#endif

public struct AccountSetupFailure: Error, LocalizedError, Sendable {
  public let message: String
  public init(_ message: String) { self.message = message }
  public var errorDescription: String? { message }
}

enum RecoveryAccountState {
  static let stateDirectory = "private/var/db/aurora-recovery-account"
  static let legacyDirectory = "private/var/db/omarchy-recovery-account"
  static let stateRelativePath = stateDirectory + "/state.json"

  /// An existing transaction, its backups and its pointer must stay together,
  /// including between creation of the directory and the first state write.
  static func stateURL(in data: URL) throws -> URL {
    let flags = O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC | O_RDONLY
    let root = open(data.path, flags)
    guard root >= 0 else {
      throw AccountSetupFailure("The recovery account volume is unavailable.")
    }
    defer { close(root) }
    func exists(_ relative: String) throws -> Bool {
      // Never follow a link in any component, including the shared ancestors.
      var parent = root
      defer { if parent != root { close(parent) } }
      for part in relative.split(separator: "/") {
        let child = openat(parent, String(part), flags)
        guard child >= 0 else {
          if errno == ENOENT { return false }
          throw AccountSetupFailure("The recovery account directory is unavailable.")
        }
        if parent != root { close(parent) }
        parent = child
      }
      return true
    }
    let prior = try exists(legacyDirectory)
    let present = try exists(stateDirectory)
    if prior, present {
      throw AccountSetupFailure("Two recovery account directories were found.")
    }
    let directory = data.appendingPathComponent(prior ? legacyDirectory : stateDirectory)
    return directory.appendingPathComponent("state.json")
  }
}
