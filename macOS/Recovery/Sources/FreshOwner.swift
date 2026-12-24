import Foundation
import RecoveryAuthorization

#if canImport(Darwin)
  import Darwin
#else
  import Glibc
#endif

struct FreshOwnerTools {
  var disk = FreshWholeDiskTools()
  var dscl = "/usr/bin/dscl"
  var bless = "/usr/sbin/bless"
  var updatePreboot = "/usr/sbin/diskutil"
  var kmutil = "/usr/bin/kmutil"
  /// recoveryOS, as the Recovery app tells it from macOS.
  var inRecovery: () -> Bool = {
    FileManager.default.fileExists(atPath: "/System/Installation/CDIS")
  }
  var isRoot: () -> Bool = { geteuid() == 0 }
  /// This Mac's chip and board, from its device tree.
  var hardware: () throws -> FreshHardwareIdentity = { try FreshHardware.live() }
  /// Creates the first Secure Access Token and local boot policy for the
  /// owner on the target Data volume's local node.
  var grantFirstSEP: (String, String, String, Data) throws -> Void = {
    nodePath, username, uid, password in
    #if canImport(Darwin)
      var error = [CChar](repeating: 0, count: 512)
      let status = password.withUnsafeBytes { raw in
        nodePath.withCString { path in
          username.withCString { name in
            uid.withCString { identity in
              aurora_create_first_sep_credential(
                path, name, identity, raw.bindMemory(to: UInt8.self).baseAddress, raw.count,
                &error, error.count)
            }
          }
        }
      }
      guard status == 0 else {
        let detail = String(cString: error)
          .trimmingCharacters(in: .whitespacesAndNewlines)
        let reason = detail.isEmpty ? "." : ": \(detail)\(detail.hasSuffix(".") ? "" : ".")"
        throw FreshPayloadRefusal(
          message: "The first Secure Access Token and local boot policy couldn’t be created"
            + reason
            + " The account and journal were preserved.")
      }
    #else
      _ = (nodePath, username, uid, password)
      throw FreshPayloadRefusal(
        message:
          "Creating the first Secure Access Token requires macOS. The account and journal were preserved."
      )
    #endif
  }
  var dsclRetryInterval: TimeInterval = 0.2
}

/// What the person asks for. Which boot object is enrolled, and whether
/// custom boot arguments are allowed, is never part of it: enrollment reads
/// both from the installation's own configuration and this Mac's chip.
struct FreshOwnerRequest: Equatable {
  let wholeDisk: FreshWholeDiskRequest
  let username: String
  let deviceIdentifier: String
}

struct FreshOwnerOutcome: Equatable {
  let username: String
  let generatedUID: String
  let ownerVerified: Bool
}

struct FreshOwnerJournal: Codable, Equatable {
  var schema = 1
  let disk: String
  let label: String
  let username: String
  var generatedUID: String?
  var phase: String
}

struct FreshCommandResult {
  let status: Int32
  let output: Data
}

enum FreshCommand {
  struct Failure: Error, LocalizedError {
    let message: String
    var errorDescription: String? { message }
  }

  /// Runs a command in its own session with no controlling terminal, its
  /// input, output and errors on pipes (`aurora_account_command`). dscl and
  /// bless read a password from /dev/tty when they have one; here they can
  /// only read the bytes in `input`, and never hang on a prompt.
  static func captured(
    _ path: String, _ arguments: [String], input: Data = Data(), timeout: UInt32 = 60
  ) throws -> FreshCommandResult {
    guard input.count <= 8192, (1...90).contains(timeout) else {
      throw Failure(message: "The input for \(path) is too long.")
    }
    var copies = ([path] + arguments).map { strdup($0) }
    defer { for copy in copies { free(copy) } }
    guard copies.allSatisfy({ $0 != nil }) else {
      throw Failure(message: "\(path) couldn’t be started.")
    }
    copies.append(nil)
    let pointers = copies.map { UnsafePointer<CChar>($0) }
    var output: UnsafeMutablePointer<UInt8>?
    var size = 0
    var secret = [UInt8](input)
    defer {
      secret.withUnsafeMutableBytes { raw in
        if let base = raw.baseAddress { aurora_account_wipe(base, raw.count) }
      }
    }
    let status = pointers.withUnsafeBufferPointer { argv in
      secret.withUnsafeBufferPointer { bytes in
        aurora_account_command(
          path, argv.baseAddress, bytes.baseAddress, bytes.count, &output, &size, timeout)
      }
    }
    defer { if let output { aurora_account_free(output, size) } }
    guard status >= 0 else {
      throw Failure(message: "\(path) couldn’t be run or didn’t finish in time.")
    }
    return FreshCommandResult(
      status: status, output: output.map { Data(bytes: $0, count: size) } ?? Data())
  }

  private final class Output {
    var text = ""
    let secret: String
    let log: (String) -> Void
    init(secret: String, log: @escaping (String) -> Void) {
      self.secret = secret
      self.log = log
    }
  }

  /// Runs bputil or kmutil with the owner's name and password answered on a
  /// pseudo-terminal of the command's own session
  /// (`aurora_authorized_command_logged`, as the Recovery app does). The
  /// command never shares this tool's terminal or process group, so it can't
  /// be stopped as a background reader, and the password is never an argument.
  static func authorized(
    _ path: String, _ arguments: [String], username: String, password: Data,
    log: @escaping (String) -> Void
  ) throws -> (status: Int32, output: String) {
    guard let secret = String(data: password, encoding: .utf8) else {
      throw Failure(message: "The owner password isn’t text.")
    }
    #if canImport(Darwin)
      let box = Output(secret: secret, log: log)
      let context = Unmanaged.passUnretained(box).toOpaque()
      let argv = ([path] + arguments).map { strdup($0) } + [nil]
      defer { for pointer in argv { free(pointer) } }
      let result = argv.withUnsafeBufferPointer { pointers in
        aurora_authorized_command_logged(
          path, pointers.baseAddress, username, secret,
          { text, context in
            guard let text, let context else { return }
            let box = Unmanaged<Output>.fromOpaque(context).takeUnretainedValue()
            // Each call carries everything the command has printed so far.
            box.text = String(cString: text)
          }, context)
      }
      let shown = box.text.replacingOccurrences(of: secret, with: "********")
        .trimmingCharacters(in: .whitespacesAndNewlines)
      if !shown.isEmpty { log(shown) }
      if result < 0 {
        log("Authorization failed: " + String(cString: aurora_authorization_failure(result)))
      }
      return (result, shown)
    #elseif FRESH_WHOLE_DISK_TEST
      // Disk-image tests have no pseudo-terminal authorization: the stand-in
      // reads the password from its input, still without a terminal.
      var input = password
      input.append(10)
      let result = try captured(path, arguments + ["--test-user", username], input: input)
      let shown = String(decoding: result.output, as: UTF8.self)
        .replacingOccurrences(of: secret, with: "********")
        .trimmingCharacters(in: .whitespacesAndNewlines)
      if !shown.isEmpty { log(shown) }
      return (result.status, shown)
    #else
      throw Failure(message: "Owner authorization runs only in recoveryOS.")
    #endif
  }
}

/// The installation's own record of what it enrolls, written by the payload
/// stage on its System volume.
struct FreshInstallConfiguration: Equatable {
  let mode: AuraBootMode
  let stage2Path: String
  let allowCustomBootArguments: Bool
}

enum FreshOwnerEnroll {
  static let statePath = "Aurora/Recovery/State/fresh-owner.json"
  static let pointerPath = "Aurora/Recovery/account-target.json"

  private static func refuse(_ message: String) -> FreshPayloadRefusal {
    FreshPayloadRefusal(message: message)
  }

  private static func plist(_ data: Data) throws -> [String: Any] {
    guard
      let value = try? PropertyListSerialization.propertyList(from: data, format: nil)
        as? [String: Any]
    else { throw refuse("The volume metadata isn’t a property list.") }
    return value
  }

  private static func info(_ identifier: String, tools: FreshOwnerTools) throws
    -> [String: Any]
  {
    try plist(
      FreshWholeDiskInstall.run(tools.disk.diskutil, ["info", "-plist", identifier]))
  }

