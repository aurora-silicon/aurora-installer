import Foundation

struct RecoveryFailure: Error { let message: String }

@main struct RecoveryAccountRestartCheck {
  enum Injected: Error { case failure }
  static func main() throws {
    let original: [String: Any] = [
      "status": "installed", "recoveryAccountRequired": true, "stage1SHA256": "unchanged",
    ]
    var calls = [String]()
    try RecoveryAccountRestart.perform(
      receipt: original, hasPendingInstallation: false, isTargetDefault: { true },
      verifyNoAccount: { calls.append("no account") },
      persist: { updated in
        calls.append("persist")
        precondition(updated["recoveryAccountDeferred"] as? Bool == true)
        precondition(updated["recoveryAccountRequired"] as? Bool == true)
        precondition(updated["stage1SHA256"] as? String == "unchanged")
      }, restart: { calls.append("restart") })
    precondition(calls == ["no account", "persist", "no account", "restart"])
    for (receipt, pending) in [
      (["status": "prepared"], false), (["status": "installed"], true),
    ] {
      do {
        try RecoveryAccountRestart.perform(
          receipt: receipt, hasPendingInstallation: pending, isTargetDefault: { true },
          verifyNoAccount: {},
          persist: { _ in preconditionFailure("Unfinished setup changed") },
          restart: { preconditionFailure("Unfinished setup restarted") })
        preconditionFailure("Unfinished setup accepted")
      } catch is RecoveryFailure {}
    }
    do {
      try RecoveryAccountRestart.perform(
        receipt: original, hasPendingInstallation: false, isTargetDefault: { true },
        verifyNoAccount: {},
        persist: { _ in throw Injected.failure },
        restart: { preconditionFailure("Unsaved deferral restarted") })
      preconditionFailure("Write failure lost")
    } catch Injected.failure {}
    calls = []
    do {
      try RecoveryAccountRestart.perform(
        receipt: original, hasPendingInstallation: false, isTargetDefault: { true },
        verifyNoAccount: {},
        persist: { _ in calls.append("persist") }, restart: { throw Injected.failure })
      preconditionFailure("Restart failure lost")
    } catch Injected.failure {}
    precondition(calls == ["persist"])
    do {
      try RecoveryAccountRestart.perform(
        receipt: original, hasPendingInstallation: false, isTargetDefault: { false },
        verifyNoAccount: {},
        persist: { _ in preconditionFailure("Wrong boot target persisted") },
        restart: { preconditionFailure("Wrong boot target restarted") })
      preconditionFailure("Unselected target accepted")
    } catch is RecoveryFailure {}
    var reads = 0
    do {
      try RecoveryAccountRestart.perform(
        receipt: original, hasPendingInstallation: false,
        isTargetDefault: {
          reads += 1
          return reads == 1
        }, verifyNoAccount: {}, persist: { _ in },
        restart: { preconditionFailure("Changed boot target restarted") })
      preconditionFailure("Changed target accepted")
    } catch is RecoveryFailure {}
    calls = []
    try RecoveryDirectRestart.perform(
      receipt: original, hasPendingInstallation: false,
      verifyBundle: { calls.append("verify") },
      isTargetDefault: {
        calls.append("default")
        return true
      },
      verifyOwnership: { calls.append("owner") },
      restart: { calls.append("restart") })
    precondition(calls == ["default", "verify", "owner", "default", "restart"])
    for (receipt, pending, bundleValid, targetDefault) in [
      (["status": "prepared"], false, true, true),
      (["status": "installed"], true, true, true),
      (original, false, false, true),
      (original, false, true, false),
    ] {
      do {
        try RecoveryDirectRestart.perform(
          receipt: receipt, hasPendingInstallation: pending,
          verifyBundle: { if !bundleValid { throw Injected.failure } },
          isTargetDefault: { targetDefault },
          verifyOwnership: {},
          restart: { preconditionFailure("Invalid direct restart proceeded") })
        preconditionFailure("Invalid direct restart accepted")
      } catch is RecoveryFailure {} catch Injected.failure {}
    }
    var directReads = 0
    do {
      try RecoveryDirectRestart.perform(
        receipt: original, hasPendingInstallation: false,
        verifyBundle: {},
        isTargetDefault: {
          directReads += 1
          return directReads == 1
        },
        verifyOwnership: {},
        restart: { preconditionFailure("Changed startup target restarted") })
      preconditionFailure("Changed direct startup target accepted")
    } catch is RecoveryFailure {}
    try RecoveryAccountRestart.requireOwnership(account: nil, allowMissing: true) {
      preconditionFailure("Checked ownership on an installation without an account")
    }
    let refused: [(String, Bool)?] = [
      nil, ("allocating", false), ("creating", false), ("prepared", false),
      ("awaiting-ownership", true), ("finalized", false),
    ]
    for account in refused {
      do {
        try RecoveryDirectRestart.perform(
          receipt: original, hasPendingInstallation: false,
          verifyBundle: {}, isTargetDefault: { true },
          verifyOwnership: {
            try RecoveryAccountRestart.requireOwnership(account: account, allowMissing: false) {
              preconditionFailure("Read APFS before checking password verification")
            }
          },
          restart: { preconditionFailure("Incomplete owner restarted") })
        preconditionFailure("Incomplete owner accepted")
      } catch let error as RecoveryFailure {
        precondition(error.message.contains("ownership isn’t verified"))
      }
    }
    try RecoveryAccountRestart.requireOwnership(
      account: ("finalized", true), allowMissing: false, verify: {})
    do {
      try RecoveryAccountRestart.requireOwnership(
        account: ("finalized", true), allowMissing: false, verify: { throw Injected.failure })
      preconditionFailure("APFS ownership readback failure accepted")
    } catch let error as RecoveryFailure {
      precondition(error.message.contains("ownership isn’t verified"))
    }
    for accountAppearsAfterSave in [false, true] {
      var saved = false
      do {
        try RecoveryAccountRestart.perform(
          receipt: original, hasPendingInstallation: false, isTargetDefault: { true },
          verifyNoAccount: {
            if !accountAppearsAfterSave || saved {
              throw RecoveryAccountRestart.ownershipIncomplete
            }
          },
          persist: { _ in saved = true },
          restart: { preconditionFailure("Defer bypassed an existing account") })
        preconditionFailure("Existing account deferred")
      } catch is RecoveryFailure {
        precondition(saved == accountAppearsAfterSave)
      }
    }
    print("PASS restart ordering, deferred account resume and no restart before committed setup")
    print("PASS incomplete, unauthenticated or unverifiable account cannot restart")
  }
}
