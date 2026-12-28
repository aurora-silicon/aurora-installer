import Foundation

#if canImport(Darwin)
  import Darwin
#else
  import Glibc
#endif

// The normal build must refuse to delete macOS while the Remove macOS gate is
// off (#423), before it creates a journal or runs any partition command.
// Disk-image tests opt in with FRESH_WHOLE_DISK_TEST instead.
@main struct Check {
  static let sector: UInt64 = 4096
  static let isc = WholeDiskPartition(
    identifier: "disk0s1", uuid: "A4F8108B-5947-4704-8443-270DA7A387F6", type: "Apple_APFS_ISC",
    offset: 6 * sector, size: 128_000 * sector)
  static let macOSPart = WholeDiskPartition(
    identifier: "disk0s2", uuid: "BC0BE725-522A-482A-A65E-2920C3DCF8D8", type: "Apple_APFS",
    offset: 128_006 * sector, size: 59_840_624 * sector)
  static let sfr = WholeDiskPartition(
    identifier: "disk0s3", uuid: "BDEC1911-82EA-4D1E-BD69-BE51B7920694",
    type: "Apple_APFS_Recovery", offset: 59_968_630 * sector, size: 1_310_709 * sector)
  static let macGroup = "1C4CD44A-0C57-46F1-A834-58808BFF3A68"
  static let diskSize: UInt64 = 251_000_193_024
  static let request = FreshWholeDiskRequest(
    stubBytes: 5_999_951_872, espBytes: 524_288_000, bootBytes: 2_147_483_648,
    rootMinimumBytes: 34_359_738_368, label: "Aurora")

  static func vol(_ uuid: String, _ name: String, _ role: String, _ group: String? = nil)
    -> WholeDiskVolume
  {
    WholeDiskVolume(uuid: uuid, name: name, roles: [role], group: group)
  }

  static let macOS = WholeDiskContainer(
    uuid: "22222222-2222-4222-8222-222222222222", reference: "disk3", storeUUID: macOSPart.uuid,
    volumes: [
      vol("289201F6-2691-4B71-8CB2-42C376C6986D", "Macintosh HD", "System", macGroup),
      vol(macGroup, "Data", "Data", macGroup),
      vol("B383A990-6E71-458A-880B-A18AA4CBD078", "Preboot", "Preboot"),
      vol("515CA90E-4695-49FD-A254-4EDA5A16FD34", "Recovery", "Recovery"),
      vol("F19BDFD6-EA36-4F24-A96E-083159C0319B", "Update", "Update"),
      vol("95FEA450-5D7B-480E-B582-09BDC69F8122", "VM", "VM"),
    ])
  static let iscContainer = WholeDiskContainer(
    uuid: "11111111-1111-4111-8111-111111111111", reference: "disk1", storeUUID: isc.uuid,
    volumes: [vol("08393B35-B9B9-4FC3-94C6-3D41B0F3F82C", "iSCPreboot", "Preboot")])
  static let sfrContainer = WholeDiskContainer(
    uuid: "44444444-4444-4444-8444-444444444444", reference: "disk2", storeUUID: sfr.uuid,
    volumes: [vol("BEDC4AAE-2A98-4FD1-A663-55A8C9DD4321", "Recovery", "Recovery")])

