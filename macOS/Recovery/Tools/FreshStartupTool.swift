import Foundation

// aurora-fresh-startup: the startup-container fill stage of a fresh
// whole-disk installation, run as root in recoveryOS after
// aurora-fresh-install finished the disk layout. It makes the container's
// System, Data, Preboot and Recovery volumes in one APFS group, writes the
// pinned restore image's stub files and the owner-independent System files,
// reads every written file back and resumes across a restart of recoveryOS.
//
//   aurora-fresh-startup --request REQUEST.json --journal PATH
//       [--release-key PKCS8_PEM] [--archive-key RAW_KEY] [--dry-run]
//
// REQUEST carries the disk stage's request (disk, stubBytes, espBytes,
// bootBytes, rootMinimumBytes, label), the restore identity (productVersion,
// deviceClass, boardID, chipID, sourceBytes, manifestSHA256, build) and
// image (a local file or https://updates.cdn-apple.com/ URL). The first owner
// is not created here: that stage is blocked until a documented native
// mechanism exists (see aurora-fresh-owner).

@main struct FreshStartupTool {
  static func usage() -> Never {
    FileHandle.standardError.write(
      Data(
        ("usage: aurora-fresh-startup --request REQUEST.json --journal PATH "
          + "[--release-key PEM] [--archive-key PATH] [--dry-run]\n").utf8))
    exit(64)
  }

  static func main() {
    var args = Array(CommandLine.arguments.dropFirst())
    func value(_ flag: String) -> String? {
      guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
      let v = args[i + 1]
      args.removeSubrange(i...i + 1)
      return v
    }
    let dryRun = args.contains("--dry-run")
    args.removeAll { $0 == "--dry-run" }
    let requestPath = value("--request")
    let journalPath = value("--journal")
    let releaseKeyPath = value("--release-key")
    let archiveKeyPath = value("--archive-key")
    #if FRESH_WHOLE_DISK_TEST
      let testTools = value("--test-tools")
    #endif
    guard requestPath != nil, journalPath != nil, args.isEmpty,
      releaseKeyPath == nil || archiveKeyPath == nil,
      let data = FileManager.default.contents(atPath: requestPath!),
      let r = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    else { usage() }
    func number(_ value: Any?) -> UInt64 {
      guard let n = value as? NSNumber, n.int64Value > 0 else { return 0 }
      return n.uint64Value
    }
    func string(_ key: String) -> String? {
      guard let value = r[key] as? String, !value.isEmpty else { return nil }
      return value
    }
    guard let disk = string("disk"), let label = string("label"),
      let version = string("productVersion"), let deviceClass = string("deviceClass"),
      let build = string("build"), let manifest = string("manifestSHA256"),
      let image = string("image"), manifest.count == 64
    else { usage() }
    let request = FreshStartupRequest(
      wholeDisk: FreshWholeDiskRequest(
        stubBytes: number(r["stubBytes"]), espBytes: number(r["espBytes"]),
        bootBytes: number(r["bootBytes"]), rootMinimumBytes: number(r["rootMinimumBytes"]),
        label: label),
      productVersion: version, deviceClass: deviceClass,
      boardID: number(r["boardID"]), chipID: number(r["chipID"]),
      sourceBytes: Int(number(r["sourceBytes"])), manifestSHA256: manifest.lowercased(),
      build: build)
    var releasePEM: Data?
    if let path = releaseKeyPath {
      guard let pem = FileManager.default.contents(atPath: path), pem.count <= 16384 else {
        FileHandle.standardError.write(
          Data("aurora-fresh-startup: can't read the release key \(path)\n".utf8))
        exit(1)
      }
      releasePEM = pem
    }
    var tools = FreshWholeDiskTools()
    #if FRESH_WHOLE_DISK_TEST
      if let dir = testTools {
        tools.diskutil = dir + "/diskutil"
        tools.newfsMSDOS = dir + "/newfs_msdos"
        tools.nvram = dir + "/nvram"
        tools.bputil = dir + "/bputil"
      }
    #endif
    var singleKey: Data?
    if let path = archiveKeyPath {
      guard let key = FileManager.default.contents(atPath: path), key.count == 32 else {
        FileHandle.standardError.write(
          Data("aurora-fresh-startup: \(path) must be a 32-byte archive key\n".utf8))
        exit(1)
      }
      singleKey = key
    }
    func say(_ line: String) { print(line) }
    do {
      let source = try FreshRestoreImageSource.open(image)
      if dryRun {
        try FreshStartupInstall.preview(
          disk: disk, request: request, source: source, tools: tools, log: say)
        exit(0)
      }
      let keyProvider: ((RestoreImageDirectory.Entry, [String: Data]) throws -> Data?) =
        { _, metadata in
          if let singleKey { return singleKey }
          if let releasePEM {
            return try RestoreImageKey.unwrap(metadata, releaseKey: releasePEM)
          }
          let url = try RestoreImageKey.keyURL(metadata)
          let pem = try FreshRestoreImageSource.fetchReleaseKey(url)
          return try RestoreImageKey.unwrap(metadata, releaseKey: pem)
        }
      let outcome = try FreshStartupInstall.install(
        disk: disk, request: request, source: source, archiveKey: keyProvider,
        journalURL: URL(fileURLWithPath: journalPath!), tools: tools, log: say)
      say(
        "Startup container filled: group \(outcome.state.groupUUID ?? "-"), "
          + "\(outcome.files.count) restore-image files and \(outcome.systemFiles.count) System files."
      )
      say("First owner is not created: " + FreshFirstOwner.noMechanismMessage)
    } catch let refusal as FreshStartupRefusal {
      FileHandle.standardError.write(Data(("Refused: " + refusal.message + "\n").utf8))
      exit(2)
    } catch let refusal as FreshWholeDiskRefusal {
      FileHandle.standardError.write(Data(("Refused: " + refusal.message + "\n").utf8))
      exit(2)
    } catch {
      FileHandle.standardError.write(Data(("Failed: " + error.localizedDescription + "\n").utf8))
      exit(1)
    }
  }
}
