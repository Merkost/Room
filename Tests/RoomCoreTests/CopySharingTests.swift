#if !ROOM_APP_STORE
import Darwin
import Foundation
import Testing
@testable import RoomCore

@Suite("Share space on APFS")
struct CopySharingTests {
    typealias Fixture = ExactCopyScannerTests.Fixture

    private func engine(_ f: Fixture) -> CopySharing {
        CopySharing(home: f.root, records: f.root.appendingPathComponent("receipts"))
    }

    private func plan(_ f: Fixture, protecting paths: [RoomProtectionPath] = []) async -> CopySharePlan {
        let scan = await ExactCopyScanner.scan(in: f.downloads)
        return await engine(f).plan(in: f.downloads, groups: scan.groups, protecting: paths)
    }

    @Test func choosingAFolderInsideARepositoryDoesNotBypassWorktreeChecks() async throws {
        let f = Fixture()
        defer { f.remove() }
        _ = try f.file("Project/Assets/a.png")
        _ = try f.file("Project/Assets/b.png")
        let git = f.downloads.appendingPathComponent("Project/.git", isDirectory: true)
        try FileManager.default.createDirectory(at: git, withIntermediateDirectories: false)
        let folder = f.downloads.appendingPathComponent("Project/Assets", isDirectory: true)
        let report = await ExactCopyScanner.scan(in: folder)
        #expect(report.groups.count == 1)
        #expect(await engine(f).plan(in: folder, groups: report.groups).pairs.isEmpty)
    }

    @Test func openFilesAndSharedWritableDestinationsAreNotOffered() async throws {
        let f = Fixture()
        defer { f.remove() }
        _ = try f.file("a")
        let b = try f.file("sub/b")
        let doc = try FileHandle(forUpdating: b)
        #expect(await plan(f).pairs.isEmpty)
        try doc.close()
        #expect(await plan(f).pairs.count == 1)
        try #require(chmod(b.deletingLastPathComponent().path, 0o777) == 0)
        #expect(await plan(f).pairs.isEmpty)
    }

    @Test func reviewCountsOnlyExtraPhysicalStorageAndLeavesPathsUntouched() async throws {
        let f = Fixture()
        defer { f.remove() }
        let a = try f.file("a")
        let b = try f.file("b")
        let c = try f.file("c")
        let original = try #require(readSortStat(a.path))
        let beforeB = try #require(readSortStat(b.path))
        let beforeC = try #require(readSortStat(c.path))
        let result = await plan(f)
        #expect(result.pairs.map(\.source.url) == [a, a])
        #expect(result.pairs.map(\.file.url) == [b, c])
        #expect(result.bytes == (beforeB.st_blocks + beforeC.st_blocks) * 512)
        #expect(result.bytes > 0)
        #expect(readSortStat(a.path)?.st_ino == original.st_ino)
        #expect(readSortStat(b.path)?.st_ino == beforeB.st_ino)
        #expect(readSortStat(c.path)?.st_ino == beforeC.st_ino)
        #expect(await plan(f, protecting: [RoomProtectionPath(f.downloads.path)]).pairs.isEmpty)
    }

    @Test func anExistingCloneIsAFreeSourceAndNeverCountedAgain() async throws {
        let f = Fixture()
        defer { f.remove() }
        let privateCopy = try f.file("a")
        let b = try f.file("b")
        let c = f.downloads.appendingPathComponent("c")
        try #require(clonefile(b.path, c.path, 0) == 0)
        let result = await plan(f)
        #expect(result.pairs.map(\.file.url) == [privateCopy])
        #expect(result.pairs.first?.source.url == b)
        #expect(result.bytes == Reclaim.privateBytes(of: privateCopy.roomWithoutSystemAliases))
        try FileManager.default.removeItem(at: privateCopy)
        let shared = await plan(f)
        #expect(shared.pairs.isEmpty)
        #expect(shared.alreadyShared > 0)
    }

    @Test func aPreferredSourceIsNeverSilentlyReplacedAndProtectionsAreSymmetric() async throws {
        let f = Fixture()
        defer { f.remove() }
        let one = try f.file("one")
        let two = try f.file("two")
        let groups = await ExactCopyScanner.scan(in: f.downloads).groups
        let group = try #require(groups.first)
        let result = await engine(f).plan(in: f.downloads, groups: groups, keepers: [group.id: two])
        #expect(result.pairs.map(\.file.url) == [one])
        #expect(result.pairs.map(\.source.url) == [two])
        for file in [one, two] {
            let held = await engine(f).plan(in: f.downloads, groups: groups,
                protecting: [RoomProtectionPath(file.path)], keepers: [group.id: two])
            #expect(held.pairs.isEmpty)
        }
        let other = f.root.appendingPathComponent("elsewhere")
        #expect(await engine(f).plan(in: other, groups: groups).pairs.isEmpty)
        #expect(await CopySharing(home: f.root, records: f.downloads).plan(in: f.downloads, groups: groups).pairs.isEmpty)
    }
}
#endif
