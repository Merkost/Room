import Darwin
import Foundation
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
        expectMatchingReports(plain, referencePlain)

        for policy in [DiskScanPolicy(skipApplicationContainers: false),
                       DiskScanPolicy(skipApplicationContainers: true, separatelyMappedFolders: [separate])] {
            let retained = await engine.scanTree(url: fixture.root, policy: policy)
            let reference = await referenceTree(fixture.root, policy: policy)
            expectMatchingReports(retained.report, reference.report)
            #expect(retained.tree == reference.tree)
            #expect(retained.volumeID == reference.volumeID)
            #expect(retained.volumeID == (try fixture.root.resourceValues(forKeys: [.volumeUUIDStringKey])).volumeUUIDString)
        }
    }

    @Test func lowestFullPathOwnsHardLinkAllocation() async throws {
        let fixture = try ScanFixture()
        defer { fixture.remove() }
        let original = try fixture.write("folder/.inside/photo.jpg", bytes: 9_000)
        let lowest = fixture.root.appendingPathComponent("folder.zip")
        try FileManager.default.linkItem(at: original, to: lowest)
        let engine = DiskMapEngine()
        for report in [await engine.scan(url: fixture.root), await referenceScan(fixture.root)] {
            #expect(report.fileCount == 2)
            #expect(report.logicalBytes == 18_000)
            #expect(report.allocatedBytes > 0)
            #expect(report.largestFiles.map(\.url) == [lowest])
            #expect(report.hiddenAllocatedBytes == 0)
            #expect(report.kindAllocatedBytes == [.archives: report.allocatedBytes])
        }
    }

    @Test func retainedScanRejectsSymbolicLinkRoot() async throws {
        let fixture = try ScanFixture()
        defer { fixture.remove() }
        _ = try fixture.write("file.txt", bytes: 4_096)
        let link = fixture.root.appendingPathComponent("loop")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: fixture.root)
        let result = await DiskMapEngine().scanTree(url: link)
        #expect(result.report.isPartial)
        #expect(result.report.fileCount == 0)
        #expect(result.volumeID == nil)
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
            expectMatchingReports(optimized, baseline)

            start = clock.now
            let baselineTree = await referenceTree(fixture.root, policy: policy)
            treeReference.append(start.duration(to: clock.now))
            start = clock.now
            let optimizedTree = await engine.scanTree(url: fixture.root, policy: policy)
            treeFast.append(start.duration(to: clock.now))
            expectMatchingReports(optimizedTree.report, baselineTree.report)
            #expect(optimizedTree.tree == baselineTree.tree)
        }
        print("Disk scan, 60,000 files, median of 3: reference \(plainReference.sorted()[1]), optimized \(plainFast.sorted()[1])")
        print("Retained scan, 60,000 files, median of 3: reference \(treeReference.sorted()[1]), optimized \(treeFast.sorted()[1])")
    }

    private func referenceScan(_ url: URL) async -> DiskMapReport {
        await DiskMapEngine().referenceScan(url: url)
    }

    private func referenceTree(_ url: URL, policy: DiskScanPolicy) async -> DiskTreeReport {
        await DiskMapEngine().referenceScanTree(url: url, policy: policy)
    }

    private func expectMatchingReports(_ actual: DiskMapReport, _ expected: DiskMapReport) {
        // Report and issue IDs and scan timestamps are generated for each scan.
        #expect(actual.url == expected.url)
        #expect(actual.children == expected.children)
        #expect(actual.largestFiles == expected.largestFiles)
        #expect(actual.allocatedBytes == expected.allocatedBytes)
        #expect(actual.logicalBytes == expected.logicalBytes)
        #expect(actual.fileCount == expected.fileCount)
        #expect(actual.issues.map { [$0.url.path, $0.message] } == expected.issues.map { [$0.url.path, $0.message] })
        #expect(actual.cancelled == expected.cancelled)
        #expect(actual.isPartial == expected.isPartial)
        #expect(actual.unreadableItemCount == expected.unreadableItemCount)
        #expect(actual.categories == expected.categories)
        #expect(actual.hiddenAllocatedBytes == expected.hiddenAllocatedBytes)
        #expect(actual.hiddenLogicalBytes == expected.hiddenLogicalBytes)
        #expect(actual.hiddenFileCount == expected.hiddenFileCount)
        #expect(actual.kindAllocatedBytes == expected.kindAllocatedBytes)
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
