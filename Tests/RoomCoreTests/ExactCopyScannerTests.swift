import Darwin
import Foundation
import Testing
@testable import RoomCore

@Suite("Local exact copies")
struct ExactCopyScannerTests {
    struct Fixture {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("RoomCopies-\(UUID())", isDirectory: true)
        var downloads: URL { root.appendingPathComponent("Downloads", isDirectory: true) }
        func file(_ path: String, bytes: Data = Data(repeating: 42, count: 256_000)) throws -> URL {
            let url = downloads.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try bytes.write(to: url)
            return url
        }
        func remove() { try? FileManager.default.removeItem(at: root) }
    }

    @Test func findsRealCopiesWithDifferentNamesAndRejectsLateDifferencesAndLinks() async throws {
        let f = Fixture()
        defer { f.remove() }
        let first = try f.file("alpha/sample.bin")
        let second = try f.file("beta/different.bin")
        var almost = Data(repeating: 42, count: 256_000)
        almost[128_000] = 11
        _ = try f.file("beta/sample.bin", bytes: almost)
        _ = try f.file("Example.app/Contents/item")
        _ = try f.file("Private.photoslibrary/image")
        _ = try f.file(".excluded/item")
        let linked = try f.file("link-a")
        try FileManager.default.linkItem(at: linked, to: f.downloads.appendingPathComponent("link-b"))
        try FileManager.default.createSymbolicLink(at: f.downloads.appendingPathComponent("alias"), withDestinationURL: first)
        let unreadable = try f.file("unreadable")
        _ = chmod(unreadable.path, 0)
        let result = await ExactCopyScanner.scan(in: f.downloads)
        #expect(result.groups.count == 1)
        let group = try #require(result.groups.first)
        #expect(Set(group.files.map(\.url)) == [first, second])
        #expect(group.logicalBytes == 256_000)
        #expect(group.files.allSatisfy { ($0.privateBytes ?? 0) <= $0.allocatedBytes })
        #expect(result.skipped > 0)
        #if !ROOM_APP_STORE
        #expect(group.requests(keeping: nil, selected: [second]).isEmpty)
        #expect(group.requests(keeping: first, selected: [first, second]).isEmpty)
        #expect(group.requests(keeping: first, selected: [linked]).isEmpty)
        #expect(group.requests(keeping: first, selected: [second]).map(\.url) == [second])
        #endif
    }

    @Test func aChosenSubfolderOfAPackageOrArchiveCannotBypassProtection() async throws {
        let fixture = Fixture()
        defer { fixture.remove() }
        for folder in ["Tool.app/Contents/Files", "Project.xcarchive/Products", "Private.photoslibrary/originals"] {
            let file = try fixture.file(folder + "/a")
            _ = try fixture.file(folder + "/b")
            let result = await ExactCopyScanner.scan(in: file.deletingLastPathComponent())
            #expect(result.incomplete && result.groups.isEmpty)
        }
    }

    @Test func largeFilesWithEqualFirstAndLastChunksStillNeedEqualContents() async throws {
        let fixture = Fixture()
        defer { fixture.remove() }
        var data = Data(repeating: 82, count: 1_300_341)
        let original = try fixture.file("Original", bytes: data)
        let copy = try fixture.file("Copy", bytes: data)
        data[700_001] = 0
        _ = try fixture.file("Edited", bytes: data)
        let result = await ExactCopyScanner.scan(in: fixture.downloads)
        #expect(result.groups.count == 1)
        #expect(Set(try #require(result.groups.first).files.map(\.url)) == [original, copy])
    }

    @Test func refusesCloudPlaceholdersAndTruncatedOrCancelledReads() async throws {
        let f = Fixture()
        defer { f.remove() }
        let a = try f.file("sample")
        _ = try f.file("other")
        var info = try #require(readSortStat(a.path))
        info.st_flags |= UInt32(SF_DATALESS)
        #expect(!ExactCopyScanner.isLocalFile(info))
        let partial = await ExactCopyScanner.scan(in: f.downloads, limit: 1)
        #expect(partial.incomplete && partial.groups.isEmpty)
        let task = Task { await ExactCopyScanner.scan(in: f.downloads) }
        task.cancel()
        let stopped = await task.value
        #expect(stopped.groups.isEmpty && stopped.incomplete)
    }

    #if !ROOM_APP_STORE
    enum Edit: CaseIterable { case none, newKeeper, newCopy, noKeeper, becameLink, conflictingKeepers }

    @Test(arguments: Edit.allCases)
    func rechecksEveryPairImmediatelyBeforeTrash(_ edit: Edit) async throws {
        let f = Fixture()
        defer { f.remove() }
        let a = try f.file("Original")
        let b = try f.file("Other")
        let group = try #require(await ExactCopyScanner.scan(in: f.downloads).groups.first)
        var requests = group.requests(keeping: a, selected: [b])
        #expect(requests.count == 1)
        switch edit {
        case .none: break
        case .newKeeper, .newCopy:
            try Data(repeating: 23, count: 256_000).write(to: edit == .newKeeper ? a : b)
        case .noKeeper: try FileManager.default.removeItem(at: a)
        case .becameLink: try FileManager.default.linkItem(at: a, to: f.downloads.appendingPathComponent("third"))
        case .conflictingKeepers: requests += group.requests(keeping: b, selected: [a])
        }
        let outside = f.root.appendingPathComponent("FixtureTrash")
        let engine = FolderTrashEngine(home: f.root, directory: f.root.appendingPathComponent("receipts"), trash: { item in
            try FileManager.default.moveItem(at: item, to: outside)
            return outside
        })
        let result = try await engine.move(requests, origin: "copies")
        #expect(result.movedCount == (edit == .none ? 1 : 0))
        #expect(FileManager.default.fileExists(atPath: b.path) == (edit != .none))
        #expect(FileManager.default.fileExists(atPath: a.path) == (edit != .noKeeper))
        if edit == .none {
            let restored = await engine.restore(receiptID: result.id)
            #expect(restored?.items.first?.status == .restored)
        }
    }
    #endif
}
