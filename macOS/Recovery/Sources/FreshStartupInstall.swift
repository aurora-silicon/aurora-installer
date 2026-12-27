import Foundation

#if canImport(Darwin)
  import Darwin
#else
  import Glibc
#endif

/// Carries out filling a fresh whole-disk installation's startup container
/// from recoveryOS: makes its APFS volumes, mounts them, writes the restore
/// image's stub files and the owner-independent System files, and verifies
/// every receipt before recording completion. The journal lives on the
/// startup container's Data volume as well as at the caller's path, so a
/// restart of recoveryOS resumes without adopting volumes it did not make.
struct FreshStartupOutcome: Equatable {
  let plan: FreshStartupContainerPlan
  let state: FreshStartupContainerState
  let journal: FreshStartupJournal
  let files: [FreshStartupFileReceipt]
  let systemFiles: [FreshStartupFileReceipt]
}

enum FreshStartupInstall {
  static let durableJournalPath = "Aurora/Recovery/State/fresh-startup.json"

  private static func failure(_ message: String) -> FreshWholeDiskInstallFailure {
    FreshWholeDiskInstallFailure(message: message)
  }

  private static func refuse(_ message: String) -> FreshStartupRefusal {
    FreshStartupRefusal(message: message)
  }

  private static func planDigest(
    _ plan: RestoreImageStubPlan, directory: RestoreImageDirectory, pin: FreshStartupPin
  ) -> String {
    let copies = plan.copies.map {
      [
        "member": $0.member, "role": $0.role, "path": $0.path,
        "installerDataName": $0.installerDataName ?? "",
      ] as [String: Any]
    }
    let links = plan.linkTargets.keys.sorted().map {
      ["member": $0, "target": plan.linkTargets[$0]!] as [String: Any]
    }
    let object: [String: Any] = [
      "pin": [
        "sourceBytes": pin.sourceBytes, "manifestSHA256": pin.manifestSHA256,
        "build": pin.build, "productVersion": pin.productVersion,
        "deviceClass": pin.deviceClass, "boardID": pin.boardID, "chipID": pin.chipID,
      ],
      "archiveSize": directory.archiveSize,
      "manifest": RecoveryDigest.sha256(plan.manifest),
      "systemVersion": RecoveryDigest.sha256(plan.systemVersion),
      "stubInfo": RecoveryDigest.sha256(plan.stubInfo),
      "restorePath": plan.restorePath,
      "recovery": [
        plan.recoveryMember.name, String(plan.recoveryMember.size),
        String(plan.recoveryMember.crc32), String(plan.recoveryMember.compressedSize),
        String(plan.recoveryMember.method),
      ],
      "copies": copies, "links": links,
    ]
    let data =
      (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data()
    return RecoveryDigest.sha256(data)
  }

  // MARK: Journal

  private static func save(_ journal: FreshStartupJournal, to url: URL) throws {
    try FreshWholeDiskInstall.writeDurable(
      JSONEncoder().encode(journal), to: url, label: "The startup-container journal")
  }

  private static func load(_ url: URL) throws -> FreshStartupJournal? {
    var info = stat()
    guard lstat(url.path, &info) == 0 else {
      if errno == ENOENT { return nil }
      throw refuse(
        "The startup-container journal at \(url.path) can’t be read. Nothing was changed.")
    }
    guard info.st_mode & S_IFMT == S_IFREG, info.st_size > 0, info.st_size <= 1 << 20 else {
      throw refuse(
        "The startup-container journal at \(url.path) is unreadable. Nothing was changed.")
    }
    let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
    guard descriptor >= 0 else {
      throw refuse(
        "The startup-container journal at \(url.path) is unreadable. Nothing was changed.")
    }
    defer { close(descriptor) }
    var data = Data()
    var buffer = [UInt8](repeating: 0, count: 4096)
    while true {
      let count = read(descriptor, &buffer, buffer.count)
      if count < 0, errno == EINTR { continue }
      guard count >= 0 else {
        throw refuse(
          "The startup-container journal at \(url.path) is unreadable. Nothing was changed.")
      }
      if count == 0 { break }
      data.append(contentsOf: buffer.prefix(count))
      guard data.count <= 1 << 20 else {
        throw refuse(
          "The startup-container journal at \(url.path) is unreadable. Nothing was changed.")
      }
    }
    guard let journal = try? JSONDecoder().decode(FreshStartupJournal.self, from: data) else {
      throw refuse(
        "The startup-container journal at \(url.path) is unreadable. Nothing was changed.")
    }
    return try journal.validated()
  }

  static func save(_ journal: FreshStartupJournal, durable: URL, working: URL) throws {
    try save(journal, to: durable)
    try save(journal, to: working)
  }

  // MARK: Disks and mounts

  private static func volumeInfo(_ uuid: String, tools: FreshWholeDiskTools) throws
    -> [String: Any]
  {
    let info = try FreshWholeDiskInstall.plist(
      FreshWholeDiskInstall.run(tools.diskutil, ["info", "-plist", uuid]))
    guard
      (info["VolumeUUID"] as? String)?.uppercased() == uuid.uppercased()
        || (info["DiskUUID"] as? String)?.uppercased() == uuid.uppercased()
    else { throw failure("diskutil didn’t report the volume \(uuid).") }
    return info
  }

  private static func volumeDevice(_ uuid: String, tools: FreshWholeDiskTools) throws -> String {
    let info = try volumeInfo(uuid, tools: tools)
    guard let device = info["DeviceIdentifier"] as? String,
      device.range(of: #"\Adisk[0-9]+s[0-9]+\z"#, options: .regularExpression) != nil
    else { throw failure("The volume \(uuid) has no partition device.") }
    return device
  }

  private static func mountVolume(
    _ uuid: String, tools: FreshWholeDiskTools, expectedName: String? = nil,
    expectedGroup: String? = nil
  ) throws -> URL {
    var info = try volumeInfo(uuid, tools: tools)
    if let expectedName {
      guard info["VolumeName"] as? String == expectedName else {
        throw refuse("The volume \(uuid) has another name than planned. Nothing was changed.")
      }
    }
    if let expectedGroup {
      guard (info["APFSVolumeGroupID"] as? String)?.uppercased() == expectedGroup.uppercased(),
        (info["VolumeUUID"] as? String)?.uppercased() == uuid.uppercased()
      else {
        throw refuse("The volume \(uuid) isn’t in its planned APFS group. Nothing was changed.")
      }
    }
    if (info["MountPoint"] as? String)?.isEmpty != false {
      _ = try FreshWholeDiskInstall.run(tools.diskutil, ["mount", uuid])
      info = try volumeInfo(uuid, tools: tools)
    }
    guard let mount = info["MountPoint"] as? String, mount.hasPrefix("/"),
      FileManager.default.fileExists(atPath: mount)
    else { throw failure("The volume \(uuid) can’t be mounted.") }
    if info["WritableVolume"] as? Bool == false || info["ReadOnlyVolume"] as? Bool == true {
      throw refuse("The volume \(uuid) is mounted read-only. Nothing was changed.")
    }
    return URL(fileURLWithPath: mount, isDirectory: true)
  }

  private static func verifyDiskJournal(
    _ whole: FreshWholeDiskPlan, container: FreshStartupContainerPlan,
    dataRoot: URL, request: FreshWholeDiskRequest
  ) throws {
    let url = dataRoot.appendingPathComponent(FreshWholeDiskInstall.durableJournalPath)
    guard let bytes = FileManager.default.contents(atPath: url.path),
      let saved = try? JSONDecoder().decode(FreshWholeDiskInstall.Journal.self, from: bytes),
      saved.schema == 1, saved.disk == container.disk,
      saved.rows == FreshWholeDiskInstall.rows(whole),
      saved.created["stub"] == container.partition.uuid,
      ["esp", "boot", "root"].allSatisfy(saved.written.contains),
      saved.imagePins?["boot"] != nil, saved.imagePins?["root"] != nil
    else {
      throw refuse(
        "The disk stage’s journal on the startup container is missing or doesn’t match this installation. Run aurora-fresh-install first. Nothing was changed."
      )
    }
  }

  private static func preflightKeys(
    _ plan: RestoreImageStubPlan, directory: RestoreImageDirectory,
    read: RestoreImageMember.Read,
    provider: (
      (RestoreImageDirectory.Entry, [String: Data]) throws
        -> Data?
    )?
  ) throws -> [String: Data] {
    var keys = [String: Data]()
    func requireKey(_ entry: RestoreImageDirectory.Entry) throws {
      guard keys[entry.name] == nil else { return }
      guard try directory.isAppleEncryptedArchive(entry, read: read) else { return }
      let prefix = try directory.appleEncryptedPrefix(entry, read: read)
      let metadata = try RestoreImageKey.metadata(prefix)
      guard let key = try provider?(entry, metadata) else {
        throw refuse(
          "The release key is needed to decode \(entry.name) from the restore image. Nothing was changed."
        )
      }
      guard key.count == 32 else {
        throw refuse("The release key for \(entry.name) isn’t 32 bytes. Nothing was changed.")
      }
      do { try RestoreImageKey.authenticateRoot(prefix, archiveKey: key) } catch {
        throw refuse(
          "The release key doesn’t authenticate \(entry.name). Nothing was changed.")
      }
      keys[entry.name] = key
    }
    for copy in plan.copies
    where plan.linkTargets[copy.member] == nil && plan.isTopLevelRestore(copy) {
      guard let entry = directory.entries.first(where: { $0.name == copy.member }) else {
        throw refuse("The restore plan names a member the image doesn’t hold.")
      }
      try requireKey(entry)
    }
    try requireKey(plan.recoveryMember)
    return keys
  }

  private static func receipts(_ installed: [RestoreImageStubFiles.Installed])
    -> [FreshStartupFileReceipt]
  {
    installed.map {
      FreshStartupFileReceipt(
        role: $0.role, path: $0.path, installerDataName: $0.installerDataName,
        bytes: $0.identity.bytes, sha256: $0.identity.sha256, linkTarget: $0.linkTarget)
    }
  }

  /// Prints the startup-container state and restored plan without mounting or
  /// changing anything.
  static func preview(
    disk: String, request: FreshStartupRequest, source: FreshRestoreImageSource,
    tools: FreshWholeDiskTools = FreshWholeDiskTools(), log: (String) -> Void = { _ in }
  ) throws {
    let directory = try RestoreImageDirectory.read(archiveSize: source.size, read: source.read)
    let restorePlan = try RestoreImageStubPlan(
      directory: directory, read: source.read, productVersion: request.productVersion,
      deviceClass: request.deviceClass, boardID: request.boardID, chipID: request.chipID,
      pin: RestoreImageStubPlan.Pin(
        sourceBytes: request.sourceBytes, manifestSHA256: request.manifestSHA256,
        build: request.build), sha256: RecoveryDigest.sha256)
    let layout = try FreshWholeDiskInstall.read(disk, tools: tools)
    let whole = try FreshWholeDisk.plan(
      layout, request: request.wholeDisk, stubCheckedByJournal: true)
    guard
      try FreshWholeDisk.next(whole, now: layout, stubCheckedByJournal: true)
        == .laidOut
    else {
      throw refuse(
        "The disk stage isn’t finished yet; run aurora-fresh-install first. Nothing was changed.")
    }
    let container = try FreshStartupContainer.plan(
      whole, layout: layout, request: request.wholeDisk)
    let state = try FreshStartupContainer.classify(container, layout: layout)
    log(FreshWholeDisk.describe(whole))
    log(
      "Startup container: \(container.partition.identifier) (partition \(container.partition.uuid))."
    )
    log(FreshStartupContainer.describe(state))
    log(
      "Restore image plan: \(restorePlan.copies.count) copied files, \(restorePlan.linkTargets.count) links, "
        + "Recovery image \(restorePlan.recoveryMember.name) (\(restorePlan.recoveryMember.size) bytes)."
    )
    log("Dry run: nothing was changed.")
  }

  struct Preflight {
    let directory: RestoreImageDirectory
    let plan: RestoreImageStubPlan
    let digest: String
    let keys: [String: Data]
  }

  /// Checks, without changing anything, that the restore image is the pinned
  /// one for this release and Mac and that every encrypted member this stage
  /// reads has a release key that authenticates it.
  static func preflight(
    request: FreshStartupRequest, source: FreshRestoreImageSource,
    archiveKey: ((RestoreImageDirectory.Entry, [String: Data]) throws -> Data?)?
  ) throws -> Preflight {
    let directory: RestoreImageDirectory
    let restorePlan: RestoreImageStubPlan
    do {
      directory = try RestoreImageDirectory.read(archiveSize: source.size, read: source.read)
      restorePlan = try RestoreImageStubPlan(
        directory: directory, read: source.read,
        productVersion: request.productVersion, deviceClass: request.deviceClass,
        boardID: request.boardID, chipID: request.chipID,
        pin: RestoreImageStubPlan.Pin(
          sourceBytes: request.sourceBytes, manifestSHA256: request.manifestSHA256,
          build: request.build),
        sha256: RecoveryDigest.sha256)
    } catch let error as RestoreImageStubPlan.Failure {
      throw refuse(
        "The restore image doesn’t match this release or Mac (\(error)). Nothing was changed.")
    } catch let error as RestoreImageDirectory.Failure {
      throw refuse(
        "The restore image isn’t the expected restore image (\(error)). Nothing was changed.")
    } catch {
      throw refuse(
        "The restore image couldn’t be read (\(error.localizedDescription)). Nothing was changed.")
    }
    let digest = planDigest(restorePlan, directory: directory, pin: request.pin)
    let keys: [String: Data]
    do {
      keys = try preflightKeys(
        restorePlan, directory: directory, read: source.read, provider: archiveKey)
    } catch let refusal as FreshStartupRefusal {
      throw refusal
    } catch {
      throw refuse(
        "The release key couldn’t be read for the restore image (\(error)). Nothing was changed.")
    }
    return Preflight(directory: directory, plan: restorePlan, digest: digest, keys: keys)
  }

  /// The archive key for a restore-image member: a given key, one unwrapped
  /// with a given release key, or with the release key Apple serves for it.
  static func keyProvider(archiveKey: Data?, releaseKey: Data?)
    -> (RestoreImageDirectory.Entry, [String: Data]) throws -> Data?
  {
    { _, metadata in
      if let archiveKey { return archiveKey }
      if let releaseKey { return try RestoreImageKey.unwrap(metadata, releaseKey: releaseKey) }
      let url = try RestoreImageKey.keyURL(metadata)
      let pem = try FreshRestoreImageSource.fetchReleaseKey(url)
      return try RestoreImageKey.unwrap(metadata, releaseKey: pem)
    }
  }

  /// Runs the startup-container fill stage after `FreshWholeDiskInstall`
  /// completed its disk stage. The restore plan is checked against the pin
  /// before any volume is changed. Every volume step is journaled, checked
  /// against a fresh disk reading and resumed only from its own exact result.
  static func install(
    disk: String, request: FreshStartupRequest, source: FreshRestoreImageSource,
    archiveKey: ((RestoreImageDirectory.Entry, [String: Data]) throws -> Data?)? = nil,
    journalURL: URL, tools: FreshWholeDiskTools = FreshWholeDiskTools(),
    owner: uid_t = geteuid(), chunkBytes: Int = RestoreImageDirectory.streamChunk,
    log: (String) -> Void = { _ in }
  ) throws -> FreshStartupOutcome {
    if let refusal = FreshWholeDisk.mutationRefusal { throw refusal }
    let checked = try preflight(request: request, source: source, archiveKey: archiveKey)
    let (directory, restorePlan, digest, keys) = (
      checked.directory, checked.plan, checked.digest, checked.keys
    )

    var layout = try FreshWholeDiskInstall.read(disk, tools: tools)
    let whole = try FreshWholeDisk.plan(
      layout, request: request.wholeDisk, stubCheckedByJournal: true)
    guard
      try FreshWholeDisk.next(whole, now: layout, stubCheckedByJournal: true)
        == .laidOut
    else {
      throw refuse(
        "The disk stage isn’t finished yet; run aurora-fresh-install first. Nothing was changed.")
    }
    let containerPlan = try FreshStartupContainer.plan(
      whole, layout: layout, request: request.wholeDisk)
    var state = try FreshStartupContainer.classify(containerPlan, layout: layout)
    let dataUUID = state.volumes["Data"]!
    var dataRoot = try mountVolume(dataUUID, tools: tools)
    var durableURL = dataRoot.appendingPathComponent(durableJournalPath)
    let workingSaved = try load(journalURL)
    let durableSaved = try load(durableURL)
    try verifyDiskJournal(
      whole, container: containerPlan, dataRoot: dataRoot, request: request.wholeDisk)

    var journal: FreshStartupJournal
    if let saved = durableSaved ?? (state.phase == 0 ? workingSaved : nil) {
      guard saved.disk == disk, saved.stubPartitionUUID == containerPlan.partition.uuid,
        saved.containerUUID == containerPlan.containerUUID, saved.label == request.wholeDisk.label,
        saved.pin == request.pin, saved.planDigest == digest
      else {
        throw refuse(
          "The startup-container journal belongs to another plan, release or disk. Nothing was changed."
        )
      }
      journal = saved
      log("Resuming startup-container fill from its journal at \(durableURL.path).")
    } else {
      guard state.phase == 0 else {
        throw refuse(
          "The startup container has volumes but no journal on its Data volume. Nothing was changed."
        )
      }
      journal = FreshStartupJournal(
        disk: disk, stubPartitionUUID: containerPlan.partition.uuid,
        containerUUID: containerPlan.containerUUID, label: request.wholeDisk.label,
        pin: request.pin, planDigest: digest,
        volumes: ["Data": dataUUID])
      try save(journal, durable: durableURL, working: journalURL)
    }
    state = try FreshStartupContainer.reconcile(
      &journal, plan: containerPlan, layout: layout)
    log(FreshStartupContainer.describe(state))
    try save(journal, durable: durableURL, working: journalURL)

    while state.phase < 5 {
      let step = FreshStartupContainer.next(state)
      guard let intent = step.intent else { break }
      let before = state.phase
      if case .addSystem = step {
        // `diskutil rename` leaves Data mounted under its first name, the one
        // the System volume takes. Data is remounted under its own name
        // first, so both volumes are where a restart mounts them and links
        // between them stay valid.
        let data = state.volumes["Data"]!
        if (try? FreshWholeDiskInstall.run(tools.diskutil, ["unmount", data])) == nil {
          log("The Data volume couldn’t be remounted under its new name; continuing.")
        }
        dataRoot = try mountVolume(
          data, tools: tools, expectedName: request.wholeDisk.label + " - Data")
        durableURL = dataRoot.appendingPathComponent(durableJournalPath)
      }
      journal.intent = intent
      try save(journal, durable: durableURL, working: journalURL)
      let arguments = try FreshStartupContainer.command(
        step, plan: containerPlan, containerReference: state.containerReference,
        volumeDevice: { uuid in try volumeDevice(uuid, tools: tools) })
      log("Startup container: diskutil \(arguments.joined(separator: " "))")
      _ = try FreshWholeDiskInstall.run(tools.diskutil, arguments)
      layout = try FreshWholeDiskInstall.read(disk, tools: tools)
      _ = try FreshWholeDisk.verifyLaidOut(
        whole, after: layout, stubCheckedByJournal: true)
      state = try FreshStartupContainer.reconcile(
        &journal, plan: containerPlan, layout: layout)
      guard state.phase == before + 1 else {
        throw failure("diskutil reported success but the startup container didn’t change.")
      }
      let dataName =
        state.phase == 1 ? request.wholeDisk.label : request.wholeDisk.label + " - Data"
      dataRoot = try mountVolume(
        state.volumes["Data"]!, tools: tools, expectedName: dataName,
        expectedGroup: state.phase >= 3 ? state.groupUUID : nil)
      durableURL = dataRoot.appendingPathComponent(durableJournalPath)
      try save(journal, durable: durableURL, working: journalURL)
      log(FreshStartupContainer.describe(state))
    }
    guard state.phase == 5, let group = state.groupUUID else {
      throw failure("The startup container isn’t complete after its volume steps.")
    }

    let roots = [
      "System": try mountVolume(
        state.volumes["System"]!, tools: tools, expectedName: request.wholeDisk.label,
        expectedGroup: group),
      "Preboot": try mountVolume(
        state.volumes["Preboot"]!, tools: tools, expectedName: "Preboot"),
      "Recovery": try mountVolume(
        state.volumes["Recovery"]!, tools: tools, expectedName: "Recovery"),
    ]
    if let files = journal.files {
      try FreshStartupReceipts.verify(
        files, roots: roots, owner: owner, group: group)
    }
    if let systemFiles = journal.systemFiles {
      try FreshStartupReceipts.verify(
        systemFiles, roots: roots, owner: owner, group: group)
    }

    if journal.complete, let files = journal.files, let systemFiles = journal.systemFiles {
      return FreshStartupOutcome(
        plan: containerPlan, state: state, journal: journal, files: files,
        systemFiles: systemFiles)
    }

    log("Writing the restore image’s stub files into the startup container.")
    let written: RestoreImageStubFiles
    do {
      written = try RestoreImageStubFiles(
        plan: restorePlan, directory: directory, read: source.read, roots: roots, group: group,
        owner: owner, chunkBytes: chunkBytes,
        archiveKey: { entry, _ in
          guard let key = keys[entry.name] else {
            throw RestoreImageStubFiles.Failure.changedFile
          }
          return key
        })
    } catch {
      throw refuse(
        "Writing the restore image’s files stopped: \(error). Nothing more was written.")
    }
    guard written.pending.isEmpty else {
      throw refuse(
        "The restore image still has undecoded files after this pass. Nothing more was written.")
    }
    let fileReceipts = receipts(written.installed)
    try FreshStartupReceipts.verify(fileReceipts, roots: roots, owner: owner, group: group)

    let completion = try FreshStartupSystemFiles.write(
      plan: restorePlan, roots: roots, group: group, owner: owner)
    try FreshStartupReceipts.verify(
      completion, roots: roots, owner: owner, group: group)

    journal.files = fileReceipts
    journal.systemFiles = completion
    journal.complete = true
    journal.intent = nil
    try save(journal, durable: durableURL, working: journalURL)
    log(
      "Startup container filled: \(fileReceipts.count) restore-image files and "
        + "\(completion.count) System files, all verified.")
    return FreshStartupOutcome(
      plan: containerPlan, state: state, journal: journal, files: fileReceipts,
      systemFiles: completion)
  }
}
