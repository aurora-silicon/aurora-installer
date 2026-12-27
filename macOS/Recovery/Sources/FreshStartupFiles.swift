import Foundation

#if canImport(Darwin)
  import Darwin
#else
  import Glibc
#endif

/// The owner-independent files a startup container gets after the restore
/// image's own files: the System restore link, the compatibility launcher and
/// the Recovery launch marker. Admin metadata that needs an existing owner
/// (`AdminUserRecoveryInfo.plist`) is deliberately not written here.
enum FreshStartupSystemFiles {
  static let recoveryAppBundleName = "Aurora Installer.app"
  static let recoveryExecutablePath = "Contents/MacOS/OmarchyRecovery"
  static let launcherPath = "Finish Installation.app/Contents/Resources/step2.sh"
  static let markerPath = ".IAPhysicalMedia"

  static func launcher() -> Data {
    Data(
      ("#!/bin/sh\nset -eu\nresources=$(CDPATH= cd -- \"$(dirname -- \"$0\")\" && pwd)\n"
        + "exec \"$resources/../../../\(recoveryAppBundleName)/\(recoveryExecutablePath)\" \"$@\"\n")
        .utf8)
  }

  static func marker() throws -> Data {
    try PropertyListSerialization.data(
      fromPropertyList: [
        "AppName": recoveryAppBundleName, "ProductBuildVersion": "00A191",
        "ProductVersion": "12.1",
      ], format: .xml, options: 0)
  }

  /// Writes the three files into `roots` (System and Preboot must be present).
  /// Existing identical files and links are adopted; another file or link at
  /// a destination stops the run and is left untouched.
  static func write(
    plan: RestoreImageStubPlan, roots: [String: URL], group: String, owner: uid_t = geteuid()
  ) throws -> [FreshStartupFileReceipt] {
    guard Set(roots.keys) == Set(RestoreImageStubFiles.roles) else {
      throw RestoreImageStubFiles.Failure.invalidPlan
    }
    let system = try RestoreImageStubFiles.Tree(
      roots["System"]!, owner: owner, namespace: group)
    let preboot = try RestoreImageStubFiles.Tree(
      roots["Preboot"]!, owner: owner, namespace: group)
    var receipts = [FreshStartupFileReceipt]()

    let linkDestination = roots["Preboot"]!.appendingPathComponent(
      group + "/" + plan.restorePath
    ).path
    let linkIdentity = try system.absoluteLink(
      plan.restorePath, destination: linkDestination, admittedRoot: roots["Preboot"]!)
    receipts.append(
      FreshStartupFileReceipt(
        role: "System", path: plan.restorePath, installerDataName: nil,
        bytes: linkIdentity.bytes, sha256: linkIdentity.sha256, linkTarget: linkDestination))

    let launcherData = launcher()
    let launcherIdentity = try system.data(launcherData, at: launcherPath, mode: 0o755)
    receipts.append(
      FreshStartupFileReceipt(
        role: "System", path: launcherPath, installerDataName: nil,
        bytes: launcherIdentity.bytes, sha256: launcherIdentity.sha256))

    let markerData = try marker()
    let markerIdentity = try system.data(markerData, at: markerPath, mode: 0o644)
    receipts.append(
      FreshStartupFileReceipt(
        role: "System", path: markerPath, installerDataName: nil,
        bytes: markerIdentity.bytes, sha256: markerIdentity.sha256))

    // Unused here but keeps the Preboot tree opened and validated as part of
    // this pass, as the link destination was checked against it.
    _ = preboot
    return receipts
  }
}

extension RestoreImageStubFiles.Tree {
  /// A symlink at `path` to an absolute destination under `admittedRoot`.
  @discardableResult
  func absoluteLink(_ path: String, destination: String, admittedRoot: URL) throws
    -> RestoreImageStubFiles.Identity
  {
    // Do not standardize only the root: on macOS it resolves an existing
    // /private prefix to /var while the destination keeps the path the caller
    // built from the same root. Both strings must be compared as given.
    let rootPath = admittedRoot.path
    let prefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
    guard destination.hasPrefix(prefix),
      !destination.utf8.contains(0), destination.utf8.count <= 4096
    else { throw RestoreImageStubFiles.Failure.invalidPlan }
    let (parent, leaf) = try self.parent(path)
    defer { close(parent) }
    let bytes = Array(destination.utf8)
    if symlinkat(destination, parent, leaf) != 0 {
      guard errno == EEXIST else { throw RestoreImageStubFiles.Failure.writeFailed }
      var info = stat()
      var buffer = [CChar](repeating: 0, count: 4097)
      let count = readlinkat(parent, leaf, &buffer, 4096)
      guard fstatat(parent, leaf, &info, AT_SYMLINK_NOFOLLOW) == 0,
        info.st_mode & S_IFMT == S_IFLNK, info.st_uid == owner, info.st_nlink == 1,
        count == bytes.count,
        Array(buffer.prefix(count).map { UInt8(bitPattern: $0) }) == bytes
      else { throw RestoreImageStubFiles.Failure.changedFile }
    }
    guard fsync(parent) == 0 else { throw RestoreImageStubFiles.Failure.writeFailed }
    return RestoreImageStubFiles.Identity(
      bytes: bytes.count, sha256: RecoveryDigest.sha256(Data(bytes)))
  }

