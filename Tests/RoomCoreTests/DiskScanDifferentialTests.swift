import Darwin
import Foundation
import Synchronization
import Testing
@testable import RoomCore

@Suite(.serialized)
struct DiskScanDifferentialTests {
    @Test(arguments: [17, 61, 479] as [UInt64])
    func matchesReference(seed: UInt64) async throws {
        let fixture = try ScanFixture()
        defer { fixture.remove() }
        let separate = try fixture.populate(seed: seed)
        let engine = DiskMapEngine()

        let plain = await engine.scan(url: fixture.root)
        let referencePlain = await referenceScan(fixture.root)
        try Self.requireMatchingReports(plain, referencePlain)

        for skipContainers in [false, true] {
            let separatelyMapped = skipContainers ? [separate] : []
            let policy = DiskScanPolicy(skipApplicationContainers: skipContainers, separatelyMappedFolders: separatelyMapped)
            let referencePolicy = ReferenceDiskScanPolicy(skipApplicationContainers: skipContainers, separatelyMappedFolders: separatelyMapped)
            let retained = await engine.scanTree(url: fixture.root, policy: policy)
            let reference = await DiskMapReference.scanTree(url: fixture.root, policy: referencePolicy)
            try Self.requireMatchingReports(retained.report, reference.report)
            #expect(Self.withoutDeviceEvidence(retained.tree) == reference.tree)
            #expect(retained.volumeID == reference.volumeID)
            #expect(retained.volumeID == (try fixture.root.resourceValues(forKeys: [.volumeUUIDStringKey])).volumeUUIDString)
        }

        // The reference has the same rules, so say outright what stopping at 128 does. Alone, nothing else in
        // "deep" is unread, and nodes are kept only for the top few levels.
        let deep = await engine.scanTree(url: fixture.root.appendingPathComponent("deep")).tree
        #expect(deep.readInFull == false)
        #expect(deep.descendant(at: "d/d/d/d")?.readInFull == false)
    }

    @Test func firstReadPathOwnsHardLinkAllocation() async throws {
        let fixture = try ScanFixture()
        defer { fixture.remove() }
        let original = try fixture.write("folder/.inside/photo.jpg", bytes: 9_000)
        let other = fixture.root.appendingPathComponent("folder.zip")
        try FileManager.default.linkItem(at: original, to: other)

        let reference = await referenceScan(fixture.root)
        #expect(reference.fileCount == 2)
        #expect(reference.logicalBytes == 18_000)
        #expect(reference.allocatedBytes > 0)
        #expect(reference.largestFiles.count == 1)
        try Self.requireMatchingReports(await DiskMapEngine().scan(url: fixture.root), reference)
    }

    @Test func linkedFilesInsideAcrossAndOutOfFoldersMatch() async throws {
        let fixture = try ScanFixture()
        defer { fixture.remove() }
        func link(_ file: URL, _ path: String) throws {
            let other = fixture.root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: other.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.linkItem(at: file, to: other)
        }
        let inside = try fixture.write("inside/a/file.bin", bytes: 9_000)
        try link(inside, "inside/b/c/file.bin")
        let across = try fixture.write("across/one/file.jpg", bytes: 8_000)
        try link(across, "across/two/file.jpg")
        let three = try fixture.write("three/one/file.txt", bytes: 7_000)
        try link(three, "three/one/again.txt")
        try link(three, "three/two/file.txt")
        let out = try fixture.write("out/a/b/file.zip", bytes: 6_000)
        try link(out, "../outside.zip")
        try link(try fixture.write("top.bin", bytes: 5_000), "kept/top.bin")
        for index in 0..<40 {
            let file = try fixture.write("many/\(index % 4)/file-\(index)", bytes: 4_096)
            try link(file, "many/\(index % 3)/link-\(index)")
        }
        try await expectBothScansMatch(fixture.root)
    }

