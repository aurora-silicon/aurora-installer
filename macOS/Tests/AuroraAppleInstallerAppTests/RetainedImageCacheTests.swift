import AuroraAppleInstallerTrustCore
import Foundation
import XCTest

@testable import AuroraAppleInstallerApp

final class RetainedImageCacheTests: XCTestCase {
  func testRetainedImageIsUsedOnlyInAnOptedInDeveloperBuild() {
    let environment = ProcessInfo.processInfo.environment
    #if DEBUG
      let expected =
        environment["AURORA_DEVELOPER_BUILD"] == "1"
        && environment["AURORA_KEEP_IMAGES"] == "1"
    #else
      let expected = false
    #endif
    XCTAssertEqual(InstallerPayloadPrefetch.retentionEnabled, expected)
  }

  #if DEBUG && AURORA_KEEP_IMAGES
    private func withFixture(
      _ body: (URL, URL, PinnedInstallerArtifact, StagedInstallerArtifact) async throws -> Void
    ) async throws {
      let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: root) }
      try FileManager.default.createDirectory(
        at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
      let data = Data("verified payload".utf8)
      let source = root.appendingPathComponent("source")
      try data.write(to: source)
      let artifact = try PinnedInstallerArtifact(
        role: "payload", sourceURL: XCTUnwrap(URL(string: "https://example.com/payload")),
        fileName: "payload", expectedDigest: SHA256Digest(hashing: data).rawValue,
        expectedSizeBytes: UInt64(data.count))
      let staged = StagedInstallerArtifact(
        artifact: artifact, fileURL: source, reusedExistingFile: false)
      try await body(root, root.appendingPathComponent("archive"), artifact, staged)
    }

    func testRetainedImageCopiesAndRepairsOnlyVerifiedBytes() async throws {
      try await withFixture { root, archive, artifact, staged in
        let cache = RetainedImageCache(directory: archive)
        XCTAssertNil(cache.source(for: artifact))
        try cache.retainVerifiedImage(staged)
        let saved = try XCTUnwrap(cache.source(for: artifact))
        let expected = try Data(contentsOf: staged.fileURL)
        XCTAssertEqual(try Data(contentsOf: saved), expected)
        let stager = VerifiedArtifactStager(verifiedLocalSource: { cache.source(for: $0) })
        XCTAssertFalse(stager.requiresNetwork(for: artifact))
        let copy = try await stager.stage(
          artifact, in: root.appendingPathComponent("reuse"), allowNetworkDownload: false)
        XCTAssertEqual(try Data(contentsOf: copy.fileURL), expected)
        let damaged = Data(repeating: 0, count: expected.count)
        try damaged.write(to: saved)
        XCTAssertNil(cache.source(for: artifact))
        XCTAssertTrue(stager.requiresNetwork(for: artifact))
        try cache.retainVerifiedImage(staged)
        XCTAssertEqual(try Data(contentsOf: saved), expected)
        try damaged.write(to: staged.fileURL)
        try damaged.write(to: saved)
        XCTAssertThrowsError(try cache.retainVerifiedImage(staged))
        XCTAssertEqual(try Data(contentsOf: saved), damaged)
      }
    }

    func testRetainedImageRejectsNonPrivateArchive() async throws {
      try await withFixture { _, archive, artifact, staged in
        try FileManager.default.createDirectory(
          at: archive, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
        try FileManager.default.setAttributes(
          [.posixPermissions: 0o755], ofItemAtPath: archive.path)
        let cache = RetainedImageCache(directory: archive)
        try cache.retainVerifiedImage(staged)
        XCTAssertNil(cache.source(for: artifact))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: archive.path), [])
      }
    }

    func testRetainedImageRejectsNonPrivateAncestor() async throws {
      try await withFixture { root, _, artifact, staged in
        let parent = root.appendingPathComponent("parent")
        let archive = parent.appendingPathComponent("archive")
        try FileManager.default.createDirectory(
          at: archive, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try FileManager.default.setAttributes([.posixPermissions: 0o770], ofItemAtPath: parent.path)
        let cache = RetainedImageCache(directory: archive)
        try cache.retainVerifiedImage(staged)
        XCTAssertNil(cache.source(for: artifact))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: archive.path), [])
      }
    }
  #endif
}
