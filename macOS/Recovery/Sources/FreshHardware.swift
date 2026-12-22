import Foundation

#if canImport(IOKit)
  import IOKit
#endif

/// What this Mac's boot firmware says it is: read from `IODeviceTree`, never
/// from a request. A fresh whole-disk installation compares every request's
/// chip, board and device with it before anything is deleted or enrolled.
struct FreshHardwareIdentity: Equatable {
  let chipID: UInt64
  let boardID: UInt64
  /// The device tree root's `compatible` strings, e.g. `J293AP`, `MacBookPro17,1`.
  let compatible: [String]
}

struct FreshHardwareRefusal: Error, LocalizedError, Equatable {
  let message: String
  var errorDescription: String? { message }
}

enum FreshHardware {
  private static func refuse(_ message: String) -> FreshHardwareRefusal {
    FreshHardwareRefusal(message: message)
  }

  /// The identity in a test's JSON file: chipID, boardID, compatible.
  static func parse(_ data: Data) throws -> FreshHardwareIdentity {
    guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
      let chip = object["chipID"] as? NSNumber, chip.int64Value > 0,
      let board = object["boardID"] as? NSNumber, board.int64Value >= 0,
      let compatible = object["compatible"] as? [String]
    else { throw refuse("The hardware identity isn’t readable. Nothing was changed.") }
    return FreshHardwareIdentity(
      chipID: chip.uint64Value, boardID: board.uint64Value, compatible: compatible)
  }

  /// This Mac, from `IODeviceTree:/chosen` and the device tree root.
  static func live() throws -> FreshHardwareIdentity {
    #if canImport(IOKit)
      func bytes(_ path: String, _ name: String) -> Data? {
        let entry = IORegistryEntryFromPath(kIOMainPortDefault, path)
        guard entry != 0 else { return nil }
        defer { IOObjectRelease(entry) }
        return IORegistryEntryCreateCFProperty(entry, name as CFString, kCFAllocatorDefault, 0)?
          .takeRetainedValue() as? Data
      }
      func number(_ data: Data?) -> UInt64? {
        guard let data, [4, 8].contains(data.count) else { return nil }
        return data.enumerated().reduce(UInt64(0)) { $0 | UInt64($1.element) << (8 * $1.offset) }
      }
      guard let chip = number(bytes("IODeviceTree:/chosen", "chip-id")), chip > 0,
        let board = number(bytes("IODeviceTree:/chosen", "board-id"))
      else {
        throw refuse("This Mac’s chip and board couldn’t be read. Nothing was changed.")
      }
      let names = (bytes("IODeviceTree:/", "compatible") ?? Data())
        .split(separator: 0).compactMap { String(data: Data($0), encoding: .utf8) }
      return FreshHardwareIdentity(chipID: chip, boardID: board, compatible: names)
    #else
      throw refuse("This Mac’s chip and board can be read only on macOS. Nothing was changed.")
    #endif
  }

  /// `apple,j293` names the board whose device tree says `J293AP`.
  static func matches(deviceIdentifier: String, compatible: [String]) -> Bool {
    let wanted = deviceIdentifier.lowercased()
    guard wanted.hasPrefix("apple,"), wanted.count > 6 else { return false }
    let board = String(wanted.dropFirst(6))
    return compatible.contains {
      let name = $0.lowercased()
      return name == board || name == board + "ap" || name == wanted
    }
  }

  /// Refuses a request made for another chip, board or device.
  static func require(
    _ identity: FreshHardwareIdentity, chipID: UInt64? = nil, boardID: UInt64? = nil,
    deviceIdentifier: String? = nil
  ) throws {
    if let chipID, chipID != identity.chipID {
      throw refuse(
        "The release inputs are for chip 0x\(String(chipID, radix: 16)), but this Mac’s chip is 0x\(String(identity.chipID, radix: 16)). Nothing was changed."
      )
    }
    if let boardID, boardID != identity.boardID {
      throw refuse(
        "The release inputs are for board 0x\(String(boardID, radix: 16)), but this Mac’s board is 0x\(String(identity.boardID, radix: 16)). Nothing was changed."
      )
    }
    if let deviceIdentifier,
      !matches(deviceIdentifier: deviceIdentifier, compatible: identity.compatible)
    {
      throw refuse(
        "The release inputs are for \(deviceIdentifier), but this Mac is \(identity.compatible.first ?? "unknown"). Nothing was changed."
      )
    }
  }
}
