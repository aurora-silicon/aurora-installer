import CoreFoundation
import Foundation

/// Observations only. Neither a valid login nor recovery after removal can be inferred.
struct RecoveryStatus {
  typealias Finding = RecoveryAccountPublication.Finding
  enum Phase: String { case pending, finalized, unavailable }
  enum Keys: String {
    case personal, iCloud, both, unavailable
    case noneRecognized = "none recognized"
  }

  private(set) var account = Finding.unavailable
  private(set) var systemPhase = Phase.unavailable
  private(set) var owner = Finding.unavailable
  private(set) var admin = Finding.unavailable
  private(set) var allUsers = Finding.unavailable
  private(set) var cryptoUsers = Finding.unavailable
  private(set) var setupMarker = RecoveryAccountPublication.SetupMarker.unavailable
  private(set) var token = RecoveryDiskToken.Comparison.unavailable
  private(set) var keys = Keys.unavailable

  // NSNumber(1) can bridge to Bool. Only accept actual plist booleans.
  private static func flag(_ field: Any?) -> Bool? {
    guard let number = field as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else {
      return nil
    }
    return number.boolValue
  }

  /// Require the selected group in both bputil's heading and the policy itself.
  static func paired(policy: String, group: String) -> Bool {
    guard EnrollmentGate.issue(isRecovery: true, isRoot: true, policy: policy) == nil,
      let id = UUID(uuidString: group), id.uuidString == group
    else { return false }
    var headings = 0
    var targets = 0
    var pairs = 0
    for line in policy.split(whereSeparator: { $0.isNewline }) {
      let row = line.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ").uppercased()
      if row.hasPrefix("OPERATING ON VOLUME GROUP UUID") {
        guard row == "OPERATING ON VOLUME GROUP UUID " + group else { return false }
        headings += 1
      } else if row.hasPrefix("VOLUME GROUP UUID") {
        guard let colon = row.firstIndex(of: ":"),
          row[..<colon].trimmingCharacters(in: .whitespaces) == "VOLUME GROUP UUID (VUID)",
          row[row.index(after: colon)...].trimmingCharacters(in: .whitespaces) == group
        else { return false }
        targets += 1
      } else if let colon = row.firstIndex(of: ":"),
        ["OS PAIRING STATUS", "PAIRING"].contains(
          row[..<colon].trimmingCharacters(in: .whitespaces))
      {
        guard row[row.index(after: colon)...].trimmingCharacters(in: .whitespaces) == "PAIRED"
        else { return false }
        pairs += 1
      }
    }
    return headings == 1 && targets == 1 && pairs == 1
  }

  var report: String {
    """
    System account setup  \(systemPhase.rawValue)
    Finalized System and Data account records  \(account.rawValue)
    System account listed as a local Data volume owner  \(owner.rawValue)
    Preboot administrator matches this account  \(admin.rawValue)
    Preboot user list contains this account ID  \(allUsers.rawValue)
    Preboot crypto list contains this account ID  \(cryptoUsers.rawValue)
    Data and Preboot disk tokens  \(token.rawValue)
    macOS setup marker on Data (informational)  \(setupMarker.rawValue)
    FileVault recovery records on this installation’s Data volume  \(keys.rawValue)
    Keep macOS. This does not test login, recovery key usability or independent Recovery.
    """
  }

