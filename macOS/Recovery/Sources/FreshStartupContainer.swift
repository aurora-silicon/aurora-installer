import Foundation

/// Filling the startup container a fresh whole-disk installation made, from
/// recoveryOS: its four APFS volumes (System, Data, Preboot and the paired
/// Recovery) in one volume group, then the restore image's boot files.
///
/// This file is the pure part. It decides from one reading of the disk which
/// volume step comes next, adopts a step that took effect just before a
/// restart, and checks the recorded plan and journal against the disk. It runs
/// no commands (`Tests/FreshStartupCheck.swift`).

struct FreshStartupRequest: Equatable {
  let wholeDisk: FreshWholeDiskRequest
  let productVersion: String
  let deviceClass: String
  let boardID: UInt64
  let chipID: UInt64
  let sourceBytes: Int
  let manifestSHA256: String
  let build: String

  init(
    wholeDisk: FreshWholeDiskRequest, productVersion: String, deviceClass: String,
    boardID: UInt64, chipID: UInt64, sourceBytes: Int, manifestSHA256: String, build: String
  ) {
    self.wholeDisk = wholeDisk
    self.productVersion = productVersion
    self.deviceClass = deviceClass
    self.boardID = boardID
    self.chipID = chipID
    self.sourceBytes = sourceBytes
    self.manifestSHA256 = manifestSHA256.lowercased()
    self.build = build
  }

  /// The request in an aurora-fresh-startup request file: the disk stage's
  /// fields, the restore identity and `image`. Nil when a field is missing.
  static func parse(_ r: [String: Any]) -> (
    disk: String, image: String, request: FreshStartupRequest
  )? {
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
    else { return nil }
    let request = FreshStartupRequest(
      wholeDisk: FreshWholeDiskRequest(
        stubBytes: number(r["stubBytes"]), espBytes: number(r["espBytes"]),
        bootBytes: number(r["bootBytes"]), rootMinimumBytes: number(r["rootMinimumBytes"]),
        label: label),
      productVersion: version, deviceClass: deviceClass,
      boardID: number(r["boardID"]), chipID: number(r["chipID"]),
      sourceBytes: Int(number(r["sourceBytes"])), manifestSHA256: manifest.lowercased(),
      build: build)
    return (disk, image, request)
  }

  var pin: FreshStartupPin {
    FreshStartupPin(
      sourceBytes: sourceBytes, manifestSHA256: manifestSHA256, build: build,
      productVersion: productVersion, deviceClass: deviceClass, boardID: boardID, chipID: chipID)
  }
}

struct FreshStartupPin: Codable, Equatable {
  let sourceBytes: Int
  let manifestSHA256: String
  let build: String
  let productVersion: String
  let deviceClass: String
  let boardID: UInt64
  let chipID: UInt64
}

struct FreshStartupRefusal: Error, LocalizedError, Equatable {
  let message: String
  var errorDescription: String? { message }
}

struct FreshStartupContainerPlan: Equatable {
  let disk: String
  let partition: WholeDiskPartition
  let containerUUID: String
  let label: String
}

enum FreshStartupVolumeRole: String, CaseIterable {
  case system = "System"
  case data = "Data"
  case preboot = "Preboot"
  case recovery = "Recovery"
}

enum FreshStartupVolumeStep: Equatable {
  case setDataRole(volumeUUID: String)
  case renameData(volumeUUID: String)
  case addSystem(dataUUID: String)
  case addPreboot
  case addRecovery
  case ready

  var intent: String? {
    switch self {
    case .setDataRole: return "setDataRole"
    case .renameData: return "renameData"
    case .addSystem: return "addSystem"
    case .addPreboot: return "addPreboot"
    case .addRecovery: return "addRecovery"
    case .ready: return nil
    }
  }
}

