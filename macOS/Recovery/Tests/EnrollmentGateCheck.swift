import Foundation

@main struct EnrollmentGateCheck {
  enum FixtureFailure: Error { case selectionFailed }
  static func main() throws {
    func check(
      _ policy: String?, _ expected: EnrollmentGateIssue?, recovery: Bool = true, root: Bool = true
    ) {
      precondition(
        EnrollmentGate.issue(isRecovery: recovery, isRoot: root, policy: policy) == expected)
    }
    check(nil, .notRecovery, recovery: false)
    check(nil, .rootRequired, root: false)
    check(nil, .cannotVerify)
    check("Current OS environment: macOS\nPairing: Paired", .notRecovery)
    check("Current OS environment: one true recoveryOS\nPairing: Paired", nil)
    check(" OS Type : one true recoveryOS\r\n Pairing : Paired\r\n", nil)
    check("Current OS environment: ordinary recoveryOS\nPairing: Paired", .powerButtonRequired)
    check("OS Type: recoveryOS\nPairing: Paired", .powerButtonRequired)
    check("OS Type: one true recoveryOS\nPairing: Unpaired", .wrongPair)
    check("OS Type: ordinary recoveryOS\nPairing: Not Paired", .wrongPair)
    check("Warning: use one true recoveryOS\nPairing: Paired", .cannotVerify)
    check("OS Type: not one true recoveryOS\nPairing: Paired", .cannotVerify)
    check("OS Type: one true recoveryOS\nPairing: Not Paired\nOther: Paired", .cannotVerify)
    check(
      "OS Type: one true recoveryOS\nCurrent OS environment: ordinary recoveryOS\nPairing: Paired",
      .powerButtonRequired)
    check("Current OS environment: one true recoveryOS\nOS Type: Paired", nil)
    check(
      "Current OS environment: one true recoveryOS\nCurrent OS environment: ordinary recoveryOS\nPairing: Paired",
      .cannotVerify)
    check("OS Type: one true recoveryOS\nPairing: Paired eventually", .cannotVerify)

    let group = "6B5564C4-E829-4111-9257-8C880410F5E4"
    let zeroKEK = "00000000-0000-0000-0000-000000000000"
    let localNonce = String(repeating: "5B03", count: 24)
    let remoteNonce = String(repeating: "077E", count: 24)
    func firstOwnerPolicy(
      environment: String = "one true recoveryOS", pairing: String = "Not Paired",
      integrity: String = "Valid", vuid: String = group, kuid: String = zeroKEK,
      currentLocalNonce: String = localNonce, policyLocalNonce: String = localNonce,
      currentRemoteNonce: String = remoteNonce, policyRemoteNonce: String = remoteNonce
    ) -> String {
      """
      Current local policy:
      OS environment:
      OS Type                                       : \(environment)
      OS Pairing Status                             : \(pairing)
      Local Policy Nonce Hash                 (lpnh): \(currentLocalNonce)
      Remote Policy Nonce Hash                (rpnh): \(currentRemoteNonce)
      Recovery OS Policy Nonce Hash           (ronh): \(String(repeating: "43D4", count: 24))

      Local policy:
      Pairing Integrity                             : \(integrity)
      Signature Type                                : BAA
      Volume Group UUID                       (vuid): \(vuid)
      KEK Group UUID                          (kuid): \(kuid)
      Local Policy Nonce Hash                 (lpnh): \(policyLocalNonce)
      Remote Policy Nonce Hash                (rpnh): \(policyRemoteNonce)
      """
    }
    func firstOwner(
      _ policy: String?, _ expected: EnrollmentGateIssue?, groupUUID: String = group,
      recovery: Bool = true, root: Bool = true
    ) {
      precondition(
        EnrollmentGate.firstOwnerIssue(
          isRecovery: recovery, isRoot: root, policy: policy, groupUUID: groupUUID) == expected)
    }
    firstOwner(firstOwnerPolicy(), nil)
    firstOwner(firstOwnerPolicy(), nil, groupUUID: group.lowercased())
    firstOwner(firstOwnerPolicy(pairing: "Paired"), nil)
    firstOwner(nil, .cannotVerify)
    firstOwner(firstOwnerPolicy(), .notRecovery, recovery: false)
    firstOwner(firstOwnerPolicy(), .rootRequired, root: false)
    firstOwner(firstOwnerPolicy(environment: "ordinary recoveryOS"), .wrongPair)
    firstOwner(firstOwnerPolicy(pairing: "Unpaired"), .wrongPair)
    firstOwner(firstOwnerPolicy(integrity: "Invalid"), .wrongPair)
    firstOwner(firstOwnerPolicy(vuid: "11111111-2222-4333-8444-555555555555"), .wrongPair)
    firstOwner(firstOwnerPolicy(kuid: "11111111-2222-4333-8444-555555555555"), .wrongPair)
    firstOwner(firstOwnerPolicy(currentLocalNonce: String(repeating: "AA", count: 48)), .wrongPair)
    firstOwner(firstOwnerPolicy(policyLocalNonce: String(repeating: "AA", count: 48)), .wrongPair)
    firstOwner(firstOwnerPolicy(currentRemoteNonce: String(repeating: "BB", count: 48)), .wrongPair)
    firstOwner(firstOwnerPolicy(policyRemoteNonce: String(repeating: "BB", count: 48)), .wrongPair)
    firstOwner(
      "Current local policy:\nOS Type: one true recoveryOS\nOS Pairing Status: Not Paired\n",
      .wrongPair)
    firstOwner(
      firstOwnerPolicy(
        environment: "one true recoveryOS",
        pairing: "Not Paired"
      ).replacingOccurrences(
        of: "Current local policy:\nOS environment:",
        with:
          "Current local policy:\nOS environment:\nCurrent OS environment: ordinary recoveryOS"
      ), .wrongPair)

    for issue in [EnrollmentGateIssue.notRecovery, .wrongPair, .powerButtonRequired, .cannotVerify]
    {
      precondition(!issue.message.contains("Omarchy"))
    }
    precondition(
      EnrollmentGateIssue.notRecovery.message(for: "Fedora Aurora Remix").contains(
        "“Fedora Aurora Remix”"))
    precondition(
      EnrollmentGateIssue.wrongPair.message(for: "Aurora NixOS").contains("“Aurora NixOS”"))

    var selected = false
    var calls: [String] = []
    try RecoveryBootRepair.perform(
      isTargetDefault: {
        calls.append("read")
        return selected
      },
      selectTarget: {
        calls.append("select")
        selected = true
      }, shutDown: { calls.append("shutdown") })
    precondition(calls == ["read", "select", "read", "shutdown"])

    calls = []
    try RecoveryBootRepair.perform(
      isTargetDefault: {
        calls.append("read")
        return true
      }, selectTarget: { preconditionFailure("Already selected; no authorization needed") },
      shutDown: { calls.append("shutdown") })
    precondition(calls == ["read", "read", "shutdown"])

    var shutDown = false
    do {
      try RecoveryBootRepair.perform(
        isTargetDefault: { false },
        selectTarget: { throw FixtureFailure.selectionFailed },
        shutDown: { shutDown = true })
      preconditionFailure("Selection failure was accepted")
    } catch FixtureFailure.selectionFailed {}
    precondition(!shutDown)
    do {
      try RecoveryBootRepair.perform(
        isTargetDefault: { false }, selectTarget: {},
        shutDown: { shutDown = true })
      preconditionFailure("Failed readback was accepted")
    } catch RecoveryBootRepair.Failure.selectionNotVerified {}
    precondition(!shutDown)
    var reads = 0
    do {
      try RecoveryBootRepair.perform(
        isTargetDefault: {
          reads += 1
          return reads == 1
        },
        selectTarget: {}, shutDown: { shutDown = true })
      preconditionFailure("Changed startup selection was accepted")
    } catch RecoveryBootRepair.Failure.selectionNotVerified {}
    precondition(!shutDown)

    // bputil pairing (17) classification and single-retry recovery.
    precondition(RecoveryBootPolicyAuthorization.isPairingFailure(status: 17, output: ""))
    precondition(
      RecoveryBootPolicyAuthorization.isPairingFailure(
        status: 1, output: "bputil: error: pairing (17)"))
    precondition(
      RecoveryBootPolicyAuthorization.isPairingFailure(
        status: 1, output: "Policy is Not Paired for volume"))
    precondition(
      !RecoveryBootPolicyAuthorization.isPairingFailure(
        status: 1, output: "the owner's credentials could not be verified"))

    var authCalls = 0
    var selectCalls = 0
    try RecoveryBootPolicyAuthorization.run(
      authorize: { authCalls += 1 },
      isTargetDefault: { preconditionFailure("no check needed on immediate success") },
      selectTarget: { selectCalls += 1 })
    precondition(authCalls == 1 && selectCalls == 0)

    authCalls = 0
    selectCalls = 0
    do {
      try RecoveryBootPolicyAuthorization.run(
        authorize: {
          authCalls += 1
          throw RecoveryBootPolicyAuthorization.CommandFailure(status: 1, output: "wrong password")
        },
        isTargetDefault: { preconditionFailure("no check on non-pairing failure") },
        selectTarget: { selectCalls += 1 })
      preconditionFailure("Non-pairing error was accepted")
    } catch let error as RecoveryBootPolicyAuthorization.CommandFailure {
      precondition(error.status == 1)
    }
    precondition(authCalls == 1 && selectCalls == 0)

    var isDefault = false
    var events: [String] = []
    try RecoveryBootPolicyAuthorization.run(
      authorize: {
        events.append("bputil")
        if events.count == 1 {
          throw RecoveryBootPolicyAuthorization.CommandFailure(
            status: 17, output: "pairing (17)")
        }
      },
      isTargetDefault: {
        events.append("check-default")
        return isDefault
      },
      selectTarget: {
        events.append("bless")
        isDefault = true
      })
    precondition(events == ["bputil", "check-default", "bless", "bputil"])

    events = []
    try RecoveryBootPolicyAuthorization.run(
      authorize: {
        events.append("bputil")
        if events.count == 1 {
          throw RecoveryBootPolicyAuthorization.CommandFailure(
            status: 1, output: "Not Paired")
        }
      },
      isTargetDefault: {
        events.append("check-default")
        return true
      },
      selectTarget: { events.append("bless") })
    precondition(events == ["bputil", "check-default", "bputil"])

    events = []
    do {
      try RecoveryBootPolicyAuthorization.run(
        authorize: {
          events.append("bputil")
          throw RecoveryBootPolicyAuthorization.CommandFailure(
            status: 17, output: "pairing (17)")
        },
        isTargetDefault: {
          events.append("check-default")
          return false
        },
        selectTarget: { events.append("bless") })
      preconditionFailure("Persistent pairing error was accepted")
    } catch RecoveryBootPolicyAuthorization.Failure.pairingRetryFailed(let status, _) {
      precondition(status == 17)
    }
    precondition(events == ["bputil", "check-default", "bless", "bputil"])

    events = []
    do {
      try RecoveryBootPolicyAuthorization.run(
        authorize: {
          events.append("bputil")
          throw RecoveryBootPolicyAuthorization.CommandFailure(status: 17, output: "")
        },
        isTargetDefault: { false },
        selectTarget: {
          events.append("bless")
          throw FixtureFailure.selectionFailed
        })
      preconditionFailure("Selection failure during pairing retry was accepted")
    } catch FixtureFailure.selectionFailed {}
    precondition(events == ["bputil", "bless"])

    // A failed retry after selecting this installation selects the previous
    // startup volume again, whatever the retry's error was.
    for (status, output) in [
      (Int32(17), "pairing (17)"), (Int32(1), "Manifest verification failed"),
    ] {
      events = []
      do {
        try RecoveryBootPolicyAuthorization.run(
          authorize: {
            events.append("bputil")
            if events.count == 1 {
              throw RecoveryBootPolicyAuthorization.CommandFailure(
                status: 17, output: "pairing (17)")
            }
            throw RecoveryBootPolicyAuthorization.CommandFailure(status: status, output: output)
          },
          isTargetDefault: { false },
          selectTarget: { events.append("bless") },
          restorePrevious: { events.append("restore") })
        preconditionFailure("Failed retry was accepted")
      } catch RecoveryBootPolicyAuthorization.Failure.pairingRetryFailed(let s, _) {
        precondition(status == 17 && s == 17)
      } catch let error as RecoveryBootPolicyAuthorization.CommandFailure {
        precondition(status == 1 && error.status == 1)
      }
      precondition(events == ["bputil", "bless", "bputil", "restore"])
    }

    // The previous startup volume cannot be selected again: reported as such.
    events = []
    do {
      try RecoveryBootPolicyAuthorization.run(
        authorize: {
          events.append("bputil")
          throw RecoveryBootPolicyAuthorization.CommandFailure(status: 17, output: "pairing (17)")
        },
        isTargetDefault: { false },
        selectTarget: { events.append("bless") },
        restorePrevious: {
          events.append("restore")
          throw FixtureFailure.selectionFailed
        })
      preconditionFailure("Unrestored startup volume was accepted")
    } catch RecoveryBootPolicyAuthorization.Failure.startupNotRestored(let status, _) {
      precondition(status == 17)
    }
    precondition(events == ["bputil", "bless", "bputil", "restore"])

    // Nothing to restore when the installation was already the default, or
    // when the retry succeeds.
    events = []
    do {
      try RecoveryBootPolicyAuthorization.run(
        authorize: {
          events.append("bputil")
          throw RecoveryBootPolicyAuthorization.CommandFailure(status: 17, output: "pairing (17)")
        },
        isTargetDefault: { true },
        selectTarget: { events.append("bless") },
        restorePrevious: { events.append("restore") })
      preconditionFailure("Persistent pairing error was accepted")
    } catch RecoveryBootPolicyAuthorization.Failure.pairingRetryFailed {}
    precondition(events == ["bputil", "bputil"])
    events = []
    try RecoveryBootPolicyAuthorization.run(
      authorize: {
        events.append("bputil")
        if events.count == 1 {
          throw RecoveryBootPolicyAuthorization.CommandFailure(status: 17, output: "pairing (17)")
        }
      },
      isTargetDefault: { false },
      selectTarget: { events.append("bless") },
      restorePrevious: { events.append("restore") })
    precondition(events == ["bputil", "bless", "bputil"])

    print(
      "PASS environment classifications; selection/readback/shutdown ordering; no shutdown on failed or changed selection; bputil pairing (17) single-retry recovery; previous startup volume restored after a failed retry"
    )
  }
}
