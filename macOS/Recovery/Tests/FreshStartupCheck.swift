import Foundation

#if canImport(Darwin)
  import Darwin
#else
  import Glibc
#endif

@main struct Check {
  static var failures = 0
  static func check(_ condition: Bool, _ what: String, line: Int = #line) {
    if !condition {
      failures += 1
      print("FAIL line \(line): \(what)")
    }
  }
  static func refuses(_ what: String, line: Int = #line, _ body: () throws -> Void) {
    do {
      try body()
      check(false, "expected a refusal: \(what)", line: line)
    } catch {
      check(!String(describing: error).isEmpty, what, line: line)
    }
  }

  static let disk = "disk0"
  static let stubPartition = WholeDiskPartition(
    identifier: "disk0s2", uuid: "AAAAAAAA-AAAA-4AAA-8AAA-AAAAAAAAAAAA", type: "Apple_APFS",
    offset: 4_096 * 6, size: 6_000_000_000)
  static let plan = FreshStartupContainerPlan(
    disk: disk, partition: stubPartition, containerUUID: "BBBBBBBB-BBBB-4BBB-8BBB-BBBBBBBBBBBB",
    label: "Aurora")
  static let containerUUID = plan.containerUUID
  static let dataUUID = "11111111-1111-4111-8111-111111111111"
  static let systemUUID = "22222222-2222-4222-8222-222222222222"
  static let prebootUUID = "33333333-3333-4333-8333-333333333333"
  static let recoveryUUID = "44444444-4444-4444-8444-444444444444"
  // APFS names a group made with `-groupWith` after its Data volume.
  static let groupUUID = dataUUID
  static let otherGroupUUID = "55555555-5555-4555-8555-555555555555"
  static let optionalUUID = "66666666-6666-4666-8666-666666666666"
  static let pin = FreshStartupPin(
    sourceBytes: 1234, manifestSHA256: String(repeating: "a", count: 64), build: "26B123",
    productVersion: "27.2", deviceClass: "j700ap", boardID: 0x22, chipID: 0x6000)
  static let digest = String(repeating: "b", count: 64)

  static func volume(
    _ uuid: String, _ name: String, _ roles: [String], group: String? = nil
  ) -> WholeDiskVolume {
    WholeDiskVolume(uuid: uuid, name: name, roles: roles, group: group)
  }
  static func layout(_ volumes: [WholeDiskVolume]) -> WholeDiskLayout {
    WholeDiskLayout(
      disk: disk, diskSize: 300_000_000_000,
      partitions: [stubPartition],
      containers: [
        WholeDiskContainer(
          uuid: containerUUID, reference: "disk3", storeUUID: stubPartition.uuid,
          volumes: volumes)
      ])
  }
  static let initial = layout([volume(dataUUID, "Aurora", [])])
  static let dataRole = layout([volume(dataUUID, "Aurora", ["Data"])])
  static let dataNamed = layout([volume(dataUUID, "Aurora - Data", ["Data"])])
  static let system = layout([
    volume(dataUUID, "Aurora - Data", ["Data"], group: groupUUID),
    volume(systemUUID, "Aurora", ["System"], group: groupUUID),
  ])
  static let preboot = layout([
    volume(dataUUID, "Aurora - Data", ["Data"], group: groupUUID),
    volume(systemUUID, "Aurora", ["System"], group: groupUUID),
    volume(prebootUUID, "Preboot", ["Preboot"]),
  ])
  static let ready = layout([
    volume(dataUUID, "Aurora - Data", ["Data"], group: groupUUID),
    volume(systemUUID, "Aurora", ["System"], group: groupUUID),
    volume(prebootUUID, "Preboot", ["Preboot"]),
    volume(recoveryUUID, "Recovery", ["Recovery"]),
  ])

  static func journal() -> FreshStartupJournal {
    FreshStartupJournal(
      disk: disk, stubPartitionUUID: stubPartition.uuid, containerUUID: containerUUID,
      label: "Aurora", pin: pin, planDigest: digest, phase: 0,
      volumes: ["Data": dataUUID])
  }