/// The four startup volumes as one reading of the disk shows them, with the
/// step in the sequence they have reached (0 initial, 1 Data role, 2 Data
/// named, 3 System, 4 Preboot, 5 Recovery).
struct FreshStartupContainerState: Equatable {
  let phase: Int
  let volumes: [String: String]
  let groupUUID: String?
  let containerUUID: String
  let containerReference: String
}

/// One file this stage wrote, as its readback receipt records it.
struct FreshStartupFileReceipt: Codable, Equatable {
  let role: String
  let path: String
  let installerDataName: String?
  let bytes: Int
  let sha256: String
  let linkTarget: String?

  init(
    role: String, path: String, installerDataName: String?, bytes: Int, sha256: String,
    linkTarget: String? = nil
  ) {
    self.role = role
    self.path = path
    self.installerDataName = installerDataName
    self.bytes = bytes
    self.sha256 = sha256
    self.linkTarget = linkTarget
  }
}

/// The fill stage's durable journal. `phase` is the volume sequence the
/// journal has adopted; `intent` is the one command that was about to run, so
/// a command that finished before the journal could be saved is adopted only
/// when the next reading is that command's exact result.
struct FreshStartupJournal: Codable, Equatable {
  var schema = 1
  let disk: String
  let stubPartitionUUID: String
  let containerUUID: String
  let label: String
  let pin: FreshStartupPin
  let planDigest: String
  var phase: Int = 0
  var volumes: [String: String] = [:]
  var groupUUID: String?
  var intent: String?
  var files: [FreshStartupFileReceipt]?
  var systemFiles: [FreshStartupFileReceipt]?
  var complete = false

  func validated() throws -> Self {
    func refuse(_ message: String) -> FreshStartupRefusal {
      FreshStartupRefusal(message: message)
    }
    func valid(_ value: String?) -> Bool {
      guard let value, let id = UUID(uuidString: value) else { return false }
      return id.uuidString == value
        && value != "00000000-0000-0000-0000-000000000000"
    }
    guard schema == 1, (0...5).contains(phase), planDigest.count == 64,
      valid(stubPartitionUUID), valid(containerUUID), valid(volumes["Data"]),
      !label.isEmpty, label.utf8.count <= 80, !label.utf8.contains(UInt8(ascii: "/"))
    else { throw refuse("The startup-container journal is unreadable. Nothing was changed.") }
    let expectedKeys: Set<String> =
      switch phase {
      case 0, 1, 2: ["Data"]
      case 3: ["Data", "System"]
      case 4: ["Data", "System", "Preboot"]
      default: ["Data", "System", "Preboot", "Recovery"]
      }
    guard Set(volumes.keys) == expectedKeys,
      volumes.values.allSatisfy({ UUID(uuidString: $0)?.uuidString == $0 }),
      Set(volumes.values).count == volumes.count
    else {
      throw refuse("The startup-container journal’s volumes are invalid. Nothing was changed.")
    }
    if phase >= 3 {
      guard valid(groupUUID) else {
        throw refuse(
          "The startup-container journal’s volume group is invalid. Nothing was changed.")
      }
    } else if groupUUID != nil {
      throw refuse("The startup-container journal’s volume group is invalid. Nothing was changed.")
    }
    if complete {
      guard phase == 5, intent == nil, files != nil, systemFiles != nil else {
        throw refuse("The startup-container journal is incomplete. Nothing was changed.")
      }
    }
    return self
  }
}

/// The pure startup-container state machine.
enum FreshStartupContainer {
  static let stateDirectory = "Aurora/Recovery/State"

  static func validUUID(_ value: String?) -> Bool {
    guard let value, let id = UUID(uuidString: value) else { return false }
    return id.uuidString == value && value != "00000000-0000-0000-0000-000000000000"
  }

  private static func refuse(_ message: String) -> FreshStartupRefusal {
    FreshStartupRefusal(message: message)
  }

