import Foundation

#if canImport(Darwin)
  import Darwin
#else
  import Glibc
#endif

// aurora-fresh-owner: the first-owner and recovery-account stage of a fresh
// whole-disk installation, plus a read-only check.
//
//   aurora-fresh-owner check --request REQUEST.json
//   aurora-fresh-owner keybag --request REQUEST.json    < password
//   aurora-fresh-owner prepare --request REQUEST.json   < password
//   aurora-fresh-owner enroll --request REQUEST.json    < password
//
// REQUEST holds disk, stubBytes, espBytes, bootBytes, rootMinimumBytes and
// label. `keybag`, `prepare` and `enroll` also need username and
// deviceIdentifier. `keybag` (run as root in System Recovery after
// aurora-fresh-payload, before the reboot into the new startup container's
// paired Recovery) gives the startup container's Data volume its APFS keybag,
// which the paired Recovery's ownerless SEP state can refuse. `prepare` (run
// as root in the new startup container's paired Recovery after
// aurora-fresh-payload) creates the offline recovery account, the first
// native Secure Access Token and local boot policy, and attempts the native
// ownership handoff. `enroll` (run as root in the same paired Recovery)
// authorizes bputil and kmutil as the owner with that password. It
// takes the boot object, Stage 2 path and custom boot-argument policy from
// the configuration the payload stage wrote on the installation, and refuses
// unless this Mac's chip (from its device tree) uses that boot object; none
// of that is read from REQUEST. Exit 0 success, 1 failed, 2 refused, 64 usage.

private var savedPasswordTermios = termios()
private var hasSavedPasswordTermios: sig_atomic_t = 0

private func restorePasswordTermiosOnSignal(_ sig: Int32) {
  if hasSavedPasswordTermios != 0 {
    var restored = savedPasswordTermios
    _ = tcsetattr(STDIN_FILENO, TCSANOW, &restored)
    hasSavedPasswordTermios = 0
  }
  _ = signal(sig, SIG_DFL)
  _ = raise(sig)
}

@main struct FreshFirstOwnerTool {
  static func usage() -> Never {
    FileHandle.standardError.write(
      Data(
        ("usage: aurora-fresh-owner check|keybag|prepare|enroll --request REQUEST.json"
          + " [--accept-recovery-lockout]\n")
          .utf8))
    exit(64)
  }

  private static func readPassword() -> Data? {
    let isTTY = isatty(STDIN_FILENO) != 0
    var original = termios()
    var echoDisabled = false
    let handledSignals: [Int32] = [SIGINT, SIGTERM, SIGHUP, SIGQUIT]
    var previousHandlers: [(Int32, (@convention(c) (Int32) -> Void)?)] = []
    if isTTY {
      guard tcgetattr(STDIN_FILENO, &original) == 0 else {
        FileHandle.standardError.write(
          Data("Failed: terminal echo couldn't be disabled for password input.\n".utf8))
        exit(1)
      }
      savedPasswordTermios = original
      hasSavedPasswordTermios = 1
      for sig in handledSignals {
        previousHandlers.append((sig, signal(sig, restorePasswordTermiosOnSignal)))
      }
      var hidden = original
      hidden.c_lflag &= ~tcflag_t(ECHO)
      guard tcsetattr(STDIN_FILENO, TCSANOW, &hidden) == 0 else {
        hasSavedPasswordTermios = 0
        for (sig, handler) in previousHandlers {
          _ = signal(sig, handler)
        }
        FileHandle.standardError.write(
          Data("Failed: terminal echo couldn't be disabled for password input.\n".utf8))
        exit(1)
      }
      echoDisabled = true
    }
    defer {
      if echoDisabled {
        var restored = original
        _ = tcsetattr(STDIN_FILENO, TCSANOW, &restored)
        hasSavedPasswordTermios = 0
        for (sig, handler) in previousHandlers {
          _ = signal(sig, handler)
        }
        FileHandle.standardError.write(Data("\n".utf8))
      }
    }
    guard let line = readLine(), let password = line.data(using: .utf8), !password.isEmpty else {
      return nil
    }
    return password
  }