  static func main() throws {
    let states: [(WholeDiskLayout, Int, FreshStartupVolumeStep)] = [
      (initial, 0, .setDataRole(volumeUUID: dataUUID)),
      (dataRole, 1, .renameData(volumeUUID: dataUUID)),
      (dataNamed, 2, .addSystem(dataUUID: dataUUID)),
      (system, 3, .addPreboot),
      (preboot, 4, .addRecovery),
      (ready, 5, .ready),
    ]
    for (value, phase, step) in states {
      let state = try FreshStartupContainer.classify(plan, layout: value)
      check(state.phase == phase, "phase \(phase) got \(state.phase)")
      check(FreshStartupContainer.next(state) == step, "next step at phase \(phase)")
      check(state.containerUUID == containerUUID, "container identity")
    }
    let readyState = try FreshStartupContainer.classify(plan, layout: ready)
    check(readyState.volumes["Recovery"] == recoveryUUID, "ready recovery")
    check(readyState.groupUUID == groupUUID, "ready group")
    check(
      try FreshStartupContainer.command(
        .addSystem(dataUUID: dataUUID), plan: plan, containerReference: "disk3",
        volumeDevice: { _ in "disk0s3" })
        == ["apfs", "addVolume", "disk3", "apfs", "Aurora", "-role", "S", "-groupWith", "disk0s3"],
      "addSystem command")
    check(
      try FreshStartupContainer.command(
        .setDataRole(volumeUUID: dataUUID), plan: plan, containerReference: "disk3",
        volumeDevice: { _ in "disk0s3" }) == ["apfs", "changeVolumeRole", "disk0s3", "D"],
      "role command")
    check(
      try FreshStartupContainer.command(
        .renameData(volumeUUID: dataUUID), plan: plan, containerReference: "disk3",
        volumeDevice: { _ in "disk0s3" }) == ["rename", "disk0s3", "Aurora - Data"],
      "rename command")

    // A late ungrouped Update volume is admitted, but a second one or an
    // unexpected role is not.
    let withUpdate = layout([
      volume(dataUUID, "Aurora - Data", ["Data"], group: groupUUID),
      volume(systemUUID, "Aurora", ["System"], group: groupUUID),
      volume(prebootUUID, "Preboot", ["Preboot"]),
      volume(recoveryUUID, "Recovery", ["Recovery"]),
      volume(optionalUUID, "Update", ["Update"]),
    ])
    check(try FreshStartupContainer.classify(plan, layout: withUpdate).phase == 5, "late Update")
    refuses("two Update volumes") {
      _ = try FreshStartupContainer.classify(
        plan,
        layout: layout([
          volume(dataUUID, "Aurora - Data", ["Data"], group: groupUUID),
          volume(systemUUID, "Aurora", ["System"], group: groupUUID),
          volume(prebootUUID, "Preboot", ["Preboot"]),
          volume(recoveryUUID, "Recovery", ["Recovery"]),
          volume(optionalUUID, "Update", ["Update"]),
          volume("77777777-7777-4777-8777-777777777777", "Update", ["Update"]),
        ]))
    }
    refuses("unknown role") {
      _ = try FreshStartupContainer.classify(
        plan,
        layout: layout([
          volume(dataUUID, "Aurora - Data", ["Data"], group: groupUUID),
          volume(systemUUID, "Aurora", ["System"], group: groupUUID),
          volume(prebootUUID, "Preboot", ["Preboot"]),
          volume(recoveryUUID, "Recovery", ["Recovery"]),
          volume(optionalUUID, "Extra", ["Extra"]),
        ]))
    }
    refuses("group mismatch") {
      _ = try FreshStartupContainer.classify(
        plan,
        layout: layout([
          volume(dataUUID, "Aurora - Data", ["Data"], group: groupUUID),
          volume(systemUUID, "Aurora", ["System"], group: otherGroupUUID),
        ]))
    }
    refuses("wrong Data name") {
      _ = try FreshStartupContainer.classify(
        plan, layout: layout([volume(dataUUID, "Aurora Data", ["Data"])]))
    }
    refuses("partition changed") {
      var changed = stubPartition
      changed = WholeDiskPartition(
        identifier: changed.identifier, uuid: changed.uuid, type: changed.type,
        offset: changed.offset, size: changed.size + 4096)
      let other = WholeDiskLayout(
        disk: disk, diskSize: 300_000_000_000, partitions: [changed],
        containers: [
          WholeDiskContainer(
            uuid: containerUUID, reference: "disk3", storeUUID: stubPartition.uuid,
            volumes: [volume(dataUUID, "Aurora", [])])
        ])
      _ = try FreshStartupContainer.classify(plan, layout: other)
    }

    // Reconcile: adopted intent, retried intent, and refusal outside it.
    var j = journal()
    var state = try FreshStartupContainer.reconcile(&j, plan: plan, layout: initial)
    check(state.phase == 0 && j.phase == 0, "initial reconcile")
    j.intent = "setDataRole"
    state = try FreshStartupContainer.reconcile(&j, plan: plan, layout: dataRole)
    check(state.phase == 1 && j.phase == 1 && j.intent == nil, "adopt role step")
    refuses("no intent cannot skip renameData") {
      var x = j
      _ = try FreshStartupContainer.reconcile(&x, plan: plan, layout: dataNamed)
    }
    j.intent = "renameData"
    state = try FreshStartupContainer.reconcile(&j, plan: plan, layout: dataRole)
    check(state.phase == 1 && j.intent == nil, "command not run clears intent")
    j.intent = "renameData"
    state = try FreshStartupContainer.reconcile(&j, plan: plan, layout: dataNamed)
    check(state.phase == 2 && j.phase == 2 && j.intent == nil, "adopt renameData")

    var j2 = journal()
    j2.intent = "setDataRole"
    refuses("wrong intent") {
      var x = j2
      _ = try FreshStartupContainer.reconcile(&x, plan: plan, layout: dataNamed)
    }
    var add = journal()
    add.phase = 2
    add.intent = "addSystem"
    state = try FreshStartupContainer.reconcile(&add, plan: plan, layout: system)
    check(
      state.phase == 3 && add.phase == 3 && add.groupUUID == groupUUID
        && add.volumes["System"] == systemUUID,
      "adopt system volume and group")
    var pre = add
    pre.intent = "addPreboot"
    state = try FreshStartupContainer.reconcile(&pre, plan: plan, layout: preboot)
    check(state.phase == 4 && pre.volumes["Preboot"] == prebootUUID, "adopt Preboot")
    var rec = pre
    rec.intent = "addRecovery"
    state = try FreshStartupContainer.reconcile(&rec, plan: plan, layout: ready)
    check(state.phase == 5 && rec.volumes["Recovery"] == recoveryUUID, "adopt Recovery")
    check(try rec.validated().phase == 5, "journal validates")
    var mismatch = j2
    refuses("changed group is refused") {
      _ = try FreshStartupContainer.reconcile(
        &mismatch, plan: plan,
        layout: layout([
          volume(dataUUID, "Aurora - Data", ["Data"], group: otherGroupUUID),
          volume(systemUUID, "Aurora", ["System"], group: otherGroupUUID),
        ]))
    }
    refuses("journal of another plan") {
      var x = j2
      let other = FreshStartupContainerPlan(
        disk: disk, partition: stubPartition, containerUUID: dataUUID, label: "Aurora")
      _ = try FreshStartupContainer.reconcile(&x, plan: other, layout: initial)
    }

    // System completion files: restore link, launcher and marker; identical
    // second run adopts them, a changed receipt refuses.
    let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .appendingPathComponent("Fixtures/RestoreImageStubPlan")
    let expected =
      try JSONSerialization.jsonObject(
        with: Data(contentsOf: fixtures.appendingPathComponent("expected.json")))
      as! [String: Any]
    let zip = fixtures.appendingPathComponent("ok.zip")
    let bytes = [UInt8](try Data(contentsOf: zip))
    let directory = try RestoreImageDirectory.read(archiveSize: bytes.count) {
      Data(bytes[$0..<($0 + $1)])
    }
    let read: RestoreImageMember.Read = { Data(bytes[$0..<($0 + $1)]) }
    let manifest = try directory.contents(
      directory.entries.first { $0.name == "BuildManifest.plist" }!, read: read)
    let restore = try RestoreImageStubPlan(
      directory: directory, read: read, productVersion: expected["version"] as! String,
      deviceClass: expected["device_class"] as! String,
      boardID: UInt64(expected["board"] as! Int), chipID: UInt64(expected["chip"] as! Int),
      pin: .init(
        sourceBytes: bytes.count, manifestSHA256: RecoveryDigest.sha256(manifest),
        build: expected["build"] as! String),
      sha256: RecoveryDigest.sha256)
    let base = FileManager.default.temporaryDirectory.appendingPathComponent(
      "fresh-startup-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: base) }
    var roots = [String: URL]()
    for role in RestoreImageStubFiles.roles {
      let url = base.appendingPathComponent(role)
      try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
      chmod(url.path, 0o755)
      roots[role] = url
    }
    chmod(base.path, 0o755)
    _ = try RestoreImageStubFiles(
      plan: restore, directory: directory, read: read, roots: roots, group: groupUUID)
    let completion = try FreshStartupSystemFiles.write(
      plan: restore, roots: roots, group: groupUUID)
    check(completion.count == 3, "three System completion files")
    try FreshStartupReceipts.verify(completion, roots: roots, group: groupUUID)
    let again = try FreshStartupSystemFiles.write(
      plan: restore, roots: roots, group: groupUUID)
    check(again == completion, "second completion run adopts files")
    // A root reached through a symlinked directory (macOS's /private alias)
    // must still admit the destination built from that same root.
    let aliasBase = FileManager.default.temporaryDirectory.appendingPathComponent(
      "fresh-startup-alias-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: aliasBase) }
    let realBase = aliasBase.appendingPathComponent("real")
    for role in RestoreImageStubFiles.roles {
      let url = realBase.appendingPathComponent(role)
      try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
      chmod(url.path, 0o755)
    }
    chmod(aliasBase.path, 0o755)
    chmod(realBase.path, 0o755)
    let alias = aliasBase.appendingPathComponent("alias")
    try FileManager.default.createSymbolicLink(
      atPath: alias.path, withDestinationPath: realBase.path)
    var aliasRoots = [String: URL]()
    for role in RestoreImageStubFiles.roles {
      aliasRoots[role] = alias.appendingPathComponent(role)
    }
    let aliased = try FreshStartupSystemFiles.write(
      plan: restore, roots: aliasRoots, group: groupUUID)
    check(aliased.count == 3, "completion under a symlinked root")
    try FreshStartupReceipts.verify(aliased, roots: aliasRoots, group: groupUUID)
    let marker = roots["System"]!.appendingPathComponent(FreshStartupSystemFiles.markerPath)
    let markerData = try Data(contentsOf: marker)
    let plist =
      try PropertyListSerialization.propertyList(from: markerData, format: nil)
      as? [String: Any]
    check(
      plist?["AppName"] as? String == FreshStartupSystemFiles.recoveryAppBundleName,
      "marker names Aurora Installer.app")
    let link = roots["System"]!.appendingPathComponent(restore.restorePath)
    check(
      try FileManager.default.destinationOfSymbolicLink(atPath: link.path)
        == roots["Preboot"]!.appendingPathComponent(groupUUID + "/" + restore.restorePath).path,
      "System restore link")
    try Data("changed".utf8).write(to: marker)
    refuses("changed receipt refuses") {
      try FreshStartupReceipts.verify(completion, roots: roots, group: groupUUID)
    }

    if failures > 0 {
      print("fresh-startup: \(failures) failure(s)")
      exit(1)
    }
    print("fresh-startup: all checks passed")
  }
}
