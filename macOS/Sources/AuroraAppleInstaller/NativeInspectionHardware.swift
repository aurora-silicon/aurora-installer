#if os(macOS)
  import Foundation
  import IOKit

  extension NativeInspectionHardware {
    static func live() throws -> Self {
      try live(selected: AuroraRecoveryInstall.session?.choice)
    }

    static func live(selected: AuroraRecoveryChoice?) throws -> Self {
      let entry = IORegistryEntryFromPath(kIOMainPortDefault, "IODeviceTree:/chosen")
      guard entry != 0 else { throw NativeInspectionError.invalidPolicy }
      defer { IOObjectRelease(entry) }
      func bytes(_ name: String) -> Data? {
        IORegistryEntryCreateCFProperty(entry, name as CFString, kCFAllocatorDefault, 0)?
          .takeRetainedValue() as? Data
      }
      guard let chip = bytes("chip-id"), [4, 8].contains(chip.count) else {
        throw NativeInspectionError.invalidPolicy
      }
      let chipID = chip.enumerated().reduce(UInt64(0)) { value, item in
        value | (UInt64(item.element) << (8 * item.offset))
      }
      let boot = bytes("system-firmware-version").flatMap {
        String(data: Data($0.prefix { $0 != 0 }), encoding: .utf8)
      }
      func version(_ path: String, _ key: String) -> String? {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)), data.count <= 65_536,
          let plist = try? PropertyListSerialization.propertyList(from: data, format: nil)
            as? [String: Any]
        else { return nil }
        return plist[key] as? String
      }
      if let selected {
        let disks = MacRemovalDiskOperator()
        let snapshot = try disks.readSnapshot(maximumPartitions: 4096, system: selected.system)
        try selected.checked(snapshot)
        let stores = snapshot.partitions.filter { $0.type == "Apple_APFS_ISC" }
        guard stores.count == 1, let store = stores.first,
          let isc = snapshot.containers.first(where: { $0.storeUUID == store.uuid }),
          isc.volumes.filter({ $0.name == "iSCPreboot" }).count == 1,
          let preboot = isc.volumes.first(where: { $0.name == "iSCPreboot" })
        else { throw AuroraRecoveryError.firmware }
        return try disks.withVolume(
          preboot.identifier, uuid: preboot.uuid,
          belongs: { info in
            let stores = info["APFSPhysicalStores"] as? [[String: Any]]
            return stores?.count == 1
              && stores?.first?["APFSPhysicalStore"] as? String == store.identifier
          },
          read: { tree in
            func field(_ file: String, _ key: String) throws -> String {
              guard let bytes = try tree.read(["SFR", "current", file], limit: 65536),
                let plist = try PropertyListSerialization.propertyList(from: bytes, format: nil)
                  as? [String: Any],
                let result = plist[key] as? String, !result.isEmpty
              else { throw AuroraRecoveryError.firmware }
              return result
            }
            // Neither the running Recovery nor the selected System version
            // can stand in for firmware measured on this Mac.
            return try Self(
              chipID: chipID, bootVersion: boot, macOSVersion: nil,
              recoveryVersion: field("RestoreVersion.plist", "RestoreLongVersion"),
              mainFirmwareVersion: field("SystemVersion.plist", "ProductVersion"))
          })
      }
      return Self(
        chipID: chipID, bootVersion: boot,
        macOSVersion: version("/System/Library/CoreServices/SystemVersion.plist", "ProductVersion"),
        recoveryVersion: version(
          "/System/Volumes/iSCPreboot/SFR/current/RestoreVersion.plist", "RestoreLongVersion"),
        mainFirmwareVersion: version(
          "/System/Volumes/iSCPreboot/SFR/current/SystemVersion.plist", "ProductVersion"))
    }
  }
#endif
