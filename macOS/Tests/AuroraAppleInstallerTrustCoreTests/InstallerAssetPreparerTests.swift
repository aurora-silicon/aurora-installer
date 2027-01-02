#if os(macOS)
  import CryptoKit
  import Foundation
  import XCTest

  @testable import AuroraAppleInstallerTrustCore

  final class InstallerAssetPreparerTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_788_000_000)

    func testTwoReleasesShareOneStagingDirectoryWithoutColliding() async throws {
      // rc delivers an installer_data.json, with different
      // bytes. A tester who tries one channel and then the other must not be
      // refused because the first channel's file is still staged.
      let first = try makeFixture(
        metadataContent: "asahi metadata",
        evidenceRevision: "4.0.2-mac.1.20260907")
      let second = try makeFixture(
        metadataContent: "aurora metadata",
        evidenceRevision: "4.0.2-mac.1.20260907-aurora")
      let directory = temporaryDirectory()
      defer { try? FileManager.default.removeItem(at: directory) }

      let one = try await first.preparer.prepare(first.request(stagingDirectory: directory))
      let two = try await second.preparer.prepare(
        second.request(stagingDirectory: directory), previouslyPrepared: one)
      let back = try await first.preparer.prepare(
        first.request(stagingDirectory: directory), previouslyPrepared: two)
      XCTAssertEqual(try Data(contentsOf: back.metadata.fileURL), first.metadata)
      let firstDownloads = await first.downloader.downloadCount
      let secondDownloads = await second.downloader.downloadCount
      XCTAssertEqual(firstDownloads, 2)
      XCTAssertEqual(secondDownloads, 2)

      XCTAssertEqual(try Data(contentsOf: one.metadata.fileURL), first.metadata)
      XCTAssertEqual(try Data(contentsOf: two.metadata.fileURL), second.metadata)
      XCTAssertNotEqual(one.metadata.fileURL, two.metadata.fileURL)
      XCTAssertEqual(
        one.metadata.fileURL.deletingLastPathComponent().lastPathComponent, "4.0.2-mac.1.20260907")
      XCTAssertEqual(
        two.metadata.fileURL.deletingLastPathComponent().lastPathComponent,
        "4.0.2-mac.1.20260907-aurora")
    }

    func testPrepareCanDeferThePayloadUntilPrefetch() async throws {
      let fixture = try makeFixture()
      let directory = temporaryDirectory()
      defer { try? FileManager.default.removeItem(at: directory) }

      let result = try await fixture.preparer.prepare(
        fixture.request(stagingDirectory: directory),
        includePayload: false
      )

      XCTAssertEqual(try Data(contentsOf: result.metadata.fileURL), fixture.metadata)
      XCTAssertFalse(FileManager.default.fileExists(atPath: result.payload.fileURL.path))
      let downloadCount = await fixture.downloader.downloadCount
      XCTAssertEqual(downloadCount, 1)
    }

    func testSignedNativeCatalogStagesExactAdmittedAssets() async throws {
      let fixture = try makeFixture()
      let directory = temporaryDirectory()
      defer { try? FileManager.default.removeItem(at: directory) }

      let result = try await fixture.preparer.prepare(
        fixture.request(stagingDirectory: directory)
      )

      XCTAssertEqual(result.catalogIdentity.sequence, 30)
      XCTAssertEqual(result.installer.deviceIdentifier, "apple,j314s")
      XCTAssertEqual(result.installer.engineVersion, NativeExecutionIdentity.version)
      XCTAssertEqual(try Data(contentsOf: result.metadata.fileURL), fixture.metadata)
      XCTAssertEqual(try Data(contentsOf: result.payload.fileURL), fixture.payload)
      let downloadCount = await fixture.downloader.downloadCount
      let maximumConcurrentDownloads = await fixture.downloader.maximumConcurrentDownloads
      XCTAssertEqual(downloadCount, 2)
      XCTAssertEqual(maximumConcurrentDownloads, 2)
    }

    func testHandoffReserveIncludesBothCopiesOfPreparedArtifacts() async throws {
      let fixture = try makeFixture()
      let directory = temporaryDirectory()
      defer { try? FileManager.default.removeItem(at: directory) }
      let assets = try await fixture.preparer.prepare(fixture.request(stagingDirectory: directory))

      XCTAssertEqual(
        assets.additionalHandoffBytes,
        2 * UInt64(fixture.metadata.count + fixture.payload.count)
      )
    }

    func testPlanningReservesThePayloadBytesNotYetDownloaded() async throws {
      let fixture = try makeFixture()
      let directory = temporaryDirectory()
      defer { try? FileManager.default.removeItem(at: directory) }
      let assets = try await fixture.preparer.prepare(fixture.request(stagingDirectory: directory))
      let payload = UInt64(fixture.payload.count)
      let handoff = assets.additionalHandoffBytes

      XCTAssertEqual(assets.planningReserveBytes(payloadBytesOnDisk: 0), handoff + payload)
      XCTAssertEqual(
        assets.planningReserveBytes(payloadBytesOnDisk: payload / 2),
        handoff + payload - payload / 2)
      XCTAssertEqual(assets.planningReserveBytes(payloadBytesOnDisk: payload), handoff)
      XCTAssertEqual(assets.planningReserveBytes(payloadBytesOnDisk: payload * 4), handoff)
    }

    func testHandoffReserveOverflowCannotAdvertiseUsableSpace() async throws {
      let fixture = try makeFixture()
      let directory = temporaryDirectory()
      defer { try? FileManager.default.removeItem(at: directory) }
      let assets = try await fixture.preparer.prepare(fixture.request(stagingDirectory: directory))

      // Cover overflow in both the copy count and the sum of artifact sizes.
      for size in [UInt64.max, UInt64.max / 2] {
        let payload = try PinnedInstallerArtifact(
          role: "payload", sourceURL: assets.payload.artifact.sourceURL,
          fileName: assets.payload.artifact.fileName,
          expectedDigest: assets.payload.artifact.expectedDigest, expectedSizeBytes: size
        )
        let oversized = PreparedInstallerAssets(
          catalogIdentity: assets.catalogIdentity, installer: assets.installer,
          metadata: assets.metadata,
          payload: StagedInstallerArtifact(
            artifact: payload, fileURL: assets.payload.fileURL, reusedExistingFile: false
          )
        )
        XCTAssertEqual(oversized.additionalHandoffBytes, UInt64.max)
        XCTAssertEqual(oversized.planningReserveBytes(payloadBytesOnDisk: 0), UInt64.max)
      }
    }

    func testReplanReusesAssetsButStillRejectsExpiredCatalog() async throws {
      let fixture = try makeFixture()
      let directory = temporaryDirectory()
      defer { try? FileManager.default.removeItem(at: directory) }
      let request = fixture.request(stagingDirectory: directory)
      let first = try await fixture.preparer.prepare(request)
      let recorder = AssetStagingProgressRecorder()
      let second = try await fixture.preparer.prepare(
        request, progress: recorder.handler, previouslyPrepared: first)
      XCTAssertTrue(recorder.events.isEmpty, "Replanning must not rehash already prepared assets")
      XCTAssertEqual(first.payload.fileURL, second.payload.fileURL)
      let expired = InstallerAssetPreparationRequest(
        host: request.host, catalogPayload: request.catalogPayload,
        catalogSignature: request.catalogSignature, trustRoot: request.trustRoot,
        validationTime: now.addingTimeInterval(365 * 86400),
        stagingDirectory: directory
      )
      do {
        _ = try await fixture.preparer.prepare(expired, previouslyPrepared: first)
        XCTFail("Reused assets must not bypass current catalog validation")
      } catch {}
      let count = await fixture.downloader.downloadCount
      XCTAssertEqual(count, 2)
    }

    func testReplanReusesAssetsAcrossSymlinkedStagingDirectory() async throws {
      let fm = FileManager.default
      let root = temporaryDirectory()
      defer { try? fm.removeItem(at: root) }
      let realHome = root.appendingPathComponent("real-home", isDirectory: true)
      let realStaging = realHome.appendingPathComponent("staging", isDirectory: true)
      try fm.createDirectory(at: realStaging, withIntermediateDirectories: true)
      let linkHome = root.appendingPathComponent("link-home", isDirectory: true)
      try fm.createSymbolicLink(at: linkHome, withDestinationURL: realHome)
      let linkStaging = linkHome.appendingPathComponent("staging", isDirectory: true)

      let fixture = try makeFixture()
      let first = try await fixture.preparer.prepare(
        fixture.request(stagingDirectory: realStaging)
      )
      let linkReleaseDir = linkStaging.appendingPathComponent(
        first.installer.evidenceRevision, isDirectory: true
      )
      XCTAssertNotEqual(
        first.metadata.fileURL.deletingLastPathComponent().standardizedFileURL,
        linkReleaseDir.standardizedFileURL
      )

      let recorder = AssetStagingProgressRecorder()
      let second = try await fixture.preparer.prepare(
        fixture.request(stagingDirectory: linkStaging),
        progress: recorder.handler,
        previouslyPrepared: first
      )
      XCTAssertTrue(recorder.events.isEmpty)
      XCTAssertEqual(first.payload.fileURL, second.payload.fileURL)
      let countAfterLink = await fixture.downloader.downloadCount
      XCTAssertEqual(countAfterLink, 2)

      // Reverse direction: staged via symlink, replanned via real path.
      let reverseFixture = try makeFixture(evidenceRevision: "evidence-s4-reverse")
      let third = try await reverseFixture.preparer.prepare(
        reverseFixture.request(stagingDirectory: linkStaging)
      )
      let reverseRecorder = AssetStagingProgressRecorder()
      let fourth = try await reverseFixture.preparer.prepare(
        reverseFixture.request(stagingDirectory: realStaging),
        progress: reverseRecorder.handler,
        previouslyPrepared: third
      )
      XCTAssertTrue(reverseRecorder.events.isEmpty)
      XCTAssertEqual(third.payload.fileURL, fourth.payload.fileURL)
      let reverseCount = await reverseFixture.downloader.downloadCount
      XCTAssertEqual(reverseCount, 2)
    }

    func testReplanReusesAssetsAcrossCaseVariantStagingDirectory() async throws {
      let fm = FileManager.default
      let root = temporaryDirectory()
      defer { try? fm.removeItem(at: root) }
      let mixedHome = root.appendingPathComponent("MixedCaseHome", isDirectory: true)
      let lowerHome = root.appendingPathComponent("mixedcasehome", isDirectory: true)
      let mixedStaging = mixedHome.appendingPathComponent("staging", isDirectory: true)
      let lowerStaging = lowerHome.appendingPathComponent("staging", isDirectory: true)
      try fm.createDirectory(at: mixedStaging, withIntermediateDirectories: true)

      guard
        let mixedID = try? mixedHome.resourceValues(forKeys: [.fileResourceIdentifierKey])
          .fileResourceIdentifier,
        let lowerID = try? lowerHome.resourceValues(forKeys: [.fileResourceIdentifierKey])
          .fileResourceIdentifier,
        mixedID.isEqual(lowerID)
      else {
        throw XCTSkip("Temporary volume is case-sensitive")
      }

      let fixture = try makeFixture()
      let first = try await fixture.preparer.prepare(
        fixture.request(stagingDirectory: mixedStaging)
      )
      let lowerReleaseDir = lowerStaging.appendingPathComponent(
        first.installer.evidenceRevision, isDirectory: true
      )
      XCTAssertNotEqual(
        first.metadata.fileURL.deletingLastPathComponent().standardizedFileURL,
        lowerReleaseDir.standardizedFileURL
      )

      let recorder = AssetStagingProgressRecorder()
      let second = try await fixture.preparer.prepare(
        fixture.request(stagingDirectory: lowerStaging),
        progress: recorder.handler,
        previouslyPrepared: first
      )
      XCTAssertTrue(recorder.events.isEmpty)
      XCTAssertEqual(first.payload.fileURL, second.payload.fileURL)
      let count = await fixture.downloader.downloadCount
      XCTAssertEqual(count, 2)

      // Removing metadata exercises the includePayload == false fallback reuse
      // branch against a case-variant staging directory.
      let deferredFixture = try makeFixture(evidenceRevision: "evidence-s4-deferred")
      let staged = try await deferredFixture.preparer.prepare(
        deferredFixture.request(stagingDirectory: mixedStaging)
      )
      try fm.removeItem(at: staged.metadata.fileURL)
      let deferred = try await deferredFixture.preparer.prepare(
        deferredFixture.request(stagingDirectory: lowerStaging),
        previouslyPrepared: staged,
        includePayload: false
      )
      XCTAssertEqual(deferred.payload.fileURL, staged.payload.fileURL)
      let countAfterDeferred = await deferredFixture.downloader.downloadCount
      XCTAssertEqual(countAfterDeferred, 3)
    }

    func testReplanDoesNotReuseAssetsFromDifferentStagingDirectory() async throws {
      let fm = FileManager.default
      let root = temporaryDirectory()
      defer { try? fm.removeItem(at: root) }
      let firstStaging = root.appendingPathComponent("staging-a", isDirectory: true)
      let secondStaging = root.appendingPathComponent("staging-b", isDirectory: true)
      let thirdStaging = root.appendingPathComponent("staging-c", isDirectory: true)

      let fixture = try makeFixture()
      let first = try await fixture.preparer.prepare(
        fixture.request(stagingDirectory: firstStaging)
      )
      let second = try await fixture.preparer.prepare(
        fixture.request(stagingDirectory: secondStaging),
        previouslyPrepared: first
      )

      XCTAssertFalse(
        InstallerAssetPreparer.sameDirectory(
          first.metadata.fileURL.deletingLastPathComponent(),
          second.metadata.fileURL.deletingLastPathComponent()
        )
      )
      let count = await fixture.downloader.downloadCount
      XCTAssertEqual(count, 4)

      // With includePayload == false, a still-present payload in the old
      // staging directory must not be paired with metadata in the new one.
      let third = try await fixture.preparer.prepare(
        fixture.request(stagingDirectory: thirdStaging),
        previouslyPrepared: first,
        includePayload: false
      )
      XCTAssertFalse(
        InstallerAssetPreparer.sameDirectory(
          first.payload.fileURL.deletingLastPathComponent(),
          third.payload.fileURL.deletingLastPathComponent()
        )
      )
      XCTAssertTrue(
        InstallerAssetPreparer.sameDirectory(
          third.metadata.fileURL.deletingLastPathComponent(),
          third.payload.fileURL.deletingLastPathComponent()
        )
      )
      XCTAssertFalse(third.payload.reusedExistingFile)
      XCTAssertFalse(fm.fileExists(atPath: third.payload.fileURL.path))
      let countAfterDeferred = await fixture.downloader.downloadCount
      XCTAssertEqual(countAfterDeferred, 5)
    }

    func testReplanReusesPayloadWhenDeferredInSymlinkedStagingDirectory() async throws {
      let fm = FileManager.default
      let root = temporaryDirectory()
      defer { try? fm.removeItem(at: root) }
      let realHome = root.appendingPathComponent("real-home", isDirectory: true)
      let realStaging = realHome.appendingPathComponent("staging", isDirectory: true)
      try fm.createDirectory(at: realStaging, withIntermediateDirectories: true)
      let linkHome = root.appendingPathComponent("link-home", isDirectory: true)
      try fm.createSymbolicLink(at: linkHome, withDestinationURL: realHome)
      let linkStaging = linkHome.appendingPathComponent("staging", isDirectory: true)

      let fixture = try makeFixture()
      let first = try await fixture.preparer.prepare(
        fixture.request(stagingDirectory: realStaging)
      )
      // Remove metadata so prepare(includePayload: false) re-stages metadata
      // and reaches the previous.payload reuse fallback.
      try fm.removeItem(at: first.metadata.fileURL)

      let second = try await fixture.preparer.prepare(
        fixture.request(stagingDirectory: linkStaging),
        previouslyPrepared: first,
        includePayload: false
      )
      XCTAssertEqual(second.payload.fileURL, first.payload.fileURL)
      let count = await fixture.downloader.downloadCount
      XCTAssertEqual(count, 3)
    }

    func testSameDirectoryRejectsLeafSymlinkDanglingSymlinkAndNonDirectoryPaths() async throws {
      let fm = FileManager.default
      let root = temporaryDirectory()
      defer { try? fm.removeItem(at: root) }

      let realStaging = root.appendingPathComponent("real-staging", isDirectory: true)
      let linkedParent = root.appendingPathComponent("linked-parent", isDirectory: true)
      try fm.createDirectory(at: realStaging, withIntermediateDirectories: true)
      try fm.createDirectory(at: linkedParent, withIntermediateDirectories: true)

      let fixture = try makeFixture()
      let first = try await fixture.preparer.prepare(
        fixture.request(stagingDirectory: realStaging)
      )
      let realReleaseDir = first.metadata.fileURL.deletingLastPathComponent()
      let leafLinkReleaseDir = linkedParent.appendingPathComponent(
        first.installer.evidenceRevision, isDirectory: true
      )
      try fm.createSymbolicLink(at: leafLinkReleaseDir, withDestinationURL: realReleaseDir)
      let leafLinkWithTrailingSlash = URL(
        fileURLWithPath: leafLinkReleaseDir.path + "/", isDirectory: true
      )

      XCTAssertFalse(InstallerAssetPreparer.sameDirectory(realReleaseDir, leafLinkReleaseDir))
      XCTAssertFalse(InstallerAssetPreparer.sameDirectory(leafLinkReleaseDir, realReleaseDir))
      XCTAssertFalse(InstallerAssetPreparer.sameDirectory(leafLinkReleaseDir, leafLinkReleaseDir))
      XCTAssertFalse(
        InstallerAssetPreparer.sameDirectory(realReleaseDir, leafLinkWithTrailingSlash))

      // Replanning against a leaf-symlink release directory must not bypass
      // VerifiedArtifactStager.ensureSafeDirectory.
      await assertAssetPreparationThrows(
        try await fixture.preparer.prepare(
          fixture.request(stagingDirectory: linkedParent),
          previouslyPrepared: first
        )
      ) { error in
        XCTAssertEqual(error as? ArtifactStageError, .unsafeStagingDirectory)
      }
      await assertAssetPreparationThrows(
        try await fixture.preparer.prepare(
          fixture.request(stagingDirectory: linkedParent),
          previouslyPrepared: first,
          includePayload: false
        )
      ) { error in
        XCTAssertEqual(error as? ArtifactStageError, .unsafeStagingDirectory)
      }

      // Dangling leaf symlinks are symlinks, not valid directories.
      let missingTarget = root.appendingPathComponent("missing-target", isDirectory: true)
      let danglingLeaf = realStaging.appendingPathComponent("dangling-leaf", isDirectory: true)
      try fm.createSymbolicLink(at: danglingLeaf, withDestinationURL: missingTarget)
      let aliasStaging = root.appendingPathComponent("alias-staging", isDirectory: true)
      try fm.createSymbolicLink(at: aliasStaging, withDestinationURL: realStaging)
      let danglingViaAlias = aliasStaging.appendingPathComponent("dangling-leaf", isDirectory: true)

      XCTAssertFalse(InstallerAssetPreparer.sameDirectory(danglingLeaf, danglingLeaf))
      XCTAssertFalse(InstallerAssetPreparer.sameDirectory(danglingLeaf, danglingViaAlias))
      XCTAssertFalse(InstallerAssetPreparer.sameDirectory(danglingLeaf, realReleaseDir))
      XCTAssertFalse(InstallerAssetPreparer.sameDirectory(realReleaseDir, danglingLeaf))
      XCTAssertFalse(InstallerAssetPreparer.sameDirectory(danglingLeaf, missingTarget))

      // Regular files, paths under regular files (ENOTDIR), and non-file URLs
      // are never equal directories.
      let regularFile = realStaging.appendingPathComponent("not-a-directory", isDirectory: false)
      try Data("x".utf8).write(to: regularFile)
      let underFile = regularFile.appendingPathComponent("child", isDirectory: true)
      let httpsURL = URL(string: "https://example.com/staging")!

      XCTAssertFalse(InstallerAssetPreparer.sameDirectory(regularFile, regularFile))
      XCTAssertFalse(InstallerAssetPreparer.sameDirectory(underFile, underFile))
      XCTAssertFalse(InstallerAssetPreparer.sameDirectory(httpsURL, httpsURL))
      XCTAssertFalse(InstallerAssetPreparer.sameDirectory(httpsURL, realReleaseDir))
      XCTAssertFalse(InstallerAssetPreparer.sameDirectory(realReleaseDir, httpsURL))
    }

    func testReplanReusesAssetsAcrossUnicodeNormalization() async throws {
      let fm = FileManager.default
      let root = temporaryDirectory()
      defer { try? fm.removeItem(at: root) }
      let nfcHome = root.appendingPathComponent("Caf\u{00E9}", isDirectory: true)
      let nfdHome = root.appendingPathComponent("Cafe\u{0301}", isDirectory: true)
      let nfcStaging = nfcHome.appendingPathComponent("staging", isDirectory: true)
      let nfdStaging = nfdHome.appendingPathComponent("staging", isDirectory: true)
      try fm.createDirectory(at: nfcStaging, withIntermediateDirectories: true)

      guard
        let nfcID = try? nfcHome.resourceValues(forKeys: [.fileResourceIdentifierKey])
          .fileResourceIdentifier,
        let nfdID = try? nfdHome.resourceValues(forKeys: [.fileResourceIdentifierKey])
          .fileResourceIdentifier,
        nfcID.isEqual(nfdID)
      else {
        throw XCTSkip("Temporary volume does not equate NFC and NFD paths")
      }

      let fixture = try makeFixture()
      let first = try await fixture.preparer.prepare(
        fixture.request(stagingDirectory: nfcStaging)
      )
      let recorder = AssetStagingProgressRecorder()
      let second = try await fixture.preparer.prepare(
        fixture.request(stagingDirectory: nfdStaging),
        progress: recorder.handler,
        previouslyPrepared: first
      )
      XCTAssertTrue(recorder.events.isEmpty)
      XCTAssertEqual(first.payload.fileURL, second.payload.fileURL)
      let count = await fixture.downloader.downloadCount
      XCTAssertEqual(count, 2)
    }

    func testSameDirectoryFallsBackWhenPathsDoNotExist() throws {
      let fm = FileManager.default
      let root = temporaryDirectory()
      defer { try? fm.removeItem(at: root) }
      let realParent = root.appendingPathComponent("real-parent", isDirectory: true)
      let otherParent = root.appendingPathComponent("other-parent", isDirectory: true)
      let otherSub = otherParent.appendingPathComponent("sub", isDirectory: true)
      try fm.createDirectory(at: realParent, withIntermediateDirectories: true)
      try fm.createDirectory(at: otherSub, withIntermediateDirectories: true)
      let linkParent = root.appendingPathComponent("link-parent", isDirectory: true)
      try fm.createSymbolicLink(at: linkParent, withDestinationURL: realParent)
      let symlinkToOther = realParent.appendingPathComponent("symlink-to-other", isDirectory: true)
      try fm.createSymbolicLink(at: symlinkToOther, withDestinationURL: otherSub)

      let missingReal = realParent.appendingPathComponent("not-yet-created", isDirectory: true)
      let missingLink = linkParent.appendingPathComponent("not-yet-created", isDirectory: true)
      let missingOther = realParent.appendingPathComponent("other-missing", isDirectory: true)

      XCTAssertTrue(InstallerAssetPreparer.sameDirectory(missingReal, missingLink))
      XCTAssertFalse(InstallerAssetPreparer.sameDirectory(missingReal, missingOther))

      // Asymmetric existence: an existing directory never matches a nonexistent
      // path, including one whose lexical `..` collapse would point at it.
      let existingRev = realParent.appendingPathComponent("existing-rev", isDirectory: true)
      try fm.createDirectory(at: existingRev, withIntermediateDirectories: true)
      let nonexistentCollapseToExisting = URL(
        fileURLWithPath: realParent.path + "/nonexistent/../existing-rev", isDirectory: true
      )
      XCTAssertFalse(
        InstallerAssetPreparer.sameDirectory(existingRev, nonexistentCollapseToExisting))
      XCTAssertFalse(
        InstallerAssetPreparer.sameDirectory(nonexistentCollapseToExisting, existingRev))
      XCTAssertFalse(InstallerAssetPreparer.sameDirectory(existingRev, missingReal))
      XCTAssertFalse(InstallerAssetPreparer.sameDirectory(missingReal, existingRev))

      // Raw `..` after a nonexistent component must not lexically collapse even
      // when both paths are missing.
      let nonexistentCollapseToMissing = URL(
        fileURLWithPath: realParent.path + "/nonexistent/../not-yet-created", isDirectory: true
      )
      XCTAssertFalse(
        InstallerAssetPreparer.sameDirectory(missingReal, nonexistentCollapseToMissing))
      XCTAssertFalse(
        InstallerAssetPreparer.sameDirectory(nonexistentCollapseToMissing, missingReal))
      XCTAssertFalse(
        InstallerAssetPreparer.sameDirectory(
          nonexistentCollapseToMissing, nonexistentCollapseToMissing))

      // Raw `..` after an existing symlink resolves through the symlink target
      // (POSIX semantics) rather than collapsing lexically.
      let viaSymlinkDotDot = URL(
        fileURLWithPath: symlinkToOther.path + "/../not-yet-created", isDirectory: true
      )
      let missingInOther = otherParent.appendingPathComponent("not-yet-created", isDirectory: true)
      XCTAssertFalse(InstallerAssetPreparer.sameDirectory(viaSymlinkDotDot, missingReal))
      XCTAssertTrue(InstallerAssetPreparer.sameDirectory(viaSymlinkDotDot, missingInOther))
    }

    func testReleaseCoordinatorFetchesSignedCatalogThenStagesExactAssets()
      async throws
    {
      let fixture = try makeFixture()
      let directory = temporaryDirectory()
      defer { try? FileManager.default.removeItem(at: directory) }
      let coordinator = InstallerReleaseAssetCoordinator(
        catalogFetcher: InstallerReleaseCatalogFetcher(
          downloader: fixture.releaseDownloader
        ),
        assetPreparer: fixture.preparer
      )

      let result = try await coordinator.prepare(
        InstallerReleasePreparationRequest(
          host: fixture.host,
          configuration: fixture.releaseConfiguration,
          channel: .stable,
          validationTime: now,
          stagingDirectory: directory
        )
      )

      XCTAssertEqual(result.catalogIdentity.sequence, 30)
      XCTAssertEqual(try Data(contentsOf: result.payload.fileURL), fixture.payload)
      let releaseDownloadCount = await fixture.releaseDownloader.downloadCount
      let artifactDownloadCount = await fixture.downloader.downloadCount
      // The catalog and its signature arrive as one envelope object, so a
      // channel update can never be read half-applied.
      XCTAssertEqual(releaseDownloadCount, 1)
      XCTAssertEqual(artifactDownloadCount, 2)
    }

    func testAnOutdatedInstallerIsRefusedBeforeAnythingIsDownloaded()
      async throws
    {
      let fixture = try makeFixture(
        installerMinimumVersion: "2.0.0"
      )
      let directory = temporaryDirectory()
      defer { try? FileManager.default.removeItem(at: directory) }
      let coordinator = InstallerReleaseAssetCoordinator(
        catalogFetcher: InstallerReleaseCatalogFetcher(
          downloader: fixture.releaseDownloader
        ),
        assetPreparer: fixture.preparer
      )

      await assertAssetPreparationThrows(
        try await coordinator.prepare(
          InstallerReleasePreparationRequest(
            host: fixture.host,
            configuration: fixture.releaseConfiguration,
            channel: .stable,
            validationTime: now,
            installerVersion: InstallerVersion("1.9.9"),
            stagingDirectory: directory
          )
        )
      ) {
        XCTAssertEqual(
          $0 as? InstallerAssetPreparationError,
          .installerOutdated(
            current: InstallerVersion("1.9.9")!,
            minimum: InstallerVersion("2.0.0")!,
            downloadURL: URL(
              string:
                "https://downloads.example.com/installer/stable/Installer.pkg"
            )!
          )
        )
      }

      let artifactDownloadCount = await fixture.downloader.downloadCount
      XCTAssertEqual(artifactDownloadCount, 0)
    }

    func testAnInstallerAtTheMinimumVersionProceeds() async throws {
      let fixture = try makeFixture(
        installerMinimumVersion: "2.0.0"
      )
      let directory = temporaryDirectory()
      defer { try? FileManager.default.removeItem(at: directory) }
      let coordinator = InstallerReleaseAssetCoordinator(
        catalogFetcher: InstallerReleaseCatalogFetcher(
          downloader: fixture.releaseDownloader
        ),
        assetPreparer: fixture.preparer
      )

      let result = try await coordinator.prepare(
        InstallerReleasePreparationRequest(
          host: fixture.host,
          configuration: fixture.releaseConfiguration,
          channel: .stable,
          validationTime: now,
          installerVersion: InstallerVersion("2.0.0"),
          stagingDirectory: directory
        )
      )

      XCTAssertEqual(
        result.installerCompatibility?.minimumVersion,
        InstallerVersion("2.0.0")
      )
    }

    func testAnUnknownInstallerVersionSkipsTheCompatibilityCheck()
      async throws
    {
      // A bare SwiftPM build has no bundle version. That must never be
      // mistaken for an out-of-date installer.
      let fixture = try makeFixture(
        installerMinimumVersion: "9.0.0"
      )
      let directory = temporaryDirectory()
      defer { try? FileManager.default.removeItem(at: directory) }
      let coordinator = InstallerReleaseAssetCoordinator(
        catalogFetcher: InstallerReleaseCatalogFetcher(
          downloader: fixture.releaseDownloader
        ),
        assetPreparer: fixture.preparer
      )

      let result = try await coordinator.prepare(
        InstallerReleasePreparationRequest(
          host: fixture.host,
          configuration: fixture.releaseConfiguration,
          channel: .stable,
          validationTime: now,
          installerVersion: nil,
          stagingDirectory: directory
        )
      )

      XCTAssertEqual(result.catalogIdentity.sequence, 30)
    }

    func testSealedCatalogIsPairedWithItsSignedAppInsteadOfRemoteMinimum() async throws {
      let fixture = try makeFixture(
        installerMinimumVersion: "9.0.0"
      )
      let directory = temporaryDirectory()
      defer { try? FileManager.default.removeItem(at: directory) }
      let original = fixture.releaseConfiguration
      let sealed = InstallerReleaseConfiguration(
        channels: original.channels,
        defaultChannel: original.defaultChannel,
        trustRoot: original.trustRoot,
        helperMachServiceName: original.helperMachServiceName,
        helperCodeSigningRequirement: original.helperCodeSigningRequirement,
        sealedCatalogDocuments: InstallerReleaseCatalogDocuments(
          payload: fixture.catalogPayload, signature: fixture.catalogSignature)
      )
      let coordinator = InstallerReleaseAssetCoordinator(
        catalogFetcher: InstallerReleaseCatalogFetcher(
          downloader: fixture.releaseDownloader
        ),
        assetPreparer: fixture.preparer
      )

      let result = try await coordinator.prepare(
        InstallerReleasePreparationRequest(
          host: fixture.host,
          configuration: sealed,
          channel: .stable,
          validationTime: now,
          installerVersion: InstallerVersion("0.1.0"),
          stagingDirectory: directory
        )
      )

      XCTAssertEqual(result.catalogIdentity.sequence, 30)
      let catalogDownloadCount = await fixture.releaseDownloader.downloadCount
      XCTAssertEqual(catalogDownloadCount, 0)
    }

    func testReleaseCoordinatorBlocksM4BeforeCatalogNetwork() async throws {
      let fixture = try makeFixture(
        host: host(
          deviceIdentifier: "apple,j614s",
          eligibility: .blocked(reason: "M4 is not enabled")
        )
      )
      let directory = temporaryDirectory()
      defer { try? FileManager.default.removeItem(at: directory) }
      let coordinator = InstallerReleaseAssetCoordinator(
        catalogFetcher: InstallerReleaseCatalogFetcher(
          downloader: fixture.releaseDownloader
        ),
        assetPreparer: fixture.preparer
      )

      await assertAssetPreparationThrows(
        try await coordinator.prepare(
          InstallerReleasePreparationRequest(
            host: fixture.host,
            configuration: fixture.releaseConfiguration,
            channel: .stable,
            validationTime: now,
            stagingDirectory: directory
          )
        )
      ) {
        XCTAssertEqual(
          $0 as? InstallerAssetPreparationError,
          .hostBlocked("M4 is not enabled")
        )
      }
      let releaseDownloadCount = await fixture.releaseDownloader.downloadCount
      let artifactDownloadCount = await fixture.downloader.downloadCount
      XCTAssertEqual(releaseDownloadCount, 0)
      XCTAssertEqual(artifactDownloadCount, 0)
    }

    func testCatalogsPinningAnEngineArchiveDriveNoDownloads() async throws {
      for schemaVersion in 1...4 {
        let fixture = try makeFixture(schemaVersion: schemaVersion)
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        await assertAssetPreparationThrows(
          try await fixture.preparer.prepare(
            fixture.request(stagingDirectory: directory)
          )
        ) {
          XCTAssertEqual(
            $0 as? SupportCatalogError,
            .nativeEngineRequired(schemaVersion: schemaVersion)
          )
        }
        let downloadCount = await fixture.downloader.downloadCount
        XCTAssertEqual(downloadCount, 0)
      }
    }

    func testM4StopsBeforeCatalogValidationOrDownload() async throws {
      let fixture = try makeFixture(
        host: host(
          deviceIdentifier: "apple,j614s",
          eligibility: .blocked(reason: "M4 is not enabled")
        )
      )
      let directory = temporaryDirectory()
      defer { try? FileManager.default.removeItem(at: directory) }

      await assertAssetPreparationThrows(
        try await fixture.preparer.prepare(
          fixture.request(stagingDirectory: directory)
        )
      ) {
        XCTAssertEqual(
          $0 as? InstallerAssetPreparationError,
          .hostBlocked("M4 is not enabled")
        )
      }
      let downloadCount = await fixture.downloader.downloadCount
      XCTAssertEqual(downloadCount, 0)
    }

    func testInvalidCatalogSignatureStopsBeforeDownload() async throws {
      let fixture = try makeFixture(invalidateSignature: true)
      let directory = temporaryDirectory()
      defer { try? FileManager.default.removeItem(at: directory) }

      await assertAssetPreparationThrows(
        try await fixture.preparer.prepare(
          fixture.request(stagingDirectory: directory)
        )
      ) {
        XCTAssertEqual($0 as? SupportCatalogError, .invalidSignature)
      }
      let downloadCount = await fixture.downloader.downloadCount
      XCTAssertEqual(downloadCount, 0)
    }

    func testACatalogBelowTheBuildFloorStopsBeforeDownload() async throws {
      // The fixture catalog is sequence 30.
      let fixture = try makeFixture()
      let directory = temporaryDirectory()
      defer { try? FileManager.default.removeItem(at: directory) }

      await assertAssetPreparationThrows(
        try await fixture.preparer.prepare(
          fixture.request(stagingDirectory: directory, minimumCatalogSequence: 31)
        )
      ) {
        XCTAssertEqual(
          $0 as? SupportCatalogSequenceError, .belowBuildFloor(floor: 31, candidate: 30))
      }
      let downloadCount = await fixture.downloader.downloadCount
      XCTAssertEqual(downloadCount, 0)
    }

    func testPrepareForwardsStagingProgressForEveryRole() async throws {
      let fixture = try makeFixture()
      let directory = temporaryDirectory()
      defer { try? FileManager.default.removeItem(at: directory) }
      let recorder = AssetStagingProgressRecorder()

      let result = try await fixture.preparer.prepare(
        fixture.request(stagingDirectory: directory),
        progress: recorder.handler
      )

      let events = recorder.events
      XCTAssertEqual(
        Set(events.filter { $0.phase == .verified }.map(\.role)),
        ["metadata", "payload"]
      )
      XCTAssertTrue(
        events.allSatisfy { $0.bytesCompleted == $0.totalBytes }
      )
      XCTAssertEqual(
        events.first(where: { $0.role == "payload" })?.totalBytes,
        UInt64(fixture.payload.count)
      )
      XCTAssertEqual(
        try Data(contentsOf: result.payload.fileURL),
        fixture.payload
      )
    }

    private func makeFixture(
      schemaVersion: Int = 5,
      host: AppleSiliconHostInspection? = nil,
      invalidateSignature: Bool = false,
      installerMinimumVersion: String? = nil,
      metadataContent: String = "installer metadata",
      evidenceRevision: String = "evidence-s4"
    ) throws -> AssetPreparationFixture {
      let metadata = Data(metadataContent.utf8)
      let payload = Data("aurora payload".utf8)
      let artifacts = [
        URL(string: "https://downloads.example.com/installer-data.json")!: metadata,
        URL(string: "https://downloads.example.com/aurora.img.zst")!: payload,
      ]
      let downloader = CatalogFixtureDownloader(artifacts: artifacts)
      let privateKey = Curve25519.Signing.PrivateKey()
      let payloadData = catalog(
        schemaVersion: schemaVersion,
        metadata: metadata,
        payload: payload,
        installerMinimumVersion: installerMinimumVersion,
        evidenceRevision: evidenceRevision
      )
      let signature = try privateKey.signature(for: payloadData)
      let deliveredSignature =
        invalidateSignature
        ? Data(repeating: 0, count: signature.count)
        : signature
      let publicKey = privateKey.publicKey.rawRepresentation
      let trustRoot = try AppOwnedTrustRoot(
        rawRepresentation: publicKey,
        expectedFingerprint: digest(publicKey)
      )
      let stableURL = URL(
        string: "https://releases.example.com/channels/stable/catalog.signed.json"
      )!
      let rcURL = URL(
        string: "https://releases.example.com/channels/rc/catalog.signed.json"
      )!
      let edgeURL = URL(
        string: "https://releases.example.com/channels/edge/catalog.signed.json"
      )!
      let envelope = Data(
        """
        {"schema_version":1,"catalog":"\(payloadData.base64EncodedString())","signature":"\(deliveredSignature.base64EncodedString())"}
        """.utf8
      )
      let releaseDownloader = ReleaseCatalogFixtureDownloader(values: [
        stableURL: envelope,
        rcURL: envelope,
        edgeURL: envelope,
      ])
      let releaseConfiguration = InstallerReleaseConfiguration(
        channels: ReleaseChannelEndpoints(endpoints: [
          .stable: stableURL,
          .rc: rcURL,
          .testing: edgeURL,
          .edge: URL(
            string: "https://releases.example.com/channels/edge-alpha/catalog.signed.json")!,
        ])!,
        defaultChannel: .stable,
        trustRoot: trustRoot,
        helperMachServiceName: "invalid.aurora.installer.helper",
        helperCodeSigningRequirement:
          #"identifier "invalid.aurora.installer.helper""#
      )

      return AssetPreparationFixture(
        preparer: InstallerAssetPreparer(
          stager: VerifiedArtifactStager(downloader: downloader)
        ),
        downloader: downloader,
        host: host
          ?? self.host(
            deviceIdentifier: "apple,j314s",
            eligibility: .requiresSignedCatalog
          ),
        catalogPayload: payloadData,
        catalogSignature: deliveredSignature,
        trustRoot: trustRoot,
        releaseConfiguration: releaseConfiguration,
        releaseDownloader: releaseDownloader,
        validationTime: now,
        metadata: metadata,
        payload: payload
      )
    }

    /// A schema-5 catalog, or an older one that pins an engine archive.
    private func catalog(
      schemaVersion: Int,
      metadata: Data,
      payload: Data,
      installerMinimumVersion: String? = nil,
      evidenceRevision: String = "evidence-s4"
    ) -> Data {
      let issued = ISO8601DateFormatter().string(
        from: now.addingTimeInterval(-3_600)
      )
      let expires = ISO8601DateFormatter().string(
        from: now.addingTimeInterval(86_400)
      )
      let engine =
        schemaVersion == 5
        ? ""
        : """
        ,"engineVersion":"v0.9.2-aurora.14","engineDigest":"sha256:\(String(repeating: "d", count: 64))","engineArtifact":{"sourceURL":"https://downloads.example.com/engine.tar.gz","fileName":"engine.tar.gz","sizeBytes":1}
        """
      let delivery = """
        \(engine),"metadataArtifact":{"sourceURL":"https://downloads.example.com/installer-data.json","fileName":"installer-data.json","sizeBytes":\(metadata.count)},"payloadArtifact":{"sourceURL":"https://downloads.example.com/aurora.img.zst","fileName":"aurora.img.zst","sizeBytes":\(payload.count)}
        """
      let installer =
        installerMinimumVersion.map {
          ",\"installer\":{\"minimumVersion\":\"\($0)\",\"latestVersion\":\"9.9.9\",\"downloadURL\":\"https://downloads.example.com/installer/stable/Installer.pkg\"}"
        } ?? ""
      return Data(
        """
        {"schemaVersion":\(schemaVersion),"channel":"stable","sequence":30,"issuedAt":"\(issued)","expiresAt":"\(expires)"\(installer),"models":[{"deviceIdentifier":"apple,j314s","status":"enabled","asahiInstallerTag":"v0.9.0","asahiInstallerRevision":"\(String(repeating: "a", count: 40))","asahiInstallerDataRevision":"\(String(repeating: "b", count: 40))","downstreamRevision":"\(String(repeating: "c", count: 40))","metadataDigest":"\(digest(metadata))","payloadDigest":"\(digest(payload))","evidenceRevision":"\(evidenceRevision)"\(delivery)}]}
        """.utf8
      )
    }

    private func host(
      deviceIdentifier: String,
      eligibility: AppleSiliconInstallEligibility
    ) -> AppleSiliconHostInspection {
      AppleSiliconHostInspection(
        identity: AppleMacIdentity(
          model: "MacBookPro18,3",
          chip: "Apple M1 Pro",
          deviceIdentifier: deviceIdentifier
        ),
        eligibility: eligibility,
        macOSVersion: "Version 15.6",
        powerSource: .ac,
        fileVaultEnabled: true,
        storage: APFSStorageInspection(
          containerIdentifier: "disk3",
          physicalStoreIdentifier: "disk0s2",
          isInternal: true,
          containerSizeBytes: 1_000,
          containerFreeBytes: 500,
          minimumPreferredSizeBytes: 600
        )
      )
    }

    private func digest(_ data: Data) -> String {
      "sha256:"
        + SHA256.hash(data: data)
        .map { String(format: "%02x", $0) }
        .joined()
    }

    private func temporaryDirectory() -> URL {
      FileManager.default.temporaryDirectory.appendingPathComponent(
        "aurora-asset-preparer-\(UUID().uuidString.lowercased())",
        isDirectory: true
      )
    }
  }

  private actor CatalogFixtureDownloader: ArtifactDownloading {
    let artifacts: [URL: Data]
    private(set) var downloadCount = 0
    private(set) var maximumConcurrentDownloads = 0
    private var concurrentDownloads = 0

    init(artifacts: [URL: Data]) {
      self.artifacts = artifacts
    }

    func download(from sourceURL: URL) async throws -> URL {
      guard let data = artifacts[sourceURL] else {
        throw URLError(.fileDoesNotExist)
      }
      downloadCount += 1
      concurrentDownloads += 1
      maximumConcurrentDownloads = max(
        maximumConcurrentDownloads,
        concurrentDownloads
      )
      defer { concurrentDownloads -= 1 }
      try await Task.sleep(for: .milliseconds(20))
      let fileURL = FileManager.default.temporaryDirectory.appendingPathComponent(
        "aurora-catalog-download-\(UUID().uuidString.lowercased())"
      )
      try data.write(to: fileURL, options: .withoutOverwriting)
      return fileURL
    }
  }

  private actor ReleaseCatalogFixtureDownloader:
    ReleaseDocumentDownloading
  {
    let values: [URL: Data]
    private(set) var downloadCount = 0

    init(values: [URL: Data]) {
      self.values = values
    }

    func download(
      from url: URL,
      maximumBytes: Int,
      role: String
    ) async throws -> Data {
      guard let data = values[url],
        !data.isEmpty,
        data.count <= maximumBytes
      else {
        throw InstallerReleaseConfigurationError.oversizedDocument(role)
      }
      downloadCount += 1
      return data
    }
  }

  private final class AssetStagingProgressRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var storage = [ArtifactStagingProgress]()

    var events: [ArtifactStagingProgress] {
      lock.lock()
      defer { lock.unlock() }
      return storage
    }

    var handler: ArtifactStagingProgressHandler {
      { [self] event in
        lock.lock()
        storage.append(event)
        lock.unlock()
      }
    }
  }

  private struct AssetPreparationFixture {
    let preparer: InstallerAssetPreparer
    let downloader: CatalogFixtureDownloader
    let host: AppleSiliconHostInspection
    let catalogPayload: Data
    let catalogSignature: Data
    let trustRoot: AppOwnedTrustRoot
    let releaseConfiguration: InstallerReleaseConfiguration
    let releaseDownloader: ReleaseCatalogFixtureDownloader
    let validationTime: Date
    let metadata: Data
    let payload: Data

    func request(
      stagingDirectory: URL,
      minimumCatalogSequence: UInt64? = nil
    ) -> InstallerAssetPreparationRequest {
      InstallerAssetPreparationRequest(
        host: host,
        catalogPayload: catalogPayload,
        catalogSignature: catalogSignature,
        trustRoot: trustRoot,
        validationTime: validationTime,
        stagingDirectory: stagingDirectory,
        minimumCatalogSequence: minimumCatalogSequence
      )
    }
  }

  private func assertAssetPreparationThrows<T>(
    _ expression: @autoclosure () async throws -> T,
    handler: (any Error) -> Void
  ) async {
    do {
      _ = try await expression()
      XCTFail("Expected expression to throw")
    } catch {
      handler(error)
    }
  }
#endif