  static func main() {
    var args = Array(CommandLine.arguments.dropFirst())
    func value(_ flag: String) -> String? {
      guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
      let v = args[i + 1]
      args.removeSubrange(i...i + 1)
      return v
    }
    let acceptsRecoveryLockout = args.contains("--accept-recovery-lockout")
    args.removeAll { $0 == "--accept-recovery-lockout" }
    let testTools = value("--test-tools")
    let testHardware = value("--test-hardware")
    guard args.count == 3, ["check", "keybag", "prepare", "enroll"].contains(args[0]),
      args[1] == "--request",
      let data = FileManager.default.contents(atPath: args[2]),
      let r = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
      let disk = r["disk"] as? String, let label = r["label"] as? String, !label.isEmpty
    else { usage() }
    let command = args[0]
    func number(_ value: Any?) -> UInt64 {
      guard let n = value as? NSNumber, n.int64Value > 0 else { return 0 }
      return n.uint64Value
    }
    let wholeDisk = FreshWholeDiskRequest(
      stubBytes: number(r["stubBytes"]), espBytes: number(r["espBytes"]),
      bootBytes: number(r["bootBytes"]), rootMinimumBytes: number(r["rootMinimumBytes"]),
      label: label)
    var tools = FreshOwnerTools()
    #if FRESH_WHOLE_DISK_TEST
      if let dir = testTools {
        tools.disk.diskutil = dir + "/diskutil"
        tools.disk.newfsMSDOS = dir + "/newfs_msdos"
        tools.disk.nvram = dir + "/nvram"
        tools.disk.bputil = dir + "/bputil"
        tools.dscl = dir + "/dscl"
        tools.bless = dir + "/bless"
        tools.updatePreboot = dir + "/diskutil"
        tools.disk.systemProfiler = dir + "/system_profiler"
        tools.disk.mount = dir + "/mount"
        tools.kmutil = dir + "/kmutil"
        tools.grantFirstSEP = { nodePath, username, uid, password in
          let result = try FreshCommand.captured(
            dir + "/sep-credential", [nodePath, username, uid], input: password)
          guard result.status == 0 else {
            let detail = String(decoding: result.output, as: UTF8.self)
              .trimmingCharacters(in: .whitespacesAndNewlines)
            let reason =
              detail.isEmpty ? "." : ": \(detail)\(detail.hasSuffix(".") ? "" : ".")"
            throw FreshPayloadRefusal(
              message: "The first Secure Access Token and local boot policy couldn’t be created"
                + reason
                + " The account and journal were preserved.")
          }
        }
        // A disk-image test is neither root nor recoveryOS; its bputil
        // stand-in still has to report the paired recoveryOS.
        tools.isRoot = { true }
        tools.inRecovery = { true }
      }
      if let path = testHardware {
        tools.hardware = {
          try FreshHardware.parse(FileManager.default.contents(atPath: path) ?? Data())
        }
      }
    #else
      _ = (testTools, testHardware)
    #endif
    do {
      if command == "check" {
        let layout = try FreshWholeDiskInstall.read(disk, tools: tools.disk)
        let whole = try FreshWholeDisk.plan(layout, request: wholeDisk, stubCheckedByJournal: true)
        guard
          try FreshWholeDisk.next(whole, now: layout, stubCheckedByJournal: true)
            == .laidOut
        else {
          throw FreshStartupRefusal(
            message: "The disk stage isn’t finished, so no startup container can be inspected.")
        }
        let containerPlan = try FreshStartupContainer.plan(
          whole, layout: layout, request: wholeDisk)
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
            tools.disk.diskutil, ["apfs", "listUsers", dataVolume.uuid, "-plist"]))
        let users = try FreshFirstOwner.parseUsers(listing)
        let decision = FreshFirstOwner.decide(
          macOSPresent: macOSPresent, startupContainerFound: container != nil, users: users)
        let message = FreshFirstOwner.message(decision)
        print(message)
        if case .existingOwnerAvailable = decision { exit(0) }
        FileHandle.standardError.write(Data("Refused: \(message)\n".utf8))
        exit(2)
      }
      guard let username = r["username"] as? String, !username.isEmpty,
        let deviceIdentifier = r["deviceIdentifier"] as? String, !deviceIdentifier.isEmpty
      else { usage() }
      let request = FreshOwnerRequest(
        wholeDisk: wholeDisk, username: username, deviceIdentifier: deviceIdentifier)
      guard let password = readPassword() else { usage() }
      if command == "keybag" {
        try FreshOwnerEnroll.keybag(
          disk: disk, request: request, password: password, tools: tools, log: { print($0) })
        print("Data volume keybag ready.")
      } else if command == "prepare" {
        let outcome = try FreshOwnerEnroll.prepare(
          disk: disk, request: request, password: password, tools: tools,
          acceptsRecoveryLockout: acceptsRecoveryLockout, log: { print($0) })
        print(
          "Owner prepared: \(outcome.username) (\(outcome.generatedUID)), owner verified: \(outcome.ownerVerified)."
        )
      } else {
        try FreshOwnerEnroll.enrollBooted(
          disk: disk, request: request, password: password, tools: tools, log: { print($0) })
        print("Startup software enrollment finished.")
      }
    } catch let refusal as FreshPayloadRefusal {
      FileHandle.standardError.write(Data(("Refused: " + refusal.message + "\n").utf8))
      exit(2)
    } catch let refusal as FreshStartupRefusal {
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
