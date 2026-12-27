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
      persist: { updated in
        calls.append("persist")
        precondition(updated["recoveryAccountDeferred"] as? Bool == true)
        precondition(updated["recoveryAccountRequired"] as? Bool == true)
        precondition(updated["stage1SHA256"] as? String == "unchanged")
      }, restart: { calls.append("restart") })
    precondition(calls == ["persist", "restart"])
    var skipped = original
    skipped["recoveryAccountDeferred"] = true
    for phase in ["prepared", "awaiting-ownership"] {
      var writes = 0
      try RecoveryAccountRestart.resume(phase: phase, receipt: skipped) { updated in
        writes += 1
        precondition(updated["recoveryAccountDeferred"] as? Bool == false)
        precondition(updated["recoveryAccountRequired"] as? Bool == true)
        precondition(updated["stage1SHA256"] as? String == "unchanged")
        precondition(updated["status"] as? String == "installed")
      }
      precondition(writes == 1)
      try RecoveryAccountRestart.resume(phase: phase, receipt: original) { _ in
        preconditionFailure("An ordinary setup rewrote the receipt")
      }
      do {
        try RecoveryAccountRestart.resume(phase: phase, receipt: skipped) { _ in
          throw Injected.failure
        }
        preconditionFailure("Offered Startup Disk after losing the resume request")
      } catch Injected.failure {}
      do {
        try RecoveryAccountRestart.resume(phase: phase, receipt: ["status": "installed"]) { _ in
          preconditionFailure("Changed a receipt without an account request")
        }
        preconditionFailure("Resumed an unrelated receipt")
      } catch is RecoveryFailure {}
    }
    for phase in ["allocating", "creating", "finalized"] {
      try RecoveryAccountRestart.resume(phase: phase, receipt: skipped) { _ in
        preconditionFailure("Changed deferral outside the authorization handoff")
      }
    }
    for (receipt, pending) in [
      (["status": "prepared"], false), (["status": "installed"], true),
    ] {
      do {
        try RecoveryAccountRestart.perform(
          receipt: receipt, hasPendingInstallation: pending, isTargetDefault: { true },
          persist: { _ in preconditionFailure("Unfinished setup changed") },
          restart: { preconditionFailure("Unfinished setup restarted") })
        preconditionFailure("Unfinished setup accepted")
      } catch is RecoveryFailure {}
    }
    do {
      try RecoveryAccountRestart.perform(
        receipt: original, hasPendingInstallation: false, isTargetDefault: { true },
        persist: { _ in throw Injected.failure },
        restart: { preconditionFailure("Unsaved deferral restarted") })
      preconditionFailure("Write failure lost")
    } catch Injected.failure {}
    calls = []
    do {
      try RecoveryAccountRestart.perform(
        receipt: original, hasPendingInstallation: false, isTargetDefault: { true },
        persist: { _ in calls.append("persist") }, restart: { throw Injected.failure })
      preconditionFailure("Restart failure lost")
    } catch Injected.failure {}
    precondition(calls == ["persist"])
    do {
      try RecoveryAccountRestart.perform(
        receipt: original, hasPendingInstallation: false, isTargetDefault: { false },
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
        }, persist: { _ in },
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
      restart: { calls.append("restart") })
    precondition(calls == ["default", "verify", "default", "restart"])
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
        restart: { preconditionFailure("Changed startup target restarted") })
      preconditionFailure("Changed direct startup target accepted")
    } catch is RecoveryFailure {}
    print("PASS restart ordering, deferred account resume and no restart before committed setup")
  }
}
