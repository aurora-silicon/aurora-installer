import Foundation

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
}

struct FreshOwnerRequest: Equatable {
  let wholeDisk: FreshWholeDiskRequest
  let username: String
  let deviceIdentifier: String
  let executeWindow: Bool
  let allowCustomBootArguments: Bool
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
  private static func runCaptured(
    _ path: String, _ arguments: [String], input: Data, inherit: Bool
  ) throws -> FreshCommandResult {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: path)
    process.arguments = arguments
    if inherit {
      process.standardInput = FileHandle.standardInput
      process.standardOutput = FileHandle.standardOutput
      process.standardError = FileHandle.standardError
    } else {
      let inputPipe = Pipe()
      let outputPipe = Pipe()
      process.standardInput = inputPipe
      process.standardOutput = outputPipe
      process.standardError = outputPipe
      try process.run()
      if !input.isEmpty {
        inputPipe.fileHandleForWriting.write(input)
      }
      inputPipe.fileHandleForWriting.closeFile()
      let data = outputPipe.fileHandleForReading.readDataToEndOfFile()
      process.waitUntilExit()
      return FreshCommandResult(status: process.terminationStatus, output: data)
    }
    try process.run()
    process.waitUntilExit()
    return FreshCommandResult(status: process.terminationStatus, output: Data())
  }

  static func captured(_ path: String, _ arguments: [String], input: Data = Data()) throws
    -> FreshCommandResult
  {
    try runCaptured(path, arguments, input: input, inherit: false)
  }

  static func interactive(_ path: String, _ arguments: [String]) throws -> Int32 {
    try runCaptured(path, arguments, input: Data(), inherit: true).status
  }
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
    let result = try FreshCommand.captured(
      tools.dscl, ["-f", database.path, "localonly"] + arguments, input: input)
    let output = String(decoding: result.output, as: UTF8.self)
    guard result.status == 0, !output.contains("DS Error:"), !output.contains("Invalid Path")
    else {
      throw refuse(
        "The target account database couldn’t complete \(arguments.first ?? "a command").")
    }
    return result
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

  private static func createAccount(
    mounts: FreshPayloadMounts, label: String, username: String, password: Data,
    tools: FreshOwnerTools, log: (String) -> Void
  ) throws -> (uid: String, phase: String) {
    let dataRoot = mounts.data
    let systemRoot = mounts.system
    let group = mounts.groupUUID
    let database = dataRoot.appendingPathComponent("private/var/db/dslocal/nodes/Default")
    try directories(database)
    for path in [
      database.deletingLastPathComponent().deletingLastPathComponent(),
      database.deletingLastPathComponent(), database,
      database.appendingPathComponent("users"), database.appendingPathComponent("groups"),
    ] {
      try directories(path)
      guard chmod(path.path, 0o700) == 0,
        geteuid() != 0 || chown(path.path, 0, 0) == 0
      else {
        throw refuse("The target account database can’t be protected.")
      }
    }
    _ = try dscl(database, ["-list", "/Local/Target"], tools: tools)
    let recordPath = database.appendingPathComponent("users/\(username).plist")
    var uid: String
    if FileManager.default.fileExists(atPath: recordPath.path) {
      let current = try readPlistFile(recordPath.path)
      guard let existing = generatedUID(current["generateduid"]) else {
        throw refuse("The target account record has no stable identity.")
      }
      uid = existing
    } else {
      let entry = "/Local/Target/Users/\(username)"
      _ = try dscl(database, ["-create", entry, "UniqueID", "501"], tools: tools)
      let deadline = Date().addingTimeInterval(10)
      var found: String?
      repeat {
        if let current = try? readPlistFile(recordPath.path),
          let value = generatedUID(current["generateduid"])
        {
          found = value
          break
        }
        Thread.sleep(forTimeInterval: 0.1)
      } while Date() < deadline
      guard let value = found else {
        throw refuse("The native account record has no GeneratedUID.")
      }
      uid = value
      for (key, value) in [
        ("PrimaryGroupID", "20"), ("RealName", "Aurora Recovery"),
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
        _ = try dscl(database, ["-merge", groupEntry, "GroupMembers", value], tools: tools)
      }
      _ = try dscl(
        database, ["-create", entry, "AuthenticationAuthority", ";DisabledTags;SecureToken"],
        tools: tools)
      var input = password
      input.append(10)
      _ = try dscl(database, ["-passwd", entry], input: input, tools: tools)
      guard try authenticate(database, username: username, password: password, tools: tools) else {
        throw refuse("The target account password didn’t verify.")
      }
      let authority = try dscl(database, ["-read", entry, "AuthenticationAuthority"], tools: tools)
      if String(decoding: authority.output, as: UTF8.self).contains(";DisabledTags;SecureToken") {
        _ = try dscl(
          database, ["-delete", entry, "AuthenticationAuthority", ";DisabledTags;SecureToken"],
          tools: tools)
      }
    }
    let home = dataRoot.appendingPathComponent("Users/\(username)")
    try directories(home)
    if geteuid() == 0 { _ = chown(home.path, 501, 20) }
    guard try authenticate(database, username: username, password: password, tools: tools) else {
      throw refuse("The target account password doesn’t verify.")
    }
    let current = try readPlistFile(recordPath.path)
    guard generatedUID(current["generateduid"]) == uid else {
      throw refuse("The target account identity changed while creating it.")
    }
    let stateDirectory = dataRoot.appendingPathComponent("private/var/db/omarchy-recovery-account")
    let record: [String: Any] = [
      "schema": 1,
      "target": [
        "volumeName": label,
        "systemUUID": mounts.systemUUID.uppercased(),
        "dataUUID": mounts.dataUUID.uppercased(),
        "groupUUID": group.uppercased(),
        "prebootUUID": mounts.prebootUUID.uppercased(),
      ],
      "username": username, "generatedUID": uid, "phase": "prepared",
      "tokenReconciled": false,
    ]
    try writeJSON(record, to: stateDirectory.appendingPathComponent("state.json").path, mode: 0o600)
    try writeJSON(record, to: systemRoot.appendingPathComponent(pointerPath).path, mode: 0o600)
    log("Prepared the recovery account \(username) on the startup container.")
    return (uid, "prepared")
  }

  private static func publishOwnerMetadata(
    prebootRoot: URL, group: String, username: String, uid: String
  ) throws {
    let db = prebootRoot.appendingPathComponent(group).appendingPathComponent("var/db")
    let adminURL = db.appendingPathComponent("AdminUserRecoveryInfo.plist")
    var ok = false
    if let value = try? readPlistFile(adminURL.path),
      let entry = value[username] as? [String: Any],
      generatedUID(entry["GeneratedUID"])?.uppercased() == uid.uppercased()
    {
      ok = true
    }
    if !ok {
      let entry: [String: Any] = ["GeneratedUID": uid, "RealName": "Aurora Recovery"]
      try writePlist([username: entry], to: adminURL.path, mode: 0o644)
    }
    let allURL = db.appendingPathComponent("AllUsersInfo.plist")
    if !FileManager.default.fileExists(atPath: allURL.path) {
      try writePlist([username: ["GeneratedUID": uid]], to: allURL.path, mode: 0o644)
    }
    let cryptoURL = db.appendingPathComponent("CryptoUserInfo.plist")
    if !FileManager.default.fileExists(atPath: cryptoURL.path) {
      try writePlist([uid: ["ShortName": username]], to: cryptoURL.path, mode: 0o644)
    }
  }

  private static func grantOwnership(
    wholeDisk: FreshWholeDiskRequest, mounts: FreshPayloadMounts, username: String,
    password: Data, tools: FreshOwnerTools, log: (String) -> Void
  ) throws -> Bool {
    let systemInfo = try info(mounts.systemUUID, tools: tools)
    guard let device = systemInfo["DeviceIdentifier"] as? String,
      device.range(of: #"\Adisk[0-9]+s[0-9]+\z"#, options: .regularExpression) != nil
    else { throw refuse("The startup container’s System volume has no partition device.") }
    let devicePath = "/dev/" + device
    let blessArguments: [[String]] = [
      ["--setBoot", "--device", devicePath, "--user", username, "--stdinpass"],
      ["--mount", mounts.system.path, "--setBoot", "--user", username, "--stdinpass"],
    ]
    var lastStatus: Int32 = -1
    var lastOutput = Data()
    for arguments in blessArguments {
      var input = password
      input.append(10)
      let result = try FreshCommand.captured(tools.bless, arguments, input: input)
      lastStatus = result.status
      lastOutput = result.output
      log(
        "bless \(arguments.joined(separator: " ")) exited \(result.status): "
          + String(decoding: result.output, as: UTF8.self).trimmingCharacters(
            in: .whitespacesAndNewlines))
      guard result.status == 0 else { continue }
      let uid = try accountUID(from: mounts, username: username, tools: tools)
      if try hasOwner(uid, dataUUID: mounts.dataUUID, tools: tools) {
        return true
      }
    }
    log(
      "Owner grant wasn’t confirmed (bless status \(lastStatus)): "
        + String(decoding: lastOutput, as: UTF8.self).trimmingCharacters(
          in: .whitespacesAndNewlines))
    return false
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

  private static func selectStartup(
    mounts: FreshPayloadMounts, tools: FreshOwnerTools
  ) throws {
    let selected = try plist(
      FreshWholeDiskInstall.run(tools.bless, ["--getBoot", "--plist"]))
    guard let volume = selected["Boot Volume"] as? String, !volume.isEmpty else {
      throw refuse("bless didn’t report the selected startup volume.")
    }
    let value = try info(volume, tools: tools)
    guard (value["APFSVolumeGroupID"] as? String)?.uppercased() == mounts.groupUUID.uppercased()
    else {
      throw refuse("The startup disk selection isn’t this installation’s volume group.")
    }
  }

  private static func verifyPayloadReady(
    disk: String, request: FreshOwnerRequest, mounts: FreshPayloadMounts, tools: FreshOwnerTools
  ) throws {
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
    guard let configData = FileManager.default.contents(atPath: configPath.path),
      let config = try? JSONSerialization.jsonObject(with: configData) as? [String: Any],
      config["schema"] as? Int == 2,
      config["systemUUID"] as? String == mounts.systemUUID.uppercased(),
      config["groupUUID"] as? String == mounts.groupUUID.uppercased()
    else { throw refuse("The Recovery install configuration doesn’t match this installation.") }
  }

  /// Creates the recovery account and attempts the first ownership grant in
  /// System Recovery. `password` is consumed in memory only.
  static func prepare(
    disk: String, request: FreshOwnerRequest, password: Data,
    tools: FreshOwnerTools = FreshOwnerTools(), owner: uid_t = geteuid(),
    log: (String) -> Void = { _ in }
  ) throws -> FreshOwnerOutcome {
    guard !password.isEmpty, password.count <= 256,
      !password.contains(0), !password.contains(10), !password.contains(13)
    else { throw refuse("Use a nonempty password without line breaks.") }
    guard
      request.username.range(
        of: #"\A[a-z][a-z0-9_-]{0,30}\z"#, options: .regularExpression) != nil,
      !["root", "daemon", "nobody"].contains(request.username)
    else { throw refuse("Use a lowercase recovery username.") }
    let (mounts, state, container, whole) = try FreshPayloadInstall.mountAll(
      disk: disk, wholeDisk: request.wholeDisk, tools: FreshPayloadTools(disk: tools.disk))
    try FreshPayloadInstall.verifyStages(
      whole: whole, container: container, state: state, mounts: mounts,
      request: request.wholeDisk, owner: owner)
    try verifyPayloadReady(disk: disk, request: request, mounts: mounts, tools: tools)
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
    let account = try createAccount(
      mounts: mounts, label: request.wholeDisk.label, username: request.username,
      password: password, tools: tools, log: log)
    var journal = FreshOwnerJournal(
      disk: disk, label: request.wholeDisk.label, username: request.username,
      generatedUID: account.uid, phase: account.phase)
    let journalBytes = try JSONEncoder().encode(journal)
    try FreshWholeDiskInstall.writeDurable(
      journalBytes, to: journalPath, label: "The owner journal")
    if try hasOwner(account.uid, dataUUID: mounts.dataUUID, tools: tools) {
      log("The recovery account is already an APFS volume owner.")
    } else if try hasAnyOwner(mounts.dataUUID, tools: tools) {
      throw refuse(
        "The startup container already has another APFS volume owner; use the existing-owner flow.")
    } else {
      log("Attempting the first ownership handoff for \(request.username).")
      _ = try? FreshWholeDiskInstall.run(
        tools.updatePreboot,
        [
          "apfs", "updatePreboot", mounts.dataUUID, "-od",
          mounts.data.appendingPathComponent(
            "private/var/db/dslocal/nodes/Default"
          ).path,
        ])
      let granted = try grantOwnership(
        wholeDisk: request.wholeDisk, mounts: mounts, username: request.username,
        password: password, tools: tools, log: log)
      guard granted else {
        throw refuse(
          "This Mac has no existing APFS volume owner to authorize the first owner, and bless didn’t create one for the new recovery account. The account and journal were preserved; no startup selection was changed."
        )
      }
    }
    _ = try FreshWholeDiskInstall.run(
      tools.updatePreboot,
      [
        "apfs", "updatePreboot", mounts.dataUUID, "-od",
        mounts.data.appendingPathComponent(
          "private/var/db/dslocal/nodes/Default"
        ).path,
      ])
    try publishOwnerMetadata(
      prebootRoot: mounts.preboot, group: mounts.groupUUID, username: request.username,
      uid: account.uid)
    try selectStartup(mounts: mounts, tools: tools)
    let record: [String: Any] = [
      "schema": 1,
      "target": [
        "volumeName": request.wholeDisk.label,
        "systemUUID": mounts.systemUUID.uppercased(),
        "dataUUID": mounts.dataUUID.uppercased(),
        "groupUUID": mounts.groupUUID.uppercased(),
        "prebootUUID": mounts.prebootUUID.uppercased(),
      ],
      "username": request.username, "generatedUID": account.uid, "phase": "finalized",
      "tokenReconciled": true,
    ]
    try writeJSON(
      record,
      to: mounts.data.appendingPathComponent(
        "private/var/db/omarchy-recovery-account/state.json"
      ).path, mode: 0o600)
    try writeJSON(
      record, to: mounts.system.appendingPathComponent(pointerPath).path, mode: 0o600)
    journal.phase = "finalized"
    try FreshWholeDiskInstall.writeDurable(
      JSONEncoder().encode(journal), to: journalPath, label: "The owner journal")
    log("First owner \(request.username) verified on the startup container.")
    return FreshOwnerOutcome(
      username: request.username, generatedUID: account.uid, ownerVerified: true)
  }

  /// Runs in the new startup container's paired Recovery (1TR). The owner
  /// authenticates bputil and kmutil interactively; passwords are never put
  /// on command lines.
  static func enrollBooted(
    disk: String, request: FreshOwnerRequest, tools: FreshOwnerTools = FreshOwnerTools(),
    owner: uid_t = geteuid(), log: (String) -> Void = { _ in }
  ) throws {
    guard FileManager.default.fileExists(atPath: "/System/Installation/CDIS") else {
      throw refuse(
        "Startup software enrollment must run in this installation’s paired recoveryOS, not macOS or System Recovery."
      )
    }
    let (mounts, state, container, whole) = try FreshPayloadInstall.mountAll(
      disk: disk, wholeDisk: request.wholeDisk, tools: FreshPayloadTools(disk: tools.disk))
    try FreshPayloadInstall.verifyStages(
      whole: whole, container: container, state: state, mounts: mounts,
      request: request.wholeDisk, owner: owner)
    try verifyPayloadReady(disk: disk, request: request, mounts: mounts, tools: tools)
    guard try users(mounts.dataUUID, tools: tools).contains(where: { $0.isOwner }) else {
      throw refuse(
        "The startup container has no APFS volume owner; run aurora-fresh-owner prepare first.")
    }
    let bputilArguments = [
      request.allowCustomBootArguments ? "-nca" : "-nc", "-v", mounts.groupUUID.uppercased(),
    ]
    log("Running bputil \(bputilArguments.joined(separator: " ")).")
    let bputilStatus = try FreshCommand.interactive("/usr/bin/bputil", bputilArguments)
    guard bputilStatus == 0 else {
      throw refuse("bputil didn’t accept the owner authorization (status \(bputilStatus)).")
    }
    let payloadRoot = mounts.system.appendingPathComponent(
      "Aurora/Recovery/InstallData/AuraPayloads")
    let objectURL = payloadRoot.appendingPathComponent("macho/aura-boot.macho")
    guard let object = FileManager.default.contents(atPath: objectURL.path) else {
      throw refuse("The startup payload has no Mach-O Stage 1 object.")
    }
    let stage1Path: String
    if request.executeWindow {
      let expanded = try MachOBootObject.expandExecuteWindow(object)
      let temporary = mounts.system.appendingPathComponent(
        "Aurora/Recovery/State/fresh-stage1.macho")
      try directories(temporary.deletingLastPathComponent())
      try expanded.write(to: temporary)
      stage1Path = temporary.path
    } else {
      stage1Path = objectURL.path
    }
    let kmutilArguments =
      ["configure-boot", "-c", stage1Path, "-v", mounts.system.path]
      + (request.executeWindow ? ["--compress"] : [])
    log("Running kmutil \(kmutilArguments.joined(separator: " ")).")
    let kmutilStatus = try FreshCommand.interactive("/usr/bin/kmutil", kmutilArguments)
    guard kmutilStatus == 0 else {
      throw refuse("kmutil didn’t enroll the startup software (status \(kmutilStatus)).")
    }
    let stage2URL = payloadRoot.appendingPathComponent("raw/boot.bin")
    guard let stage2 = FileManager.default.contents(atPath: stage2URL.path) else {
      throw refuse("The startup payload’s Stage 2 copy is missing.")
    }
    var receipt: [String: Any] = [
      "status": "installed", "mode": request.executeWindow ? "macho" : "macho-standard",
      "stage1SHA256": RecoveryDigest.sha256(object),
      "stage2SHA256": RecoveryDigest.sha256(stage2),
      "stage2Path": request.executeWindow
        ? "m1n1/boot-ctxr.bin" : "m1n1/boot.bin",
    ]
    if request.executeWindow {
      receipt["executeWindowSize"] = ExecuteWindow.size
    }
    let receiptURL = mounts.system.appendingPathComponent("Aurora/Recovery/State/installation.json")
    try writeJSON(receipt, to: receiptURL.path, mode: 0o600)
    log("Startup software enrolled and installation receipt recorded.")
  }
}
