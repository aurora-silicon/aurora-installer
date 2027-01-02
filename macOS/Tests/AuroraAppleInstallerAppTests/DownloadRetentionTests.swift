#if os(macOS)
  import AuroraAppleInstallerTrustCore
  import Darwin
  import XCTest
  @testable import AuroraAppleInstallerApp

  final class DownloadRetentionTests: XCTestCase {
    private func makeRelease(_ staging: URL, _ name: String) throws -> URL {
      let release = staging.appendingPathComponent(name, isDirectory: true)
      try FileManager.default.createDirectory(at: release, withIntermediateDirectories: true)
      try Data(count: 64).write(to: release.appendingPathComponent("payload.zip"))
      return release
    }

    func testPreparingAReleaseKeepsOnlyThatReleasesDownload() throws {
      let fm = FileManager.default
      let staging = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      defer { try? fm.removeItem(at: staging) }
      let old = try makeRelease(staging, "image-build-1")
      let current = try makeRelease(staging, "image-build-2")

      LiveInstallerEnvironment.discardStaleDownloads(in: staging, keeping: current)

      XCTAssertFalse(fm.fileExists(atPath: old.path))
      XCTAssertTrue(fm.fileExists(atPath: current.appendingPathComponent("payload.zip").path))
    }

    func testDiscardStaleDownloadsKeepsCurrentBehindSymlink() throws {
      let fm = FileManager.default
      let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      defer { try? fm.removeItem(at: root) }
      let realHome = root.appendingPathComponent("real-home", isDirectory: true)
      let realStaging = realHome.appendingPathComponent("staging", isDirectory: true)
      try fm.createDirectory(at: realStaging, withIntermediateDirectories: true)
      let linkHome = root.appendingPathComponent("link-home", isDirectory: true)
      try fm.createSymbolicLink(at: linkHome, withDestinationURL: realHome)
      let linkStaging = linkHome.appendingPathComponent("staging", isDirectory: true)

      let old = try makeRelease(realStaging, "image-build-1")
      let current = try makeRelease(realStaging, "image-build-2")
      let currentViaLink = linkStaging.appendingPathComponent("image-build-2", isDirectory: true)

      // Path string comparison fails when staging and kept cross a symlink.
      let entries = try fm.contentsOfDirectory(at: realStaging, includingPropertiesForKeys: nil)
      XCTAssertFalse(
        entries.contains { $0.standardizedFileURL.path == currentViaLink.standardizedFileURL.path })

      LiveInstallerEnvironment.discardStaleDownloads(in: realStaging, keeping: currentViaLink)
      XCTAssertFalse(fm.fileExists(atPath: old.path))
      XCTAssertTrue(fm.fileExists(atPath: current.appendingPathComponent("payload.zip").path))

      let old2 = try makeRelease(realStaging, "image-build-3")
      LiveInstallerEnvironment.discardStaleDownloads(in: linkStaging, keeping: current)
      XCTAssertFalse(fm.fileExists(atPath: old2.path))
      XCTAssertTrue(fm.fileExists(atPath: current.appendingPathComponent("payload.zip").path))
    }

    func testDiscardStaleDownloadsKeepsCurrentWithDifferentPathCase() throws {
      let fm = FileManager.default
      let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      defer { try? fm.removeItem(at: root) }
      let mixedHome = root.appendingPathComponent("MixedCaseHome", isDirectory: true)
      let staging = mixedHome.appendingPathComponent("staging", isDirectory: true)
      let lowerHome = root.appendingPathComponent("mixedcasehome", isDirectory: true)
      try fm.createDirectory(at: staging, withIntermediateDirectories: true)
      var mixedStat = stat()
      var lowerStat = stat()
      guard stat(mixedHome.path, &mixedStat) == 0, stat(lowerHome.path, &lowerStat) == 0,
        mixedStat.st_dev == lowerStat.st_dev, mixedStat.st_ino == lowerStat.st_ino
      else {
        throw XCTSkip("Temporary volume is case-sensitive")
      }

      let old = try makeRelease(staging, "image-build-1")
      let current = try makeRelease(staging, "image-build-2")
      let lowerStaging = lowerHome.appendingPathComponent("staging", isDirectory: true)
      let lowerCurrent = lowerStaging.appendingPathComponent("image-build-2", isDirectory: true)

      let entries = try fm.contentsOfDirectory(at: staging, includingPropertiesForKeys: nil)
      XCTAssertFalse(
        entries.contains { $0.standardizedFileURL.path == lowerCurrent.standardizedFileURL.path })

      LiveInstallerEnvironment.discardStaleDownloads(in: staging, keeping: lowerCurrent)
      XCTAssertFalse(fm.fileExists(atPath: old.path))
      XCTAssertTrue(fm.fileExists(atPath: current.appendingPathComponent("payload.zip").path))
    }

    func testDiscardStaleDownloadsKeepsCurrentAcrossUnicodeNormalization() throws {
      let fm = FileManager.default
      let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      defer { try? fm.removeItem(at: root) }
      let nfcHome = root.appendingPathComponent("Caf\u{00E9}", isDirectory: true)
      let nfdHome = root.appendingPathComponent("Cafe\u{0301}", isDirectory: true)
      let nfcStaging = nfcHome.appendingPathComponent("staging", isDirectory: true)
      let nfdStaging = nfdHome.appendingPathComponent("staging", isDirectory: true)
      try fm.createDirectory(at: nfcStaging, withIntermediateDirectories: true)
      var nfcStat = stat()
      var nfdStat = stat()
      guard stat(nfcHome.path, &nfcStat) == 0, stat(nfdHome.path, &nfdStat) == 0,
        nfcStat.st_dev == nfdStat.st_dev, nfcStat.st_ino == nfdStat.st_ino
      else {
        throw XCTSkip("Temporary volume does not equate NFC and NFD paths")
      }

      let old = try makeRelease(nfcStaging, "image-build-1")
      let current = try makeRelease(nfcStaging, "image-build-2")
      let nfdCurrent = nfdStaging.appendingPathComponent("image-build-2", isDirectory: true)

      LiveInstallerEnvironment.discardStaleDownloads(in: nfcStaging, keeping: nfdCurrent)
      XCTAssertFalse(fm.fileExists(atPath: old.path))
      XCTAssertTrue(fm.fileExists(atPath: current.appendingPathComponent("payload.zip").path))

      let old2 = try makeRelease(nfcStaging, "image-build-3")
      LiveInstallerEnvironment.discardStaleDownloads(in: nfdStaging, keeping: current)
      XCTAssertFalse(fm.fileExists(atPath: old2.path))
      XCTAssertTrue(fm.fileExists(atPath: current.appendingPathComponent("payload.zip").path))
    }

    func testDiscardStaleDownloadsKeepsEntriesWhenCurrentCannotBeIdentified() throws {
      let fm = FileManager.default
      let staging = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      defer { try? fm.removeItem(at: staging) }
      let first = try makeRelease(staging, "image-build-1")
      let second = try makeRelease(staging, "image-build-2")
      let missing = staging.appendingPathComponent("image-build-missing", isDirectory: true)

      LiveInstallerEnvironment.discardStaleDownloads(in: staging, keeping: missing)

      XCTAssertTrue(fm.fileExists(atPath: first.appendingPathComponent("payload.zip").path))
      XCTAssertTrue(fm.fileExists(atPath: second.appendingPathComponent("payload.zip").path))
    }

    func testDiscardStaleDownloadsKeepsAllWhenCurrentIsOutsideStaging() throws {
      let fm = FileManager.default
      let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      defer { try? fm.removeItem(at: root) }
      let staging = root.appendingPathComponent("staging", isDirectory: true)
      let otherProfile = root.appendingPathComponent("other-staging", isDirectory: true)
      let first = try makeRelease(staging, "image-build-1")
      let second = try makeRelease(staging, "image-build-2")
      let outsideCurrent = try makeRelease(otherProfile, "image-build-3")

      LiveInstallerEnvironment.discardStaleDownloads(in: staging, keeping: outsideCurrent)

      XCTAssertTrue(fm.fileExists(atPath: first.appendingPathComponent("payload.zip").path))
      XCTAssertTrue(fm.fileExists(atPath: second.appendingPathComponent("payload.zip").path))
      XCTAssertTrue(
        fm.fileExists(atPath: outsideCurrent.appendingPathComponent("payload.zip").path))
    }

    func testDiscardStaleDownloadsKeepsEntriesWhenListingChanges() throws {
      let fm = FileManager.default
      let staging = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      defer { try? fm.removeItem(at: staging) }
      let old = try makeRelease(staging, "image-build-1")
      let current = try makeRelease(staging, "image-build-2")

      // If the listing omits `current`, Pass 1 refuses to delete anything.
      LiveInstallerEnvironment.discardStaleDownloads(
        in: staging, keeping: current, listEntries: { _ in [old] })
      XCTAssertTrue(fm.fileExists(atPath: old.appendingPathComponent("payload.zip").path))
      XCTAssertTrue(fm.fileExists(atPath: current.appendingPathComponent("payload.zip").path))

      // If an entry is swapped to `current`'s inode before Pass 2 deletes it,
      // Pass 2 re-stats and keeps it.
      LiveInstallerEnvironment.discardStaleDownloads(
        in: staging, keeping: current,
        listEntries: {
          try? fm.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil)
        },
        beforeDelete: { candidate in
          guard candidate.lastPathComponent == old.lastPathComponent else { return }
          try? fm.removeItem(at: old)
          try? fm.moveItem(at: current, to: old)
        })
      XCTAssertTrue(fm.fileExists(atPath: old.appendingPathComponent("payload.zip").path))
    }

    func testAFinishedInstallationRemovesEverySystemsDownloads() throws {
      let fm = FileManager.default
      let base = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      defer { try? fm.removeItem(at: base) }
      let fedora = base.appendingPathComponent("fedora-kde")
      let arch = base.appendingPathComponent("arch-gnome")
      let fedoraBuild = try makeRelease(
        fedora.appendingPathComponent("staging"), "image-build-1")
      let archBuild = try makeRelease(arch.appendingPathComponent("staging"), "image-build-2")
      let state = arch.appendingPathComponent("state")
      try fm.createDirectory(at: state, withIntermediateDirectories: true)
      try Data("{}".utf8).write(to: state.appendingPathComponent("accepted-catalog.json"))

      LiveInstallerEnvironment.discardDownloads(productBase: base)

      XCTAssertFalse(fm.fileExists(atPath: fedoraBuild.path))
      XCTAssertFalse(fm.fileExists(atPath: archBuild.path))
      XCTAssertTrue(fm.fileExists(atPath: arch.appendingPathComponent("staging").path))
      XCTAssertTrue(
        fm.fileExists(atPath: state.appendingPathComponent("accepted-catalog.json").path))
    }

    func testOnlyAnInstallationFinishedOnThisMacDiscardsDownloads() {
      XCTAssertTrue(LiveInstallerEnvironment.finishedOnMac(.enterRecovery))
      XCTAssertTrue(LiveInstallerEnvironment.finishedOnMac(.attachInstallationMedia))
      XCTAssertTrue(LiveInstallerEnvironment.finishedOnMac(.verifyInstalledSystem))
      XCTAssertFalse(LiveInstallerEnvironment.finishedOnMac(.continueInstallation))
      XCTAssertFalse(LiveInstallerEnvironment.finishedOnMac(.manualRecovery))
    }
  }
#endif
