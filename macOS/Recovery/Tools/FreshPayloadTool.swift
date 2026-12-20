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
// optional vendorFirmwareDirectory and either chipID or executeWindow.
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
    #endif
    let cliVendorDir = value("--vendorfw-dir")
    if let cliVendorDir, cliVendorDir.isEmpty { usage() }
    guard let requestPath = value("--request"), args.isEmpty,
      let data = FileManager.default.contents(atPath: requestPath),
      let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    else { usage() }
    func number(_ key: String) -> UInt64 {
      guard let value = object[key] as? NSNumber, value.int64Value > 0 else { return 0 }
      return value.uint64Value
    }
    func file(_ key: String) -> FreshPayloadFile? {
      guard let item = object[key] as? [String: Any],
        let source = item["source"] as? String, !source.isEmpty,
        let size = item["size"] as? NSNumber, size.int64Value > 0,
        let sha = item["sha256"] as? String, sha.count == 64
      else { return nil }
      return FreshPayloadFile(source: source, size: size.uint64Value, sha256: sha.lowercased())
    }
    func imagePin(_ key: String) -> FreshPayloadImagePin? {
      guard let item = object[key] as? [String: Any],
        let size = item["size"] as? NSNumber, size.int64Value > 0,
        let sha = item["sha256"] as? String, sha.count == 64
      else { return nil }
      return FreshPayloadImagePin(size: size.uint64Value, sha256: sha.lowercased())
    }
    guard let disk = object["disk"] as? String, !disk.isEmpty,
      let label = object["label"] as? String, !label.isEmpty,
      let payload = file("payload"), let metadata = file("metadata"),
      let boot = imagePin("boot"), let root = imagePin("root"),
      let deviceIdentifier = object["deviceIdentifier"] as? String, !deviceIdentifier.isEmpty,
      let firmware = object["firmware"] as? String, !firmware.isEmpty
    else { usage() }
    let chipID: UInt64
    if let raw = object["chipID"] as? NSNumber, raw.int64Value > 0 {
      chipID = raw.uint64Value
    } else if let executeWindow = object["executeWindow"] as? Bool {
      chipID = executeWindow ? 0x8132 : 0x8103
    } else if let executeWindow = object["executeWindow"] as? NSNumber {
      chipID = executeWindow.boolValue ? 0x8132 : 0x8103
    } else {
      usage()
    }
    let allowCustomBootArguments =
      (object["allowCustomBootArguments"] as? Bool
        ?? (object["allowCustomBootArguments"] as? NSNumber)?.boolValue)
      ?? (deviceIdentifier == "apple,j700")
    let payloadName =
      object["payloadName"] as? String
      ?? URL(fileURLWithPath: payload.source).lastPathComponent
    let requestVendorDir: String?
    if let cliVendorDir {
      requestVendorDir = cliVendorDir
    } else if let raw = object["vendorFirmwareDirectory"] as? String {
      guard !raw.isEmpty else { usage() }
      requestVendorDir = raw
    } else {
      requestVendorDir = nil
    }
    let request = FreshPayloadRequest(
      wholeDisk: FreshWholeDiskRequest(
        stubBytes: number("stubBytes"), espBytes: number("espBytes"),
        bootBytes: number("bootBytes"), rootMinimumBytes: number("rootMinimumBytes"), label: label),
      payload: payload, metadata: metadata, boot: boot, root: root,
      deviceIdentifier: deviceIdentifier, firmware: firmware, chipID: chipID,
      allowCustomBootArguments: allowCustomBootArguments, payloadName: payloadName,
      vendorFirmwareDirectory: requestVendorDir)
    do {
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
    } catch {
      FileHandle.standardError.write(Data(("Failed: " + error.localizedDescription + "\n").utf8))
      exit(1)
    }
  }
}