  /// Plans from the completed disk stage's disk. The startup container is
  /// the APFS container on the planned startup partition, with no other
  /// container there.
  static func plan(
    _ whole: FreshWholeDiskPlan, layout: WholeDiskLayout, request: FreshWholeDiskRequest
  ) throws -> FreshStartupContainerPlan {
    guard layout.disk == whole.disk else {
      throw refuse("The internal disk changed identity. Nothing was changed.")
    }
    let parts = try FreshWholeDisk.verifyLaidOut(
      whole, after: layout, stubCheckedByJournal: true)
    guard let stub = parts[.stub], stub.type == "Apple_APFS" else {
      throw refuse(
        "The disk’s startup partition isn’t the planned APFS container. Nothing was changed.")
    }
    let containers = layout.containers.filter { $0.storeUUID == stub.uuid }
    guard containers.count == 1 else {
      throw refuse("The startup container couldn’t be identified. Nothing was changed.")
    }
    return FreshStartupContainerPlan(
      disk: layout.disk, partition: stub, containerUUID: containers[0].uuid,
      label: request.label)
  }

  /// Classifies the startup container's volumes. Any volume that isn't one of
  /// the four planned volumes (or a single late ungrouped Update/VM volume)
  /// refuses, as does any role, name or group outside the exact sequence.
  static func classify(
    _ plan: FreshStartupContainerPlan, layout: WholeDiskLayout
  ) throws -> FreshStartupContainerState {
    guard layout.disk == plan.disk,
      let partition = layout.partitions.first(where: { $0.uuid == plan.partition.uuid }),
      partition == plan.partition
    else {
      throw refuse("The startup partition changed. Nothing was changed.")
    }
    let matches = layout.containers.filter { $0.storeUUID == plan.partition.uuid }
    guard matches.count == 1, matches[0].uuid == plan.containerUUID,
      let container = matches.first
    else { throw refuse("The startup container changed identity. Nothing was changed.") }
    var core = [WholeDiskVolume]()
    var optional = Set<String>()
    var volumeUUIDs = Set<String>()
    for volume in container.volumes {
      guard validUUID(volume.uuid), volumeUUIDs.insert(volume.uuid).inserted else {
        throw refuse(
          "The startup container holds a volume without a distinct identity. Nothing was changed.")
      }
      if volume.group == nil, volume.roles == ["Update"] || volume.roles == ["VM"] {
        let role = volume.roles[0]
        guard optional.insert(role).inserted else {
          throw refuse(
            "The startup container holds more than one \(role) volume. Nothing was changed.")
        }
        continue
      }
      core.append(volume)
    }
    func validGroup(_ group: String?) -> Bool {
      group.map { validUUID($0) } ?? false
    }
    let label = plan.label
    let initials = core.filter { $0.name == label && $0.roles.isEmpty && $0.group == nil }
    let dataRoles = core.filter { $0.roles == ["Data"] }
    let systems = core.filter {
      $0.name == label && $0.roles == ["System"] && validGroup($0.group)
    }
    let preboots = core.filter {
      $0.name == "Preboot" && $0.roles == ["Preboot"] && $0.group == nil
    }
    let recoveries = core.filter {
      $0.name == "Recovery" && $0.roles == ["Recovery"] && $0.group == nil
    }
    guard
      initials.count + dataRoles.count + systems.count + preboots.count
        + recoveries.count == core.count
    else {
      throw refuse(
        "The startup container holds a volume outside the planned System, Data, Preboot and Recovery volumes. Nothing was changed."
      )
    }
    func state(
      _ phase: Int, _ data: WholeDiskVolume, system: WholeDiskVolume? = nil,
      preboot: WholeDiskVolume? = nil, recovery: WholeDiskVolume? = nil, group: String? = nil
    ) -> FreshStartupContainerState {
      var volumes = [String: String]()
      volumes["Data"] = data.uuid
      if let system { volumes["System"] = system.uuid }
      if let preboot { volumes["Preboot"] = preboot.uuid }
      if let recovery { volumes["Recovery"] = recovery.uuid }
      return FreshStartupContainerState(
        phase: phase, volumes: volumes, groupUUID: group, containerUUID: container.uuid,
        containerReference: container.reference)
    }

    if core.count == 1, let initial = initials.first, dataRoles.isEmpty, systems.isEmpty,
      preboots.isEmpty, recoveries.isEmpty
    {
      return state(0, initial, group: nil)
    }
    guard dataRoles.count == 1, let data = dataRoles.first else {
      throw refuse(
        "The startup container’s Data volume isn’t in its planned state. Nothing was changed.")
    }
    if core.count == 1, systems.isEmpty, preboots.isEmpty, recoveries.isEmpty {
      if data.name == label, data.group == nil, initials.isEmpty {
        return state(1, data, group: nil)
      }
      if data.name == label + " - Data", data.group == nil, initials.isEmpty {
        return state(2, data, group: nil)
      }
      throw refuse(
        "The startup container’s Data volume isn’t in its planned state. Nothing was changed.")
    }
    guard initials.isEmpty, systems.count == 1, let system = systems.first,
      let group = system.group, data.name == label + " - Data", data.group == group,
      preboots.count <= 1, recoveries.count <= 1
    else {
      throw refuse(
        "The startup container’s System and Data volumes aren’t one volume group as planned. Nothing was changed."
      )
    }
    if let preboot = preboots.first {
      if let recovery = recoveries.first {
        guard core.count == 4 else {
          throw refuse("The startup container holds extra volumes. Nothing was changed.")
        }
        return state(5, data, system: system, preboot: preboot, recovery: recovery, group: group)
      }
      guard core.count == 3 else {
        throw refuse("The startup container holds extra volumes. Nothing was changed.")
      }
      return state(4, data, system: system, preboot: preboot, group: group)
    }
    guard recoveries.isEmpty, core.count == 2 else {
      throw refuse(
        "The startup container’s volumes aren’t in their planned order. Nothing was changed.")
    }
    return state(3, data, system: system, group: group)
  }

