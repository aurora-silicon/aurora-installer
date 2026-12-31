#if os(macOS)
  import CryptoKit
  import Darwin
  import Foundation
  import Network
  import RecoveryAccountCore
  import XCTest

  @testable import AuroraAppleInstallerTrustCore

  final class DeferredPayloadHandoffResumeTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_788_000_000)

    func testHandoffCopiesValidPartialResumeFilesAndSkipsUnsafeOrSupersededOnes() async throws {
      let part0 = Data(repeating: 0x10, count: 64 * 1024)
      let part1 = Data(repeating: 0x20, count: 64 * 1024)
      let part2 = Data(repeating: 0x30, count: 64 * 1024)
      let part3 = Data(repeating: 0x40, count: 64 * 1024)
      let part4 = Data(repeating: 0x50, count: 64 * 1024)
      let part5 = Data(repeating: 0x60, count: 64 * 1024)
      let part6 = Data(repeating: 0x70, count: 64 * 1024)
      let chunks = [part0, part1, part2, part3, part4, part5, part6]
      let fixture = try makeFixture(partChunks: chunks)
      defer { try? FileManager.default.removeItem(at: fixture.root) }

      // Part 0: both completed file and stale .resume exist -> completed part wins.
      try writePrivate(
        part0, to: fixture.stagingDirectory.appendingPathComponent("aurora.img.zst.part00"))
      try writeMarkedPartial(
        Data(part0.prefix(8192)),
        to: fixture.stagingDirectory.appendingPathComponent("aurora.img.zst.part00.resume"),
        validator: "\"stale-0\""
      )
      // Part 1: valid partial .resume -> must be copied.
      let part1Prefix = Data(part1.prefix(24 * 1024))
      try writeMarkedPartial(
        part1Prefix,
        to: fixture.stagingDirectory.appendingPathComponent("aurora.img.zst.part01.resume"),
        validator: "\"etag-1\""
      )
      // Part 2: symlink .resume -> must be skipped.
      let symlinkTarget = fixture.root.appendingPathComponent("symlink-partial")
      try writeMarkedPartial(Data(part2.prefix(8192)), to: symlinkTarget, validator: "\"etag-2\"")
      try FileManager.default.createSymbolicLink(
        at: fixture.stagingDirectory.appendingPathComponent("aurora.img.zst.part02.resume"),
        withDestinationURL: symlinkTarget
      )
      // Part 3: empty 0-byte .resume -> must be skipped.
      try writeMarkedPartial(
        Data(),
        to: fixture.stagingDirectory.appendingPathComponent("aurora.img.zst.part03.resume"),
        validator: "\"etag-3\""
      )
      // Part 4: exact-size (not partial) .resume -> must be skipped.
      try writeMarkedPartial(
        part4,
        to: fixture.stagingDirectory.appendingPathComponent("aurora.img.zst.part04.resume"),
        validator: "\"etag-4\""
      )
      // Part 5: unmarked .resume (e.g. legacy plist without partial-v1 xattr) -> must be skipped.
      try writePrivate(
        Data(part5.prefix(8192)),
        to: fixture.stagingDirectory.appendingPathComponent("aurora.img.zst.part05.resume")
      )
      // Part 6: group-writable .resume -> must be skipped.
      try writeMarkedPartial(
        Data(part6.prefix(8192)),
        to: fixture.stagingDirectory.appendingPathComponent("aurora.img.zst.part06.resume"),
        validator: "\"etag-6\"",
        mode: 0o660
      )

      let submitter = ImportingHandoffSubmitter(
        transcript: fixture.executionTranscript, destination: fixture.importDestination)
      let process = ClosedEngineHandoffProcess(
        assets: fixture.assets,
        handoffDirectory: fixture.handoffDirectory,
        submitter: submitter,
        authorization: try machineOwnerAuthorization(),
        restoreImage: fixture.restoreImage,
        recoveryTemplate: nil,
        deferredPayloadStagingDirectory: fixture.stagingDirectory
      )

      _ = try await ClosedEngineProcessAdapter().execute(
        fixture.request,
        approval: fixture.approval,
        authorization: AlwaysGrantAuthorization(),
        process: process
      )

      let recordedCapture = await submitter.captured
      let captured = try XCTUnwrap(recordedCapture)
      let manifest = try XCTUnwrap(
        try JSONSerialization.jsonObject(with: captured.manifestData) as? [String: Any])
      let payloadSource = try XCTUnwrap(manifest["payload_source"] as? [String: Any])
      XCTAssertEqual(payloadSource["staged_parts"] as? [String], ["aurora.img.zst.part00"])
      XCTAssertEqual(
        payloadSource["staged_partials"] as? [String], ["aurora.img.zst.part01.resume"])
      XCTAssertEqual(
        captured.handoffPartsFileNames,
        ["aurora.img.zst.part00", "aurora.img.zst.part01.resume"]
      )

      let staging = captured.imported.packageURL.appendingPathComponent(
        ImportedEngineHandoffPackage.deferredPayloadStagingDirectoryName, isDirectory: true)
      let importedEntries = try FileManager.default.contentsOfDirectory(atPath: staging.path)
        .sorted()
      XCTAssertEqual(importedEntries, ["aurora.img.zst.part00", "aurora.img.zst.part01.resume"])
      XCTAssertEqual(
        try Data(contentsOf: staging.appendingPathComponent("aurora.img.zst.part01.resume")),
        part1Prefix
      )
      XCTAssertEqual(
        try mode(staging.appendingPathComponent("aurora.img.zst.part01.resume")), 0o600)
    }

    func testMultiPartPartialResumeCarriesAcrossHandoffAndResumesWithRangeAndProgress()
      async throws
    {
      let part0 = deterministicBytes(count: 192 * 1024, seed: 11)
      let part1 = deterministicBytes(count: 192 * 1024, seed: 23)
      let part2 = deterministicBytes(count: 192 * 1024, seed: 37)
      let part3 = deterministicBytes(count: 128 * 1024, seed: 53)
      let chunks = [part0, part1, part2, part3]
      let fullPayload = chunks.reduce(Data(), +)

      let fixture = try makeFixture(partChunks: chunks)
      defer { try? FileManager.default.removeItem(at: fixture.root) }

      let prefix0 = 80 * 1024
      let prefix1 = 96 * 1024
      let prefix2 = 64 * 1024
      let carriedTotal = UInt64(prefix0 + prefix1 + prefix2)
      try writeMarkedPartial(
        Data(part0.prefix(prefix0)),
        to: fixture.stagingDirectory.appendingPathComponent("aurora.img.zst.part00.resume"),
        validator: "\"etag-p0\""
      )
      try writeMarkedPartial(
        Data(part1.prefix(prefix1)),
        to: fixture.stagingDirectory.appendingPathComponent("aurora.img.zst.part01.resume"),
        validator: "\"etag-p1\""
      )
      try writeMarkedPartial(
        Data(part2.prefix(prefix2)),
        to: fixture.stagingDirectory.appendingPathComponent("aurora.img.zst.part02.resume"),
        validator: "\"etag-p2\""
      )

      let imported = try await buildAndImport(fixture: fixture)
      let deferred = try XCTUnwrap(imported.deferredPayload)

      let server = try MultiRouteRangeHTTPServer(
        routes: [
          "/aurora.img.zst.part00": part0,
          "/aurora.img.zst.part01": part1,
          "/aurora.img.zst.part02": part2,
          "/aurora.img.zst.part03": part3,
        ],
        etags: [
          "/aurora.img.zst.part00": "\"etag-p0\"",
          "/aurora.img.zst.part01": "\"etag-p1\"",
          "/aurora.img.zst.part02": "\"etag-p2\"",
          "/aurora.img.zst.part03": "\"etag-p3\"",
        ]
      )
      let baseURL = try await server.start()
      defer { server.stop() }

      let recorder = StagingProgressRecorder()
      let stager = NativeDeferredPayloadStager(
        stager: VerifiedArtifactStager(downloader: LocalRedirectDownloader(baseURL: baseURL)),
        retryDelays: []
      )
      try await stager.stage(deferred, in: imported, owner: geteuid()) { event in
        recorder.record(event)
      }

      XCTAssertEqual(try Data(contentsOf: imported.payloadURL), fullPayload)
      XCTAssertEqual(try mode(imported.payloadURL), 0o400)
      let stagingDirectory = imported.packageURL.appendingPathComponent(
        ImportedEngineHandoffPackage.deferredPayloadStagingDirectoryName, isDirectory: true)
      XCTAssertFalse(FileManager.default.fileExists(atPath: stagingDirectory.path))

      // Every carried part must have resumed from its prefetched offset with If-Range.
      for (path, expectedStart, expectedTag) in [
        ("/aurora.img.zst.part00", prefix0, "\"etag-p0\""),
        ("/aurora.img.zst.part01", prefix1, "\"etag-p1\""),
        ("/aurora.img.zst.part02", prefix2, "\"etag-p2\""),
      ] {
        let requests = server.requests(forPath: path)
        XCTAssertEqual(requests.count, 1, "Expected single resumed request for \(path)")
        let head = try XCTUnwrap(requests.first)
        XCTAssertTrue(
          head.lowercased().contains("range: bytes=\(expectedStart)-"),
          "Missing expected Range header for \(path): \(head)"
        )
        XCTAssertTrue(
          head.contains("If-Range: \(expectedTag)")
            || head.lowercased().contains("if-range: \(expectedTag.lowercased())"),
          "Missing expected If-Range header for \(path): \(head)"
        )
      }
      // Part 3 had no partial -> fetched from byte 0 without Range.
      let part3Requests = server.requests(forPath: "/aurora.img.zst.part03")
      XCTAssertEqual(part3Requests.count, 1)
      XCTAssertFalse(try XCTUnwrap(part3Requests.first).lowercased().contains("range: bytes="))

      // Progress must start at the carried-over total rather than 0 and remain monotonic.
      let events = recorder.events
      let firstDownloading = try XCTUnwrap(events.first { $0.phase == .downloading })
      XCTAssertGreaterThanOrEqual(firstDownloading.bytesCompleted, carriedTotal)
      XCTAssertEqual(events.last?.phase, .verified)
      XCTAssertEqual(events.last?.bytesCompleted, UInt64(fullPayload.count))
      XCTAssertEqual(events.map(\.bytesCompleted), events.map(\.bytesCompleted).sorted())
    }

    func testShortContinuationStartsAfreshOnceAndSucceeds() async throws {
      let payload = deterministicBytes(count: 64 * 1024, seed: 51)
      let prefixSize = 24 * 1024
      let fixture = try makeFixture(partChunks: [], singlePayload: payload)
      defer { try? FileManager.default.removeItem(at: fixture.root) }

      try writeMarkedPartial(
        Data(payload.prefix(prefixSize)),
        to: fixture.stagingDirectory.appendingPathComponent("aurora.img.zst.resume"),
        validator: "-"
      )

      let imported = try await buildAndImport(fixture: fixture)
      let deferred = try XCTUnwrap(imported.deferredPayload)

      let server = try MultiRouteRangeHTTPServer(
        routes: ["/aurora.img.zst": payload],
        responseOverride: { path, _, attempt in
          guard path == "/aurora.img.zst", attempt == 0 else { return nil }
          let shortBody = Data(payload[prefixSize..<(prefixSize + 4096)])
          let header =
            "HTTP/1.1 206 Partial Content\r\n"
            + "Content-Range: bytes \(prefixSize)-\(payload.count - 1)/\(payload.count)\r\n"
            + "Content-Length: \(shortBody.count)\r\n"
            + "Accept-Ranges: bytes\r\nConnection: close\r\n\r\n"
          return Data(header.utf8) + shortBody
        }
      )
      let baseURL = try await server.start()
      defer { server.stop() }

      let stager = NativeDeferredPayloadStager(
        stager: VerifiedArtifactStager(downloader: LocalRedirectDownloader(baseURL: baseURL)),
        retryDelays: []
      )
      try await stager.stage(deferred, in: imported, owner: geteuid(), onProgress: nil)

      XCTAssertEqual(try Data(contentsOf: imported.payloadURL), payload)
      let requests = server.requests(forPath: "/aurora.img.zst")
      XCTAssertEqual(requests.count, 2)
      XCTAssertTrue(requests[0].lowercased().contains("range: bytes=\(prefixSize)-"))
      XCTAssertFalse(requests[1].lowercased().contains("range: bytes="))
    }

    func testTwiceShortContinuationFailsClosedAndFreshShortNeverRetries() async throws {
      let payload = deterministicBytes(count: 64 * 1024, seed: 53)
      let prefixSize = 16 * 1024
      let shortFull = Data(payload.prefix(32 * 1024))

      // 1. Carried partial: short 206 -> deletes .resume -> one fresh GET -> still short -> fails closed (2 requests).
      let carriedFixture = try makeFixture(partChunks: [], singlePayload: payload)
      defer { try? FileManager.default.removeItem(at: carriedFixture.root) }
      try writeMarkedPartial(
        Data(payload.prefix(prefixSize)),
        to: carriedFixture.stagingDirectory.appendingPathComponent("aurora.img.zst.resume"),
        validator: "-"
      )
      let importedCarried = try await buildAndImport(fixture: carriedFixture)
      let deferredCarried = try XCTUnwrap(importedCarried.deferredPayload)

      let server = try MultiRouteRangeHTTPServer(
        routes: ["/aurora.img.zst": payload],
        responseOverride: { path, head, _ in
          guard path == "/aurora.img.zst" else { return nil }
          if head.lowercased().contains("range: bytes=") {
            let shortBody = Data(payload[prefixSize..<(prefixSize + 4096)])
            let header =
              "HTTP/1.1 206 Partial Content\r\n"
              + "Content-Range: bytes \(prefixSize)-\(payload.count - 1)/\(payload.count)\r\n"
              + "Content-Length: \(shortBody.count)\r\n"
              + "Accept-Ranges: bytes\r\nConnection: close\r\n\r\n"
            return Data(header.utf8) + shortBody
          }
          let header =
            "HTTP/1.1 200 OK\r\nContent-Length: \(shortFull.count)\r\nConnection: close\r\n\r\n"
          return Data(header.utf8) + shortFull
        }
      )
      let baseURL = try await server.start()
      defer { server.stop() }

      let stager = NativeDeferredPayloadStager(
        stager: VerifiedArtifactStager(downloader: LocalRedirectDownloader(baseURL: baseURL)),
        retryDelays: []
      )
      do {
        try await stager.stage(
          deferredCarried, in: importedCarried, owner: geteuid(), onProgress: nil)
        XCTFail("Expected twice-short download to fail closed")
      } catch let error as ArtifactStageError {
        guard case .sizeMismatch = error else {
          return XCTFail("Expected sizeMismatch, got \(error)")
        }
      }
      let carriedRequests = server.requests(forPath: "/aurora.img.zst")
      XCTAssertEqual(carriedRequests.count, 2)
      XCTAssertTrue(carriedRequests[0].lowercased().contains("range: bytes=\(prefixSize)-"))
      XCTAssertFalse(carriedRequests[1].lowercased().contains("range: bytes="))

      // 2. Fresh download (no .resume): wrong size stays an error on the very first attempt (1 request).
      let freshFixture = try makeFixture(partChunks: [], singlePayload: payload)
      defer { try? FileManager.default.removeItem(at: freshFixture.root) }
      let importedFresh = try await buildAndImport(fixture: freshFixture)
      let deferredFresh = try XCTUnwrap(importedFresh.deferredPayload)
      let beforeCount = server.requests(forPath: "/aurora.img.zst").count
      do {
        try await stager.stage(deferredFresh, in: importedFresh, owner: geteuid(), onProgress: nil)
        XCTFail("Expected fresh short download to fail closed")
      } catch let error as ArtifactStageError {
        guard case .sizeMismatch = error else {
          return XCTFail("Expected sizeMismatch, got \(error)")
        }
      }
      XCTAssertEqual(server.requests(forPath: "/aurora.img.zst").count - beforeCount, 1)
    }

    func testInterruptedDownloadShortContinuationAndFreshRetryKeepsWrongChecksumAsError()
      async throws
    {
      let payload = deterministicBytes(count: 64 * 1024, seed: 59)
      let cutAt = 24 * 1024
      let wrongChecksumBody = Data(repeating: 0xEE, count: payload.count)
      let fixture = try makeFixture(partChunks: [], singlePayload: payload)
      defer { try? FileManager.default.removeItem(at: fixture.root) }

      let imported = try await buildAndImport(fixture: fixture)
      let deferred = try XCTUnwrap(imported.deferredPayload)

      // Attempt 0: fresh GET interrupted mid-stream without error (saves .resume).
      // Attempt 1: Range continuation returns a too-short 206 (discards .resume, restarts once from 0).
      // Attempt 2: fresh GET returns full-size wrong-checksum bytes -> must fail closed, no Attempt 3.
      let server = try MultiRouteRangeHTTPServer(
        routes: ["/aurora.img.zst": payload],
        responseOverride: { path, _, attempt in
          guard path == "/aurora.img.zst" else { return nil }
          switch attempt {
          case 0:
            let header =
              "HTTP/1.1 200 OK\r\nAccept-Ranges: bytes\r\nConnection: close\r\n\r\n"
            return Data(header.utf8) + Data(payload.prefix(cutAt))
          case 1:
            let shortBody = Data(payload[cutAt..<(cutAt + 4096)])
            let header =
              "HTTP/1.1 206 Partial Content\r\n"
              + "Content-Range: bytes \(cutAt)-\(payload.count - 1)/\(payload.count)\r\n"
              + "Content-Length: \(shortBody.count)\r\n"
              + "Accept-Ranges: bytes\r\nConnection: close\r\n\r\n"
            return Data(header.utf8) + shortBody
          default:
            let header =
              "HTTP/1.1 200 OK\r\nContent-Length: \(wrongChecksumBody.count)\r\nConnection: close\r\n\r\n"
            return Data(header.utf8) + wrongChecksumBody
          }
        }
      )
      let baseURL = try await server.start()
      defer { server.stop() }

      let stager = NativeDeferredPayloadStager(
        stager: VerifiedArtifactStager(downloader: LocalRedirectDownloader(baseURL: baseURL)),
        retryDelays: []
      )
      do {
        try await stager.stage(deferred, in: imported, owner: geteuid(), onProgress: nil)
        XCTFail("Expected wrong checksum after single fresh retry to fail closed")
      } catch let error as ArtifactStageError {
        guard case .digestMismatch = error else {
          return XCTFail("Expected digestMismatch, got \(error)")
        }
      }

      XCTAssertFalse(FileManager.default.fileExists(atPath: imported.payloadURL.path))
      let requests = server.requests(forPath: "/aurora.img.zst")
      XCTAssertEqual(requests.count, 3)
      XCTAssertFalse(requests[0].lowercased().contains("range: bytes="))
      XCTAssertTrue(requests[1].lowercased().contains("range: bytes=\(cutAt)-"))
      XCTAssertFalse(requests[2].lowercased().contains("range: bytes="))
    }

    func testBrokenResumeNotDeletedAndCancellationPreventFreshRetry() async throws {
      let payload = deterministicBytes(count: 32 * 1024, seed: 61)
      let root = FileManager.default.temporaryDirectory.appendingPathComponent(
        "aurora-resume-model-\(UUID().uuidString.lowercased())",
        isDirectory: true
      )
      try FileManager.default.createDirectory(
        at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
      defer {
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)
        try? FileManager.default.removeItem(at: root)
      }

      let artifact = try PinnedInstallerArtifact(
        role: "payload",
        sourceURL: URL(string: "https://downloads.example.com/aurora.img.zst")!,
        fileName: "aurora.img.zst",
        expectedDigest: digest(payload),
        expectedSizeBytes: UInt64(payload.count)
      )
      let resumeURL = root.appendingPathComponent("aurora.img.zst.resume")
      try writeMarkedPartial(Data(payload.prefix(8 * 1024)), to: resumeURL, validator: "-")

      // 1. If the broken .resume file cannot be deleted, stager must NOT retry with it.
      let lockDir = root
      let lockedDownloader = ModelShortResumeDownloader {
        try FileManager.default.setAttributes(
          [.posixPermissions: 0o500], ofItemAtPath: lockDir.path)
        throw ArtifactStageError.sizeMismatch(
          expected: UInt64(payload.count), actual: UInt64(8 * 1024))
      }
      let lockedStager = VerifiedArtifactStager(downloader: lockedDownloader)
      do {
        _ = try await lockedStager.stage(artifact, in: root)
        XCTFail("Expected sizeMismatch when broken resume cannot be deleted")
      } catch let error as ArtifactStageError {
        guard case .sizeMismatch = error else {
          return XCTFail("Expected sizeMismatch, got \(error)")
        }
      }
      try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)
      XCTAssertEqual(lockedDownloader.calls, 1)
      XCTAssertTrue(FileManager.default.fileExists(atPath: resumeURL.path))

      // 2. If the task is cancelled when the short continuation fails, no fresh retry runs.
      let cancelDownloader = ModelShortResumeDownloader {
        withUnsafeCurrentTask { $0?.cancel() }
        throw ArtifactStageError.sizeMismatch(
          expected: UInt64(payload.count), actual: UInt64(8 * 1024))
      }
      let cancelStager = VerifiedArtifactStager(downloader: cancelDownloader)
      let running = Task {
        try await cancelStager.stage(artifact, in: root)
      }
      do {
        _ = try await running.value
        XCTFail("Expected CancellationError")
      } catch is CancellationError {
        // Expected.
      }
      XCTAssertEqual(cancelDownloader.calls, 1)
    }

    func testCorruptCarriedPartialFailsVerificationAndCleanlyRedownloadsFromByteZero()
      async throws
    {
      let part0 = deterministicBytes(count: 128 * 1024, seed: 3)
      let part1 = deterministicBytes(count: 128 * 1024, seed: 7)
      let fullPayload = part0 + part1
      let fixture = try makeFixture(partChunks: [part0, part1])
      defer { try? FileManager.default.removeItem(at: fixture.root) }

      let corruptPrefix = Data(repeating: 0xAA, count: 48 * 1024)
      try writeMarkedPartial(
        Data(part0.prefix(32 * 1024)),
        to: fixture.stagingDirectory.appendingPathComponent("aurora.img.zst.part00.resume"),
        validator: "-"
      )
      try writeMarkedPartial(
        corruptPrefix,
        to: fixture.stagingDirectory.appendingPathComponent("aurora.img.zst.part01.resume"),
        validator: "-"
      )

      let imported = try await buildAndImport(fixture: fixture)
      let deferred = try XCTUnwrap(imported.deferredPayload)

      let server = try MultiRouteRangeHTTPServer(
        routes: [
          "/aurora.img.zst.part00": part0,
          "/aurora.img.zst.part01": part1,
        ]
      )
      let baseURL = try await server.start()
      defer { server.stop() }

      let stager = NativeDeferredPayloadStager(
        stager: VerifiedArtifactStager(downloader: LocalRedirectDownloader(baseURL: baseURL)),
        retryDelays: []
      )
      try await stager.stage(deferred, in: imported, owner: geteuid(), onProgress: nil)

      XCTAssertEqual(try Data(contentsOf: imported.payloadURL), fullPayload)
      // Part 0 succeeded in 1 resumed request; part 1 resumed once, failed SHA-256,
      // discarded the corrupt partial, and succeeded on its fresh retry from byte 0.
      XCTAssertEqual(server.requests(forPath: "/aurora.img.zst.part00").count, 1)
      let part1Requests = server.requests(forPath: "/aurora.img.zst.part01")
      XCTAssertEqual(part1Requests.count, 2)
      XCTAssertTrue(part1Requests[0].lowercased().contains("range: bytes=\(corruptPrefix.count)-"))
      XCTAssertFalse(part1Requests[1].lowercased().contains("range: bytes="))
    }

    func testCorruptServerStillFailsClosedAfterSingleFreshRetry() async throws {
      let part0 = deterministicBytes(count: 64 * 1024, seed: 5)
      let part1 = deterministicBytes(count: 64 * 1024, seed: 9)
      let fixture = try makeFixture(partChunks: [part0, part1])
      defer { try? FileManager.default.removeItem(at: fixture.root) }

      try writeMarkedPartial(
        Data(part1.prefix(16 * 1024)),
        to: fixture.stagingDirectory.appendingPathComponent("aurora.img.zst.part01.resume"),
        validator: "-"
      )

      let imported = try await buildAndImport(fixture: fixture)
      let deferred = try XCTUnwrap(imported.deferredPayload)

      let tamperedPart1 = Data(repeating: 0xFF, count: part1.count)
      let server = try MultiRouteRangeHTTPServer(
        routes: [
          "/aurora.img.zst.part00": part0,
          "/aurora.img.zst.part01": tamperedPart1,
        ]
      )
      let baseURL = try await server.start()
      defer { server.stop() }

      let stager = NativeDeferredPayloadStager(
        stager: VerifiedArtifactStager(downloader: LocalRedirectDownloader(baseURL: baseURL)),
        retryDelays: []
      )
      do {
        try await stager.stage(deferred, in: imported, owner: geteuid(), onProgress: nil)
        XCTFail("Expected digest mismatch to fail closed")
      } catch let error as ArtifactStageError {
        guard case .digestMismatch = error else {
          return XCTFail("Expected digestMismatch, got \(error)")
        }
      }

      XCTAssertFalse(FileManager.default.fileExists(atPath: imported.payloadURL.path))
      let part1Requests = server.requests(forPath: "/aurora.img.zst.part01")
      XCTAssertEqual(part1Requests.count, 2)
      XCTAssertTrue(part1Requests[0].lowercased().contains("range: bytes="))
      XCTAssertFalse(part1Requests[1].lowercased().contains("range: bytes="))
    }

    func testServer416OnCarriedPartialDiscardsResumeAndDownloadsFresh() async throws {
      let part0 = deterministicBytes(count: 64 * 1024, seed: 13)
      let part1 = deterministicBytes(count: 64 * 1024, seed: 17)
      let fullPayload = part0 + part1
      let fixture = try makeFixture(partChunks: [part0, part1])
      defer { try? FileManager.default.removeItem(at: fixture.root) }

      try writeMarkedPartial(
        Data(part0.prefix(20 * 1024)),
        to: fixture.stagingDirectory.appendingPathComponent("aurora.img.zst.part00.resume"),
        validator: "-"
      )

      let imported = try await buildAndImport(fixture: fixture)
      let deferred = try XCTUnwrap(imported.deferredPayload)

      let server = try MultiRouteRangeHTTPServer(
        routes: [
          "/aurora.img.zst.part00": part0,
          "/aurora.img.zst.part01": part1,
        ],
        rejectRangeWith416: ["/aurora.img.zst.part00"]
      )
      let baseURL = try await server.start()
      defer { server.stop() }

      let stager = NativeDeferredPayloadStager(
        stager: VerifiedArtifactStager(downloader: LocalRedirectDownloader(baseURL: baseURL)),
        retryDelays: []
      )
      try await stager.stage(deferred, in: imported, owner: geteuid(), onProgress: nil)

      XCTAssertEqual(try Data(contentsOf: imported.payloadURL), fullPayload)
      let part0Requests = server.requests(forPath: "/aurora.img.zst.part00")
      XCTAssertEqual(part0Requests.count, 2)
      XCTAssertTrue(part0Requests[0].lowercased().contains("range: bytes="))
      XCTAssertFalse(part0Requests[1].lowercased().contains("range: bytes="))
    }

    func testSingleFilePartialResumeCarriesAcrossHandoffAndResumesWithRangeAndProgress()
      async throws
    {
      let payload = deterministicBytes(count: 256 * 1024, seed: 41)
      let prefixSize = 96 * 1024
      let fixture = try makeFixture(partChunks: [], singlePayload: payload)
      defer { try? FileManager.default.removeItem(at: fixture.root) }

      try writeMarkedPartial(
        Data(payload.prefix(prefixSize)),
        to: fixture.stagingDirectory.appendingPathComponent("aurora.img.zst.resume"),
        validator: "\"etag-single\""
      )

      let imported = try await buildAndImport(fixture: fixture)
      let deferred = try XCTUnwrap(imported.deferredPayload)
      XCTAssertTrue(deferred.parts.isEmpty)

      let server = try MultiRouteRangeHTTPServer(
        routes: ["/aurora.img.zst": payload],
        etags: ["/aurora.img.zst": "\"etag-single\""]
      )
      let baseURL = try await server.start()
      defer { server.stop() }

      let recorder = StagingProgressRecorder()
      let stager = NativeDeferredPayloadStager(
        stager: VerifiedArtifactStager(downloader: LocalRedirectDownloader(baseURL: baseURL)),
        retryDelays: []
      )
      try await stager.stage(deferred, in: imported, owner: geteuid()) { event in
        recorder.record(event)
      }

      XCTAssertEqual(try Data(contentsOf: imported.payloadURL), payload)
      let requests = server.requests(forPath: "/aurora.img.zst")
      XCTAssertEqual(requests.count, 1)
      let head = try XCTUnwrap(requests.first)
      XCTAssertTrue(head.lowercased().contains("range: bytes=\(prefixSize)-"), head)
      let firstDownloading = try XCTUnwrap(recorder.events.first { $0.phase == .downloading })
      XCTAssertGreaterThanOrEqual(firstDownloading.bytesCompleted, UInt64(prefixSize))
      XCTAssertEqual(recorder.events.last?.phase, .verified)
    }

    private func buildAndImport(fixture: DeferredHandoffFixture) async throws
      -> ImportedEngineHandoffPackage
    {
      let submitter = ImportingHandoffSubmitter(
        transcript: fixture.executionTranscript, destination: fixture.importDestination)
      let process = ClosedEngineHandoffProcess(
        assets: fixture.assets,
        handoffDirectory: fixture.handoffDirectory,
        submitter: submitter,
        authorization: try machineOwnerAuthorization(),
        restoreImage: fixture.restoreImage,
        recoveryTemplate: nil,
        deferredPayloadStagingDirectory: fixture.stagingDirectory
      )
      _ = try await ClosedEngineProcessAdapter().execute(
        fixture.request,
        approval: fixture.approval,
        authorization: AlwaysGrantAuthorization(),
        process: process
      )
      let recordedCapture = await submitter.captured
      return try XCTUnwrap(recordedCapture?.imported)
    }

    private func makeFixture(
      partChunks: [Data],
      singlePayload: Data? = nil
    ) throws -> DeferredHandoffFixture {
      let root = FileManager.default.temporaryDirectory.appendingPathComponent(
        "aurora-deferred-resume-\(UUID().uuidString.lowercased())",
        isDirectory: true
      )
      let handoffDirectory = root.appendingPathComponent("handoffs", isDirectory: true)
      let stagingDirectory = root.appendingPathComponent("prefetch-work", isDirectory: true)
      let importDestination = root.appendingPathComponent("helper-imports", isDirectory: true)
      for dir in [root, handoffDirectory, stagingDirectory, importDestination] {
        try FileManager.default.createDirectory(
          at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
      }

      let metadata = Data("metadata".utf8)
      let payload = singlePayload ?? partChunks.reduce(Data(), +)
      let restoreImageBytes = Data("signed decoder".utf8)
      let restoreImage = root.appendingPathComponent("Helpers/\(RestoreImageHelper.fileName)")
      try FileManager.default.createDirectory(
        at: restoreImage.deletingLastPathComponent(), withIntermediateDirectories: false)
      try restoreImageBytes.write(to: restoreImage)
      try FileManager.default.setAttributes(
        [.posixPermissions: 0o755], ofItemAtPath: restoreImage.path)

      let metadataArtifact = try PinnedInstallerArtifact(
        role: "metadata",
        sourceURL: URL(string: "https://downloads.example.com/installer-data.json")!,
        fileName: "installer-data.json",
        expectedDigest: digest(metadata),
        expectedSizeBytes: UInt64(metadata.count)
      )
      let pinnedParts = try partChunks.enumerated().map { index, chunk -> PinnedArtifactPart in
        let partName = String(format: "aurora.img.zst.part%02d", index)
        return try PinnedArtifactPart(
          sourceURL: URL(string: "https://downloads.example.com/\(partName)")!,
          fileName: partName,
          expectedDigest: digest(chunk),
          expectedSizeBytes: UInt64(chunk.count)
        )
      }
      let payloadArtifact = try PinnedInstallerArtifact(
        role: "payload",
        sourceURL: URL(string: "https://downloads.example.com/aurora.img.zst")!,
        fileName: "aurora.img.zst",
        expectedDigest: digest(payload),
        expectedSizeBytes: UInt64(payload.count),
        parts: pinnedParts
      )

      let metadataURL = root.appendingPathComponent(metadataArtifact.fileName)
      let payloadURL = root.appendingPathComponent(payloadArtifact.fileName)
      try writePrivate(metadata, to: metadataURL)
      // Canonical payload file intentionally absent so handoff defers payload staging.

      let record = PinnedInstallerRecord(
        deviceIdentifier: "apple,j314s",
        asahiInstallerTag: "v0.9.0",
        asahiInstallerRevision: String(repeating: "a", count: 40),
        asahiInstallerDataRevision: String(repeating: "b", count: 40),
        downstreamRevision: String(repeating: "c", count: 40),
        engineVersion: NativeExecutionIdentity.version,
        engineDigest: NativeExecutionIdentity.digest,
        metadataDigest: metadataArtifact.expectedDigest,
        payloadDigest: payloadArtifact.expectedDigest,
        evidenceRevision: "evidence-deferred-resume",
        delivery: PinnedInstallerDelivery(metadata: metadataArtifact, payload: payloadArtifact)
      )
      let catalog = catalogPayload(
        record: record, metadata: metadataArtifact, payload: payloadArtifact)
      let privateKey = Curve25519.Signing.PrivateKey()
      let signature = try privateKey.signature(for: catalog)
      let publicKey = privateKey.publicKey.rawRepresentation
      let trustRoot = try AppOwnedTrustRoot(
        rawRepresentation: publicKey, expectedFingerprint: digest(publicKey))
      let catalogIdentity = try AcceptedCatalogIdentity(
        sequence: 40, payloadDigest: digest(catalog))

      let transcript = buildTranscript(
        metadataDigest: record.metadataDigest, payloadDigest: record.payloadDigest)
      let request = ClosedEngineCandidateRequest(
        planningTranscript: transcript.planning,
        catalogPayload: catalog,
        catalogSignature: signature,
        trustRoot: trustRoot,
        validationTime: now
      )
      let identity = try ClosedEngineProcessAdapter().candidateIdentity(for: request)
      let assets = PreparedInstallerAssets(
        catalogIdentity: catalogIdentity,
        installer: record,
        metadata: StagedInstallerArtifact(
          artifact: metadataArtifact, fileURL: metadataURL, reusedExistingFile: false),
        payload: StagedInstallerArtifact(
          artifact: payloadArtifact, fileURL: payloadURL, reusedExistingFile: false)
      )

      return DeferredHandoffFixture(
        root: root,
        handoffDirectory: handoffDirectory,
        stagingDirectory: stagingDirectory,
        importDestination: importDestination,
        request: request,
        approval: CandidateBoundPlanApproval(
          identity: identity, approvedBindingDigest: identity.bindingDigest),
        assets: assets,
        executionTranscript: transcript.execution,
        restoreImage: restoreImage
      )
    }

    private func catalogPayload(
      record: PinnedInstallerRecord,
      metadata: PinnedInstallerArtifact,
      payload: PinnedInstallerArtifact
    ) -> Data {
      let issued = ISO8601DateFormatter().string(from: now.addingTimeInterval(-3_600))
      let expires = ISO8601DateFormatter().string(from: now.addingTimeInterval(86_400))
      let partsJSON: String
      if payload.parts.isEmpty {
        partsJSON = ""
      } else {
        let entries = payload.parts.map { part in
          """
          {"sourceURL":"\(part.sourceURL.absoluteString)","fileName":"\(part.fileName)","sizeBytes":\(part.expectedSizeBytes),"sha256":"\(part.expectedDigest)"}
          """
        }.joined(separator: ",")
        partsJSON = ",\"parts\":[\(entries)]"
      }
      return Data(
        """
        {"schemaVersion":5,"sequence":40,"issuedAt":"\(issued)","expiresAt":"\(expires)","models":[{"deviceIdentifier":"\(record.deviceIdentifier)","status":"enabled","asahiInstallerTag":"\(record.asahiInstallerTag)","asahiInstallerRevision":"\(record.asahiInstallerRevision)","asahiInstallerDataRevision":"\(record.asahiInstallerDataRevision)","downstreamRevision":"\(record.downstreamRevision)","metadataDigest":"\(record.metadataDigest)","payloadDigest":"\(record.payloadDigest)","evidenceRevision":"\(record.evidenceRevision)","metadataArtifact":{"sourceURL":"\(metadata.sourceURL.absoluteString)","fileName":"\(metadata.fileName)","sizeBytes":\(metadata.expectedSizeBytes)},"payloadArtifact":{"sourceURL":"\(payload.sourceURL.absoluteString)","fileName":"\(payload.fileName)","sizeBytes":\(payload.expectedSizeBytes)\(partsJSON)}}]}
        """.utf8
      )
    }

    private func buildTranscript(
      metadataDigest: String, payloadDigest: String
    ) -> (planning: Data, execution: Data) {
      let layoutDigest = lengthPrefixedDigest(
        ["disk0", "free", "disk0s3", "2000", "1000"], prefix: "sha256:")
      let humanSteps = ["enterOneTrueRecovery", "authenticateMachineOwner"]
      let planDigest = lengthPrefixedDigest(
        [
          "apple,j314s", "disk0", layoutDigest, "free", "disk0s3",
          "2000", "1000", NativeExecutionIdentity.version, NativeExecutionIdentity.digest,
          metadataDigest, payloadDigest, humanSteps.joined(separator: ","),
        ],
        prefix: ""
      )
      let records = [
        #"{"schema_version":1,"sequence":1,"type":"inspection","payload":{"device_identifier":"apple,j314s","support":"supported"}}"#,
        #"{"schema_version":1,"sequence":2,"type":"inventory","payload":{"layout_digest":"\#(layoutDigest)","system_store_identifier":"disk0","candidates":[{"kind":"free","source_identifier":"disk0s3","offset_bytes":2000,"length_bytes":1000,"minimum_install_bytes":100,"minimum_container_bytes":0}]}}"#,
        #"{"schema_version":1,"sequence":3,"type":"plan","payload":{"plan_digest":"\#(planDigest)","device_identifier":"apple,j314s","store_identifier":"disk0","layout_digest":"\#(layoutDigest)","candidate_kind":"free","source_identifier":"disk0s3","offset_bytes":2000,"length_bytes":1000,"engine_version":"\#(NativeExecutionIdentity.version)","engine_digest":"\#(NativeExecutionIdentity.digest)","metadata_digest":"\#(metadataDigest)","payload_digest":"\#(payloadDigest)","required_human_steps":["enterOneTrueRecovery","authenticateMachineOwner"]}}"#,
      ]
      let planning = Data((records.joined(separator: "\n") + "\n").utf8)
      let completion =
        #"{"schema_version":1,"sequence":4,"type":"completion","payload":{"plan_digest":"\#(planDigest)","outcome":"awaiting_recovery"}}"#
      let execution = Data((records.joined(separator: "\n") + "\n" + completion + "\n").utf8)
      return (planning, execution)
    }

    private func writePrivate(_ data: Data, to url: URL) throws {
      try data.write(to: url, options: .withoutOverwriting)
      try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    private func writeMarkedPartial(
      _ data: Data, to url: URL, validator: String, mode: mode_t = 0o600
    ) throws {
      try data.write(to: url, options: .withoutOverwriting)
      let fd = Darwin.open(url.path, O_RDWR | O_NOFOLLOW | O_CLOEXEC)
      XCTAssertGreaterThanOrEqual(fd, 0)
      defer { if fd >= 0 { Darwin.close(fd) } }
      ProgressReportingArtifactDownloader.setPartialValidator(validator, on: fd)
      XCTAssertEqual(fchmod(fd, mode), 0)
    }

    private func mode(_ url: URL) throws -> mode_t {
      var status = stat()
      guard lstat(url.path, &status) == 0 else {
        throw CocoaError(.fileReadUnknown)
      }
      return status.st_mode & 0o777
    }

    private func deterministicBytes(count: Int, seed: UInt8) -> Data {
      Data(
        (0..<count).map { index in
          UInt8(truncatingIfNeeded: index &* Int(seed) &+ (index >> 8) &+ Int(seed))
        })
    }

    private func digest(_ data: Data) -> String {
      "sha256:" + SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func lengthPrefixedDigest(_ fields: [String], prefix: String) -> String {
      let canonical = fields.map { "\($0.utf8.count):\($0)" }.joined(separator: "|")
      return prefix
        + SHA256.hash(data: Data(canonical.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private func machineOwnerAuthorization() throws -> MachineOwnerAuthorization {
      try MachineOwnerAuthorization(username: "mina", password: Data("owner-password".utf8))
    }
  }

  private struct DeferredHandoffFixture {
    let root: URL
    let handoffDirectory: URL
    let stagingDirectory: URL
    let importDestination: URL
    let request: ClosedEngineCandidateRequest
    let approval: CandidateBoundPlanApproval
    let assets: PreparedInstallerAssets
    let executionTranscript: Data
    let restoreImage: URL
  }

  private struct AlwaysGrantAuthorization: EngineExecutionAuthorizing {
    func decision(for invocation: ClosedEngineInvocation) async -> EngineAuthorizationDecision {
      .granted
    }
  }

  private struct CapturedImport: Sendable {
    let manifestData: Data
    let handoffPartsFileNames: [String]
    let imported: ImportedEngineHandoffPackage
  }

  private actor ImportingHandoffSubmitter: EngineHandoffSubmitting {
    private let transcript: Data
    private let destination: URL
    private(set) var captured: CapturedImport?

    init(transcript: Data, destination: URL) {
      self.transcript = transcript
      self.destination = destination
    }

    func submit(
      _ handoff: PreparedEngineHandoff,
      authorization: MachineOwnerAuthorization,
      operation: EngineHandoffOperation
    ) async throws -> Data {
      let manifestData = try Data(contentsOf: handoff.manifestURL)
      let partsDirectory = handoff.packageURL.appendingPathComponent("parts", isDirectory: true)
      let partsFileNames =
        (try? FileManager.default.contentsOfDirectory(atPath: partsDirectory.path).sorted()) ?? []
      let fd = Darwin.open(
        handoff.packageURL.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
      guard fd >= 0 else {
        throw CocoaError(.fileReadUnknown)
      }
      let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
      let imported = try EngineHandoffPackageImporter().prepare(from: handle, in: destination)
      captured = CapturedImport(
        manifestData: manifestData,
        handoffPartsFileNames: partsFileNames,
        imported: imported
      )
      return transcript
    }
  }

  private struct LocalRedirectDownloader: ArtifactDownloading {
    let baseURL: URL
    private let downloader = ProgressReportingArtifactDownloader()

    func download(from sourceURL: URL) async throws -> URL {
      try await downloader.download(from: redirected(sourceURL))
    }

    func download(
      from sourceURL: URL,
      expectedSizeBytes: UInt64,
      onBytes: ArtifactByteProgressHandler?
    ) async throws -> URL {
      try await downloader.download(
        from: redirected(sourceURL), expectedSizeBytes: expectedSizeBytes, onBytes: onBytes)
    }

    func download(
      from sourceURL: URL,
      expectedSizeBytes: UInt64,
      resumeData: URL,
      onBytes: ArtifactByteProgressHandler?
    ) async throws -> URL {
      try await downloader.download(
        from: redirected(sourceURL),
        expectedSizeBytes: expectedSizeBytes,
        resumeData: resumeData,
        onBytes: onBytes
      )
    }

    func downloadVerifiedStream(
      from sourceURL: URL,
      expectedSizeBytes: UInt64,
      resumeData: URL,
      onBytes: ArtifactByteProgressHandler?
    ) async throws -> DownloadedArtifact {
      try await downloader.downloadVerifiedStream(
        from: redirected(sourceURL),
        expectedSizeBytes: expectedSizeBytes,
        resumeData: resumeData,
        onBytes: onBytes
      )
    }

    private func redirected(_ url: URL) -> URL {
      baseURL.appendingPathComponent(url.lastPathComponent)
    }
  }

  private final class ModelShortResumeDownloader: ArtifactDownloading, @unchecked Sendable {
    private let lock = NSLock()
    private var _calls = 0
    private let action: @Sendable () throws -> DownloadedArtifact

    var calls: Int { lock.withLock { _calls } }

    init(action: @escaping @Sendable () throws -> DownloadedArtifact) {
      self.action = action
    }

    func download(from sourceURL: URL) async throws -> URL {
      throw URLError(.cannotOpenFile)
    }

    func download(
      from sourceURL: URL, expectedSizeBytes: UInt64, onBytes: ArtifactByteProgressHandler?
    ) async throws -> URL {
      throw URLError(.cannotOpenFile)
    }

    func downloadVerifiedStream(
      from sourceURL: URL,
      expectedSizeBytes: UInt64,
      resumeData: URL,
      onBytes: ArtifactByteProgressHandler?
    ) async throws -> DownloadedArtifact {
      lock.withLock { _calls += 1 }
      return try action()
    }
  }

  private final class MultiRouteRangeHTTPServer: @unchecked Sendable {
    private let listener: NWListener
    private let routes: [String: Data]
    private let etags: [String: String]
    private let rejectRangeWith416: Set<String>
    private let responseOverride: (@Sendable (String, String, Int) -> Data?)?
    private let lock = NSLock()
    private var connections: [NWConnection] = []
    private var receivedByPath: [String: [String]] = [:]
    private var startContinuation: CheckedContinuation<URL, any Error>?

    init(
      routes: [String: Data],
      etags: [String: String] = [:],
      rejectRangeWith416: Set<String> = [],
      responseOverride: (@Sendable (String, String, Int) -> Data?)? = nil
    ) throws {
      listener = try NWListener(using: .tcp, on: .any)
      self.routes = routes
      self.etags = etags
      self.rejectRangeWith416 = rejectRangeWith416
      self.responseOverride = responseOverride
    }

    func start() async throws -> URL {
      try await withCheckedThrowingContinuation { continuation in
        lock.withLock { startContinuation = continuation }
        listener.stateUpdateHandler = { [weak self] state in
          guard let self else { return }
          switch state {
          case .ready:
            guard let port = self.listener.port else { return }
            self.resumeStart(.success(URL(string: "http://127.0.0.1:\(port.rawValue)")!))
          case .failed(let error):
            self.resumeStart(.failure(error))
          default:
            break
          }
        }
        listener.newConnectionHandler = { [weak self] connection in
          guard let self else { return }
          self.lock.withLock { self.connections.append(connection) }
          connection.start(queue: .global())
          self.readRequest(connection, buffered: Data())
        }
        listener.start(queue: .global())
      }
    }

    private func readRequest(_ connection: NWConnection, buffered: Data) {
      connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) {
        [weak self] data, _, _, error in
        guard let self, error == nil, let data else { return }
        let request = buffered + data
        guard let end = request.range(of: Data("\r\n\r\n".utf8)) else {
          self.readRequest(connection, buffered: request)
          return
        }
        let head = String(decoding: request[..<end.lowerBound], as: UTF8.self)
        let firstLine = head.components(separatedBy: "\r\n").first ?? ""
        let path = firstLine.split(separator: " ").dropFirst().first.map(String.init) ?? ""
        let attemptIndex = self.lock.withLock { () -> Int in
          let idx = self.receivedByPath[path, default: []].count
          self.receivedByPath[path, default: []].append(head)
          return idx
        }
        self.respond(head, path: path, attempt: attemptIndex, on: connection)
      }
    }

    private func respond(
      _ head: String, path: String, attempt: Int, on connection: NWConnection
    ) {
      if let raw = responseOverride?(path, head, attempt) {
        connection.send(
          content: raw,
          completion: .contentProcessed { _ in connection.cancel() })
        return
      }
      guard let body = routes[path] else {
        let header = "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
        connection.send(
          content: Data(header.utf8),
          completion: .contentProcessed { _ in connection.cancel() })
        return
      }
      let total = body.count
      let etagLine = etags[path].map { "ETag: \($0)\r\n" } ?? ""
      let validators = "Accept-Ranges: bytes\r\n\(etagLine)"
      let range = head.lowercased().components(separatedBy: "\r\n").first {
        $0.hasPrefix("range: bytes=")
      }
      if let range,
        let start = Int(range.dropFirst("range: bytes=".count).prefix { $0 != "-" })
      {
        if rejectRangeWith416.contains(path) || start >= total {
          let header =
            "HTTP/1.1 416 Range Not Satisfiable\r\n"
            + "Content-Range: bytes */\(total)\r\n"
            + "Content-Length: 0\r\nConnection: close\r\n\r\n"
          connection.send(
            content: Data(header.utf8),
            completion: .contentProcessed { _ in connection.cancel() })
          return
        }
        let header =
          "HTTP/1.1 206 Partial Content\r\n"
          + "Content-Range: bytes \(start)-\(total - 1)/\(total)\r\n"
          + "Content-Length: \(total - start)\r\n\(validators)Connection: close\r\n\r\n"
        connection.send(
          content: Data(header.utf8) + body[start...],
          completion: .contentProcessed { _ in connection.cancel() })
        return
      }

      let header =
        "HTTP/1.1 200 OK\r\nContent-Length: \(total)\r\n\(validators)Connection: close\r\n\r\n"
      connection.send(
        content: Data(header.utf8) + body,
        completion: .contentProcessed { _ in connection.cancel() })
    }

    func requests(forPath path: String) -> [String] {
      lock.withLock { receivedByPath[path] ?? [] }
    }

    func stop() {
      let pending = lock.withLock { () -> [NWConnection] in
        let current = connections
        connections.removeAll()
        return current
      }
      for connection in pending { connection.cancel() }
      listener.cancel()
    }

    private func resumeStart(_ result: Result<URL, any Error>) {
      let pending = lock.withLock { () -> CheckedContinuation<URL, any Error>? in
        let value = startContinuation
        startContinuation = nil
        return value
      }
      pending?.resume(with: result)
    }
  }

  private final class StagingProgressRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var storage = [ArtifactStagingProgress]()

    var events: [ArtifactStagingProgress] {
      lock.withLock { storage }
    }

    func record(_ event: ArtifactStagingProgress) {
      lock.withLock { storage.append(event) }
    }
  }
#endif
