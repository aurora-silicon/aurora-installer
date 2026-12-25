import Foundation

@main struct BootstrapOwnerCheck {
  static func main() throws {
    let first = "11111111-1111-4111-8111-111111111111"
    let second = "22222222-2222-4222-8222-222222222222"
    let sourceID = "33333333-3333-4333-8333-333333333333"
    let sourceGroup = "44444444-4444-4444-8444-444444444444"
    let bootstrap = BootstrapAuthorization(
      mode: "source-volume-owner", sourceSystemUUID: sourceID,
      sourceGroupUUID: sourceGroup, ownerUUIDs: [first, second])
    let admins: [String: Any] = ["source-owner": ["GeneratedUID": first]]
    func volume(_ id: String, group: String, role: String = "System") -> [String: Any] {
      ["VolumeUUID": id, "APFSVolumeGroupID": group, "Roles": [role]]
    }
    let sourceInfo = volume(sourceID, group: sourceGroup)
    func unexpectedUsers(_: String, _: String) -> [String: Any] {
      fatalError("must not query source ownership without a unique System volume")
    }
    func users(_ ids: [String]) -> [String: Any] {
      ["Users": ids.map { ["APFSCryptoUserUUID": $0, "VolumeOwner": true] }]
    }
    let result = try RecoveryOwnerResolver.resolve(
      admins: admins, targetUsers: users([]), bootstrap: bootstrap,
      sourceSystems: { [sourceInfo] }, sourceUsers: { _, _ in users([first]) })
    precondition(result.username == "source-owner" && result.uuid == UUID(uuidString: first))
    let pending = RecoveryOwner(username: "new-owner", uuid: UUID(uuidString: second)!)
    let firstBoot = try RecoveryOwnerResolver.resolve(
      admins: admins, targetUsers: users([]), bootstrap: bootstrap, pendingAccount: pending,
      sourceSystems: { [sourceInfo] }, sourceUsers: { _, _ in users([first]) })
    precondition(firstBoot == result)
    let authorized = try RecoveryOwnerResolver.resolve(
      admins: admins, targetUsers: users([second]), bootstrap: bootstrap, pendingAccount: pending,
      sourceSystems: { fatalError("authorized recovery account must not fall back to source") },
      sourceUsers: unexpectedUsers)
    precondition(authorized == pending)
    let actualTarget = try RecoveryOwnerResolver.resolve(
      admins: admins, targetUsers: users([first]), bootstrap: bootstrap,
      sourceSystems: { fatalError("target owner must not query source") },
      sourceUsers: unexpectedUsers)
    precondition(result == actualTarget)
    func refused(_ work: () throws -> RecoveryOwner) {
      do {
        _ = try work()
        fatalError("unexpected owner authorization")
      } catch {}
    }
    refused {
      try RecoveryOwnerResolver.resolve(
        admins: admins, targetUsers: users([first]), bootstrap: nil, pendingAccount: pending,
        sourceSystems: { fatalError("pending account requires explicitly configured bootstrap") },
        sourceUsers: unexpectedUsers)
    }
    refused {
      try RecoveryOwnerResolver.resolve(
        admins: ["forged": ["GeneratedUID": second]], targetUsers: users([]), bootstrap: bootstrap,
        sourceSystems: { [sourceInfo] }, sourceUsers: { _, _ in users([first]) })
    }
    refused {
      try RecoveryOwnerResolver.resolve(
        admins: admins, targetUsers: users([]), bootstrap: bootstrap,
        sourceSystems: { throw RecoveryOwnerError.noOwner }, sourceUsers: unexpectedUsers)
    }
    refused {
      try RecoveryOwnerResolver.resolve(
        admins: ["one": ["GeneratedUID": first], "two": ["GeneratedUID": second]],
        targetUsers: users([]), bootstrap: bootstrap,
        sourceSystems: { [sourceInfo] }, sourceUsers: { _, _ in users([first, second]) })
    }
    refused {
      try RecoveryOwnerResolver.resolve(
        admins: admins, targetUsers: users([]), bootstrap: nil,
        sourceSystems: { fatalError("implicit source fallback must not run") },
        sourceUsers: unexpectedUsers)
    }
    let unregistered = BootstrapAuthorization(
      mode: "source-volume-owner", sourceSystemUUID: sourceID,
      sourceGroupUUID: sourceGroup, ownerUUIDs: [second])
    refused {
      try RecoveryOwnerResolver.resolve(
        admins: admins, targetUsers: users([]), bootstrap: unregistered,
        sourceSystems: { [sourceInfo] }, sourceUsers: { _, _ in users([first]) })
    }
    // The old System (or a legacy boot snapshot) is gone. Only the
    // current System in this group may be used to find the Data volume.
    let currentID = "AAAAAAAA-5555-4555-8555-555555555555"
    let current = volume(currentID.lowercased(), group: sourceGroup)
    let foreign = volume(sourceID, group: second)
    let data = volume(first, group: sourceGroup, role: "Data")
    let migrated = try RecoveryOwnerResolver.resolve(
      admins: admins, targetUsers: users([]), bootstrap: bootstrap,
      sourceSystems: { [foreign, data, current] },
      sourceUsers: { system, group in
        precondition(system == currentID && group == sourceGroup)
        return users([first])
      })
    precondition(migrated == result)
    for candidates in [
      [], [foreign], [data], [current, sourceInfo], [volume("invalid", group: sourceGroup)],
      [volume("00000000-0000-0000-0000-000000000000", group: sourceGroup)],
    ] {
      refused {
        try RecoveryOwnerResolver.resolve(
          admins: admins, targetUsers: users([]), bootstrap: bootstrap,
          sourceSystems: { candidates }, sourceUsers: unexpectedUsers)
      }
    }
    refused {
      try RecoveryOwnerResolver.resolve(
        admins: admins, targetUsers: users([]), bootstrap: bootstrap,
        sourceSystems: { [current] }, sourceUsers: { _, _ in throw RecoveryOwnerError.noOwner })
    }
    for records in [
      users([]), users([second]),
      ["Users": [["APFSCryptoUserUUID": first, "VolumeOwner": false]]],
    ] {
      refused {
        try RecoveryOwnerResolver.resolve(
          admins: admins, targetUsers: users([]), bootstrap: bootstrap,
          sourceSystems: { [current] }, sourceUsers: { _, _ in records })
      }
    }
    print(
      "PASS explicit bootstrap, target precedence, replaced System, group and owner checks"
    )
  }
}