    @Test func deniedAttributesRemainAnUnreadableItem() async throws {
        let fixture = try ScanFixture()
        defer { fixture.remove() }
        let denied = try fixture.write("denied.bin", bytes: 9_000)
        try changeACL("+a", "everyone deny readattr,readsecurity", denied.path)
        defer { try? changeACL("-N", denied.path) }
        let readable = try fixture.write("readable.bin", bytes: 5_000)

        let reference = await referenceScan(fixture.root)
        #expect(reference.unreadableItemCount == 1)
        #expect(reference.isPartial)
        #expect(reference.fileCount == 1)
        #expect(reference.largestFiles.map(\.url) == [readable])
        let tree = await DiskMapEngine().scanTree(url: fixture.root).tree
        #expect(tree.descendant(at: "denied.bin")?.readInFull == false)
        #expect(tree.descendant(at: "readable.bin")?.readInFull == true)
        #expect(tree.readInFull == false)
        try await expectBothScansMatch(fixture.root)
    }

    @Test func readOnlyDirectoryStillListsItsUnsearchableEntries() async throws {
        let fixture = try ScanFixture()
        defer { fixture.remove() }
        let folder = fixture.root.appendingPathComponent("read-only")
        for index in 0..<108 { _ = try fixture.write("read-only/entry-\(index)", bytes: 1) }
        try #require(chmod(folder.path, 0o400) == 0)
        defer { _ = chmod(folder.path, 0o700) }

        let reference = await referenceScan(fixture.root)
        #expect(reference.unreadableItemCount == 108)
        #expect(reference.issues.count == 101)
        #expect(reference.issues.last?.message.hasPrefix("8 additional unreadable") == true)
        try await expectBothScansMatch(fixture.root)
    }

    @Test func canonicallyEquivalentDirectoryNamesAreReadSeparately() async throws {
        let fixture = try ScanFixture()
        defer { fixture.remove() }
        // Pass the raw spellings to POSIX so URL normalization cannot merge the paths in the fixture.
        let composed = fixture.root.path + "/Caf\u{e9}"
        let decomposed = fixture.root.path + "/Cafe\u{301}"
        try #require(mkdir(composed, 0o700) == 0)
        let status = mkdir(decomposed, 0o700)
        let code = errno
        if status == -1 && code == EEXIST { return } // The volume has one directory for both spellings.
        try #require(status == 0)
        try Self.makeFile(composed + "/picture.jpg", size: 10_000)
        try Self.makeFile(decomposed + "/notes.txt", size: 5_000)

        let reference = await referenceScan(fixture.root)
        #expect(reference.fileCount == 2)
        #expect(reference.children.count == 2)
        try await expectBothScansMatch(fixture.root)
    }

