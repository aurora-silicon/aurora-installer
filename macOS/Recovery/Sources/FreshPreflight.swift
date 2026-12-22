import Foundation

/// What the stages after the disk stage will be given. The disk stage
/// deletes macOS, which can't be undone from recoveryOS, so it checks all of
/// this first: a Mac left without macOS and without usable inputs for the
/// startup container, payload or enrollment has nothing to start from.
struct FreshLaterStages {
  let startup: FreshStartupRequest
  /// The restore image: a local file or an https://updates.cdn-apple.com/ URL.
  let image: String
  let archiveKey: ((RestoreImageDirectory.Entry, [String: Data]) throws -> Data?)?
  let payload: FreshPayloadRequest
}

enum FreshPreflight {
  /// FAT32 needs at least 65,525 clusters. On 4 KiB sectors the smallest
  /// usable cluster size needs 257 MiB; leave a proportional reserve below
  /// for the reserved sectors and the two FAT tables.
  static let minimumESPBytes: UInt64 = 257 * 1024 * 1024
  private static let espFilesystemReserveDivisor: UInt64 = 128

  private static func refuse(_ message: String) -> FreshWholeDiskRefusal {
    FreshWholeDiskRefusal(message: message)
  }

  private static func requireESPForFAT32(_ bytes: UInt64) throws {
    guard bytes >= minimumESPBytes else {
      throw refuse(
        "The EFI partition (\(bytes) bytes) is too small for FAT32 (needs at least 257 MiB). Nothing was changed."
      )
    }
  }

  private static func path(_ path: String, isOn mount: String) -> Bool {
    let lexical = URL(fileURLWithPath: path).standardizedFileURL.path
    let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
    let mountLexical = URL(fileURLWithPath: mount).standardizedFileURL.path
    let mountResolved = URL(fileURLWithPath: mount).resolvingSymlinksInPath()
      .standardizedFileURL.path
    func inside(_ candidate: String, _ root: String) -> Bool {
      candidate == root || candidate.hasPrefix(root.hasSuffix("/") ? root : root + "/")
    }
    return inside(lexical, mountLexical) || inside(lexical, mountResolved)
      || inside(resolved, mountLexical) || inside(resolved, mountResolved)
  }

  /// Refuses any local input, request, key or tool path on a volume of the
  /// macOS container that would be deleted before it is read.
  private static func refusePathsOnMacOS(
    _ paths: [String], plan: FreshWholeDiskPlan, tools: FreshWholeDiskTools
  ) throws {
    guard let macOS = plan.macOS else { return }
    var mounts = [String]()
    for volume in macOS.volumes {
      let data: Data
      do {
        data = try FreshWholeDiskInstall.run(
          tools.diskutil, ["info", "-plist", volume.uuid], timeout: 30)
      } catch {
        throw refuse(
          "The macOS container’s volume \(volume.name) couldn’t be inspected before removal. Nothing was changed."
        )
      }
      guard let info = try? FreshWholeDiskInstall.plist(data),
        (info["VolumeUUID"] as? String)?.uppercased() == volume.uuid.uppercased()
      else {
        throw refuse(
          "The macOS container’s volume \(volume.name) wasn’t reported correctly before removal. Nothing was changed."
        )
      }
      if let mount = info["MountPoint"] as? String, !mount.isEmpty {
        guard mount.hasPrefix("/") else {
          throw refuse(
            "The macOS container’s volume \(volume.name) reported an invalid mount point. Nothing was changed."
          )
        }
        mounts.append(mount)
      }
    }
    for path in paths where !path.isEmpty {
      for mount in mounts where self.path(path, isOn: mount) {
        throw refuse(
          "The input \(path) is on the macOS container that would be deleted. Move the release files, requests and tools somewhere else first. Nothing was changed."
        )
      }
    }
  }

  private static func jsonBytes(_ object: [String: Any]) throws -> UInt64 {
    guard JSONSerialization.isValidJSONObject(object) else {
      throw refuse("The Recovery configuration isn’t valid JSON. Nothing was changed.")
    }
    do {
      return UInt64(
        try JSONSerialization.data(
          withJSONObject: object,
          options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        ).count)
    } catch {
      throw refuse("The Recovery configuration couldn’t be encoded. Nothing was changed.")
    }
  }

