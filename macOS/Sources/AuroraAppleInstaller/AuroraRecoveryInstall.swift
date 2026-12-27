#if os(macOS)
  import Darwin
  import Foundation
  import RecoveryAccountCore

  public struct AuroraRecoveryChoice: Identifiable, Sendable {
    public var id: String { source.group }
    public let name: String
    let source: AuroraRecoverySource
    let system: String
    let data: String
    let preboot: String
    let version: String

    func checked(_ snapshot: RemovalSnapshot) throws {
      guard snapshot.macOSContainerUUID == source.container.uuid,
        snapshot.macOSStoreUUID == source.partition.uuid,
        let part = snapshot.partitions.first(where: { $0.uuid == source.partition.uuid }),
        part.identifier == source.partition.identifier, part.offset == source.partition.offset,
        part.type == "Apple_APFS",
        let group = snapshot.containers.first(where: { $0.uuid == source.container.uuid }),
        group.storeUUID == part.uuid,
        group.volumes.contains(where: {
          $0.identifier == system && $0.uuid == source.system.uuid && $0.group == id
            && $0.roles == ["System"]
        }),
        group.volumes.contains(where: {
          $0.identifier == data && $0.uuid == source.data.uuid && $0.group == id
            && $0.roles == ["Data"]
        }),
        group.volumes.contains(where: {
          $0.identifier == preboot && $0.uuid == source.preboot.uuid && $0.roles == ["Preboot"]
        })
      else { throw AuroraRecoveryError.changed }
    }

    func info(_ device: String, uuid: String) throws -> [String: Any] {
      let result = try AuroraRecoveryInstall.query(["info", "-plist", device])
      guard result["DeviceIdentifier"] as? String == device, result["Internal"] as? Bool == true,
        (result["VolumeUUID"] as? String)?.uppercased() == uuid,
        (result["APFSVolumeGroupID"] as? String)?.uppercased() == id,
        result["APFSContainerReference"] as? String == source.container.reference,
        let stores = result["APFSPhysicalStores"] as? [[String: Any]], stores.count == 1,
        stores[0]["APFSPhysicalStore"] as? String == source.partition.identifier
      else { throw AuroraRecoveryError.changed }
      return result
    }

    static func dataMountPoint(_ volume: [String: Any]) throws -> String {
      guard let path = volume["MountPoint"] as? String, path.hasPrefix("/Volumes/"),
        volume["Locked"] as? Bool != true
      else { throw AuroraRecoveryError.locked }
      guard volume["WritableVolume"] as? Bool == true || volume["ReadOnlyVolume"] as? Bool == false
      else { throw AuroraRecoveryError.storage }
      return path
    }

    // Walk from the verified Data mount by descriptor. Never accept a user-controlled
    // link in place of the desktop helper's journal or a writable parent.
    func workspace(create: Bool) throws -> URL {
      let path = try Self.dataMountPoint(info(data, uuid: source.data.uuid))
      var url = URL(fileURLWithPath: path, isDirectory: true)
      guard url.resolvingSymlinksInPath().path == path,
        url.deletingLastPathComponent().path == "/Volumes"
      else { throw AuroraRecoveryError.storage }
      let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
      var fd = open(path, flags)
      guard fd >= 0 else { throw AuroraRecoveryError.storage }
      defer { close(fd) }
      try NativeHandoffFileTree.verifyVolumeRoot(fd, url: url, device: data)
      var root = stat()
      guard fstat(fd, &root) == 0, root.st_uid == 0, root.st_mode & 0o002 == 0
      else { throw AuroraRecoveryError.storage }
      for name in [
        "private", "var", "db", InstallerProductIdentity.appIdentifier, "RecoveryWorkspace",
      ] {
        let own = name == InstallerProductIdentity.appIdentifier || name == "RecoveryWorkspace"
        if create && own && mkdirat(fd, name, 0o700) != 0 && errno != EEXIST {
          throw AuroraRecoveryError.storage
        }
        let next = openat(fd, name, flags)
        guard next >= 0 else { throw AuroraRecoveryError.storage }
        close(fd)
        fd = next
        var item = stat()
        guard fstat(fd, &item) == 0, item.st_dev == root.st_dev, item.st_uid == 0,
          item.st_mode & (own ? 0o077 : 0o022) == 0
        else { throw AuroraRecoveryError.storage }
        url.appendPathComponent(name, isDirectory: true)
      }
      return url.deletingLastPathComponent()
    }
  }

  public enum AuroraRecoveryInstall {
    public static let isActive: Bool = {
      #if AURORA_RECOVERY_INSTALL
        FileManager.default.fileExists(atPath: "/System/Installation/CDIS")
      #else
        false
      #endif
    }()

    private static let lock = NSLock()
    nonisolated(unsafe) private static var current: AuroraRecoverySession?
    static var session: AuroraRecoverySession? { lock.withLock { current } }
    static func requireSession() throws -> AuroraRecoverySession {
      guard isActive, let session else { throw AuroraRecoveryError.unavailable }
      return session
    }
    public static var isBusy: Bool { session?.server.work.isIdle == false }
    public static var isReady: Bool { session != nil }
    public static var workingDirectory: URL? { session?.directory }
    public static var applicationSupport: URL? {
      workingDirectory?.appendingPathComponent("RecoveryWorkspace", isDirectory: true)
    }
    static var system: String { isActive ? session?.choice.system ?? "" : "/" }
    static var signingEnvironment: [String: String] {
      isActive ? session?.environment ?? [:] : ProcessInfo.processInfo.environment
    }

    static func query(_ arguments: [String]) throws -> [String: Any] {
      guard
        let info = try PropertyListSerialization.propertyList(
          from: NativeInspectionCommands.run(arguments), format: nil) as? [String: Any]
      else { throw AuroraRecoveryError.changed }
      return info
    }

    public static func choices() throws -> (available: [AuroraRecoveryChoice], skipped: Int) {
      guard isActive, geteuid() == 0 else { throw AuroraRecoveryError.unavailable }
      let inventory = try? query(["apfs", "list", "-plist"])
      return try choices(in: inventory, inspecting: inspect)
    }

    static func choices(
      in inventory: [String: Any]?, inspecting inspect: (String) throws -> AuroraRecoveryChoice
    ) throws -> (available: [AuroraRecoveryChoice], skipped: Int) {
      guard let containers = inventory?["Containers"] as? [[String: Any]]
      else { throw AuroraRecoveryError.diskList }
      let lists = containers.compactMap { $0["Volumes"] as? [[String: Any]] }
      let systems = lists.joined().filter { $0["Roles"] as? [String] == ["System"] }
      let candidates = systems.compactMap { $0["DeviceIdentifier"] as? String }
      guard systems.count <= 64, Set(candidates).count == candidates.count else {
        throw AuroraRecoveryError.diskList
      }
      let results = candidates.compactMap { try? inspect($0) }
      guard Set(results.map(\.id)).count == results.count else {
        throw AuroraRecoveryError.diskList
      }
      // An unreadable list, installer media or a Mac with only Aurora
      // startup volumes can all leave the chooser empty. None proves a lock.
      if results.isEmpty {
        guard lists.count == containers.count, candidates.count == systems.count,
          lists.joined().allSatisfy({ $0["Roles"] is [String] })
        else { throw AuroraRecoveryError.diskList }
        throw AuroraRecoveryError.noSource
      }
      return (results, systems.count - results.count)
    }

    private static func inspect(_ system: String) throws -> AuroraRecoveryChoice {
      guard NativeInspectionCommands.identifier(system),
        let ref = try query(["info", "-plist", system])["APFSContainerReference"] as? String,
        NativeInspectionCommands.identifier(ref)
      else { throw AuroraRecoveryError.changed }
      let disks = MacRemovalDiskOperator()
      let snapshot = try disks.readSnapshot(maximumPartitions: 4096, system: system)
      guard
        let container = snapshot.containers.first(where: { $0.uuid == snapshot.macOSContainerUUID }
        ),
        let part = snapshot.partitions.first(where: { $0.uuid == snapshot.macOSStoreUUID }),
        let source = AuroraRecoverySource(container.fresh(reference: ref), on: part.fresh),
        let data = container.volumes.first(where: { $0.uuid == source.data.uuid }),
        let preboot = container.volumes.first(where: { $0.uuid == source.preboot.uuid }),
        NativeInspectionCommands.identifier(data.identifier),
        NativeInspectionCommands.identifier(preboot.identifier)
      else { throw AuroraRecoveryError.changed }
      let version: String = try disks.withVolume(
        system, uuid: source.system.uuid,
        belongs: {
          $0["APFSContainerReference"] as? String == ref
            && ($0["APFSVolumeGroupID"] as? String)?.uppercased() == source.group
        },
        read: { tree in
          guard try tree.exists("Library"), try !tree.exists("Finish Installation.app"),
            try !tree.exists(".IAPhysicalMedia"),
            let bytes = try tree.read(
              ["System", "Library", "CoreServices", "SystemVersion.plist"], limit: 65536),
            let plist = try PropertyListSerialization.propertyList(from: bytes, format: nil)
              as? [String: Any],
            let version = plist["ProductVersion"] as? String,
            version.range(of: #"^[0-9]+(\.[0-9]+){0,2}$"#, options: .regularExpression) != nil
          else { throw AuroraRecoveryError.changed }
          return version
        })
      let result = AuroraRecoveryChoice(
        name: "\(source.system.name) · macOS \(version) (\(part.identifier))",
        source: source, system: system, data: data.identifier, preboot: preboot.identifier,
        version: version)
      try result.checked(snapshot)
      _ = try result.info(system, uuid: source.system.uuid)
      return result
    }

    public static func select(_ choice: AuroraRecoveryChoice) throws {
      guard isActive, geteuid() == 0, !isReady else { throw AuroraRecoveryError.unavailable }
      let fresh = try inspect(choice.system)
      guard choice.source == fresh.source, choice.data == fresh.data,
        choice.preboot == fresh.preboot,
        choice.version == fresh.version
      else { throw AuroraRecoveryError.changed }
      let environment: [String: String]
      do {
        let helper = SessionHelperLauncher.bundledHelperURL()
        let release = try InstallerReleaseConfigurationLocator().loadFromMainBundle()
        try NativeRecoveryTemplate.verify(helper, requirement: release.helperCodeSigningRequirement)
        guard let embedded = try SessionHelperLauncher.embeddedLaunchdJob(at: helper.path),
          let env = try SessionHelperLauncher.job(
            embedded: embedded,
            label: InstallerProductIdentity.helperIdentifier, program: helper.path)[
              "EnvironmentVariables"] as? [String: String],
          let client = env[InstallerProductIdentity.clientRequirementEnvironmentVariable],
          RestoreImageHelper.teamIdentifier(inClientRequirement: client) == "B55DTZ6VSU",
          RestoreImageHelper.requirement(environment: env) != nil,
          NativeRecoveryTemplate.requirement(environment: env) != nil
        else { throw AuroraRecoveryError.trust }
        try NativeRecoveryTemplate.verify(Bundle.main.bundleURL, requirement: client)
        environment = env
      } catch { throw AuroraRecoveryError.trust }
      // The running Recovery image may be older than the system firmware.
      // Qualify the target stub against the board and SFR before creating
      // a workspace, even when the current Recovery has all the UI services.
      do {
        let hardware = try NativeInspectionHardware.live(selected: fresh)
        let device = try AppleSiliconHostInspector().inspectIdentity().deviceIdentifier
        try FreshHardware.require(FreshHardware.live(), deviceIdentifier: device)
        _ = try NativeFirmwareSelection.chooseQualifiedDefault(
          deviceIdentifier: device,
          facts: .init(deviceIdentifier: device, hardware: hardware), policy: .sealed())
      } catch { throw AuroraRecoveryError.firmware }
      try AuroraRecoveryTerminal.detach()
      let session = try AuroraRecoverySession(
        choice: fresh, directory: fresh.workspace(create: true), environment: environment)
      // Do not attach an unreadable registry to the window. It holds the work
      // lock indefinitely, so the user could neither continue nor quit.
      guard session.server.jobs.hasReadableJobHistory else { throw AuroraRecoveryError.jobHistory }
      try lock.withLock {
        guard current == nil else { throw AuroraRecoveryError.unavailable }
        RestoreImageCacheHousekeeping.run(in: session.directory)
        session.server.jobs.removeOrphanedRecoveryImports()
        session.server.removeOrphanedRecoveryStaging()
        current = session
      }
    }
  }

  extension RemovalPartition {
    var fresh: WholeDiskPartition {
      .init(identifier: identifier, uuid: uuid, type: type, offset: offset, size: size)
    }
  }
  extension RemovalContainer {
    func fresh(reference: String) -> WholeDiskContainer {
      .init(
        uuid: uuid, reference: reference, storeUUID: storeUUID,
        volumes: volumes.map {
          .init(uuid: $0.uuid, name: $0.name, roles: $0.roles, group: $0.group)
        })
    }
  }
#endif