    @Test func overlappingScansOnOneEngineStayWithinTheDescriptorLimit() async throws {
        // A soft descriptor limit applies to the entire process, including other test suites.
        try await #require(processExitsWith: .success) {
            try await Self.scanWithLoweredDescriptorLimit()
        }
    }

    private static func scanWithLoweredDescriptorLimit() async throws {
        let fixture = try ScanFixture()
        defer { fixture.remove() }
        for index in 0..<64 {
            _ = try fixture.write("folder-\(index)/a/b/c/d/e/file.txt", bytes: 4_096)
        }
        var originalLimit = rlimit()
        try #require(getrlimit(RLIMIT_NOFILE, &originalLimit) == 0)
        // Leave enough descriptors for a serial walk and the test runner's existing open files.
        let openDescriptors = try FileManager.default.contentsOfDirectory(atPath: "/dev/fd").count
        var loweredLimit = rlimit(rlim_cur: min(originalLimit.rlim_cur, rlim_t(openDescriptors + 16)),
                                  rlim_max: originalLimit.rlim_max)
        try #require(setrlimit(RLIMIT_NOFILE, &loweredLimit) == 0)
        defer { _ = setrlimit(RLIMIT_NOFILE, &originalLimit) }

        let reference = await DiskMapReference.scan(url: fixture.root)
        let expectedTree = await DiskMapReference.scanTree(url: fixture.root, policy: .standard)
        try #require(reference.fileCount == 64)
        try #require(!reference.isPartial)
        // One engine takes its scans one at a time, as it always has.
        let engine = DiskMapEngine()
        try await withThrowingTaskGroup(of: DiskTreeReport.self) { group in
            for _ in 0..<8 {
                group.addTask { await engine.scanTree(url: fixture.root) }
            }
            for try await result in group {
                try Self.requireMatchingReports(result.report, reference)
                try #require(Self.withoutDeviceEvidence(result.tree) == expectedTree.tree)
                try #require(result.volumeID == expectedTree.volumeID)
            }
        }
    }

    @Test func anotherEnginesScanDoesNotWaitForALongOne() async throws {
        let fixture = try ScanFixture()
        defer { fixture.remove() }
        _ = try fixture.write("folder/nested.txt", bytes: 4_096)
        let holding = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let held = Mutex(false)
        let releasedByTheOtherScan = Mutex(false)
        let long = Task {
            await DiskMapEngine(progressInterval: 0).scan(url: fixture.root) { _ in
                guard held.withLock({ value in defer { value = true }; return !value }) else { return }
                holding.signal()
                releasedByTheOtherScan.withLock { $0 = release.wait(timeout: .now() + 20) == .success }
            }
        }
        await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                holding.wait()
                continuation.resume()
            }
        }
        let other = await DiskMapEngine().scan(url: fixture.root)
        release.signal()
        _ = await long.value
        #expect(other.fileCount == 1)
        #expect(releasedByTheOtherScan.withLock { $0 }, "the second engine finished while the first was still held")
    }

    @Test func aPrefixThatJoinsASlashKeepsTodaysCategory() async throws {
        let fixture = try ScanFixture()
        defer { fixture.remove() }
        _ = try fixture.write("\u{0600}/build/photo.jpg", bytes: 8_192)
        _ = try fixture.write("plain\u{0600}/.codex/cache/notes.txt", bytes: 4_096)
        _ = try fixture.write("Library\u{0600}/Caches/movie.mov", bytes: 4_096)
        try await expectBothScansMatch(fixture.root)
    }

    @Test func categorizesNamesStartingWithCombiningMarks() async throws {
        let fixture = try ScanFixture()
        defer { fixture.remove() }
        _ = try fixture.write("build/\u{301}picture.jpg", bytes: 8_192)
        _ = try fixture.write("Bundle.app/\u{301}inner/notes.txt", bytes: 4_096)
        _ = try fixture.write("Folder/notes.txt ", bytes: 4_096)
        try await expectBothScansMatch(fixture.root)
    }

    @Test func containersNamedLikeDirectoriesAreMeasuredWhenTheyAreFiles() async throws {
        let fixture = try ScanFixture()
        defer { fixture.remove() }
        _ = try fixture.write("Library/Containers", bytes: 8_192)
        _ = try fixture.write("Library/Group Containers", bytes: 4_096)
        try await expectBothScansMatch(fixture.root)
    }

    @Test func reportsProgressInReadOrder() async throws {
        let fixture = try ScanFixture()
        defer { fixture.remove() }
        _ = try fixture.write("folder/nested.txt", bytes: 4_096)
        _ = try fixture.write("top-level.txt", bytes: 8_192)
        let actual = Mutex<[DiskScanProgress]>([])
        let expected = Mutex<[DiskScanProgress]>([])
        _ = await DiskMapEngine(progressInterval: 0).scanTree(url: fixture.root) { progress in
            actual.withLock { $0.append(progress) }
        }
        _ = await DiskMapReference.scanTree(url: fixture.root, policy: .standard, progressInterval: 0) { progress in
            expected.withLock { $0.append(progress) }
        }
        #expect(actual.withLock { $0 } == expected.withLock { $0 })
    }

    @Test func retainedScanRejectsSymbolicLinkRoot() async throws {
        let fixture = try ScanFixture()
        defer { fixture.remove() }
        _ = try fixture.write("file.txt", bytes: 4_096)
        let link = fixture.root.appendingPathComponent("loop")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: fixture.root)
        try await expectBothScansMatch(link)
        let result = await DiskMapEngine().scanTree(url: link)
        #expect(result.report.isPartial)
        #expect(result.report.fileCount == 0)
    }

    @Test func cancelsDuringTraversal() async throws {
        let fixture = try ScanFixture()
        defer { fixture.remove() }
        try fixture.populateBenchmark(folders: 32, files: 64)
        let clock = ContinuousClock()
        let task = Task {
            await DiskMapEngine(progressInterval: 0).scanTree(url: fixture.root) { progress in
                if progress.visitedFiles >= 5 { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        let start = clock.now
        let result = await task.value
        #expect(start.duration(to: clock.now) < .seconds(2))
        #expect(result.report.cancelled && result.report.isPartial && result.tree.isPartial)
        #expect(result.report.fileCount >= 5 && result.report.fileCount < 2_048)
        #expect(result.tree.fileCount == result.report.fileCount)
        #expect(result.tree.allocatedBytes == result.report.allocatedBytes)
        #expect(result.report.children.reduce(0) { $0 + $1.fileCount } == result.report.fileCount)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["ROOM_BENCHMARK"] == "1"))
    func benchmark() async throws {
        let fixture = try ScanFixture()
        defer { fixture.remove() }
        try fixture.populateBenchmark(folders: 120, files: 500)
        let engine = DiskMapEngine()
        let policy = DiskScanPolicy.standard
        let clock = ContinuousClock()
        var plainReference: [Duration] = [], plainFast: [Duration] = []
        var treeReference: [Duration] = [], treeFast: [Duration] = []
        for _ in 0..<3 {
            var start = clock.now
            let baseline = await referenceScan(fixture.root)
            plainReference.append(start.duration(to: clock.now))
            start = clock.now
            let optimized = await engine.scan(url: fixture.root)
            plainFast.append(start.duration(to: clock.now))
            #expect(optimized.fileCount == 60_000)
            try Self.requireMatchingReports(optimized, baseline)

            start = clock.now
            let baselineTree = await DiskMapReference.scanTree(url: fixture.root, policy: .standard)
            treeReference.append(start.duration(to: clock.now))
            start = clock.now
            let optimizedTree = await engine.scanTree(url: fixture.root, policy: policy)
            treeFast.append(start.duration(to: clock.now))
            try Self.requireMatchingReports(optimizedTree.report, baselineTree.report)
            #expect(Self.withoutDeviceEvidence(optimizedTree.tree) == baselineTree.tree)
        }
        print("Disk scan, 60,000 files, median of 3: reference \(plainReference.sorted()[1]), optimized \(plainFast.sorted()[1])")
        print("Retained scan, 60,000 files, median of 3: reference \(treeReference.sorted()[1]), optimized \(treeFast.sorted()[1])")
    }

    private func referenceScan(_ url: URL) async -> DiskMapReport {
        await DiskMapReference.scan(url: url)
    }

    private func expectBothScansMatch(_ url: URL) async throws {
        let engine = DiskMapEngine()
        try Self.requireMatchingReports(await engine.scan(url: url), await referenceScan(url))
        let actual = await engine.scanTree(url: url)
        let expected = await DiskMapReference.scanTree(url: url, policy: .standard)
        try Self.requireMatchingReports(actual.report, expected.report)
        #expect(Self.withoutDeviceEvidence(actual.tree) == expected.tree)
        #expect(actual.volumeID == expected.volumeID)
    }

    /// The reference predates device evidence. The tree's sizes and shape still compare exactly.
    private static func withoutDeviceEvidence(_ node: RoomTreeNode) -> RoomTreeNode {
        var comparable = node
        comparable.scannedDevice = nil
        comparable.scannedID = nil
        comparable.children = node.children.map(withoutDeviceEvidence)
        return comparable
    }

    private static func makeFile(_ path: String, size: off_t) throws {
        let descriptor = open(path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        try #require(descriptor >= 0)
        defer { close(descriptor) }
        try #require(ftruncate(descriptor, size) == 0)
    }

    private func changeACL(_ arguments: String...) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/chmod")
        process.arguments = arguments
        try process.run()
        process.waitUntilExit()
        try #require(process.terminationStatus == 0)
    }

    private static func requireMatchingReports(_ actual: DiskMapReport, _ expected: DiskMapReport) throws {
        // Report and issue IDs and scan timestamps are generated for each scan.
        try #require(actual.url == expected.url)
        try #require(actual.children == expected.children)
        try #require(actual.largestFiles == expected.largestFiles)
        try #require(actual.children.map { Array($0.name.utf8) } == expected.children.map { Array($0.name.utf8) })
        try #require(actual.largestFiles.map { Array($0.url.path.utf8) } == expected.largestFiles.map { Array($0.url.path.utf8) })
        try #require(actual.allocatedBytes == expected.allocatedBytes)
        try #require(actual.logicalBytes == expected.logicalBytes)
        try #require(actual.fileCount == expected.fileCount)
        try #require(actual.issues.map { [$0.url.path, $0.message] } == expected.issues.map { [$0.url.path, $0.message] })
        try #require(actual.cancelled == expected.cancelled)
        try #require(actual.isPartial == expected.isPartial)
        try #require(actual.unreadableItemCount == expected.unreadableItemCount)
        try #require(actual.lostRoot == expected.lostRoot)
        try #require(actual.categories == expected.categories)
        try #require(actual.hiddenAllocatedBytes == expected.hiddenAllocatedBytes)
        try #require(actual.hiddenLogicalBytes == expected.hiddenLogicalBytes)
        try #require(actual.hiddenFileCount == expected.hiddenFileCount)
        try #require(actual.kindAllocatedBytes == expected.kindAllocatedBytes)
    }
}

private struct ScanFixture {
    private let base = URL(fileURLWithPath: "/private/tmp/RoomDiskDifferential-\(UUID().uuidString)", isDirectory: true)
    var root: URL { base.appendingPathComponent("selected", isDirectory: true) }
    private var locked: URL { root.appendingPathComponent("unreadable", isDirectory: true) }

    init() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    func remove() {
        _ = chmod(locked.path, 0o700)
        try? FileManager.default.removeItem(at: base)
    }

    func write(_ path: String, bytes: Int) throws -> URL {
        let file = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 0x5A, count: bytes).write(to: file)
        return file
    }

    func populate(seed: UInt64) throws -> URL {
        var random = ScanRandom(state: seed)
        let files = FileManager.default
        let paths = [
            "", "tree/leaves", "tree/.hidden/inside", "🌿/Cafe\u{301}", "Bundle.app/Contents/Resources",
            "Library/Caches", ".gradle/caches", ".codex/cache", "Application Support/Claude",
            "Library/Containers", "Library/Group Containers", "Pictures/Sample.photoslibrary", "separate",
        ]
        let extensions = ["", ".jpg", ".md", ".zip", ".swift", ".txt", ".pdf", ".app", ".ABC"]
        for index in 0..<360 {
            let directory = paths[random.next(paths.count)]
            let name = (random.next(4) == 0 ? "." : "") + "file-\(index)" + extensions[random.next(extensions.count)]
            _ = try write(directory.isEmpty ? name : "\(directory)/\(name)", bytes: random.next(30_000))
        }
        _ = try write("tree/.hidden/inside/linked.jpg", bytes: 60_000)
        try files.linkItem(at: root.appendingPathComponent("tree/.hidden/inside/linked.jpg"),
                           to: root.appendingPathComponent("Bundle.app/linked.zip"))
        let outside = base.appendingPathComponent("outside")
        try Data(repeating: 7, count: 80_000).write(to: outside)
        try files.createSymbolicLink(at: root.appendingPathComponent("external"), withDestinationURL: outside)
        try files.createSymbolicLink(at: root.appendingPathComponent("tree/loop"), withDestinationURL: root)
        try files.createDirectory(at: root.appendingPathComponent("empty"), withIntermediateDirectories: false)
        try #require(mkfifo(root.appendingPathComponent("pipe").path, 0o600) == 0)
        let sparse = try write("tree/sparse.bin", bytes: 0)
        try #require(truncate(sparse.path, 32_000_000) == 0)
        let flagged = try write("tree/flagged.md", bytes: 4_097)
        try #require(chflags(flagged.path, UInt32(UF_HIDDEN)) == 0)
        let resourceFork = Data(repeating: 42, count: 12_000)
        let resourceStatus = resourceFork.withUnsafeBytes {
            setxattr(flagged.path, XATTR_RESOURCEFORK_NAME, $0.baseAddress, $0.count, 0, 0)
        }
        try #require(resourceStatus == 0)
        _ = try write("deep/" + String(repeating: "d/", count: 130) + "beyond.bin", bytes: 52_000)
        _ = try write("unreadable/private.bin", bytes: 50_000)
        try #require(chmod(locked.path, 0) == 0)
        return root.appendingPathComponent("separate")
    }

    func populateBenchmark(folders: Int, files: Int) throws {
        let data = Data(repeating: 0x5A, count: 320)
        for index in 0..<folders {
            let folder = root.appendingPathComponent("room-\(index)/Documents", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            for file in 0..<files {
                try data.write(to: folder.appendingPathComponent("file-\(file).txt"))
            }
        }
    }
}

private struct ScanRandom {
    var state: UInt64
    mutating func next(_ upperBound: Int) -> Int {
        state = state &* 6_364_136_223_846_793_005 &+ 1
        return Int((state >> 32) % UInt64(upperBound))
    }
}
