import Foundation

/// Authenticated, strictly read-only Recovery action that exports this Mac's
/// verified `vendorfw/firmware.cpio` SHA-256 digest and exact byte length.
///
/// Security contract:
/// - Requires paired Recovery (`requireEnvironment`), verified installation
///   target binding (`resolveTarget`), resolved volume owner (`resolveOwner`),
///   AND real read-only password authentication (`authenticateOwner`) against
///   the local account database (`dscl -f <db> localonly` `authonly`).
///   `requireEnrollmentEnvironment()` and `resolveOwner()` alone are NOT
///   sufficient.
/// - Never mounts any volume read-write, never runs `kmutil`, `bputil -c`, or
///   `bless`, and never enrolls or changes the boot configuration.
/// - Never reads or hashes the mutable ESP. Refuses legacy baselines without
///   `native-vendor-firmware-v1` provenance and refuses hand-edited manifests.
enum RecoveryVendorFirmwareExport {
  static let pinnedMacRestoreWarning =
    "Warning: if this Mac already has a Linux Secure Boot vendor firmware pin, "
    + "restoring a different archive turns its radios off on a signed boot "
    + "until the pin is moved."

  static func formattedRestoreReport(_ summary: VendorFirmwareDigestSummary) -> String {
    [
      "Restored verified vendorfw/* files to the ESP (Stage 2 was left unchanged).",
      summary.formattedOwnerReport,
      pinnedMacRestoreWarning,
    ].joined(separator: "\n\n")
  }

  static func export(
    installDataRoot: URL,
    requireEnvironment: () throws -> Void,
    resolveTarget: () throws -> VendorFirmwareTargetBinding,
    resolveOwner: () throws -> RecoveryOwner,
    readPassword: (RecoveryOwner) -> Data,
    authenticateOwner: (RecoveryOwner, Data) throws -> Bool,
    readInstallationReceipt: () throws -> Data?
  ) throws -> VendorFirmwareDigestSummary {
    try requireEnvironment()
    let target = try resolveTarget()
    let owner = try resolveOwner()
    var password = readPassword(owner)
    defer {
      if !password.isEmpty {
        password.resetBytes(in: 0..<password.count)
      }
    }
    guard !password.isEmpty,
      !password.contains(0), !password.contains(10), !password.contains(13),
      String(data: password, encoding: .utf8) != nil
    else {
      throw VendorFirmwareProvenanceError.ownerAuthenticationFailed(
        "Owner password authentication is required to export the trusted vendor firmware digest.")
    }
    let authenticated: Bool
    do {
      authenticated = try authenticateOwner(owner, password)
    } catch {
      throw VendorFirmwareProvenanceError.ownerAuthenticationFailed(
        "Owner password authentication could not complete for \(owner.username).")
    }
    guard authenticated else {
      throw VendorFirmwareProvenanceError.ownerAuthenticationFailed(
        "Owner password authentication failed for \(owner.username).")
    }

    let receiptData = try readInstallationReceipt()
    // Once 1TR enrollment has written installation.json, the enrolled receipt
    // must carry the matching commitment so neither legacy baselines nor post-
    // enrollment edits can be exported as trusted.
    let requireReceiptBinding = receiptData != nil
    return try VendorFirmwareProvenance.verifyBaseline(
      installDataRoot: installDataRoot,
      expectedTarget: target,
      installationReceiptData: receiptData,
      requireInstallationReceiptBinding: requireReceiptBinding)
  }

  /// Owner-authenticated Recovery action that restores ONLY the verified
  /// `vendorfw/*` set from a baseline passing `VendorFirmwareProvenance.verifyBaseline`,
  /// backs up the existing ESP `vendorfw/*` files first, rolls back on failure,
  /// and leaves Stage 2 byte-identical.
  ///
  /// Refuses unauthenticated callers, legacy unprovenanced baselines, and
  /// tampered manifests BEFORE calling `mountReadWrite` or touching the ESP.
  static func restore(
    installDataRoot: URL,
    requireEnvironment: () throws -> Void,
    resolveTarget: () throws -> VendorFirmwareTargetBinding,
    resolveOwner: () throws -> RecoveryOwner,
    readPassword: (RecoveryOwner) -> Data,
    authenticateOwner: (RecoveryOwner, Data) throws -> Bool,
    readInstallationReceipt: () throws -> Data?,
    mountReadWrite: () throws -> Void,
    resolveESP: () throws -> URL,
    backupDirectory: () throws -> URL,
    write: (Data, URL) throws -> Void
  ) throws -> VendorFirmwareDigestSummary {
    let verified = try export(
      installDataRoot: installDataRoot,
      requireEnvironment: requireEnvironment,
      resolveTarget: resolveTarget,
      resolveOwner: resolveOwner,
      readPassword: readPassword,
      authenticateOwner: authenticateOwner,
      readInstallationReceipt: readInstallationReceipt)

    let payloadsRoot = installDataRoot.appendingPathComponent("AuraPayloads", isDirectory: true)
    let manifestData = try VendorFirmwareProvenance.readRegularNoFollow(
      relativePath: "AuraPayloads/manifest.json",
      beneath: installDataRoot,
      maximum: VendorFirmwareProvenance.maxManifestBytes)
    guard
      let manifest = try JSONSerialization.jsonObject(with: manifestData) as? [String: Any]
    else {
      throw VendorFirmwareProvenanceError.invalidSchema(
        "Verified AuraPayloads/manifest.json could not be decoded.")
    }
    let files = try RecoveryBaseline.firmware(manifest: manifest, root: payloadsRoot)
    guard let archive = files[VendorFirmwareProvenance.archivePath],
      archive.count == verified.bytes,
      VendorFirmwareProvenance.sha256(archive) == verified.sha256
    else {
      throw VendorFirmwareProvenanceError.archiveContentMismatch(
        "Baseline vendorfw/firmware.cpio changed before restore.")
    }

    // Only mount read-write and touch the ESP AFTER owner authentication and
    // full provenance verification have succeeded.
    try mountReadWrite()
    let espRoot = try resolveESP()
    let backup = try backupDirectory()
    try RecoveryBaseline.restoreVendorFirmware(
      files: files, root: espRoot, backup: backup, write: write)
    return verified
  }
}
