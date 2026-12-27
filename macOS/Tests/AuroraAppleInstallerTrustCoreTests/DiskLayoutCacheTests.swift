#if os(macOS)
  import Foundation
  import XCTest
  @testable import AuroraAppleInstallerTrustCore

  final class DiskLayoutCacheTests: XCTestCase {
    typealias F = RemovalFixtures

    /// Stands in for Disk Arbitration and the clock.
    private final class World: @unchecked Sendable {
      private let lock = NSLock()
      private var report: (@Sendable () -> Void)?
      private var nanoseconds: UInt64 = 1_000_000_000
      var watching = true

      func watch(_ onChange: @escaping @Sendable () -> Void) -> Bool {
        lock.withLock { report = onChange }
        return watching
      }
      func diskChanged() { lock.withLock { report }?() }
      func now() -> UInt64 { lock.withLock { nanoseconds } }
      func advance(seconds: Double) {
        lock.withLock { nanoseconds += UInt64(seconds * 1_000_000_000) }
      }
    }

    private func fixture(_ model: RemovalSnapshot) -> (
      FakeDiskutil, MacRemovalDiskOperator, DiskLayoutCache, World
    ) {
      let world = World()
      let cache = DiskLayoutCache(
        timeToLive: 15, now: { world.now() }, watch: { world.watch($0) })
      let fake = FakeDiskutil(model)
      var disks = fake.makeOperator()
      disks.layoutCache = cache
      return (fake, disks, cache, world)
    }

    /// diskutil queries one uncached snapshot makes.
    private func queriesPerSnapshot(_ model: RemovalSnapshot) throws -> Int {
      let fake = FakeDiskutil(model)
      _ = try fake.makeOperator().snapshot(maximumPartitions: 4096)
      return fake.log.count
    }

    func testAnUnchangedLayoutIsQueriedOnceAcrossAStepsChecks() throws {
      let model = F.converged()
      let perSnapshot = try queriesPerSnapshot(model)
      XCTAssertGreaterThanOrEqual(perSnapshot, 6)
      let (fake, disks, cache, world) = fixture(model)
      // One step as the helper runs it: the owner check reads the layout
      // before and after, the step reads it, checks it again before the
      // change (fresh), changes the disk, and reads the result.
      var reads = 0
      func read() throws {
        reads += 1
        XCTAssertEqual(try disks.snapshot(maximumPartitions: 4096), model)
        world.advance(seconds: 1.5)
      }
      try read()
      try read()
      try read()
      try DiskLayoutCache.fresh { try read() }
      let change = cache.starting("/usr/sbin/diskutil", ["addPartition", "disk0s2", "%noformat%"])
      change?.finish()
      try read()
      try read()
      try read()
      let before = reads * perSnapshot
      let after = fake.log.count
      // First read, the fresh read, and the first read after the change.
      XCTAssertEqual(after, 3 * perSnapshot)
      XCTAssertEqual(cache.hits, 4)
      print(
        "DiskLayoutCache: \(reads) layout reads, \(before) diskutil queries uncached, "
          + "\(after) cached")
    }

    func testADiskArbitrationReportForgetsTheLayout() throws {
      let model = F.converged()
      let perSnapshot = try queriesPerSnapshot(model)
      let (fake, disks, _, world) = fixture(model)
      _ = try disks.snapshot(maximumPartitions: 4096)
      _ = try disks.snapshot(maximumPartitions: 4096)
      XCTAssertEqual(fake.log.count, perSnapshot)
      world.diskChanged()
      _ = try disks.snapshot(maximumPartitions: 4096)
      XCTAssertEqual(fake.log.count, 2 * perSnapshot)
    }

    func testNothingIsKeptWhileADiskChangeRuns() throws {
      let model = F.converged()
      let perSnapshot = try queriesPerSnapshot(model)
      let (fake, disks, cache, _) = fixture(model)
      _ = try disks.snapshot(maximumPartitions: 4096)
      let change = try XCTUnwrap(
        cache.starting("/sbin/newfs_msdos", ["-F", "32", "/dev/rdisk0s9"]))
      _ = try disks.snapshot(maximumPartitions: 4096)
      _ = try disks.snapshot(maximumPartitions: 4096)
      XCTAssertEqual(fake.log.count, 3 * perSnapshot)
      change.finish()
      change.finish()
      _ = try disks.snapshot(maximumPartitions: 4096)
      _ = try disks.snapshot(maximumPartitions: 4096)
      XCTAssertEqual(fake.log.count, 4 * perSnapshot)
    }

    func testAChangeDroppedWithoutFinishingStillEnds() throws {
      let model = F.converged()
      let perSnapshot = try queriesPerSnapshot(model)
      let (fake, disks, cache, _) = fixture(model)
      do { _ = cache.starting("/usr/sbin/diskutil", ["mount", "nobrowse", "disk0s9"]) }
      _ = try disks.snapshot(maximumPartitions: 4096)
      _ = try disks.snapshot(maximumPartitions: 4096)
      XCTAssertEqual(fake.log.count, perSnapshot)
    }

    func testAFreshReadAlwaysQueriesAndAnOldLayoutExpires() throws {
      let model = F.converged()
      let perSnapshot = try queriesPerSnapshot(model)
      let (fake, disks, _, world) = fixture(model)
      _ = try disks.snapshot(maximumPartitions: 4096)
      _ = try DiskLayoutCache.fresh { try disks.snapshot(maximumPartitions: 4096) }
      XCTAssertEqual(fake.log.count, 2 * perSnapshot)
      world.advance(seconds: 14)
      _ = try disks.snapshot(maximumPartitions: 4096)
      XCTAssertEqual(fake.log.count, 2 * perSnapshot)
      world.advance(seconds: 2)
      _ = try disks.snapshot(maximumPartitions: 4096)
      XCTAssertEqual(fake.log.count, 3 * perSnapshot)
      // A different partition limit is a different question.
      _ = try disks.snapshot(maximumPartitions: 32)
      XCTAssertEqual(fake.log.count, 4 * perSnapshot)
    }

    func testWithoutDiskArbitrationEveryReadQueries() throws {
      let model = F.converged()
      let perSnapshot = try queriesPerSnapshot(model)
      let world = World()
      world.watching = false
      let cache = DiskLayoutCache(timeToLive: 15, now: { world.now() }, watch: { world.watch($0) })
      let fake = FakeDiskutil(model)
      var disks = fake.makeOperator()
      disks.layoutCache = cache
      for _ in 0..<3 { _ = try disks.snapshot(maximumPartitions: 4096) }
      XCTAssertEqual(fake.log.count, 3 * perSnapshot)
    }

    func testAFailedReadKeepsNothing() throws {
      let model = F.converged()
      let (fake, disks, cache, _) = fixture(model)
      fake.override["list -plist internal physical"] = ["AllDisksAndPartitions": []]
      XCTAssertThrowsError(try disks.snapshot(maximumPartitions: 4096))
      fake.override = [:]
      XCTAssertEqual(try disks.snapshot(maximumPartitions: 4096), model)
      XCTAssertEqual(cache.hits, 0)
    }

    func testOnlyQueriesAndToolsThatNeverTouchDisksCountAsReads() {
      let reads: [(String, [String])] = [
        ("/usr/sbin/diskutil", ["info", "-plist", "disk0s1"]),
        ("/usr/sbin/diskutil", ["list", "-plist", "internal", "physical"]),
        ("/usr/sbin/diskutil", ["apfs", "list", "-plist"]),
        ("/usr/sbin/diskutil", ["apfs", "listVolumeGroups", "-plist"]),
        ("/usr/sbin/diskutil", ["apfs", "listUsers", "A12E", "-plist"]),
        ("/usr/sbin/diskutil", ["apfs", "resizeContainer", "disk4", "limits", "-plist"]),
        ("/usr/sbin/bless", ["--getBoot", "--plist"]),
        ("/usr/bin/codesign", ["--verify", "x"]),
      ]
      let changes: [(String, [String])] = [
        ("/usr/sbin/diskutil", ["apfs", "resizeContainer", "disk0s2", "100g"]),
        ("/usr/sbin/diskutil", ["addPartition", "disk0s7", "%noformat%", "1g"]),
        ("/usr/sbin/diskutil", ["apfs", "addVolume", "disk3", "apfs", "Preboot"]),
        ("/usr/sbin/diskutil", ["apfs", "changeVolumeRole", "disk3s1", "D"]),
        ("/usr/sbin/diskutil", ["rename", "disk3s1", "x"]),
        ("/usr/sbin/diskutil", ["mount", "nobrowse", "disk0s8"]),
        ("/usr/sbin/diskutil", ["unmount", "disk0s8"]),
        ("/sbin/newfs_msdos", ["-F", "32", "/dev/rdisk0s8"]),
        ("/sbin/mount", ["-u", "-w", "/Volumes/x"]),
        ("/usr/bin/hdiutil", ["attach", "x.dmg"]),
        ("/usr/sbin/bless", ["--setBoot", "--device", "/dev/disk3s2"]),
        ("/usr/local/bin/anything-else", []),
      ]
      for (tool, arguments) in reads {
        XCTAssertFalse(DiskLayoutCache.mayChangeDisks(tool, arguments), "\(arguments)")
      }
      for (tool, arguments) in changes {
        XCTAssertTrue(DiskLayoutCache.mayChangeDisks(tool, arguments), "\(tool) \(arguments)")
      }
    }

    func testOnlyAValidatedRunningSystemIsKept() throws {
      RunningSystemInfo.forget()
      defer { RunningSystemInfo.forget() }
      let group = UUID().uuidString
      var reads = 0
      var replies: [[String: Any]] = [
        // Malformed but successful replies: handed back, never kept.
        ["APFSContainerReference": "disk3"],
        ["APFSVolumeGroupID": "not-a-uuid", "APFSContainerReference": "disk3"],
        ["APFSVolumeGroupID": group, "APFSContainerReference": "disk3; rm"],
        [
          "APFSVolumeGroupID": group, "APFSContainerReference": "disk3",
          "FreeSpace": 1, "MountPoint": "/",
        ],
      ]
      func read() throws -> [String: Any] {
        try RunningSystemInfo.read {
          reads += 1
          return replies.removeFirst()
        }
      }
      XCTAssertNil(try read()["APFSVolumeGroupID"])
      XCTAssertEqual(try read()["APFSVolumeGroupID"] as? String, "not-a-uuid")
      XCTAssertEqual(try read()["APFSContainerReference"] as? String, "disk3; rm")
      for _ in 0..<5 {
        let info = try read()
        XCTAssertEqual(info["APFSVolumeGroupID"] as? String, group)
        XCTAssertEqual(info["APFSContainerReference"] as? String, "disk3")
        // Only the identity is kept, never a fact that changes.
        XCTAssertEqual(info.count, 2)
      }
      XCTAssertEqual(reads, 4)
      XCTAssertTrue(replies.isEmpty)
    }

    func testAFailedFreshReadForgetsTheKeptLayout() throws {
      let model = F.converged()
      let perSnapshot = try queriesPerSnapshot(model)
      let (fake, disks, cache, _) = fixture(model)
      _ = try disks.snapshot(maximumPartitions: 4096)
      _ = try disks.snapshot(maximumPartitions: 4096)
      XCTAssertEqual(cache.hits, 1)
      fake.override["list -plist internal physical"] = ["AllDisksAndPartitions": []]
      XCTAssertThrowsError(
        try DiskLayoutCache.fresh { try disks.snapshot(maximumPartitions: 4096) })
      fake.override = [:]
      let queried = fake.log.count
      XCTAssertEqual(try disks.snapshot(maximumPartitions: 4096), model)
      XCTAssertEqual(fake.log.count, queried + perSnapshot, "read again, not the old layout")
      XCTAssertEqual(cache.hits, 1)
    }

    func testAReadThatOverlappedAFailureIsNotKept() throws {
      let world = World()
      let cache = DiskLayoutCache(timeToLive: 15, now: { world.now() }, watch: { world.watch($0) })
      _ = cache.snapshot(maximumPartitions: 4096)
      let overlapping = cache.begin()
      cache.invalidate()  // what a failed read does
      cache.keep(F.converged(), maximumPartitions: 4096, since: overlapping)
      XCTAssertNil(cache.snapshot(maximumPartitions: 4096))
    }

    func testAnOlderReadFinishingLastDoesNotReplaceANewerOne() throws {
      let world = World()
      let cache = DiskLayoutCache(timeToLive: 15, now: { world.now() }, watch: { world.watch($0) })
      _ = cache.snapshot(maximumPartitions: 4096)
      let older = cache.begin()
      world.advance(seconds: 1)
      let newer = cache.begin()
      cache.keep(F.alarm(), maximumPartitions: 4096, since: newer)
      cache.keep(F.converged(), maximumPartitions: 4096, since: older)
      XCTAssertEqual(cache.snapshot(maximumPartitions: 4096)?.snapshot, F.alarm())
      // Its age counts from when its read began.
      world.advance(seconds: 15)
      XCTAssertNil(cache.snapshot(maximumPartitions: 4096))
    }

    func testEveryParallelQueryOfASnapshotIsLogged() async throws {
      let model = F.converged()
      let perSnapshot = try queriesPerSnapshot(model)
      let fake = FakeDiskutil(model)
      let base = fake.makeOperator()
      var disks = base
      disks.commands = { arguments in
        let log = InstallerProcessLog.begin("/usr/sbin/diskutil", arguments)
        defer { log?.end(status: 0) }
        return try base.commands(arguments)
      }
      let buffer = InstallerLogBuffer(capacity: 1_000)
      let snapshot = disks
      try await InstallerLog.logging(into: buffer) {
        _ = try snapshot.snapshot(maximumPartitions: 4096)
      }
      let started = buffer.snapshot().filter { $0.message.hasPrefix("Started #") }
      XCTAssertEqual(started.count, perSnapshot)
    }

    /// Records diskutil queries across the snapshot's worker threads.
    private final class Queries: @unchecked Sendable {
      private let lock = NSLock()
      private var started = [[String]]()
      private var answered = [String: Int]()
      private var early = false
      /// Whether the listing saw the details already asked for.
      var sawDetailsDuringListing: Bool {
        get { lock.withLock { early } }
        set { lock.withLock { early = newValue } }
      }
      func start(_ arguments: [String]) { lock.withLock { started.append(arguments) } }
      var all: [[String]] { lock.withLock { started } }
      /// How often `key` was answered before, counting this time.
      func answer(_ key: String) -> Int {
        lock.withLock {
          answered[key, default: 0] += 1
          return answered[key]!
        }
      }
      func waitFor(_ arguments: [String], seconds: Double) -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
          if lock.withLock({ started.contains(arguments) }) { return true }
          usleep(5_000)
        }
        return false
      }
    }

    /// After one read, a fresh read asks for each partition's details while
    /// the listing is still running, with no more queries than before.
    func testAFreshReadAsksForPartitionDetailsWithTheListing() throws {
      let model = F.converged()
      let perSnapshot = try queriesPerSnapshot(model)
      let (fake, base, _, _) = fixture(model)
      _ = try base.snapshot(maximumPartitions: 4096)
      let queries = Queries()
      let lastPartition = try XCTUnwrap(model.partitions.last).identifier
      var disks = base
      disks.commands = { arguments in
        queries.start(arguments)
        if arguments == ["list", "-plist", "internal", "physical"] {
          let seen = queries.waitFor(["info", "-plist", lastPartition], seconds: 3)
          queries.sawDetailsDuringListing = seen
        }
        return try base.commands(arguments)
      }
      let before = fake.log.count
      XCTAssertEqual(
        try DiskLayoutCache.fresh { try disks.snapshot(maximumPartitions: 4096) }, model)
      XCTAssertTrue(queries.sawDetailsDuringListing, "details waited for the listing")
      XCTAssertEqual(fake.log.count - before, perSnapshot)
    }

    /// An early answer that disagrees with the listing (a partition that
    /// changed while the queries ran) is never used: the read asks again
    /// after the listing and returns what that says.
    func testAnEarlyAnswerThatDisagreesIsAskedAgain() throws {
      let model = F.converged()
      let perSnapshot = try queriesPerSnapshot(model)
      let (fake, base, _, _) = fixture(model)
      _ = try base.snapshot(maximumPartitions: 4096)
      let partition = try XCTUnwrap(model.partitions.first).identifier
      let queries = Queries()
      var disks = base
      disks.commands = { arguments in
        queries.start(arguments)
        let data = try base.commands(arguments)
        // The first answer about this partition reports another size.
        guard arguments == ["info", "-plist", partition],
          queries.answer(partition) == 1,
          var info = try PropertyListSerialization.propertyList(from: data, format: nil)
            as? [String: Any],
          let size = info["Size"] as? Int
        else { return data }
        info["Size"] = size - 4096
        return try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
      }
      let before = fake.log.count
      XCTAssertEqual(
        try DiskLayoutCache.fresh { try disks.snapshot(maximumPartitions: 4096) }, model)
      // The guessed details, then every detail again after the listing.
      XCTAssertEqual(fake.log.count - before, perSnapshot + model.partitions.count + 1)
      XCTAssertEqual(
        queries.all.filter { $0 == ["info", "-plist", partition] }.count, 2)
    }

    /// A guess from another layout is only a guess: a read of a disk that
    /// now lists other partitions returns that disk's layout.
    func testAGuessFromAnotherLayoutIsNotUsed() throws {
      let (_, first, cache, _) = fixture(F.converged())
      _ = try first.snapshot(maximumPartitions: 4096)
      let other = FakeDiskutil(F.alarm())
      var disks = other.makeOperator()
      disks.layoutCache = cache
      XCTAssertNotEqual(
        F.alarm().partitions.map(\.identifier), F.converged().partitions.map(\.identifier))
      XCTAssertEqual(
        try DiskLayoutCache.fresh { try disks.snapshot(maximumPartitions: 4096) }, F.alarm())
      // And the next read guesses the new layout.
      let next = other.log.count
      XCTAssertEqual(
        try DiskLayoutCache.fresh { try disks.snapshot(maximumPartitions: 4096) }, F.alarm())
      XCTAssertEqual(other.log.count - next, try queriesPerSnapshot(F.alarm()))
    }
  }
#endif
