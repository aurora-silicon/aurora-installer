import Foundation

@main struct AuroraRecoverySourceCheck {
  static func main() throws {
    func id() -> String { UUID().uuidString }
    let group = id()
    let unit = FreshWholeDiskRequest.unit
    let part = WholeDiskPartition(
      identifier: "disk0s2", uuid: id(), type: "Apple_APFS", offset: 32 * unit, size: 90000 * unit)
    func volume(_ role: String, _ group: String? = nil) -> WholeDiskVolume {
      .init(uuid: id(), name: "Same name", roles: [role], group: group)
    }
    let volumes = [
      volume("System", group), volume("Data", group), volume("Recovery"),
      volume("Preboot"), volume("Update"),
    ]
    func selection(_ list: [WholeDiskVolume], stub: Bool = false, store: String? = nil)
      -> AuroraRecoverySource?
    {
      AuroraRecoverySource(
        WholeDiskContainer(
          uuid: id(), reference: "disk3", storeUUID: store ?? part.uuid,
          volumes: list, isStartupContainer: stub), on: part)
    }
    guard let source = selection(volumes) else { fatalError("missing source") }
    precondition(!MacOSRemovalFeature.isEnabled)
    precondition(FreshWholeDisk.mutationRefusal != nil)
    precondition(selection(volumes, stub: true) == nil)
    precondition(selection(volumes, store: id()) == nil)
    precondition(selection(volumes + [volume("System", group)]) == nil)
    precondition(selection(volumes + [volume("Preboot")]) == nil)
    for index in volumes.indices {
      var incomplete = volumes
      incomplete.remove(at: index)
      precondition(selection(incomplete) == nil)
    }
    var mismatched = volumes
    mismatched[1] = volume("Data", id())
    precondition(selection(mismatched) == nil)
    let owner = id()
    let admin = try PropertyListSerialization.data(
      fromPropertyList: [
        "fixture": ["GeneratedUID": owner]
      ], format: .binary, options: 0)
    func authenticated(_ flag: Any, _ uuid: String, _ count: Int = 1, account: String = "fixture")
      -> Bool
    {
      let user: [String: Any] = ["APFSCryptoUserUUID": uuid, "VolumeOwner": flag]
      return
        (try? source.requireOwner(
          account: account, administrators: admin,
          users: ["Users": Array(repeating: user, count: count)])) == owner
    }
    precondition(authenticated(true, owner))
    precondition(!authenticated(false, owner))
    precondition(!authenticated(1, owner))
    precondition(!authenticated(true, id()))
    precondition(!authenticated(true, owner, 2))
    precondition(!authenticated(true, owner, 0))
    precondition(!authenticated(true, owner, account: "other"))
    let request = FreshWholeDiskRequest(
      stubBytes: 6000 * unit, espBytes: 512 * unit,
      bootBytes: 1024 * unit, rootMinimumBytes: 10000 * unit, label: "Aurora")
    let size = 20000 * unit
    func allows(_ kind: String, _ start: UInt64, _ length: UInt64, _ device: String = "disk0s2")
      -> Bool
    {
      guard
        let rows = try? source.checkExtent(
          kind: kind, source: device, offset: start,
          length: length, request: request)
      else { return false }
      return rows.map(\.role) == [.stub, .esp, .boot, .root]
        && rows.first?.offset == start && rows.last?.end == start + length
    }
    precondition(allows("free", part.end, size))
    precondition(allows("resize", part.end - size, size))
    precondition(!allows("resize", part.end, size))
    let resumed = try source.checkExtent(
      kind: "resize", source: part.identifier,
      offset: part.end, length: size, request: request, recordedResume: true)
    precondition(resumed.first?.offset == part.end)
    precondition(!allows("replace", part.end, size))
    precondition(!allows("reinstall", part.end, size))
    precondition(!allows("free", part.end - unit, size))
    precondition(!allows("resize", part.end - size, size, "disk0s3"))
    precondition(!allows("resize", part.offset, part.size))
    precondition(!allows("resize", part.end - size, size - unit))
    precondition(!allows("free", part.end, unit))
    precondition(!allows("free", part.end + 1, size))
    precondition(!allows("free", UInt64.max - 4095, size))
    precondition(!FreshWholeDiskRequest.fits(image: 0, partition: unit))
    precondition(!FreshWholeDiskRequest.fits(image: unit + 4096, partition: unit))
    precondition(FreshWholeDiskRequest.fits(image: unit, partition: unit))
    print("Recovery source, owner, reviewed extent and removal gate passed")
  }
}
