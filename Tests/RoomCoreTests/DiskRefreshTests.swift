import Darwin
import Foundation
import Testing
@testable import RoomCore

@Suite("Verified Disk Map refresh")
struct DiskRefreshTests {
    struct Fixture {
        let root: URL
        let volume: String
        let device: UInt64
        let engine = DiskMapEngine()

        init() throws {
            let url = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
                .appendingPathComponent("RoomRefresh-\(UUID())", isDirectory: true)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
            for folder in ["Project/Build", "Other", ".secret"] {
                let sub = url.appendingPathComponent(folder, isDirectory: true)
                try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
                for n in 0..<120 {
                    try Data(repeating: UInt8(n), count: 10 + n * 513).write(to: sub.appendingPathComponent("\(n).jpg"))
                }
            }
            try Data([23]).write(to: url.appendingPathComponent("note.txt"))
            var info = stat()
            try #require(lstat(url.path, &info) == 0)
            root = url
            device = UInt64(UInt32(bitPattern: info.st_dev))
            volume = try #require(url.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString)
        }

        func remove() { try? FileManager.default.removeItem(at: root) }
        func refresh(_ previous: DiskRefreshSeed? = nil) async throws -> DiskRefreshResult {
            try #require(await engine.refreshTree(url: root, volumeID: volume, device: device, using: previous))
        }

        func expectSame(_ result: DiskRefreshResult, allowPartial: Bool = false) async {
            let complete = await engine.scanTree(url: root)
            #expect(complete.tree == result.map.tree)
            #expect(result.map.volumeID == complete.volumeID)
            let a = result.map.report, b = complete.report
            #expect(a.children == b.children)
            #expect(a.largestFiles == b.largestFiles)
            #expect(a.allocatedBytes == b.allocatedBytes && a.logicalBytes == b.logicalBytes && a.fileCount == b.fileCount)
            #expect(a.kindAllocatedBytes == b.kindAllocatedBytes && a.categories == b.categories)
            #expect(a.hiddenAllocatedBytes == b.hiddenAllocatedBytes && a.hiddenLogicalBytes == b.hiddenLogicalBytes)
            #expect(a.hiddenFileCount == b.hiddenFileCount && a.unreadableItemCount == b.unreadableItemCount)
            // Each scan assigns fresh IDs to its warnings.
            #expect(a.issues.map(\.url) == b.issues.map(\.url))
            #expect(a.issues.map(\.message) == b.issues.map(\.message))
            #expect(a.isPartial == b.isPartial && !a.cancelled)
            if !allowPartial { #expect(!a.isPartial) }
        }
    }

    @Test func automaticRefreshMeasuresChangedFilesAndOnlyKeepsUnchangedLeaves() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let first = try await fixture.refresh()
        let seed = try #require(first.seed)
        #expect(seed.reusableFiles == 360)
        try Data(repeating: 3, count: 300).write(to: fixture.root.appendingPathComponent("Other/3.jpg"))
        let next = try #require(await fixture.engine.refreshTree(url: fixture.root, volumeID: fixture.volume,
            device: fixture.device, using: seed, mode: .automatic))
        #expect(next.reusedFolders == 2)
        #expect(next.seed?.reusableFiles == 240)
        await fixture.expectSame(next)
    }

    @Test func refreshedTreeAndLargestFilesMatchFreshWalksAfterChanges() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let baseline = try await fixture.refresh()
        await fixture.expectSame(baseline)
        let seed = try #require(baseline.seed)
        let same = try await fixture.refresh(seed)
        #expect(same.reusedFolders == 3)
        await fixture.expectSame(same)

        let new = fixture.root.appendingPathComponent("Project/Build/new.mp4")
        try Data(repeating: 7, count: 330_000).write(to: new)
        let added = try await fixture.refresh(same.seed)
        #expect(added.reusedFolders == 2)
        await fixture.expectSame(added)
        let renamed = new.deletingLastPathComponent().appendingPathComponent(".renamed.zip")
        try FileManager.default.moveItem(at: new, to: renamed)
        let changed = try await fixture.refresh(added.seed)
        #expect(changed.reusedFolders == 2)
        await fixture.expectSame(changed)
        let other = fixture.root.appendingPathComponent("Other/moved.data")
        try FileManager.default.moveItem(at: renamed, to: other)
        let moved = try await fixture.refresh(changed.seed)
        #expect(moved.reusedFolders == 1)
        await fixture.expectSame(moved)

        // File writes do not have to change the containing folder's mtime.
        try Data(repeating: 11, count: 990_000).write(to: other)
        let modified = try await fixture.refresh(moved.seed)
        #expect(modified.reusedFolders == 2)
        await fixture.expectSame(modified)
        try FileManager.default.removeItem(at: other)
        let removed = try await fixture.refresh(modified.seed)
        await fixture.expectSame(removed)
    }

    @Test func aDifferentDiskPolicyOrFolderCannotBorrowTheSeed() async throws {
        let f = try Fixture()
        defer { f.remove() }
        let seed = try #require(try await f.refresh().seed)
        #expect(await f.engine.refreshTree(url: f.root, volumeID: "other", device: f.device, using: seed) == nil)
        #expect(await f.engine.refreshTree(url: f.root, volumeID: f.volume, device: f.device + 1, using: seed) == nil)
        let policy = DiskScanPolicy(skipApplicationContainers: false)
        #expect(await f.engine.refreshTree(url: f.root, policy: policy, volumeID: f.volume, device: f.device, using: seed) == nil)
        let old = f.root.appendingPathExtension("original")
        try FileManager.default.moveItem(at: f.root, to: old)
        defer { try? FileManager.default.removeItem(at: old) }
        try FileManager.default.createDirectory(at: f.root, withIntermediateDirectories: false)
        #expect(await f.engine.refreshTree(url: f.root, volumeID: f.volume, device: f.device, using: seed) == nil)
    }

    @Test func partialReadsAndSharedFilesCannotBecomeVerifiedFolders() async throws {
        let f = try Fixture()
        defer { f.remove() }
        let seed = try #require(try await f.refresh().seed)
        let link = f.root.appendingPathComponent("Other/a-link")
        let source = f.root.appendingPathComponent("Project/Build/2.jpg")
        try FileManager.default.linkItem(at: source, to: link)
        let shared = try await f.refresh(seed)
        #expect(shared.seed == nil)
        await f.expectSame(shared, allowPartial: true)
        let automatic = try #require(await f.engine.refreshTree(url: f.root, volumeID: f.volume,
            device: f.device, using: seed, mode: .automatic))
        #expect(automatic.seed == nil)
        await f.expectSame(automatic, allowPartial: true)
        try FileManager.default.removeItem(at: link)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: source)
        let partial = try await f.refresh(seed)
        #expect(partial.map.report.isPartial && partial.seed == nil)
        await f.expectSame(partial, allowPartial: true)
        let cancelled = Task { await f.engine.refreshTree(url: f.root, volumeID: f.volume, device: f.device, using: seed) }
        cancelled.cancel()
        #expect(await cancelled.value?.seed == nil)
    }
}
