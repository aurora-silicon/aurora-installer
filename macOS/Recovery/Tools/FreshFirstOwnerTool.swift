import Foundation

// aurora-fresh-owner: a read-only check for the first-owner stage after a
// fresh whole-disk installation removed macOS. It always fails closed when
// no APFS volume owner exists: Apple documents no native way to create the
// first owner or Secure Token without macOS Setup Assistant or an existing
// owner, so this command never creates an account or writes to the disk.
//
//   aurora-fresh-owner check --request REQUEST.json
//
// REQUEST holds disk, stubBytes, espBytes, bootBytes, rootMinimumBytes and
// label. Exit 0 when an existing owner can authorize the normal flow, 2 when
// the first-owner path is blocked, 64 for usage.

@main struct FreshFirstOwnerTool {
  static func usage() -> Never {
    FileHandle.standardError.write(
      Data("usage: aurora-fresh-owner check --request REQUEST.json\n".utf8))
    exit(64)
  }

  static func main() {
    var args = Array(CommandLine.arguments.dropFirst())
    func value(_ flag: String) -> String? {
      guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
      let v = args[i + 1]
      args.removeSubrange(i...i + 1)
      return v
    }
    let testTools = value("--test-tools")
    guard args.count == 3, args[0] == "check", args[1] == "--request",
      let data = FileManager.default.contents(atPath: args[2]),
      let r = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
      let disk = r["disk"] as? String, let label = r["label"] as? String, !label.isEmpty
    else { usage() }
    func number(_ value: Any?) -> UInt64 {
      guard let n = value as? NSNumber, n.int64Value > 0 else { return 0 }
      return n.uint64Value
    }
    let request = FreshWholeDiskRequest(
      stubBytes: number(r["stubBytes"]), espBytes: number(r["espBytes"]),
      bootBytes: number(r["bootBytes"]), rootMinimumBytes: number(r["rootMinimumBytes"]),
      label: label)
    var tools = FreshWholeDiskTools()
    #if FRESH_WHOLE_DISK_TEST
      if let dir = testTools {
        tools.diskutil = dir + "/diskutil"
        tools.newfsMSDOS = dir + "/newfs_msdos"
        tools.nvram = dir + "/nvram"
        tools.bputil = dir + "/bputil"
      }
    #endif
    do {
      let layout = try FreshWholeDiskInstall.read(disk, tools: tools)
      let whole = try FreshWholeDisk.plan(layout, request: request)
      guard try FreshWholeDisk.next(whole, now: layout) == .laidOut else {
        throw FreshStartupRefusal(
          message: "The disk stage isn’t finished, so no startup container can be inspected.")
      }
      let containerPlan = try FreshStartupContainer.plan(
        whole, layout: layout, request: request)
      let container = layout.containers.first { $0.uuid == containerPlan.containerUUID }
      let macOSPresent = layout.containers.contains {
        $0.uuid != containerPlan.containerUUID && $0.looksLikeMacOS
      }
      guard let dataVolume = container?.volumes.first(where: { $0.roles == ["Data"] }) else {
        throw FreshStartupRefusal(
          message:
            "The startup container has no Data volume yet; fill it before checking for an owner. Nothing was changed."
        )
      }
      let listing = try FreshWholeDiskInstall.plist(
        FreshWholeDiskInstall.run(
          tools.diskutil, ["apfs", "listUsers", dataVolume.uuid, "-plist"]))
      let users = try FreshFirstOwner.parseUsers(listing)
      let decision = FreshFirstOwner.decide(
        macOSPresent: macOSPresent, startupContainerFound: container != nil, users: users)
      let message = FreshFirstOwner.message(decision)
      print(message)
      if case .existingOwnerAvailable = decision { exit(0) }
      FileHandle.standardError.write(Data("Refused: \(message)\n".utf8))
      exit(2)
    } catch let refusal as FreshStartupRefusal {
      FileHandle.standardError.write(Data("Refused: \(refusal.message)\n".utf8))
      exit(2)
    } catch let refusal as FreshWholeDiskRefusal {
      FileHandle.standardError.write(Data("Refused: \(refusal.message)\n".utf8))
      exit(2)
    } catch {
      FileHandle.standardError.write(Data("Failed: \(error.localizedDescription)\n".utf8))
      exit(1)
    }
  }
}
