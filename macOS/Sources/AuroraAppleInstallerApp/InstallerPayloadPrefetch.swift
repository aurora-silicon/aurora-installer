import AuroraAppleInstallerTrustCore
import Darwin
import Foundation

enum InstallerPayloadPrefetch {
  static var retentionEnabled: Bool {
    #if DEBUG && AURORA_KEEP_IMAGES
      true
    #else
      false
    #endif
  }

  static func make() -> PayloadPrefetchOrchestrator {
    #if DEBUG && AURORA_KEEP_IMAGES
      let cache = RetainedImageCache()
      let stager = VerifiedArtifactStager(verifiedLocalSource: { cache.source(for: $0) })
      return PayloadPrefetchOrchestrator(
        stager: stager,
        didStage: { staged in
          do {
            try cache.retainVerifiedImage(staged)
          } catch is CancellationError {
            throw CancellationError()
          } catch {
            InstallerLog.progress("Could not retain verified image: " + error.localizedDescription)
          }
        })
    #else
      return PayloadPrefetchOrchestrator()
    #endif
  }
}

#if DEBUG && AURORA_KEEP_IMAGES
  struct RetainedImageCache: Sendable {
    private let directory: URL?
    private let verifier = VerifiedArtifactStager()

    init(directory: URL? = nil) {
      let offline = Bundle.main.object(forInfoDictionaryKey: "AuroraOfflineBundle") as? Bool == true
      self.directory =
        geteuid() == 0 || offline
        ? nil
        : directory
          ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
            "Library/Caches/AuroraInstaller-RetainedImages", isDirectory: true)
    }

    func source(for artifact: PinnedInstallerArtifact) -> URL? {
      guard let saved = archiveURL(for: artifact), isPrivateRetainedFile(saved),
        verifier.matches(artifact, at: saved)
      else { return nil }
      return saved
    }

    // Keep an optional, private, digest-addressed archive. Validate both
    // descriptor components again at the filesystem boundary.
    private func archiveURL(for artifact: PinnedInstallerArtifact, create: Bool = false) -> URL? {
      guard artifact.role == "payload", let directory,
        let digest = SHA256Digest(rawValue: artifact.expectedDigest),
        PinnedInstallerArtifact.isSafeFileName(artifact.fileName)
      else { return nil }
      do {
        let root = try checkedArchiveDirectory(directory, create: create)
        let parent = try checkedArchiveDirectory(
          root.appendingPathComponent(digest.hexadecimal, isDirectory: true), create: create)
        return parent.appendingPathComponent(artifact.fileName)
      } catch {
        return nil
      }
    }

    // Walk absolute components without resolving arbitrary symlinks. The only
    // aliases permitted are macOS's fixed /var and /tmp names. No ancestor may
    // be writable by another user; cache and digest directories are owner-only.
    private func checkedArchiveDirectory(_ directory: URL, create: Bool) throws -> URL {
      var components = directory.pathComponents
      guard directory.isFileURL, components.first == "/" else {
        throw ArtifactStageError.unsafeStagingDirectory
      }
      components.removeFirst()
      if components.first == "var" || components.first == "tmp" {
        components.insert("private", at: 0)
      }
      guard !components.isEmpty else { throw ArtifactStageError.unsafeStagingDirectory }
      var current = URL(fileURLWithPath: "/", isDirectory: true)
      for (index, component) in components.enumerated() {
        guard PinnedInstallerArtifact.isSafeFileName(component) else {
          throw ArtifactStageError.unsafeStagingDirectory
        }
        current.appendPathComponent(component, isDirectory: true)
        var info = stat()
        if lstat(current.path, &info) != 0 {
          guard errno == ENOENT, create, mkdir(current.path, 0o700) == 0,
            lstat(current.path, &info) == 0
          else { throw ArtifactStageError.unsafeStagingDirectory }
        }
        let leaf = index == components.count - 1
        guard (info.st_mode & S_IFMT) == S_IFDIR,
          info.st_uid == geteuid() || (!leaf && info.st_uid == 0),
          info.st_mode & (leaf ? 0o077 : 0o022) == 0
        else { throw ArtifactStageError.unsafeStagingDirectory }
      }
      return current
    }

    private func isPrivateRetainedFile(_ file: URL) -> Bool {
      var info = stat()
      return lstat(file.path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFREG
        && info.st_uid == geteuid() && info.st_mode & 0o077 == 0 && info.st_nlink == 1
    }

    func retainVerifiedImage(_ staged: StagedInstallerArtifact) throws {
      try Task.checkCancellation()
      guard let target = archiveURL(for: staged.artifact, create: true) else { return }
      if isPrivateRetainedFile(target), verifier.matches(staged.artifact, at: target) { return }
      let manager = FileManager.default
      let parent = target.deletingLastPathComponent()
      let temporary = parent.appendingPathComponent(UUID().uuidString + ".partial")
      defer { try? manager.removeItem(at: temporary) }
      try manager.copyItem(at: staged.fileURL, to: temporary)
      try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: temporary.path)
      let verified = verifier.matches(staged.artifact, at: temporary)
      try Task.checkCancellation()
      guard verified else {
        throw ArtifactStageError.unsafeStagedFile(staged.artifact.fileName)
      }
      // A damaged retained image is only replaced after the new copy verifies.
      // An atomic same-directory rename also replaces a symlink, not its target.
      guard Darwin.rename(temporary.path, target.path) == 0 else {
        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
      }
      InstallerLog.progress("Archived verified image: " + target.path)
    }
  }
#endif