  static func state(from journal: FreshStartupJournal) throws -> FreshStartupContainerState {
    let journal = try journal.validated()
    return FreshStartupContainerState(
      phase: journal.phase, volumes: journal.volumes, groupUUID: journal.groupUUID,
      containerUUID: journal.containerUUID, containerReference: "")
  }

  static func next(_ state: FreshStartupContainerState) -> FreshStartupVolumeStep {
    switch state.phase {
    case 0: return .setDataRole(volumeUUID: state.volumes["Data"]!)
    case 1: return .renameData(volumeUUID: state.volumes["Data"]!)
    case 2: return .addSystem(dataUUID: state.volumes["Data"]!)
    case 3: return .addPreboot
    case 4: return .addRecovery
    default: return .ready
    }
  }

  private static func same(
    _ a: FreshStartupContainerState, _ b: FreshStartupContainerState
  ) -> Bool {
    a.phase == b.phase && a.volumes == b.volumes && a.groupUUID == b.groupUUID
      && a.containerUUID == b.containerUUID
  }

  /// Reconciles the journal with one reading of the disk. A matching state
  /// means nothing changed since the journal was last saved. A state exactly
  /// one step beyond a recorded `intent` is adopted, including the new
  /// volume UUID and group; anything else refuses.
  @discardableResult
  static func reconcile(
    _ journal: inout FreshStartupJournal, plan: FreshStartupContainerPlan,
    layout: WholeDiskLayout
  ) throws -> FreshStartupContainerState {
    var saved = try journal.validated()
    guard saved.disk == plan.disk, saved.stubPartitionUUID == plan.partition.uuid,
      saved.containerUUID == plan.containerUUID, saved.label == plan.label
    else {
      throw refuse(
        "The startup-container journal belongs to another disk or installation. Nothing was changed."
      )
    }
    let current = try classify(plan, layout: layout)
    let expected = try state(from: saved)
    if same(current, expected) {
      if saved.intent != nil {
        saved.intent = nil
        journal = saved
      }
      return current
    }
    guard let intent = saved.intent, let stepIntent = intentFromState(expected),
      intent == stepIntent, current.phase == saved.phase + 1
    else {
      throw refuse(
        "The startup container’s volumes changed outside this installation. Nothing was changed."
      )
    }
    for (role, uuid) in saved.volumes {
      guard current.volumes[role] == uuid else {
        throw refuse(
          "The startup container’s \(role) volume changed identity. Nothing was changed.")
      }
    }
    let added: Set<String> =
      switch current.phase {
      case 3: ["System"]
      case 4: ["Preboot"]
      case 5: ["Recovery"]
      default: []
      }
    guard Set(current.volumes.keys).subtracting(saved.volumes.keys) == added else {
      throw refuse("The startup container gained unexpected volumes. Nothing was changed.")
    }
    if current.phase >= 3 {
      if saved.phase >= 3 {
        guard current.groupUUID == saved.groupUUID else {
          throw refuse("The startup container’s volume group changed. Nothing was changed.")
        }
      } else {
        // APFS names a group made with `-groupWith` after its Data volume.
        guard validUUID(current.groupUUID),
          let data = current.volumes["Data"], let system = current.volumes["System"],
          current.groupUUID == data
        else {
          throw refuse("The startup container’s new volume group is invalid. Nothing was changed.")
        }
        guard data == saved.volumes["Data"], !saved.volumes.values.contains(system) else {
          throw refuse(
            "The startup container’s System volume isn’t the one made. Nothing was changed.")
        }
      }
    }
    saved.phase = current.phase
    saved.volumes = current.volumes
    saved.groupUUID = current.groupUUID
    saved.intent = nil
    journal = saved
    return current
  }