  static func main() throws {
    if CommandLine.arguments.dropFirst().first == "--grandchild-hold" {
      let noisy = CommandLine.arguments.dropFirst(2).first == "noisy"
      // Keep only stdin/stdout/stderr open so the pipe-drain check isolates
      // stdout/stderr inheritance on both macOS (kqueue) and Linux (where
      // Foundation.Process uses an internal socketpair).
      for fd in Int32(3)..<Int32(256) {
        _ = close(fd)
      }
      if noisy {
        let outByte: [UInt8] = [UInt8(ascii: "x")]
        let errByte: [UInt8] = [UInt8(ascii: "y")]
        while true {
          _ = outByte.withUnsafeBytes { write(STDOUT_FILENO, $0.baseAddress!, 1) }
          _ = errByte.withUnsafeBytes { write(STDERR_FILENO, $0.baseAddress!, 1) }
          usleep(20_000)
        }
      } else {
        sleep(60)
      }
      return
    }
    if CommandLine.arguments.dropFirst().first == "--emit-large" {
      let outChunk = [UInt8](repeating: UInt8(ascii: "a"), count: 16_384)
      let errChunk = [UInt8](repeating: UInt8(ascii: "b"), count: 8_192)
      for _ in 0..<16 {
        _ = outChunk.withUnsafeBytes { write(STDOUT_FILENO, $0.baseAddress!, $0.count) }
        _ = errChunk.withUnsafeBytes { write(STDERR_FILENO, $0.baseAddress!, $0.count) }
      }
      return
    }

    let layout = WholeDiskLayout(
      disk: "disk0", diskSize: diskSize,
      partitions: [isc, macOSPart, sfr].sorted { $0.offset < $1.offset },
      containers: [iscContainer, macOS, sfrContainer])
    let plan = try FreshWholeDisk.plan(layout, request: request)
    precondition(plan.macOS != nil)
    guard let refusal = FreshWholeDiskInstall.removalRefusal(for: plan) else {
      fatalError("normal build must refuse macOS removal while the gate is off")
    }
    precondition(refusal.message == MacOSRemoval.disabledMessage)

    let work = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: work) }
    func plist(_ name: String, _ object: Any) throws -> String {
      let url = work.appendingPathComponent(name)
      let data = try PropertyListSerialization.data(
        fromPropertyList: object, format: .xml, options: 0)
      try data.write(to: url)
      return url.path
    }
    let listObject: [String: Any] = [
      "AllDisksAndPartitions": [
        [
          "DeviceIdentifier": "disk0", "Content": "GUID_partition_scheme",
          "Partitions": [
            ["DeviceIdentifier": "disk0s1"] as [String: Any],
            ["DeviceIdentifier": "disk0s2"] as [String: Any],
            ["DeviceIdentifier": "disk0s3"] as [String: Any],
          ] as [[String: Any]],
        ] as [String: Any]
      ] as [[String: Any]]
    ]
    let list = try plist("list.plist", listObject)
    let wholeObject: [String: Any] = [
      "DeviceIdentifier": "disk0", "Internal": true, "Size": NSNumber(value: diskSize),
    ]
    let whole = try plist("whole.plist", wholeObject)
    func info(_ name: String, _ part: WholeDiskPartition) throws -> String {
      let object: [String: Any] = [
        "DeviceIdentifier": part.identifier, "ParentWholeDisk": "disk0",
        "DiskUUID": part.uuid, "Content": part.type,
        "PartitionMapPartitionOffset": NSNumber(value: part.offset),
        "Size": NSNumber(value: part.size),
      ]
      return try plist(name, object)
    }
    let info1 = try info("info1.plist", isc)
    let info2 = try info("info2.plist", macOSPart)
    let info3 = try info("info3.plist", sfr)
    func volumes(_ container: WholeDiskContainer) -> [[String: Any]] {
      container.volumes.map { v in
        [
          "APFSVolumeUUID": v.uuid, "Name": v.name, "Roles": v.roles,
        ] as [String: Any]
      }
    }
    let containers: [[String: Any]] = layout.containers.map { c in
      guard let store = layout.partitions.first(where: { $0.uuid == c.storeUUID }) else {
        fatalError("fixture has no physical store for \(c.reference)")
      }
      let physicalStore: [String: Any] = [
        "DeviceIdentifier": store.identifier, "DiskUUID": store.uuid,
        "Size": NSNumber(value: store.size),
      ]
      return [
        "APFSContainerUUID": c.uuid, "ContainerReference": c.reference,
        "DesignatedPhysicalStore": store.identifier, "PhysicalStores": [physicalStore],
        "Volumes": volumes(c),
      ]
    }
    let apfsObject: [String: Any] = ["Containers": containers]
    let apfs = try plist("apfs.plist", apfsObject)
    let listings: [[String: Any]] = layout.containers.map { c in
      let members = c.volumes.filter { $0.group == macGroup }.map { ["DiskUUID": $0.uuid] }
      let groups: [[String: Any]] =
        members.isEmpty ? [] : [["APFSVolumeGroupUUID": macGroup, "Volumes": members]]
      return [
        "APFSContainerUUID": c.uuid, "ContainerReference": c.reference, "VolumeGroups": groups,
      ]
    }
    let groups = try plist("groups.plist", ["Containers": listings])
    let system = macOS.volumes[0].uuid
    let root = work.appendingPathComponent("Test System", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    func volumeInfo(_ name: String, _ mount: String, _ container: String) throws -> String {
      try plist(
        name, ["VolumeUUID": system, "APFSContainerReference": container, "MountPoint": mount])
    }
    let unmounted = try volumeInfo("unmounted.plist", "", macOS.reference)
    let mounted = try volumeInfo("mounted.plist", root.path, macOS.reference)
    let changed = try volumeInfo("changed.plist", root.path, sfrContainer.reference)
    let calls = work.appendingPathComponent("calls.log").path
    let script = work.appendingPathComponent("diskutil")
    let scriptText = """
      #!/bin/sh
      printf '%s\\n' "$*" >> '\(calls)'
      case "$*" in
        'list -plist disk0') cat '\(list)' ;;
        'info -plist disk0') cat '\(whole)' ;;
        'info -plist disk0s1') cat '\(info1)' ;;
        'info -plist disk0s2') cat '\(info2)' ;;
        'info -plist disk0s3') cat '\(info3)' ;;
        'info -plist \(system)')
          if [ -f '\(work.path)/mounted' ]; then cat '\(mounted)'; else cat '\(unmounted)'; fi ;;
        'mount readOnly \(system)') : > '\(work.path)/mounted' ;;
        'info -plist \(root.path)')
          if [ -f '\(work.path)/changed' ]; then cat '\(changed)'; else cat '\(mounted)'; fi
          if [ -f '\(work.path)/drift' ]; then : > '\(work.path)/changed'; fi ;;
        'apfs list -plist') cat '\(apfs)' ;;
        'apfs listVolumeGroups -plist') cat '\(groups)' ;;
        *) echo "unexpected diskutil $*" >&2; exit 1 ;;
      esac
      """
    try scriptText.write(to: script, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o755], ofItemAtPath: script.path)
    var tools = FreshWholeDiskTools()
    tools.diskutil = script.path
    let observed = try FreshWholeDiskInstall.read(layout.disk, tools: tools)
    precondition(observed == layout, "stand-in diskutil must reproduce the planned layout")
    let probes = (try String(contentsOfFile: calls, encoding: .utf8)).split(separator: "\n")
    precondition(probes.filter { $0 == "mount readOnly \(system)" }.count == 1)
    precondition(probes.filter { $0 == "info -plist \(root.path)" }.count == 2)
    let journal = work.appendingPathComponent("journal.json")
    do {
      _ = try FreshWholeDiskInstall.install(
        disk: "disk0", request: request,
        boot: FreshWholeDiskImage(source: "", size: 1, sha256: String(repeating: "0", count: 64)),
        root: FreshWholeDiskImage(source: "", size: 1, sha256: String(repeating: "0", count: 64)),
        espLabel: "EFI", espVolumeID: nil, journalURL: journal,
        confirmed: { _ in fatalError("the confirmation must not be reached") },
        tools: tools, preflight: nil, log: { _ in })
      fatalError("normal build must refuse before deleting macOS")
    } catch let refusal as FreshWholeDiskRefusal {
      precondition(refusal.message == MacOSRemoval.disabledMessage)
    }
    // Neither kind of Aurora marker may be mistaken for a clean macOS installation.
    for name in ["Finish Installation.app", "Aurora/Recovery/State/installation.json"] {
      let marker = root.appendingPathComponent(name)
      try FileManager.default.createDirectory(
        at: marker.deletingLastPathComponent(), withIntermediateDirectories: true)
      try Data().write(to: marker)
      let marked = try FreshWholeDiskInstall.read(layout.disk, tools: tools)
      precondition(marked.containers.contains { $0.uuid == macOS.uuid && $0.isStartupContainer })
      do {
        _ = try FreshWholeDisk.plan(marked, request: request)
        fatalError("an Aurora startup container must not be offered for removal")
      } catch is FreshWholeDiskRefusal {}
      try FileManager.default.removeItem(at: marker)
    }

    func expectProbeRefusal() throws {
      do {
        _ = try FreshWholeDiskInstall.read(layout.disk, tools: tools)
        fatalError("a failed marker check must stop the fresh installer")
      } catch is FreshWholeDiskRefusal {}
    }
    // A path component that is a file returns ENOTDIR, not ENOENT.
    let aurora = root.appendingPathComponent("Aurora")
    try FileManager.default.removeItem(at: aurora)
    try Data().write(to: aurora)
    try expectProbeRefusal()
    try FileManager.default.removeItem(at: aurora)
    // The same mount path reports a different container after the marker reads.
    try Data().write(to: work.appendingPathComponent("drift"))
    try expectProbeRefusal()
    precondition(
      FileManager.default.fileExists(atPath: work.appendingPathComponent("changed").path))
    precondition(!FileManager.default.fileExists(atPath: journal.path))
    let ran = (try String(contentsOfFile: calls, encoding: .utf8)).split(separator: "\n")
    precondition(!ran.contains { $0.contains("deleteContainer") })
    precondition(!ran.contains { $0.contains("addPartition") })

    let empty = WholeDiskLayout(
      disk: "disk0", diskSize: diskSize, partitions: [isc, sfr],
      containers: [iscContainer, sfrContainer])
    let direct = try FreshWholeDisk.plan(empty, request: request)
    precondition(direct.macOS == nil)
    precondition(FreshWholeDiskInstall.removalRefusal(for: direct) != nil)

    // Timed-out commands must stop promptly even when SIGTERM is ignored
    // (as inherited from install.sh or AuroraRecoveryTerminal), and even when
    // a grandchild keeps the stdout/stderr pipes open after the child exits.
    let okStart = ProcessInfo.processInfo.systemUptime
    let ok = try FreshWholeDiskInstall.run("/bin/sh", ["-c", "printf ok"], timeout: 5)
    precondition(String(decoding: ok, as: UTF8.self) == "ok")
    precondition(
      ProcessInfo.processInfo.systemUptime - okStart < 2.0,
      "fast command must see EOF immediately without waiting for drain timeout")

    // Large simultaneous stdout and stderr must drain completely without deadlocking.
    let selfPath = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL.path
    let large = try FreshWholeDiskInstall.run(selfPath, ["--emit-large"], timeout: 10)
    precondition(large.count == 256 * 1024, "large stdout must drain without truncation")

    let termStart = ProcessInfo.processInfo.systemUptime
    do {
      _ = try FreshWholeDiskInstall.run("/bin/sh", ["-c", "exec sleep 60"], timeout: 0.2)
      fatalError("timed-out command must fail")
    } catch is FreshWholeDiskInstallFailure {}
    precondition(
      ProcessInfo.processInfo.systemUptime - termStart < 8.0,
      "timed-out command must stop promptly")

    let killStart = ProcessInfo.processInfo.systemUptime
    do {
      _ = try FreshWholeDiskInstall.run(
        "/bin/sh", ["-c", "trap '' TERM; exec sleep 60"], timeout: 0.2)
      fatalError("timed-out command ignoring SIGTERM must fail")
    } catch is FreshWholeDiskInstallFailure {}
    let killElapsed = ProcessInfo.processInfo.systemUptime - killStart
    precondition(killElapsed < 8.0, "SIGKILL fallback must stop a SIGTERM-ignoring child")

    func runGrandchildTimeout(_ script: String, label: String) throws {
      let pidFile = work.appendingPathComponent("grandchild-\(UUID().uuidString).pid")
      defer {
        if let text = try? String(contentsOf: pidFile, encoding: .utf8),
          let pid = Int32(text.trimmingCharacters(in: .whitespacesAndNewlines)),
          pid > 0
        {
          kill(pid, SIGKILL)
        }
        try? FileManager.default.removeItem(at: pidFile)
      }
      let expanded =
        script
        .replacingOccurrences(of: "__SELF__", with: selfPath)
        .replacingOccurrences(of: "__PID__", with: pidFile.path)
      let start = ProcessInfo.processInfo.systemUptime
      do {
        _ = try FreshWholeDiskInstall.run("/bin/sh", ["-c", expanded], timeout: 0.2)
        fatalError("\(label) must fail")
      } catch is FreshWholeDiskInstallFailure {}
      precondition(
        ProcessInfo.processInfo.systemUptime - start < 8.0,
        "\(label) must not hang when a grandchild keeps stdout/stderr open")
    }

    try runGrandchildTimeout(
      "'__SELF__' --grandchild-hold quiet & echo $! > '__PID__'; wait",
      label: "SIGTERM timed-out command with grandchild")
    try runGrandchildTimeout(
      "trap '' TERM; '__SELF__' --grandchild-hold quiet & echo $! > '__PID__'; wait",
      label: "SIGKILL timed-out command with grandchild")
    try runGrandchildTimeout(
      "trap '' TERM; '__SELF__' --grandchild-hold noisy & echo $! > '__PID__'; wait",
      label: "SIGKILL timed-out command with noisy grandchild")

    // Destructive container deletion in MacOSRemovalActions must not escalate
    // a timeout to SIGKILL mid-flight while its catch block inspects the disk.
    let recoveryRoot = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent()
      .deletingLastPathComponent()
    let removalActions = try String(
      contentsOf: recoveryRoot.appendingPathComponent("Sources/MacOSRemovalActions.swift"),
      encoding: .utf8)
    let deleteCall = removalActions.range(of: "\"deleteContainer\"")
    precondition(deleteCall != nil, "MacOSRemovalActions.swift must keep the deleteContainer call")
    let deleteTail = removalActions[deleteCall!.lowerBound...]
    let deleteEnd = deleteTail.firstIndex(of: ")") ?? deleteTail.endIndex
    precondition(
      deleteTail[..<deleteEnd].contains("forceKillOnTimeout: false"),
      "diskutil apfs deleteContainer must opt out of SIGKILL on timeout")
    let recoveryActions = try String(
      contentsOf: recoveryRoot.appendingPathComponent("Sources/RecoveryActions.swift"),
      encoding: .utf8)
    precondition(
      recoveryActions.contains("forceKillOnTimeout: Bool = true")
        && recoveryActions.contains("if forceKillOnTimeout"),
      "RecoveryActions.run must default forceKillOnTimeout to true and gate SIGKILL on it")
    precondition(
      recoveryActions.contains("FreshWholeDiskInstall.PipeCollector()")
        && !recoveryActions.contains("readDataToEndOfFile()"),
      "RecoveryActions.run must drain output via PipeCollector after waitUntilExit")

    print("fresh-whole-disk-gate: all checks passed")
  }
}