  static func inspect(
    target: RecoveryAccountTarget, system: URL, container: String,
    disk: (String) throws -> [String: Any], users: [[String: Any]]?,
    read: (URL, Int) throws -> Data,
    marker: (URL) -> RecoveryAccountPublication.SetupMarker = RecoveryAccountPublication.setupMarker
  ) -> Self {
    var result = Self()
    // Never mount or unlock a volume. Verify the path belongs to the selected volume.
    func mounted(_ id: String) -> URL? {
      guard let path = try? disk(id)["MountPoint"] as? String, path.hasPrefix("/Volumes/"),
        URL(fileURLWithPath: path, isDirectory: true).deletingLastPathComponent().path
          == "/Volumes",
        let info = try? disk(path), info["MountPoint"] as? String == path,
        (info["VolumeUUID"] as? String)?.uppercased() == id,
        info["APFSContainerReference"] as? String == container
      else { return nil }
      if id == target.dataUUID {
        guard (info["APFSVolumeGroupID"] as? String)?.uppercased() == target.groupUUID,
          flag(info["GlobalPermissionsEnabled"]) == true
        else { return nil }
      }
      return URL(fileURLWithPath: path, isDirectory: true)
    }

    func record(_ path: URL) -> RecoveryAccountRecord? {
      guard let bytes = try? read(path, 65536),
        let saved = try? JSONDecoder().decode(RecoveryAccountRecord.self, from: bytes),
        (try? saved.validate()) != nil, saved.target == target,
        saved.generatedUID != "00000000-0000-0000-0000-000000000000"
      else { return nil }
      return saved
    }

    let pointer = record(
      system.appendingPathComponent(RecoveryAccountInstaller.pointerRelativePath))
    if let pointer {
      result.systemPhase = pointer.phase == "finalized" ? .finalized : .pending
    }
    result.checkUsers(users, pointer: pointer)
    let data = mounted(target.dataUUID)
    if let data { result.setupMarker = marker(data) }
    if let data, let pointer,
      let saved = record(data.appendingPathComponent(RecoveryAccountInstaller.stateRelativePath))
    {
      result.account =
        pointer.phase == "finalized" && saved.phase == "finalized"
          && pointer.username == saved.username && pointer.generatedUID == saved.generatedUID
        ? .confirmed : .unconfirmed
    }
    if let preboot = mounted(target.prebootUUID) {
      // A locked Data volume need not hide the separate Preboot observation.
      if let pointer {
        let published = RecoveryAccountPublication(preboot: preboot, record: pointer, read: read)
        result.admin = published.admin
        result.allUsers = published.allUsers
        result.cryptoUsers = published.cryptoUsers
      }
      if let data {
        let context = RecoveryAccountInstaller.Context(
          target: target, system: system, data: data, preboot: preboot)
        result.token = RecoveryDiskToken.compare(
          database: context.database, metadata: context.metadata, read: read)
      }
      if mounted(target.prebootUUID) != preboot { return Self() }
    }
    // A missing mount at entry still permits the APFS user query. A changed
    // binding invalidates the observation, including its earlier user query.
    if let data, mounted(target.dataUUID) != data { return Self() }
    return result
  }

  private mutating func checkUsers(_ users: [[String: Any]]?, pointer: RecoveryAccountRecord?) {
    guard let users, !users.isEmpty else { return }
    var seen = Set<UUID>()
    var personal = false
    var cloud = false
    for entry in users {
      guard let raw = entry["APFSCryptoUserUUID"] as? String, let id = UUID(uuidString: raw),
        id.uuidString != "00000000-0000-0000-0000-000000000000",
        seen.insert(id).inserted, let kind = entry["APFSCryptoUserType"] as? String, !kind.isEmpty
      else { return }
      if MacOSRemoval.recoveryKeyUserTypes.contains(kind) {
        if kind.hasPrefix("Personal") {
          personal = true
        } else if kind.hasPrefix("iCloud") {
          cloud = true
        } else {
          return
        }
      }
    }
    keys = personal ? (cloud ? .both : .personal) : (cloud ? .iCloud : .noneRecognized)
    guard let pointer else { return }
    let local = users.first { entry in
      (entry["APFSCryptoUserUUID"] as? String)?.uppercased() == pointer.generatedUID
        && ["LocalOpenDirectory", "Local Open Directory User"]
          .contains(entry["APFSCryptoUserType"] as? String ?? "")
    }
    guard let local else {
      owner = .unconfirmed
      return
    }
    guard let owns = Self.flag(local["VolumeOwner"]) else { return }
    owner = owns ? .confirmed : .unconfirmed
  }
}