  private static func intentFromState(_ state: FreshStartupContainerState) -> String? {
    switch next(state) {
    case .setDataRole: return "setDataRole"
    case .renameData: return "renameData"
    case .addSystem: return "addSystem"
    case .addPreboot: return "addPreboot"
    case .addRecovery: return "addRecovery"
    case .ready: return nil
    }
  }

  /// The semantic commands for the current search, independent of the
  /// diskutil output. The executor resolves the volume devices and runs them.
  static func command(
    _ step: FreshStartupVolumeStep, plan: FreshStartupContainerPlan,
    containerReference: String, volumeDevice: (String) throws -> String
  ) throws -> [String] {
    switch step {
    case .setDataRole(let uuid):
      return ["apfs", "changeVolumeRole", try volumeDevice(uuid), "D"]
    case .renameData(let uuid):
      return ["rename", try volumeDevice(uuid), plan.label + " - Data"]
    case .addSystem(let uuid):
      return [
        "apfs", "addVolume", containerReference, "apfs", plan.label, "-role", "S", "-groupWith",
        try volumeDevice(uuid),
      ]
    case .addPreboot:
      return ["apfs", "addVolume", containerReference, "apfs", "Preboot", "-role", "B"]
    case .addRecovery:
      return ["apfs", "addVolume", containerReference, "apfs", "Recovery", "-role", "R"]
    case .ready:
      return []
    }
  }

  static func describe(_ state: FreshStartupContainerState) -> String {
    switch state.phase {
    case 0:
      return "The startup container has its initial volume “\(state.volumes["Data"]!)”."
    case 1:
      return "The startup container’s Data volume has the Data role."
    case 2:
      return "The startup container’s Data volume is named “<label> - Data”."
    case 3:
      return "The startup container holds its System and Data volumes in group \(state.groupUUID!)."
    case 4:
      return "The startup container holds System, Data and Preboot."
    default:
      return "The startup container holds System, Data, Preboot and Recovery."
    }
  }
}
