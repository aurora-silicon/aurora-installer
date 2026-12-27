import Foundation

/// The full installer keeps macOS. Only the reviewed extent, never the
/// whole disk or the source group, goes to the fresh partition planner.
struct AuroraRecoverySource: Equatable, Sendable {
  let container: WholeDiskContainer
  let partition: WholeDiskPartition
  let group: String
  let system: WholeDiskVolume
  let data: WholeDiskVolume
  let preboot: WholeDiskVolume

  init?(_ container: WholeDiskContainer, on partition: WholeDiskPartition) {
    guard partition.type == "Apple_APFS", partition.uuid == container.storeUUID,
      container.holdsMacOS, FreshStartupContainer.validUUID(container.uuid),
      FreshStartupContainer.validUUID(partition.uuid),
      container.volumes.allSatisfy({ FreshStartupContainer.validUUID($0.uuid) }),
      Set(container.volumes.map(\.uuid)).count == container.volumes.count,
      let system = container.volumes.first(where: { $0.roles == ["System"] }),
      let group = system.group, FreshStartupContainer.validUUID(group),
      let data = container.volumes.first(where: { $0.roles == ["Data"] }),
      let preboot = container.volumes.first(where: { $0.roles == ["Preboot"] }),
      container.volumes.contains(where: { $0.roles == ["Recovery"] })
    else { return nil }
    self.container = container
    self.partition = partition
    self.group = group
    self.system = system
    self.data = data
    self.preboot = preboot
  }

  func admits(_ kind: String, source: String) -> Bool {
    kind == "free" || (kind == "resize" && source == partition.identifier)
  }

  func requireOwner(
    account: String, administrators: Data, users: [String: Any]
  ) throws -> String {
    let parsed = try FreshFirstOwner.parseUsers(users)
    guard
      case .existingOwnerAvailable(let owners) = FreshFirstOwner.decide(
        macOSPresent: true, startupContainerFound: true, users: parsed),
      let entries = try PropertyListSerialization.propertyList(
        from: administrators, format: nil) as? [String: Any],
      let entry = entries[account] as? [String: Any],
      let uuid = entry["GeneratedUID"] as? String, let id = UUID(uuidString: uuid)?.uuidString,
      owners.contains(id)
    else { throw AuroraRecoveryError.owner }
    return id
  }

  func checkExtent(
    kind: String, source: String, offset: UInt64, length: UInt64,
    request: FreshWholeDiskRequest, recordedResume: Bool = false
  ) throws -> [FreshWholeDiskRow] {
    let end = offset.addingReportingOverflow(length)
    let macEnd = partition.offset.addingReportingOverflow(partition.size)
    guard admits(kind, source: source), !end.overflow, !macEnd.overflow,
      request.espBytes >= FreshWholeDiskRequest.minimumESPBytes,
      kind == "resize"
        ? (recordedResume
          ? offset == macEnd.partialValue
          : offset > partition.offset && end.partialValue == macEnd.partialValue)
        : end.partialValue <= partition.offset || offset >= macEnd.partialValue
    else { throw AuroraRecoveryError.changed }
    return try FreshWholeDisk.rows(extentOffset: offset, extentSize: length, request: request)
  }
}

public enum AuroraRecoveryError: Error, LocalizedError {
  case unavailable, firmware, diskList, noSource, changed, locked, owner, trust, storage, jobHistory
  public var errorDescription: String? {
    switch self {
    case .unavailable: "Open the installer from Terminal in macOS Recovery."
    case .firmware:
      "Update macOS in Software Update to get the required firmware, then start Recovery again."
    case .diskList:
      "Aurora couldn’t identify the disks. Check them in Disk Utility, then choose Check again."
    case .noSource:
      "Aurora couldn’t find an internal macOS installation it can use. Check the disk in Disk Utility and unlock it if needed."
    case .changed:
      "The selected macOS installation changed. Quit and check the disk in Disk Utility."
    case .locked:
      "In Disk Utility, unlock the macOS Data volume if needed and mount it. Then choose Check again."
    case .owner: "Enter the short name and password of an owner of the selected macOS volume."
    case .trust:
      "Aurora couldn’t verify the signed installer. Download it again from the Aurora website."
    case .jobHistory:
      "Aurora couldn’t read the saved installation on this disk. Quit the installer and contact Aurora support before trying again."
    case .storage:
      "Check that the macOS Data volume is writable and has free space. Keep macOS installed."
    }
  }
}
