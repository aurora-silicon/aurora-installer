import Foundation

/// Deferring the separate account never marks its ownership as completed.
/// Keep the normal Recovery resume path available after the restart.
enum RecoveryAccountRestart {
  static var ownershipIncomplete: RecoveryFailure {
    RecoveryFailure(
      message:
        "Recovery account ownership isn’t verified. Your Mac has not restarted. Keep macOS installed and continue recovery account setup in Aurora Installer."
    )
  }

  static func requireOwnership(
    account: (phase: String, passwordVerified: Bool)?, allowMissing: Bool,
    verify: () throws -> Void
  ) throws {
    guard let account else {
      if allowMissing { return }
      throw ownershipIncomplete
    }
    guard account.phase == "finalized", account.passwordVerified else {
      throw ownershipIncomplete
    }
    do { try verify() } catch { throw ownershipIncomplete }
  }

  static func perform(
    receipt: [String: Any], hasPendingInstallation: Bool,
    isTargetDefault: () throws -> Bool,
    verifyNoAccount: () throws -> Void,
    persist: ([String: Any]) throws -> Void, restart: () throws -> Void
  ) throws {
    guard receipt["status"] as? String == "installed", !hasPendingInstallation else {
      throw RecoveryFailure(message: "Finish installing the startup software before restarting.")
    }
    guard try isTargetDefault() else {
      throw RecoveryFailure(
        message:
          "Select this installation in Apple menu → Startup Disk before restarting. Your Mac has not been restarted."
      )
    }
    try verifyNoAccount()
    var deferred = receipt
    deferred["recoveryAccountDeferred"] = true
    try persist(deferred)
    guard try isTargetDefault() else {
      throw RecoveryFailure(
        message: "The startup disk changed. Select this installation before restarting.")
    }
    try verifyNoAccount()
    try restart()
  }
}

enum RecoveryDirectRestart {
  static func perform(
    receipt: [String: Any], hasPendingInstallation: Bool,
    verifyBundle: () throws -> Void, isTargetDefault: () throws -> Bool,
    verifyOwnership: () throws -> Void,
    restart: () throws -> Void
  ) throws {
    guard receipt["status"] as? String == "installed", !hasPendingInstallation else {
      throw RecoveryFailure(message: "Finish installing the startup software before restarting.")
    }
    // Check the startup disk before and after verifying the bundle, so the
    // selection that is restarted is the one checked last.
    guard try isTargetDefault() else {
      throw RecoveryFailure(
        message:
          "Select this installation in Apple menu → Startup Disk before restarting. Your Mac has not been restarted."
      )
    }
    try verifyBundle()
    try verifyOwnership()
    guard try isTargetDefault() else {
      throw RecoveryFailure(
        message: "The startup disk changed. Select this installation before restarting.")
    }
    try restart()
  }
}