  private static func users(
    _ dataUUID: String, tools: FreshOwnerTools
  ) throws -> [FreshFirstOwnerUser] {
    let data = try FreshWholeDiskInstall.run(
      tools.disk.diskutil, ["apfs", "listUsers", "-plist", dataUUID])
    return try FreshFirstOwner.parseUsers(plist(data))
  }

  private static func hasOwner(
    _ uid: String, dataUUID: String, tools: FreshOwnerTools
  ) throws -> Bool {
    try users(dataUUID, tools: tools).contains {
      $0.uuid.uppercased() == uid.uppercased() && $0.isOwner
    }
  }

  private static func hasAnyOwner(_ dataUUID: String, tools: FreshOwnerTools) throws -> Bool {
    try users(dataUUID, tools: tools).contains(where: \.isOwner)
  }

  private struct DataVolumeState {
    let device: String
    let encrypted: Bool
    let locked: Bool
  }

  private static func dataVolumeState(_ uuid: String, tools: FreshOwnerTools) throws
    -> DataVolumeState
  {
    let listing = try plist(
      FreshWholeDiskInstall.run(tools.updatePreboot, ["apfs", "list", "-plist"]))
    guard let containers = listing["Containers"] as? [[String: Any]] else {
      throw refuse("The startup container’s APFS volume state couldn’t be read.")
    }
    let matches = containers.flatMap { $0["Volumes"] as? [[String: Any]] ?? [] }
      .filter { ($0["APFSVolumeUUID"] as? String)?.uppercased() == uuid.uppercased() }
    guard matches.count == 1,
      let device = matches[0]["DeviceIdentifier"] as? String,
      device.range(of: #"\Adisk[0-9]+s[0-9]+\z"#, options: .regularExpression) != nil
    else {
      throw refuse("The startup container’s Data volume state couldn’t be read.")
    }
    let volume = matches[0]
    func flag(_ key: String) -> Bool {
      if let value = volume[key] as? Bool { return value }
      if let value = volume[key] as? NSNumber { return value.boolValue }
      return false
    }
    return DataVolumeState(
      device: device, encrypted: flag("Encryption"), locked: flag("Locked"))
  }

  private static func unlockDataIfNeeded(
    dataUUID: String, password: Data, tools: FreshOwnerTools, log: (String) -> Void
  ) throws {
    let state = try dataVolumeState(dataUUID, tools: tools)
    guard state.locked else { return }
    var input = password
    input.append(10)
    let result = try FreshCommand.captured(
      tools.updatePreboot,
      ["apfs", "unlockVolume", dataUUID, "-user", "disk", "-stdinpassphrase"], input: input)
    guard result.status == 0 else {
      let detail = String(decoding: result.output, as: UTF8.self)
        .trimmingCharacters(in: .whitespacesAndNewlines)
      throw refuse(
        "The startup container’s encrypted Data volume didn’t unlock with this account’s password"
          + (detail.isEmpty ? "." : ": \(detail).") + " Nothing was changed.")
    }
    log("Unlocked the startup container’s encrypted Data volume for this account.")
  }

  /// A first Secure Access Token needs the Data volume's APFS keybag. A
  /// volume created without a passphrase has none, which makes AppleSEPKeyStore
  /// refuse the first verifier with `kIOReturnNotReady`. The temporary Disk
  /// user uses the recovery account's password so a retry after a restart can
  /// unlock the Data volume before mounting it.
  private static func ensureDataVolumeKeybag(
    mounts: FreshPayloadMounts, password: Data, tools: FreshOwnerTools,
    log: (String) -> Void
  ) throws {
    let initial = try dataVolumeState(mounts.dataUUID, tools: tools)
    guard !initial.encrypted else { return }
    var input = password
    input.append(10)
    let result = try FreshCommand.captured(
      tools.updatePreboot,
      ["apfs", "encryptVolume", initial.device, "-user", "disk", "-stdinpassphrase"],
      input: input)
    let detail = String(decoding: result.output, as: UTF8.self)
      .trimmingCharacters(in: .whitespacesAndNewlines)
    guard result.status == 0 else {
      throw refuse(
        "The startup container’s Data volume couldn’t be encrypted for the first Secure Access Token"
          + (detail.isEmpty ? "." : ": \(detail).")
          + " No account or ownership change was made.")
    }
    var state = try dataVolumeState(mounts.dataUUID, tools: tools)
    var remaining = 25
    while !state.encrypted, remaining > 0 {
      remaining -= 1
      Thread.sleep(forTimeInterval: 0.2)
      state = try dataVolumeState(mounts.dataUUID, tools: tools)
    }
    guard state.encrypted else {
      throw refuse(
        "The startup container’s Data volume didn’t report encryption after the request. No account or ownership change was made."
      )
    }
    log(
      "Enabled APFS encryption on the startup container’s Data volume with the recovery account password."
    )
  }

  /// Gives the Data volume its APFS keybag while the Mac is still running
  /// System Recovery, before the first reboot into the new startup container's
  /// paired Recovery. On an ownerless container after macOS is gone,
  /// AppleSEPKeyStore refuses a new KEK from the paired 1TR (`0xe00002d8`,
  /// diskutil `-69596`), while the same request succeeds before that reboot.
  /// `prepare` later unlocks this keybag and creates the first Secure Access
  /// Token on it.
  static func keybag(
    disk: String, request: FreshOwnerRequest, password: Data,
    tools: FreshOwnerTools = FreshOwnerTools(), log: (String) -> Void = { _ in }
  ) throws {
    guard tools.isRoot() else {
      throw refuse("The Data volume keybag must be created as root. Nothing was changed.")
    }
    try requirePassword(password)
    let found = try FreshPayloadInstall.identify(
      disk: disk, wholeDisk: request.wholeDisk, tools: FreshPayloadTools(disk: tools.disk))
    try unlockDataIfNeeded(
      dataUUID: found.dataUUID, password: password, tools: tools, log: log)
    let (mounts, _, _, _) = try FreshPayloadInstall.mountAll(
      disk: disk, wholeDisk: request.wholeDisk, tools: FreshPayloadTools(disk: tools.disk))
    let database = mounts.data.appendingPathComponent("private/var/db/dslocal/nodes/Default")
    if try secureAccessToken(database) != nil
      || (try hasAnyOwner(mounts.dataUUID, tools: tools))
    {
      log(
        "The startup container already has an APFS owner or Secure Access Token; the Data volume keybag was not changed."
      )
      return
    }
    try ensureDataVolumeKeybag(
      mounts: mounts, password: password, tools: tools, log: log)
  }

  private static func secureAccessToken(_ database: URL) throws -> Data? {
    let url = database.appendingPathComponent("secureaccesstoken.plist")
    var info = stat()
    guard lstat(url.path, &info) == 0 else {
      guard errno == ENOENT else {
        throw refuse("The Secure Access Token file couldn’t be inspected.")
      }
      return nil
    }
    guard info.st_mode & S_IFMT == S_IFREG, info.st_size > 0, info.st_size <= 1 << 20,
      geteuid() != 0 || info.st_uid == 0, info.st_mode & 0o022 == 0,
      let data = FileManager.default.contents(atPath: url.path),
      let values = try? plist(data),
      let token = values["SecureAccessToken"] as? Data, !token.isEmpty
    else {
      throw refuse("The Secure Access Token file on the startup container is unsuitable.")
    }
    return data
  }

  /// Creates the first Secure Access Token and LocalPolicy unlock record when
  /// the account has none. `dscl` against an offline node only adds an APFS
  /// crypto user; the OpenDirectory PlistFile module's first-owner handoff
  /// writes the token and, in the startup container's own paired Recovery,
  /// updates the booted group's LocalPolicy with the first unlock verifier.
  /// The Data volume must already have an APFS keybag (`ensureDataVolumeKeybag`)
  /// or AppleSEPKeyStore refuses to create the verifier.
  private static func ensureFirstSEP(
    mounts: FreshPayloadMounts, username: String, uid: String, password: Data,
    tools: FreshOwnerTools, log: (String) -> Void
  ) throws {
    let database = mounts.data.appendingPathComponent("private/var/db/dslocal/nodes/Default")
    if try secureAccessToken(database) != nil {
      log("The recovery account already has a native Secure Access Token.")
      return
    }
    log("Creating the first Secure Access Token and local boot policy for \(username).")
    try tools.grantFirstSEP(database.path, username, uid, password)
    guard try secureAccessToken(database) != nil else {
      throw refuse(
        "The first Secure Access Token wasn’t written to the startup container. The account and journal were preserved."
      )
    }
    log("The native Secure Access Token was created.")
  }

  /// The startup container's boot policy must exist after the first owner:
  /// without a LocalPolicy the firmware boots recoveryOS (Recovery
  /// Assistant), not this installation.
  private static func requireLocalPolicy(
    mounts: FreshPayloadMounts, tools: FreshOwnerTools, log: (String) -> Void
  ) throws {
    let group = mounts.groupUUID.uppercased()
    let result = try? FreshCommand.captured(tools.disk.bputil, ["-d", "-v", group])
    let text = result.map { String(decoding: $0.output, as: UTF8.self) } ?? ""
    guard let result, result.status == 0,
      text.contains("Current local policy"), text.contains("OS Type"),
      !text.contains("Can't get local policy"),
      !text.lowercased().contains("no local policy")
    else {
      throw refuse(
        "The startup container has no local boot policy after the first owner was created"
          + (text.isEmpty
            ? "." : " (bputil: \(text.trimmingCharacters(in: .whitespacesAndNewlines))).")
          + " The account and journal were preserved.")
    }
    log("Local boot policy verified for \(group).")
  }

  private static func readPlistFile(_ path: String) throws -> [String: Any] {
    guard let data = FileManager.default.contents(atPath: path) else {
      throw refuse("The account record \(path) is missing.")
    }
    return try plist(data)
  }

  private static func generatedUID(_ value: Any?) -> String? {
    if let text = value as? String { return UUID(uuidString: text)?.uuidString }
    if let values = value as? [String] {
      return values.first.flatMap(UUID.init(uuidString:))?.uuidString
    }
    return nil
  }

  private static func directories(_ url: URL) throws {
    var current = URL(fileURLWithPath: "/", isDirectory: true)
    for part in url.pathComponents.dropFirst() {
      current.appendPathComponent(part, isDirectory: true)
      var info = stat()
      if lstat(current.path, &info) == 0 {
        guard info.st_mode & S_IFMT == S_IFDIR else {
          throw refuse("The account path \(current.path) is unsuitable.")
        }
      } else {
        guard errno == ENOENT, mkdir(current.path, 0o700) == 0 else {
          throw refuse("The account directory \(current.path) can’t be created.")
        }
        if geteuid() == 0, chown(current.path, 0, 0) != 0 {
          throw refuse("The account directory \(current.path) can’t be protected.")
        }
      }
    }
  }

  private static func dscl(
    _ database: URL, _ arguments: [String], input: Data = Data(), tools: FreshOwnerTools
  ) throws -> FreshCommandResult {
    var result = try FreshCommand.captured(
      tools.dscl, ["-f", database.path, "localonly"] + arguments, input: input)
    var output = String(decoding: result.output, as: UTF8.self)
    // Opening a new localonly database can race its node's registration. Only
    // that error, and only commands safe to repeat, are tried again; a
    // credential command never is (as RecoveryAccountCore.ds).
    var attempt = 0
    while attempt < 19, output.contains("eDSUnknownNodeName"),
      ["-create", "-merge", "-delete", "-read", "-list"].contains(arguments.first ?? "")
    {
      attempt += 1
      Thread.sleep(forTimeInterval: tools.dsclRetryInterval)
      result = try FreshCommand.captured(
        tools.dscl, ["-f", database.path, "localonly"] + arguments, input: input)
      output = String(decoding: result.output, as: UTF8.self)
    }
    guard result.status == 0, !output.contains("DS Error:"), !output.contains("failed."),
      !output.contains("Invalid Path")
    else {
      throw refuse(
        "The target account database couldn’t complete \(arguments.first ?? "a command").")
    }
    return result
  }

  /// recoveryOS doesn't follow the System volume's firmlinks, so `var` and
  /// `private/var` there are made links to the Data volume's `private/var`,
  /// where the account database is (as RecoveryAccountCore.prepareLookup).
  private static func linkAccountPaths(_ mounts: FreshPayloadMounts) throws {
    let target = mounts.data.appendingPathComponent("private/var")
    func relative(from origin: URL) -> String {
      let a = origin.standardizedFileURL.pathComponents
      let b = target.standardizedFileURL.pathComponents
      let shared = zip(a, b).prefix { $0 == $1 }.count
      return (Array(repeating: "..", count: a.count - shared) + b.dropFirst(shared))
        .joined(separator: "/")
    }
    for link in [
      mounts.system.appendingPathComponent("var"),
      mounts.system.appendingPathComponent("private/var"),
    ] {
      let parent = link.deletingLastPathComponent()
      try directories(parent)
      let wanted = relative(from: parent)
      var status = stat()
      if lstat(link.path, &status) == 0 {
        if status.st_mode & S_IFMT == S_IFLNK {
          if (try? FileManager.default.destinationOfSymbolicLink(atPath: link.path)) == wanted {
            continue
          }
          guard unlink(link.path) == 0 else {
            throw refuse("The System volume’s \(link.lastPathComponent) link can’t be replaced.")
          }
        } else {
          guard status.st_mode & S_IFMT == S_IFDIR, rmdir(link.path) == 0 else {
            throw refuse(
              "An existing System account path was preserved; it cannot be replaced.")
          }
        }
      } else if errno != ENOENT {
        throw refuse("The System volume’s account paths couldn’t be inspected.")
      }
      guard symlink(wanted, link.path) == 0 else {
        throw refuse("The System volume’s account paths couldn’t be linked to its Data volume.")
      }
    }
  }

  private static func authenticate(
    _ database: URL, username: String, password: Data, tools: FreshOwnerTools
  ) throws -> Bool {
    var input = Data("cd /Local/Target\nauthonly \(username)\n".utf8)
    input.append(password)
    input.append(Data("\nquit\n".utf8))
    let result = try FreshCommand.captured(
      tools.dscl, ["-f", database.path, "localonly"], input: input)
    let output = String(decoding: result.output, as: UTF8.self)
    guard output.contains("Password:"), output.contains("Goodbye") else {
      throw refuse("Native password verification did not complete.")
    }
    if output.contains("eDSAuthFailed"),
      output.contains("Authentication for node /Local/Target failed.")
    {
      return false
    }
    guard result.status == 0, !output.contains("DS Error:"), !output.contains("failed."),
      !output.contains("Unknown command")
    else {
      throw refuse("Native password verification could not complete.")
    }
    return true
  }

  /// The right password is accepted and a random one is refused, so a
  /// database that accepts anything doesn't pass.
  private static func passwordVerifies(
    _ database: URL, username: String, password: Data, tools: FreshOwnerTools
  ) throws -> Bool {
    try authenticate(database, username: username, password: password, tools: tools)
      && !authenticate(
        database, username: username, password: Data(UUID().uuidString.utf8), tools: tools)
  }

  private static func writeJSON(_ object: [String: Any], to path: String, mode: mode_t) throws {
    let url = URL(fileURLWithPath: path)
    try directories(url.deletingLastPathComponent())
    guard
      let data = try? JSONSerialization.data(
        withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    else { throw refuse("The owner record at \(path) couldn’t be encoded.") }
    let temporary = url.path + ".new"
    try? FileManager.default.removeItem(atPath: temporary)
    guard
      FileManager.default.createFile(
        atPath: temporary, contents: data,
        attributes: [.posixPermissions: NSNumber(value: Int(mode))])
    else { throw refuse("The owner record at \(path) can’t be written.") }
    guard rename(temporary, url.path) == 0, chmod(url.path, mode) == 0 else {
      throw refuse("The owner record at \(path) can’t be saved.")
    }
  }

  private static func writePlist(_ value: [String: Any], to path: String, mode: mode_t) throws {
    let url = URL(fileURLWithPath: path)
    try directories(url.deletingLastPathComponent())
    let data: Data
    do {
      data = try PropertyListSerialization.data(
        fromPropertyList: value, format: .xml, options: 0)
    } catch {
      throw refuse("The owner metadata at \(path) couldn’t be encoded.")
    }
    let temporary = path + ".new"
    try? FileManager.default.removeItem(atPath: temporary)
    guard
      FileManager.default.createFile(
        atPath: temporary, contents: data,
        attributes: [.posixPermissions: NSNumber(value: Int(mode))])
    else { throw refuse("The owner metadata at \(path) can’t be written.") }
    guard rename(temporary, path) == 0, chmod(path, mode) == 0 else {
      throw refuse("The owner metadata at \(path) can’t be saved.")
    }
  }

  private static func target(_ mounts: FreshPayloadMounts, label: String) -> [String: Any] {
    [
      "volumeName": label,
      "systemUUID": mounts.systemUUID.uppercased(),
      "dataUUID": mounts.dataUUID.uppercased(),
      "groupUUID": mounts.groupUUID.uppercased(),
      "prebootUUID": mounts.prebootUUID.uppercased(),
    ]
  }

  private static func stateURL(_ mounts: FreshPayloadMounts) -> URL {
    mounts.data.appendingPathComponent("private/var/db/omarchy-recovery-account/state.json")
  }

  /// The account record in the Recovery app's own format, so the app resumes
  /// or reuses this account: on the Data volume and as the System volume's
  /// pointer.
  private static func saveRecord(
    mounts: FreshPayloadMounts, label: String, username: String, uid: String, phase: String,
    tokenReconciled: Bool
  ) throws {
    let record: [String: Any] = [
      "schema": 1, "target": target(mounts, label: label), "username": username,
      "generatedUID": uid, "phase": phase, "tokenReconciled": tokenReconciled,
    ]
    try writeJSON(record, to: stateURL(mounts).path, mode: 0o600)
    try writeJSON(
      record, to: mounts.system.appendingPathComponent(pointerPath).path, mode: 0o600)
  }

  private struct SavedRecord {
    let username: String
    let uid: String
    let phase: String
    let tokenReconciled: Bool
  }

  /// The saved record for this installation, nil when there is none. One for
  /// another installation, or that can't be read, refuses.
  private static func savedRecord(_ mounts: FreshPayloadMounts, label: String) throws
    -> SavedRecord?
  {
    let url = stateURL(mounts)
    var info = stat()
    guard lstat(url.path, &info) == 0 else {
      guard errno == ENOENT else { throw refuse("The account record can’t be inspected.") }
      return nil
    }
    guard info.st_mode & S_IFMT == S_IFREG,
      let data = FileManager.default.contents(atPath: url.path),
      let record = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
      record["schema"] as? Int == 1, let saved = record["target"] as? [String: Any],
      NSDictionary(dictionary: saved).isEqual(to: target(mounts, label: label)),
      let username = record["username"] as? String,
      let uid = (record["generatedUID"] as? String).flatMap(UUID.init(uuidString:))?.uuidString,
      let phase = record["phase"] as? String,
      ["allocating", "creating", "prepared", "awaiting-ownership", "finalized"].contains(phase)
    else {
      throw refuse(
        "The account record on the startup container is unreadable or belongs to another installation. It was preserved."
      )
    }
    return SavedRecord(
      username: username, uid: uid, phase: phase,
      tokenReconciled: record["tokenReconciled"] as? Bool ?? false)
  }

  private static func user(_ database: URL, _ username: String) throws -> [String: Any] {
    try readPlistFile(database.appendingPathComponent("users/\(username).plist").path)
  }

  private static func hasPassword(_ record: [String: Any]?) -> Bool {
    !(record?["ShadowHashData"] as? [Data] ?? []).isEmpty
  }

  /// Creates the offline account in phases, as the Recovery app does
  /// (`RecoveryAccountInstaller.prepare`): the record on the Data volume says
  /// how far an earlier attempt got, and a retry repeats every step from
  /// there. A user record left by an attempt that stopped early is completed,
  /// never taken as a finished account.
  private static func createAccount(
    mounts: FreshPayloadMounts, label: String, username: String, password: Data,
    tools: FreshOwnerTools, log: (String) -> Void
  ) throws -> (uid: String, phase: String, tokenReconciled: Bool) {
    let dataRoot = mounts.data
    let database = dataRoot.appendingPathComponent("private/var/db/dslocal/nodes/Default")
    var uid: String
    var phase: String
    var tokenReconciled = false
    if let saved = try savedRecord(mounts, label: label) {
      guard saved.username == username else {
        throw refuse(
          "This installation already has the recovery account \(saved.username); retry with that username."
        )
      }
      (uid, phase, tokenReconciled) = (saved.uid, saved.phase, saved.tokenReconciled)
      log("Resuming the recovery account \(username) from its \(phase) phase.")
    } else {
      (uid, phase) = (UUID().uuidString, "allocating")
      try saveRecord(
        mounts: mounts, label: label, username: username, uid: uid, phase: phase,
        tokenReconciled: false)
    }
    try linkAccountPaths(mounts)
    let recordPath = database.appendingPathComponent("users/\(username).plist")
    var info = stat()
    let exists = lstat(recordPath.path, &info) == 0
    guard exists || errno == ENOENT else {
      throw refuse("The target account could not be inspected.")
    }
    let existing = exists ? try user(database, username) : nil
    if let existing, phase != "allocating" {
      guard existing["generateduid"] as? [String] == [uid] else {
        throw refuse("The account UUID changed. Its existing data has been preserved.")
      }
    }
    if ["allocating", "creating"].contains(phase) {
      for path in [
        database.deletingLastPathComponent().deletingLastPathComponent(),
        database.deletingLastPathComponent(), database,
        database.appendingPathComponent("users"), database.appendingPathComponent("groups"),
      ] {
        try directories(path)
        guard chmod(path.path, 0o700) == 0, geteuid() != 0 || chown(path.path, 0, 0) == 0
        else { throw refuse("The target account database can’t be protected.") }
      }
      _ = try dscl(database, ["-list", "/Local/Target"], tools: tools)
      let entry = "/Local/Target/Users/\(username)"
      if phase == "allocating" {
        guard !hasPassword(existing) else {
          throw refuse("An unexpected credential appeared while creating the recovery account.")
        }
        if existing == nil {
          _ = try dscl(database, ["-create", entry, "UniqueID", "501"], tools: tools)
        }
        let deadline = Date().addingTimeInterval(10)
        var native: String?
        repeat {
          if let current = try? user(database, username),
            let ids = current["generateduid"] as? [String], ids.count == 1,
            UUID(uuidString: ids[0])?.uuidString == ids[0],
            current["name"] as? [String] == [username], current["uid"] as? [String] == ["501"],
            !hasPassword(current)
          {
            native = ids[0]
            break
          }
          Thread.sleep(forTimeInterval: 0.1)
        } while Date() < deadline
        guard let native else {
          throw refuse(
            "The native account identity has not finished saving. Run prepare again to resume.")
        }
        (uid, phase) = (native, "creating")
        try saveRecord(
          mounts: mounts, label: label, username: username, uid: uid, phase: phase,
          tokenReconciled: false)
      }
      for (key, value) in [
        ("UniqueID", "501"), ("PrimaryGroupID", "20"), ("RealName", "Aurora Recovery"),
        ("NFSHomeDirectory", "/Users/\(username)"), ("UserShell", "/bin/zsh"),
      ] {
        _ = try dscl(database, ["-create", entry, key, value], tools: tools)
      }
      for (groupName, gid) in [("staff", "20"), ("admin", "80")] {
        let groupEntry = "/Local/Target/Groups/\(groupName)"
        _ = try dscl(database, ["-create", groupEntry, "PrimaryGroupID", gid], tools: tools)
        _ = try dscl(database, ["-create", groupEntry, "RealName", groupName], tools: tools)
        _ = try dscl(
          database, ["-merge", groupEntry, "GroupMembership", username], tools: tools)
        _ = try dscl(database, ["-merge", groupEntry, "GroupMembers", uid], tools: tools)
      }
      if !hasPassword(try? user(database, username)) {
        _ = try dscl(
          database, ["-create", entry, "AuthenticationAuthority", ";DisabledTags;SecureToken"],
          tools: tools)
        var input = password
        input.append(10)
        _ = try dscl(database, ["-passwd", entry], input: input, tools: tools)
      }
      guard try passwordVerifies(database, username: username, password: password, tools: tools)
      else {
        throw refuse(
          "The recovery password did not verify. Enter the same password to resume.")
      }
      let authority = try dscl(database, ["-read", entry, "AuthenticationAuthority"], tools: tools)
      if String(decoding: authority.output, as: UTF8.self).contains(";DisabledTags;SecureToken") {
        _ = try dscl(
          database, ["-delete", entry, "AuthenticationAuthority", ";DisabledTags;SecureToken"],
          tools: tools)
      }
      let home = dataRoot.appendingPathComponent("Users/\(username)")
      try directories(home)
      guard geteuid() != 0 || chown(home.path, 501, 20) == 0 else {
        throw refuse("Couldn’t prepare the recovery account’s home.")
      }
    }
    guard try passwordVerifies(database, username: username, password: password, tools: tools)
    else {
      throw refuse(
        "The recovery password did not verify. Enter the password for this account again.")
    }
    let current = try user(database, username)
    guard current["generateduid"] as? [String] == [uid], current["uid"] as? [String] == ["501"],
      current["gid"] as? [String] == ["20"]
    else { throw refuse("The native recovery account identity did not verify.") }
    for group in ["staff", "admin"] {
      guard
        let item = try? readPlistFile(
          database.appendingPathComponent("groups/\(group).plist").path),
        (item["users"] as? [String] ?? []).contains(username),
        (item["groupmembers"] as? [String] ?? []).contains(uid)
      else {
        throw refuse(
          "Recovery administrator membership has not finished saving. Run prepare again to resume."
        )
      }
    }
    if phase == "creating" { phase = "prepared" }
    try saveRecord(
      mounts: mounts, label: label, username: username, uid: uid, phase: phase,
      tokenReconciled: tokenReconciled)
    log("Prepared the recovery account \(username) on the startup container.")
    return (uid, phase, tokenReconciled)
  }

  /// Marks the account as a Secure Token holder once APFS itself accepts its
  /// password for the Data volume, as `RecoveryAccountInstaller.finalize`.
  private static func reconcileToken(
    mounts: FreshPayloadMounts, username: String, uid: String, password: Data,
    tools: FreshOwnerTools
  ) throws {
    let database = mounts.data.appendingPathComponent("private/var/db/dslocal/nodes/Default")
    let account = try user(database, username)
    if (account["authentication_authority"] as? [String] ?? []).contains(";SecureToken;") {
      return
    }
    guard let hashes = account["ShadowHashData"] as? [Data], !hashes.isEmpty else {
      throw refuse("The native account password record is unavailable.")
    }
    var secret = password
    secret.append(10)
    let arguments = [
      "apfs", "unlockVolume", mounts.dataUUID, "-user", uid, "-verify", "-stdinpassphrase",
    ]
    let verified = try FreshCommand.captured(tools.updatePreboot, arguments, input: secret)
    let rejected = try FreshCommand.captured(
      tools.updatePreboot, arguments, input: Data((UUID().uuidString + "\n").utf8))
    guard verified.status == 0,
      String(decoding: verified.output, as: UTF8.self).contains("Passphrase valid"),
      rejected.status != 0
    else {
      throw refuse(
        "The matching APFS credential could not be verified. Account metadata was preserved.")
    }
    _ = try dscl(
      database,
      ["-merge", "/Local/Target/Users/\(username)", "AuthenticationAuthority", ";SecureToken;"],
      tools: tools)
    let deadline = Date().addingTimeInterval(10)
    repeat {
      let updated = try user(database, username)
      guard updated["generateduid"] as? [String] == [uid],
        updated["ShadowHashData"] as? [Data] == hashes
      else { throw refuse("The account changed while its metadata was being saved.") }
      if (updated["authentication_authority"] as? [String] ?? []).contains(";SecureToken;") {
        return
      }
      Thread.sleep(forTimeInterval: 0.1)
    } while Date() < deadline
    throw refuse(
      "The native account metadata has not finished saving. Run prepare again to resume.")
  }

  private static func containsUUID(_ value: Any, _ expected: String) -> Bool {
    if let text = value as? String { return text.uppercased() == expected.uppercased() }
    if let array = value as? [Any] { return array.contains { containsUUID($0, expected) } }
    if let dictionary = value as? [String: Any] {
      return dictionary.keys.contains { $0.uppercased() == expected.uppercased() }
        || dictionary.values.contains { containsUUID($0, expected) }
    }
    return false
  }

  /// Checks the Preboot metadata `diskutil apfs updatePreboot` generated for
  /// the owner and copies the native Secure Access Token beside it. Nothing
  /// is made up here: recoveryOS reads these files to offer the owner, and a
  /// placeholder would name an owner it can't unlock.
  private static func verifyOwnerMetadata(
    mounts: FreshPayloadMounts, username: String, uid: String
  ) throws {
    let metadata = mounts.preboot.appendingPathComponent(mounts.groupUUID)
      .appendingPathComponent("var/db")
    guard
      let admins = try? readPlistFile(
        metadata.appendingPathComponent("AdminUserRecoveryInfo.plist").path),
      let selected = admins[username] as? [String: Any],
      generatedUID(selected["GeneratedUID"])?.uppercased() == uid.uppercased()
    else {
      throw refuse(
        "Recovery user metadata has not been generated for this account. The account was preserved; run prepare again to resume."
      )
    }
    for name in ["AllUsersInfo.plist", "CryptoUserInfo.plist"] {
      guard
        let bytes = FileManager.default.contents(
          atPath: metadata.appendingPathComponent(name).path),
        let value = try? PropertyListSerialization.propertyList(from: bytes, format: nil),
        containsUUID(value, uid)
      else {
        throw refuse(
          "Recovery’s \(name) is missing the new owner. The account was preserved; run prepare again to resume."
        )
      }
    }
    let source = mounts.data.appendingPathComponent(
      "private/var/db/dslocal/nodes/Default/secureaccesstoken.plist")
    var info = stat()
    guard lstat(source.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
      info.st_size <= 1 << 20, let token = FileManager.default.contents(atPath: source.path),
      let values = try? plist(token),
      let wrapped = values["SecureAccessToken"] as? Data, !wrapped.isEmpty
    else {
      throw refuse(
        "The target’s native Recovery disk token is not available yet. The account was preserved; run prepare again to resume."
      )
    }
    let destination = metadata.appendingPathComponent("secureaccesstoken.plist")
    do { try token.write(to: destination, options: .atomic) } catch {
      throw refuse("Recovery’s native disk token couldn’t be saved.")
    }
    guard chmod(destination.path, 0o600) == 0,
      geteuid() != 0 || chown(destination.path, 0, 0) == 0,
      FileManager.default.contents(atPath: destination.path) == token
    else { throw refuse("Recovery’s native disk token did not verify.") }
  }

  /// The volume `bless --getBoot` names, nil when it names none.
  private static func bootVolume(tools: FreshOwnerTools) -> String? {
    guard let result = try? FreshCommand.captured(tools.bless, ["--getBoot", "--plist"]),
      result.status == 0, let value = try? plist(result.output),
      let volume = value["Boot Volume"] as? String, !volume.isEmpty
    else { return nil }
    return volume
  }

  /// Puts back the startup selection read before `bless --setBoot`, and says
  /// whether it is confirmed.
  private static func restoreBoot(
    _ previous: String?, tools: FreshOwnerTools, log: (String) -> Void
  ) -> Bool {
    guard let previous else {
      log("No earlier startup selection was readable, so none can be put back.")
      return false
    }
    if bootVolume(tools: tools) == previous { return true }
    var mount = (try? info(previous, tools: tools))?["MountPoint"] as? String
    if mount?.isEmpty != false {
      _ = try? FreshWholeDiskInstall.run(tools.disk.diskutil, ["mount", "readOnly", previous])
      mount = (try? info(previous, tools: tools))?["MountPoint"] as? String
    }
    if let mount, mount.hasPrefix("/") {
      let result = try? FreshCommand.captured(tools.bless, ["--mount", mount, "--setBoot"])
      log("bless --mount \(mount) --setBoot exited \(result?.status ?? -1).")
    }
    let restored = bootVolume(tools: tools) == previous
    log(
      restored
        ? "The earlier startup selection (\(previous)) was put back."
        : "The earlier startup selection (\(previous)) could not be put back.")
    return restored
  }

  private enum Grant {
    case granted
    /// Not granted; whether `bless --setBoot` changed the startup selection.
    case refused(selectionChanged: Bool)
  }

  private static func grantOwnership(
    mounts: FreshPayloadMounts, username: String, uid: String, password: Data,
    tools: FreshOwnerTools, log: (String) -> Void
  ) throws -> Grant {
    let systemInfo = try info(mounts.systemUUID, tools: tools)
    guard let device = systemInfo["DeviceIdentifier"] as? String,
      device.range(of: #"\Adisk[0-9]+s[0-9]+\z"#, options: .regularExpression) != nil
    else { throw refuse("The startup container’s System volume has no partition device.") }
    let devicePath = "/dev/" + device
    let blessArguments: [[String]] = [
      ["--setBoot", "--device", devicePath, "--user", username, "--stdinpass"],
      ["--mount", mounts.system.path, "--setBoot", "--user", username, "--stdinpass"],
    ]
    var selectionChanged = false
    for arguments in blessArguments {
      var input = password
      input.append(10)
      let result = try FreshCommand.captured(tools.bless, arguments, input: input)
      log(
        "bless \(arguments.joined(separator: " ")) exited \(result.status): "
          + String(decoding: result.output, as: UTF8.self).trimmingCharacters(
            in: .whitespacesAndNewlines))
      guard result.status == 0 else { continue }
      selectionChanged = true
      if try hasOwner(uid, dataUUID: mounts.dataUUID, tools: tools) { return .granted }
    }
    return .refused(selectionChanged: selectionChanged)
  }

  private static func accountUID(
    from mounts: FreshPayloadMounts, username: String, tools: FreshOwnerTools
  ) throws -> String {
    let pointerURL = mounts.system.appendingPathComponent(pointerPath)
    guard let data = FileManager.default.contents(atPath: pointerURL.path),
      let pointer = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
      let target = pointer["target"] as? [String: Any],
      (target["dataUUID"] as? String)?.uppercased() == mounts.dataUUID.uppercased(),
      let uid = pointer["generatedUID"] as? String,
      let id = UUID(uuidString: uid)
    else { throw refuse("The account pointer doesn’t match this installation.") }
    return id.uuidString
  }

  private static func isStartup(_ mounts: FreshPayloadMounts, tools: FreshOwnerTools) -> Bool {
    guard let volume = bootVolume(tools: tools), let value = try? info(volume, tools: tools)
    else { return false }
    return (value["APFSVolumeGroupID"] as? String)?.uppercased() == mounts.groupUUID.uppercased()
  }

  /// `bless --setBoot` as the owner, the password on standard input.
  private static func blessTarget(
    mounts: FreshPayloadMounts, username: String, password: Data, tools: FreshOwnerTools,
    log: (String) -> Void
  ) throws {
    var input = password
    input.append(10)
    let arguments = ["--mount", mounts.system.path, "--setBoot", "--user", username, "--stdinpass"]
    let result = try FreshCommand.captured(tools.bless, arguments, input: input)
    log("bless \(arguments.joined(separator: " ")) exited \(result.status).")
    guard result.status == 0 else {
      throw refuse("bless couldn’t select this installation as the startup disk.")
    }
  }

  /// This installation is the startup disk: selected with the owner's
  /// authorization when another volume is, then read back.
  private static func selectStartup(
    mounts: FreshPayloadMounts, username: String, password: Data, tools: FreshOwnerTools,
    log: (String) -> Void
  ) throws {
    if !isStartup(mounts, tools: tools) {
      log("Another startup disk is selected; selecting this installation.")
      try blessTarget(
        mounts: mounts, username: username, password: password, tools: tools, log: log)
    }
    guard isStartup(mounts, tools: tools) else {
      throw refuse("The startup disk selection isn’t this installation’s volume group.")
    }
  }

  /// The payload stage's journal and the configuration it wrote for this
  /// installation. Enrollment takes its boot mode, Stage 2 path and custom
  /// boot-argument choice from here, never from a request.
  @discardableResult
  private static func verifyPayloadReady(
    disk: String, request: FreshOwnerRequest, mounts: FreshPayloadMounts
  ) throws -> FreshInstallConfiguration {
    let payloadJournalURL = mounts.data.appendingPathComponent(
      FreshPayloadInstall.journalPath)
    guard let bytes = FileManager.default.contents(atPath: payloadJournalURL.path),
      let journal = try? JSONDecoder().decode(FreshPayloadJournal.self, from: bytes),
      journal.schema == 1, journal.disk == disk, journal.label == request.wholeDisk.label,
      journal.complete
    else {
      throw refuse("The payload stage isn’t complete. Run aurora-fresh-payload first.")
    }
    let configPath = mounts.system.appendingPathComponent(
      "Aurora/Recovery/InstallData/install-config.json")
    var info = stat()
    guard lstat(configPath.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
      info.st_uid == 0 || geteuid() != 0, info.st_mode & 0o022 == 0, info.st_nlink == 1,
      info.st_size <= 1 << 20,
      let configData = FileManager.default.contents(atPath: configPath.path),
      let config = try? JSONSerialization.jsonObject(with: configData) as? [String: Any],
      config["schema"] as? Int == 2,
      config["volumeName"] as? String == request.wholeDisk.label,
      config["systemUUID"] as? String == mounts.systemUUID.uppercased(),
      config["groupUUID"] as? String == mounts.groupUUID.uppercased(),
      config["prebootUUID"] as? String == mounts.prebootUUID.uppercased(),
      config["espUUID"] as? String == mounts.espUUID.uppercased(),
      let mode = (config["bootMode"] as? String).flatMap(AuraBootMode.init(recorded:)),
      let stage2Path = config["stage2Path"] as? String,
      RestoreImageDirectory.safeRelative(Array(stage2Path.utf8)),
      let allowCustom = config["allowCustomBootArguments"] as? Bool
    else { throw refuse("The Recovery install configuration doesn’t match this installation.") }
    return FreshInstallConfiguration(
      mode: mode, stage2Path: stage2Path, allowCustomBootArguments: allowCustom)
  }

  private static func requirePassword(_ password: Data) throws {
    guard !password.isEmpty, password.count <= 256, String(data: password, encoding: .utf8) != nil,
      !password.contains(0), !password.contains(10), !password.contains(13)
    else { throw refuse("Use a nonempty password without line breaks.") }
  }

  /// What `prepare` says when the lockout it can cause wasn't accepted.
  static let lockoutWarning =
    "Preparing the first owner is unproven on hardware and can leave a Mac with no usable Recovery: after it, paired Recovery and System Recovery opened only Recovery Assistant (Activate Mac failed, no Terminal), leaving Erase Mac or a DFU restore. It now runs only in the new startup container’s paired Recovery and creates the native Secure Access Token and local boot policy, but that path hasn’t been tested on a Mac yet. To test it anyway, add --accept-recovery-lockout. Nothing was changed."

  /// Creates the recovery account and attempts the first ownership grant in
  /// the new startup container's paired Recovery. `password` is consumed in
  /// memory only.
  static func prepare(
    disk: String, request: FreshOwnerRequest, password: Data,
    tools: FreshOwnerTools = FreshOwnerTools(), owner: uid_t = geteuid(),
    acceptsRecoveryLockout: Bool = false, log: (String) -> Void = { _ in }
  ) throws -> FreshOwnerOutcome {
    // On a J293 with no macOS left, the account this makes was never
    // activated: from then on paired and System Recovery both opened
    // Recovery Assistant's Activate Mac, which failed, with no Terminal.
    guard acceptsRecoveryLockout else { throw refuse(lockoutWarning) }
    guard tools.isRoot() else {
      throw refuse("The recovery account must be prepared as root. Nothing was changed.")
    }
    try requirePassword(password)
    guard
      request.username.range(
        of: #"\A[a-z][a-z0-9_-]{0,30}\z"#, options: .regularExpression) != nil,
      !["root", "daemon", "nobody"].contains(request.username)
    else { throw refuse("Use a lowercase recovery username.") }
    let found = try FreshPayloadInstall.identify(
      disk: disk, wholeDisk: request.wholeDisk, tools: FreshPayloadTools(disk: tools.disk))
    let group = found.groupUUID.uppercased()
    let policy = try? FreshCommand.captured(tools.disk.bputil, ["-d", "-v", group])
    let policyText = policy.map { String(decoding: $0.output, as: UTF8.self) }
    if let issue = EnrollmentGate.firstOwnerIssue(
      isRecovery: tools.inRecovery(), isRoot: true, policy: policyText, groupUUID: group)
    {
      if let policyText { log(EnrollmentGate.diagnosticSummary(policy: policyText)) }
      throw refuse(
        "The first owner must be prepared in the new startup container’s paired Recovery (restart, hold the power button, choose “\(request.wholeDisk.label)”), not in System Recovery. "
          + issue.message(for: request.wholeDisk.label) + " Nothing was changed.")
    }
    try unlockDataIfNeeded(
      dataUUID: found.dataUUID, password: password, tools: tools, log: log)
    let (mounts, state, container, whole) = try FreshPayloadInstall.mountAll(
      disk: disk, wholeDisk: request.wholeDisk, tools: FreshPayloadTools(disk: tools.disk))
    try FreshPayloadInstall.verifyStages(
      whole: whole, container: container, state: state, mounts: mounts,
      request: request.wholeDisk, owner: owner)
    try verifyPayloadReady(disk: disk, request: request, mounts: mounts)
    let journalPath = mounts.data.appendingPathComponent(statePath)
    if let journalData = FileManager.default.contents(atPath: journalPath.path) {
      guard let existing = try? JSONDecoder().decode(FreshOwnerJournal.self, from: journalData),
        existing.schema == 1
      else {
        throw refuse("The owner journal is unreadable.")
      }
      guard existing.disk == disk, existing.label == request.wholeDisk.label else {
        throw refuse("The owner journal belongs to another installation.")
      }
      guard existing.username == request.username else {
        throw refuse(
          "The owner journal already prepared account \(existing.username); retry with that username."
        )
      }
    }
    let database = mounts.data.appendingPathComponent("private/var/db/dslocal/nodes/Default")
    if try secureAccessToken(database) == nil,
      !(try hasAnyOwner(mounts.dataUUID, tools: tools))
    {
      try ensureDataVolumeKeybag(
        mounts: mounts, password: password, tools: tools, log: log)
    }
    var account = try createAccount(
      mounts: mounts, label: request.wholeDisk.label, username: request.username,
      password: password, tools: tools, log: log)
    var journal = FreshOwnerJournal(
      disk: disk, label: request.wholeDisk.label, username: request.username,
      generatedUID: account.uid, phase: account.phase)
    func save(_ phase: String) throws {
      account.phase = phase
      journal.phase = phase
      try saveRecord(
        mounts: mounts, label: request.wholeDisk.label, username: request.username,
        uid: account.uid, phase: phase, tokenReconciled: account.tokenReconciled)
      try FreshWholeDiskInstall.writeDurable(
        JSONEncoder().encode(journal), to: journalPath, label: "The owner journal")
    }
    try FreshWholeDiskInstall.writeDurable(
      JSONEncoder().encode(journal), to: journalPath, label: "The owner journal")
    let updatePreboot = ["apfs", "updatePreboot", mounts.dataUUID, "-od", database.path]
    if try hasOwner(account.uid, dataUUID: mounts.dataUUID, tools: tools) {
      log("The recovery account is already an APFS volume owner.")
      try ensureFirstSEP(
        mounts: mounts, username: request.username, uid: account.uid, password: password,
        tools: tools, log: log)
    } else if try hasAnyOwner(mounts.dataUUID, tools: tools) {
      throw refuse(
        "The startup container already has another APFS volume owner; use the existing-owner flow.")
    } else {
      try ensureFirstSEP(
        mounts: mounts, username: request.username, uid: account.uid, password: password,
        tools: tools, log: log)
      log("Attempting the first ownership handoff for \(request.username).")
      _ = try? FreshWholeDiskInstall.run(tools.updatePreboot, updatePreboot)
      // bless may select this installation and still grant nothing; the
      // selection read here is put back when that happens.
      let previousBoot = bootVolume(tools: tools)
      let grant = try grantOwnership(
        mounts: mounts, username: request.username, uid: account.uid, password: password,
        tools: tools, log: log)
      if case .refused(let selectionChanged) = grant {
        try save("awaiting-ownership")
        let selection: String
        if !selectionChanged {
          selection = "no startup selection was changed"
        } else if restoreBoot(previousBoot, tools: tools, log: log) {
          selection = "the earlier startup selection was put back"
        } else {
          selection =
            "bless changed the startup selection and the earlier one couldn’t be put back; choose a startup disk in Startup Options"
        }
        throw refuse(
          "This Mac has no existing APFS volume owner to authorize the first owner, and bless didn’t create one for the new recovery account. The account and journal were preserved; \(selection)."
        )
      }
    }
    if !account.tokenReconciled {
      try reconcileToken(
        mounts: mounts, username: request.username, uid: account.uid, password: password,
        tools: tools)
      account.tokenReconciled = true
      try save(account.phase)
    }
    _ = try FreshWholeDiskInstall.run(tools.updatePreboot, updatePreboot)
    try verifyOwnerMetadata(mounts: mounts, username: request.username, uid: account.uid)
    guard try hasOwner(account.uid, dataUUID: mounts.dataUUID, tools: tools) else {
      throw refuse("Recovery ownership changed during finalization.")
    }
    try requireLocalPolicy(mounts: mounts, tools: tools, log: log)
    try selectStartup(
      mounts: mounts, username: request.username, password: password, tools: tools, log: log)
    try save("finalized")
    log("First owner \(request.username) verified on the startup container.")
    return FreshOwnerOutcome(
      username: request.username, generatedUID: account.uid, ownerVerified: true)
  }

  /// Runs in the new startup container's paired Recovery (1TR), as root. The
  /// owner's password answers bputil and kmutil on their own pseudo-terminal;
  /// it is never put on a command line. The boot object and policy come from
  /// the installation's configuration, checked against this Mac's chip.
  static func enrollBooted(
    disk: String, request: FreshOwnerRequest, password: Data,
    tools: FreshOwnerTools = FreshOwnerTools(), owner: uid_t = geteuid(),
    log: @escaping (String) -> Void = { _ in }
  ) throws {
    // Cheap prerequisites first, then the target's own policy, before any
    // volume is mounted or remounted.
    guard tools.inRecovery() else {
      throw refuse(EnrollmentGateIssue.notRecovery.message(for: request.wholeDisk.label))
    }
    guard tools.isRoot() else {
      throw refuse(EnrollmentGateIssue.rootRequired.message(for: request.wholeDisk.label))
    }
    try requirePassword(password)
    let found = try FreshPayloadInstall.identify(
      disk: disk, wholeDisk: request.wholeDisk, tools: FreshPayloadTools(disk: tools.disk))
    let group = found.groupUUID.uppercased()
    let policy = try? FreshWholeDiskInstall.run(tools.disk.bputil, ["-d", "-v", group])
    let policyText = policy.map { String(decoding: $0, as: UTF8.self) }
    if let issue = EnrollmentGate.issue(isRecovery: true, isRoot: true, policy: policyText) {
      if let policyText { log(EnrollmentGate.diagnosticSummary(policy: policyText)) }
      throw refuse(
        issue.title + ". " + issue.message(for: request.wholeDisk.label)
          + " Nothing was changed.")
    }
    let identity = try tools.hardware()
    do {
      try FreshHardware.require(identity, deviceIdentifier: request.deviceIdentifier)
    } catch let refusal as FreshHardwareRefusal {
      throw refuse(refusal.message)
    }
    try unlockDataIfNeeded(
      dataUUID: found.dataUUID, password: password, tools: tools, log: log)
    let (mounts, state, container, whole) = try FreshPayloadInstall.mountAll(
      disk: disk, wholeDisk: request.wholeDisk, tools: FreshPayloadTools(disk: tools.disk))
    // A finished enrollment renamed the autolaunch marker the startup stage
    // recorded, so it is recognized before those records are checked.
    let receiptURL = mounts.system.appendingPathComponent("Aurora/Recovery/State/installation.json")
    if let saved = FileManager.default.contents(atPath: receiptURL.path),
      let done = (try? JSONSerialization.jsonObject(with: saved)) as? [String: Any],
      done["status"] as? String == "installed",
      !FileManager.default.fileExists(
        atPath: mounts.system.appendingPathComponent(".IAPhysicalMedia").path),
      FileManager.default.fileExists(
        atPath: mounts.system.appendingPathComponent("IAPhysicalMedia-disabled.plist").path)
    {
      log("The startup software is already enrolled. Nothing was changed.")
      return
    }
    try FreshPayloadInstall.verifyStages(
      whole: whole, container: container, state: state, mounts: mounts,
      request: request.wholeDisk, owner: owner)
    let config = try verifyPayloadReady(disk: disk, request: request, mounts: mounts)
    guard AuraBootMode.required(chipID: identity.chipID) == config.mode else {
      throw refuse(
        "This Mac’s chip (0x\(String(identity.chipID, radix: 16))) can’t start from the \(config.mode.rawValue) startup software this installation holds. Nothing was changed."
      )
    }
    guard let account = try savedRecord(mounts, label: request.wholeDisk.label),
      account.phase == "finalized",
      try hasOwner(account.uid, dataUUID: mounts.dataUUID, tools: tools)
    else {
      throw refuse(
        "The startup container has no verified APFS volume owner; run aurora-fresh-owner prepare first. Nothing was changed."
      )
    }
    // The volumes are mounted under other names after a restart, so the
    // System volume's account links are pointed at the Data volume again
    // (as RecoveryAccountCore.finalize).
    try linkAccountPaths(mounts)
    let payloadRoot = mounts.system.appendingPathComponent(
      "Aurora/Recovery/InstallData/AuraPayloads")
    guard
      let object = FileManager.default.contents(
        atPath: payloadRoot.appendingPathComponent(config.mode.stage1Path).path)
    else { throw refuse("The startup payload has no Mach-O Stage 1 object.") }
    guard
      let stage2 = FileManager.default.contents(
        atPath: payloadRoot.appendingPathComponent(config.mode.stage2Path).path)
    else { throw refuse("The startup payload’s Stage 2 copy is missing.") }
    do { try MachOBootObject.check(object) } catch {
      throw refuse(
        "The startup software isn’t a usable boot object (\(error.localizedDescription)). Nothing was changed."
      )
    }
    // The file kmutil enrolls is staged, checked with `kmutil inspect`, and
    // removed again however this ends.
    let staged = mounts.system.appendingPathComponent("Aurora/Recovery/State/fresh-stage1.macho")
    try directories(staged.deletingLastPathComponent())
    defer { unlink(staged.path) }
    let readOnlySize: UInt64
    do {
      if let window = config.mode.executeWindowSize {
        let usage = try FreshWholeDiskInstall.run(tools.kmutil, ["configure-boot", "--help"])
        guard String(decoding: usage, as: UTF8.self).contains("--compress") else {
          throw refuse(
            "This Recovery’s kmutil cannot compress startup software, which this Mac needs. Nothing was changed."
          )
        }
        let expanded = try MachOBootObject.expandExecuteWindow(object, window: window)
        var space = statvfs()
        guard statvfs(staged.deletingLastPathComponent().path, &space) == 0 else {
          throw refuse("Could not read the System volume’s free space. Nothing was changed.")
        }
        try expanded.requireSpace(freeBytes: UInt64(space.f_bavail) * UInt64(space.f_frsize))
        try expanded.write(to: staged)
        readOnlySize = expanded.readOnlySize
      } else {
        readOnlySize = try MachOBootObject.readOnlySize(object)
        try FreshWholeDiskInstall.writeDurable(
          object, to: staged, label: "The staged startup software")
      }
      let inspection = try FreshWholeDiskInstall.run(
        tools.kmutil, ["inspect", "-z", "-B", staged.path, "--show-mach-boot-properties"])
      let used = try MachOBootObject.checkInspection(
        String(decoding: inspection, as: UTF8.self), readOnlySize: readOnlySize)
      log("Startup software checked by kmutil: \(used).")
    } catch let refusal as FreshPayloadRefusal {
      throw refusal
    } catch {
      throw refuse(
        "The startup software couldn’t be staged and checked, so it was not enrolled (\(error.localizedDescription)). The boot policy was not changed."
      )
    }
    let bputilArguments = RecoveryBootPolicy.authorizationArguments(
      groupUUID: group, allowCustomBootArguments: config.allowCustomBootArguments)
    log("Running bputil \(bputilArguments.joined(separator: " ")).")
    // A pairing (17) refusal is answered once by selecting this installation
    // as the startup disk; if bputil still refuses, the earlier selection is
    // put back so the Mac doesn't start an installation without a policy.
    var previousBoot: String?
    do {
      try RecoveryBootPolicyAuthorization.run(
        authorize: {
          let (status, output) = try FreshCommand.authorized(
            tools.disk.bputil, bputilArguments, username: account.username, password: password,
            log: log)
          if status != 0 {
            throw RecoveryBootPolicyAuthorization.CommandFailure(status: status, output: output)
          }
        },
        isTargetDefault: { isStartup(mounts, tools: tools) },
        selectTarget: {
          previousBoot = bootVolume(tools: tools)
          log(
            "bputil reported a pairing error (17); selecting this installation as the startup volume and retrying once."
          )
          try blessTarget(
            mounts: mounts, username: account.username, password: password, tools: tools,
            log: log)
        },
        restorePrevious: {
          log("bputil still failed; selecting the previous startup volume again.")
          guard restoreBoot(previousBoot, tools: tools, log: log) else {
            throw refuse("The previous startup disk could not be selected again.")
          }
        })
    } catch RecoveryBootPolicyAuthorization.Failure.pairingRetryFailed {
      throw refuse(
        "bputil could not authorize this installation because this Recovery session is not paired with it (pairing 17), even after selecting it as the startup disk. Shut down, hold the power button continuously until Startup Options appears, select this installation, and try again."
      )
    } catch RecoveryBootPolicyAuthorization.Failure.startupNotRestored {
      throw refuse(
        "bputil could not authorize this installation, and the previous startup disk could not be selected again. Before restarting, choose a startup disk in Startup Options, or the Mac will try to start this unfinished installation."
      )
    } catch let failure as RecoveryBootPolicyAuthorization.CommandFailure {
      throw refuse("bputil didn’t accept the owner authorization (status \(failure.status)).")
    }
    let kmutilArguments = config.mode.enrollmentArguments(
      stage1: staged.path, volume: mounts.system.path)
    log("Running kmutil \(kmutilArguments.joined(separator: " ")).")
    let kmutilStatus = try FreshCommand.authorized(
      tools.kmutil, kmutilArguments, username: account.username, password: password, log: log
    ).status
    guard kmutilStatus == 0 else {
      throw refuse("kmutil didn’t enroll the startup software (status \(kmutilStatus)).")
    }
    var receipt: [String: Any] = [
      "schema": 1, "status": "installed", "mode": config.mode.rawValue,
      "stage1SHA256": RecoveryDigest.sha256(object),
      "stage2SHA256": RecoveryDigest.sha256(stage2),
      "stage2Path": config.stage2Path, "recoveryAccountRequired": true,
    ]
    if config.mode == .standard { receipt["nestedVirtualization"] = false }
    if let window = config.mode.executeWindowSize { receipt["executeWindowSize"] = window }
    try writeJSON(receipt, to: receiptURL.path, mode: 0o600)
    // With the receipt saved the installer no longer opens by itself: its
    // marker is kept under the name the Recovery app gives it.
    let marker = mounts.system.appendingPathComponent(".IAPhysicalMedia")
    var markerInfo = stat()
    if lstat(marker.path, &markerInfo) == 0 {
      guard markerInfo.st_mode & S_IFMT == S_IFREG,
        let contents = FileManager.default.contents(atPath: marker.path)
      else { throw refuse("The installer’s autolaunch marker isn’t a regular file.") }
      try FreshWholeDiskInstall.writeDurable(
        contents, to: mounts.system.appendingPathComponent("IAPhysicalMedia-disabled.plist"),
        label: "The disabled autolaunch marker")
      guard unlink(marker.path) == 0 else {
        throw refuse("The installer’s autolaunch marker couldn’t be removed.")
      }
      let directory = open(mounts.system.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
      if directory >= 0 {
        _ = fsync(directory)
        close(directory)
      }
    } else if errno != ENOENT {
      throw refuse("The installer’s autolaunch marker couldn’t be inspected.")
    }
    log("Startup software enrolled and installation receipt recorded.")
  }
}
