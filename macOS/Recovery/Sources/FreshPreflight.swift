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
  private static func refuse(_ message: String) -> FreshWholeDiskRefusal {
    FreshWholeDiskRefusal(message: message)
  }

  /// Reads only. Refuses unless the later stages' requests are for this disk
  /// plan and this Mac, the restore image is the pinned one and its release
  /// key authenticates it, the payload and metadata match their pins and
  /// qualify this board on the system firmware it runs, and the payload holds
  /// the boot and root images the disk stage is about to write.
  static func check(
    request: FreshWholeDiskRequest, boot: FreshWholeDiskImage, root: FreshWholeDiskImage,
    stages: FreshLaterStages, hardware: FreshHardwareIdentity, systemFirmware: String
  ) throws {
    guard stages.startup.wholeDisk == request, stages.payload.wholeDisk == request else {
      throw refuse(
        "The startup-container or payload request plans a different disk layout than this one. Nothing was changed."
      )
    }
    for (image, pin, name) in [
      (boot, stages.payload.boot, "boot"), (root, stages.payload.root, "root"),
    ] {
      guard image.size == pin.size, image.sha256.lowercased() == pin.sha256.lowercased() else {
        throw refuse(
          "The payload request pins another \(name) image than this stage writes. Nothing was changed."
        )
      }
    }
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
      let source = try FreshRestoreImageSource.open(stages.image)
      _ = try FreshStartupInstall.preflight(
        request: stages.startup, source: source, archiveKey: stages.archiveKey)
      _ = try FreshPayloadInstall.preflight(stages.payload)
    } catch let refusal as FreshStartupRefusal {
      throw refuse(refusal.message)
    } catch let refusal as FreshPayloadRefusal {
      let text = refusal.message
      throw refuse(text.hasSuffix("Nothing was changed.") ? text : text + " Nothing was changed.")
    } catch let refusal as FreshWholeDiskRefusal {
      throw refusal
    } catch {
      throw refuse(
        "The later stages’ inputs couldn’t be read (\(error.localizedDescription)). Nothing was changed."
      )
    }
  }
}