  /// Reads back one receipt's path without following links in its parents or
  /// at the file itself. Returns the actual identity and, for a link, target.
  func readBack(_ path: String, linkTarget: String?) throws
    -> (identity: RestoreImageStubFiles.Identity, linkTarget: String?)
  {
    guard RestoreImageDirectory.safeRelative(Array(path.utf8)) else {
      throw RestoreImageStubFiles.Failure.invalidPlan
    }
    var parts = Array(path.utf8).split(separator: UInt8(ascii: "/")).map {
      String(decoding: $0, as: UTF8.self)
    }
    let leaf = parts.removeLast()
    var current = dup(root)
    guard current >= 0 else { throw RestoreImageStubFiles.Failure.unsafeFile }
    defer { close(current) }
    for part in parts {
      let next = openat(current, part, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
      guard next >= 0 else { throw RestoreImageStubFiles.Failure.unsafeFile }
      close(current)
      current = next
      try Self.requireDirectory(current, owner: owner)
    }
    if let linkTarget {
      var info = stat()
      var buffer = [CChar](repeating: 0, count: 4097)
      let count = readlinkat(current, leaf, &buffer, 4096)
      guard fstatat(current, leaf, &info, AT_SYMLINK_NOFOLLOW) == 0,
        info.st_mode & S_IFMT == S_IFLNK, info.st_uid == owner, info.st_nlink == 1,
        count > 0, count <= 4096
      else { throw RestoreImageStubFiles.Failure.changedFile }
      let actual = String(
        decoding: buffer.prefix(count).map { UInt8(bitPattern: $0) }, as: UTF8.self)
      guard actual == linkTarget else { throw RestoreImageStubFiles.Failure.changedFile }
      return (
        RestoreImageStubFiles.Identity(
          bytes: actual.utf8.count, sha256: RecoveryDigest.sha256(Data(actual.utf8))),
        actual
      )
    }
    let descriptor = openat(current, leaf, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
    guard descriptor >= 0 else { throw RestoreImageStubFiles.Failure.unsafeFile }
    defer { close(descriptor) }
    var info = stat()
    guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
      info.st_uid == owner, info.st_mode & 0o022 == 0, info.st_nlink == 1
    else { throw RestoreImageStubFiles.Failure.changedFile }
    return (
      try Self.identity(
        descriptor, owner: owner, maximum: Int(RestoreImageDirectory.maximumMember)), nil
    )
  }
}

enum FreshStartupReceipts {
  /// Reads every recorded file back and requires its size and SHA-256 to
  /// match the receipt. A changed or missing file refuses before any new
  /// write.
  static func verify(
    _ receipts: [FreshStartupFileReceipt], roots: [String: URL], owner: uid_t = geteuid(),
    group: String
  ) throws {
    guard Set(roots.keys) == Set(RestoreImageStubFiles.roles) else {
      throw RestoreImageStubFiles.Failure.invalidPlan
    }
    var trees = [String: RestoreImageStubFiles.Tree]()
    for role in RestoreImageStubFiles.roles {
      trees[role] = try RestoreImageStubFiles.Tree(roots[role]!, owner: owner, namespace: group)
    }
    for receipt in receipts {
      let role = receipt.role
      guard roots[role] != nil, let tree = trees[role] else {
        throw RestoreImageStubFiles.Failure.invalidPlan
      }
      let actual = try tree.readBack(receipt.path, linkTarget: receipt.linkTarget)
      guard actual.identity.bytes == receipt.bytes,
        actual.identity.sha256 == receipt.sha256,
        actual.linkTarget == receipt.linkTarget
      else { throw RestoreImageStubFiles.Failure.changedFile }
    }
  }
}