  /// Checks that the restore image, Recovery app and InstallData fit the
  /// planned startup container and that the selected ESP files fit the EFI
  /// partition before macOS is deleted.
  private static func checkCapacity(
    request: FreshWholeDiskRequest, startup: FreshStartupInstall.Preflight,
    payload: FreshPayloadInstall.Preflight, allowCustomBootArguments: Bool
  ) throws {
    let entries = Dictionary(
      uniqueKeysWithValues: payload.directory.entries.map { ($0.name, $0) })
    func memberBytes(_ name: String?) throws -> UInt64 {
      guard let name, let entry = entries[name], !entry.isDirectory, entry.size >= 0 else {
        throw refuse(
          "The payload is missing a file needed for its space check. Nothing was changed.")
      }
      return UInt64(entry.size)
    }
    func sum(_ values: [UInt64], _ what: String) throws -> UInt64 {
      var total: UInt64 = 0
      for value in values {
        let (next, overflow) = total.addingReportingOverflow(value)
        guard !overflow else {
          throw refuse(
            "The \(what) needs more space than this layout provides. Nothing was changed.")
        }
        total = next
      }
      return total
    }
    let plan = payload.plan
    let stage1 = try memberBytes(plan.stage1Member)
    let stage2 = try memberBytes(plan.selectedStage2Member)
    let object = try memberBytes(plan.stage1MachOMember)
    var installData: [String: UInt64] = [
      "raw/aura-raw.bin": stage1,
      "raw/boot.bin": stage2,
      "macho/aura-boot.macho": object,
    ]
    if let secure = plan.secureStage1Member {
      installData["macho/aura-secure-boot.macho"] = try memberBytes(secure)
    }
    for vendor in plan.vendorFiles {
      installData[vendor.path] = UInt64(max(0, vendor.size))
    }
    var manifestFiles = [String: [String: Any]]()
    for (name, bytes) in installData {
      manifestFiles[name] = [
        "bytes": NSNumber(value: bytes), "sha256": String(repeating: "0", count: 64),
      ]
    }
    var manifest: [String: Any] = [
      "schema": 2, "defaultMode": plan.bootMode,
      "modes": [plan.bootMode: ["espPath": plan.stage2Path]],
      "vendorFirmware": installData.keys.filter { $0.hasPrefix("vendorfw/") }.sorted(),
      "files": manifestFiles,
    ]
    if !plan.template.executeWindow { manifest["nestedVirtualization"] = false }
    let manifestBytes = try jsonBytes(manifest)
    let placeholder = "00000000-0000-0000-0000-000000000000"
    let config: [String: Any] = [
      "schema": 2, "volumeName": request.label,
      "systemUUID": placeholder, "groupUUID": placeholder, "prebootUUID": placeholder,
      "espUUID": placeholder, "bootMode": plan.bootMode, "stage2Path": plan.stage2Path,
      "bootstrap": NSNull(), "allowCustomBootArguments": allowCustomBootArguments,
    ]
    let configBytes = try jsonBytes(config)
    let appBytes = try sum(
      try plan.appFiles.map { try memberBytes($0.member) }, "startup container")
    let installDataBytes = try sum(Array(installData.values), "startup container")
    let startupSystemBytes =
      UInt64(FreshStartupSystemFiles.launcher().count)
      + UInt64((try? FreshStartupSystemFiles.marker())?.count ?? 0)
    let startupNeed = try sum(
      [
        startup.plan.stubBytes, appBytes, installDataBytes, startupSystemBytes,
        stage1, object, try memberBytes(plan.icon), manifestBytes, configBytes,
      ], "startup container")
    guard startupNeed <= request.stubBytes else {
      throw refuse(
        "The startup container (\(request.stubBytes) bytes) is too small for the restore image, Recovery app and InstallData (\(startupNeed) bytes). Nothing was changed."
      )
    }
    var espParts = try plan.espFiles.map { try memberBytes($0.member) }
    espParts += plan.vendorFiles.filter { $0.sourcePath != nil }.map {
      UInt64(max(0, $0.size))
    }
    let espNeed = try sum(espParts, "EFI partition")
    try requireESPForFAT32(request.espBytes)
    let espReserve = max(UInt64(1) << 20, request.espBytes / espFilesystemReserveDivisor)
    guard request.espBytes >= espReserve, espNeed <= request.espBytes - espReserve else {
      throw refuse(
        "The EFI partition (\(request.espBytes) bytes) is too small for the ESP payload files (\(espNeed) bytes) and the FAT tables. Nothing was changed."
      )
    }
  }

