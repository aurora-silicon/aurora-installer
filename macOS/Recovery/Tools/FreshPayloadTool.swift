import Foundation

// aurora-fresh-payload: the payload/ESP/Recovery stage of a fresh whole-disk
// installation, run as root in recoveryOS after aurora-fresh-startup filled
// the startup container. It verifies the pinned release payload and metadata,
// writes the mapped ESP payload, the signed native Recovery app and its
// InstallData, and the owner-independent install configuration.
//
//   aurora-fresh-payload --request REQUEST.json [--vendorfw-dir DIR]
//
// REQUEST carries the disk-stage request fields (disk, stubBytes, espBytes,
// bootBytes, rootMinimumBytes, label, boot/root pins), payload {source,size,
// sha256}, metadata {source,size,sha256}, deviceIdentifier, firmware,
// optional vendorFirmwareDirectory and optionally chipID or executeWindow, which must
// agree with this Mac's own chip.
// Exit 0 installed, 1 failed, 2 refused.

@main struct FreshPayloadTool {
  static func usage() -> Never {
    FileHandle.standardError.write(
      Data("usage: aurora-fresh-payload --request REQUEST.json [--vendorfw-dir DIR]\n".utf8))
    exit(64)
  }

  static func main() {
    var args = Array(CommandLine.arguments.dropFirst())
    func value(_ flag: String) -> String? {
      guard let index = args.firstIndex(of: flag), index + 1 < args.count else { return nil }
      let value = args[index + 1]
      args.removeSubrange(index...index + 1)
      return value
    }
    var tools = FreshPayloadTools()
    #if FRESH_WHOLE_DISK_TEST
      if let dir = value("--test-tools") {
        tools.disk.diskutil = dir + "/diskutil"
        tools.disk.newfsMSDOS = dir + "/newfs_msdos"
        tools.disk.nvram = dir + "/nvram"
        tools.disk.bputil = dir + "/bputil"
        tools.codesign = dir + "/codesign"
      }
      let testHardware = value("--test-hardware")
    #endif
    let cliVendorDir = value("--vendorfw-dir")
    if let cliVendorDir, cliVendorDir.isEmpty { usage() }
    guard let requestPath = value("--request"), args.isEmpty,
      let data = FileManager.default.contents(atPath: requestPath),
      let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    else { usage() }
    do {
      // The chip is this Mac's own, as the disk stage's preflight read it.
      var chipID = UInt64(0)
      #if FRESH_WHOLE_DISK_TEST
        if let path = testHardware {
          chipID = try FreshHardware.parse(FileManager.default.contents(atPath: path) ?? Data())
            .chipID
        }
      #endif
      if chipID == 0 { chipID = try FreshHardware.live().chipID }
      guard
        let (disk, request) = FreshPayloadRequest.parse(
          object, vendorDirectory: cliVendorDir, chipID: chipID)
      else {
        guard FreshPayloadRequest.parse(object, vendorDirectory: cliVendorDir) != nil else {
          usage()
        }
        throw FreshPayloadRefusal(
          message:
            "The request is for another chip or boot object than this Mac’s. Nothing was changed."
        )
      }
      let outcome = try FreshPayloadInstall.install(
        disk: disk, request: request, tools: tools, log: { print($0) })
      print(
        "Payload stage finished: \(outcome.espFiles) ESP files, \(outcome.recoveryAppFiles) Recovery app files, \(outcome.vendorFiles) vendor firmware files, plan \(outcome.planDigest)."
      )
    } catch let refusal as FreshPayloadRefusal {
      FileHandle.standardError.write(Data(("Refused: " + refusal.message + "\n").utf8))
      exit(2)
    } catch let refusal as FreshWholeDiskRefusal {
      FileHandle.standardError.write(Data(("Refused: " + refusal.message + "\n").utf8))
      exit(2)
    } catch let refusal as FreshHardwareRefusal {
      FileHandle.standardError.write(Data(("Refused: " + refusal.message + "\n").utf8))
      exit(2)
    } catch {
      FileHandle.standardError.write(Data(("Failed: " + error.localizedDescription + "\n").utf8))
      exit(1)
    }
  }
}
