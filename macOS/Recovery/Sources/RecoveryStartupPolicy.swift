import Foundation

/// A receipt describes a previous installation. Only the live policy can
/// tell us whether this group still has a custom boot object. The manifest
/// hash is not the SHA-256 of the Stage 1 file in the receipt.
struct RecoveryStartupPolicy: Equatable {
  private let group: String
  private let manifest: String

  enum Failure: Error, LocalizedError {
    case missingApproval, unverified, changedDuringRestore

    var errorDescription: String? {
      switch self {
      case .missingApproval:
        return
          "This Mac hasn’t approved the first stage of startup for this installation. Restoring files can’t grant that approval. Keep macOS and your Linux partitions in place."
      case .unverified:
        return
          "Aurora couldn’t verify startup approval. Open this installation’s paired Recovery by holding the power button at startup, then check again."
      case .changedDuringRestore:
        return
          "The files were restored, but Aurora couldn’t confirm the same startup approval afterwards. Keep macOS and check again before restarting."
      }
    }
  }

  init(report: String, group: String) throws {
    guard RecoveryStatus.paired(policy: report, group: group) else { throw Failure.unverified }
    var modes = [String]()
    var objects = [String]()
    var integrity = [String]()
    for line in report.split(whereSeparator: { $0.isNewline }) {
      let row = line.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ").lowercased()
      guard let colon = row.firstIndex(of: ":") else { continue }
      let value = row[row.index(after: colon)...].trimmingCharacters(in: .whitespaces)
      switch row[..<colon].trimmingCharacters(in: .whitespaces) {
      case "pairing integrity": integrity.append(value)
      case "security mode": modes.append(value)
      case "customkc or fuos image4 hash (coih)": objects.append(value)
      default: continue
      }
    }
    guard integrity == ["valid"], modes.count == 1, objects.count == 1 else {
      throw Failure.unverified
    }
    let mode = modes[0]
    let object = objects[0]
    if object == "absent" || ["full", "full security", "full (smb0): absent"].contains(mode) {
      throw Failure.missingApproval
    }
    guard ["permissive", "permissive security", "permissive (smb0 && smb1): 1"].contains(mode),
      object.utf8.count == 96, object.allSatisfy({ $0.isASCII && $0.isHexDigit }),
      object.contains(where: { $0 != "0" })
    else { throw Failure.unverified }
    self.group = group
    manifest = object
  }

  /// Restoring Stage 2 cannot repair Stage 1. Check before any writes and
  /// require the same policy object again after the file transaction.
  static func restore(read: () throws -> Self, files: () throws -> Void) throws {
    let before = try read()
    try files()
    guard (try? read()) == before else { throw Failure.changedDuringRestore }
  }
}