  /// Reads only. Refuses unless the later stages' requests are for this disk
  /// plan and this Mac, the restore image is the pinned one and its release
  /// key authenticates it, the payload and metadata match their pins and
  /// qualify this board on the system firmware it runs, the payload holds
  /// the boot and root images the disk stage is about to write, and their
  /// sources, the Recovery app and all later files fit the planned layout
  /// without living on the macOS container being deleted.
  static func check(
    request: FreshWholeDiskRequest, boot: FreshWholeDiskImage, root: FreshWholeDiskImage,
    stages: FreshLaterStages, hardware: FreshHardwareIdentity, systemFirmware: String,
    plan: FreshWholeDiskPlan, tools: FreshWholeDiskTools, paths: [String] = []
  ) throws {
    guard stages.startup.wholeDisk == request, stages.payload.wholeDisk == request else {
      throw refuse(
        "The startup-container or payload request plans a different disk layout than this one. Nothing was changed."
      )
    }
    try requireESPForFAT32(request.espBytes)
    for (image, pin, name) in [
      (boot, stages.payload.boot, "boot"), (root, stages.payload.root, "root"),
    ] {
      guard image.size == pin.size, image.sha256.lowercased() == pin.sha256.lowercased() else {
        throw refuse(
          "The payload request pins another \(name) image than this stage writes. Nothing was changed."
        )
      }
    }
    var protectedPaths = paths
    for path in [
      boot.source, root.source, stages.image, stages.payload.payload.source,
      stages.payload.metadata.source,
    ] where !path.isEmpty && !path.hasPrefix("https://") {
      protectedPaths.append(path)
    }
    if let vendor = stages.payload.vendorFirmwareDirectory { protectedPaths.append(vendor) }
    try refusePathsOnMacOS(protectedPaths, plan: plan, tools: tools)
    do {
      try FreshHardware.require(
        hardware, chipID: stages.startup.chipID, boardID: stages.startup.boardID)
      try FreshHardware.require(
        hardware, chipID: stages.payload.chipID,
        deviceIdentifier: stages.payload.deviceIdentifier)
    } catch let refusal as FreshHardwareRefusal {
      throw refuse(refusal.message)
    }
    guard
      hardware.compatible.contains(where: {
        $0.lowercased() == stages.startup.deviceClass.lowercased()
      })
    else {
      throw refuse(
        "The restore identity is for \(stages.startup.deviceClass), but this Mac is \(hardware.compatible.first ?? "unknown"). Nothing was changed."
      )
    }
    guard stages.payload.firmware == systemFirmware else {
      throw refuse(
        "The payload request is for system firmware \(stages.payload.firmware), but this Mac runs \(systemFirmware). Nothing was changed."
      )
    }
    do {
      try FreshWholeDiskInstall.verifyImageSource(boot, role: .boot, tools: tools)
      try FreshWholeDiskInstall.verifyImageSource(root, role: .root, tools: tools)
    } catch let failure as FreshWholeDiskInstallFailure {
      throw refuse(failure.message)
    }
    let startup: FreshStartupInstall.Preflight
    let payload: FreshPayloadInstall.Preflight
    do {
      let source = try FreshRestoreImageSource.open(stages.image)
      startup = try FreshStartupInstall.preflight(
        request: stages.startup, source: source, archiveKey: stages.archiveKey)
      payload = try FreshPayloadInstall.preflight(stages.payload)
    } catch let refusal as FreshStartupRefusal {
      throw refuse(refusal.message)
    } catch let refusal as FreshPayloadRefusal {
      let text = refusal.message
      throw refuse(text.hasSuffix("Nothing was changed.") ? text : text + " Nothing was changed.")
    } catch let refusal as FreshWholeDiskRefusal {
      throw refusal
    } catch let failure as FreshWholeDiskInstallFailure {
      throw refuse(failure.message)
    } catch {
      throw refuse(
        "The later stages’ inputs couldn’t be read (\(error.localizedDescription)). Nothing was changed."
      )
    }
    try checkCapacity(
      request: request, startup: startup, payload: payload,
      allowCustomBootArguments: stages.payload.allowCustomBootArguments)
  }
}
