#if !ROOM_APP_STORE
import Darwin
import Foundation
import Testing
@testable import RoomCore

@Suite("Interrupted share cleanup")
struct CopyShareJournalTests {
    typealias Fixture = ExactCopyScannerTests.Fixture

    private func journal(_ f: Fixture) -> CopyShareJournal {
        CopyShareJournal(records: f.root.appendingPathComponent("receipts"))
    }

    /// What a crash leaves: Room's hidden folder beside the file, holding one copy.
    private func leftover(_ f: Fixture, beside file: URL, bytes: Data) throws -> URL {
        let staging = file.deletingLastPathComponent().appendingPathComponent(CopyShareJournal.prefix + UUID().uuidString)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: false)
        try bytes.write(to: staging.appendingPathComponent(file.lastPathComponent))
        return staging
    }

    @Test func aCopyIdenticalToTheFileGoesAndTheFileStays() throws {
        let f = Fixture()
        defer { f.remove() }
        let file = try f.file("b")
        let staging = try leftover(f, beside: file, bytes: try Data(contentsOf: file))
        let notes = journal(f)
        #expect(notes.add(staging: staging, path: file, process: 0))
        #expect(notes.sweep().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: staging.path))
        #expect(try Data(contentsOf: file) == Data(repeating: 42, count: 256_000))
        #expect(notes.entries.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: notes.file.path))
    }

    @Test func aCopyThatDiffersIsKept() throws {
        let f = Fixture()
        defer { f.remove() }
        let file = try f.file("b")
        let staging = try leftover(f, beside: file, bytes: Data("An older version".utf8))
        let notes = journal(f)
        #expect(notes.add(staging: staging, path: file, process: 0))
        #expect(notes.sweep() == [URL(fileURLWithPath: staging.path, isDirectory: true)])
        #expect(try Data(contentsOf: staging.appendingPathComponent("b")) == Data("An older version".utf8))
        #expect(notes.entries.count == 1)
        // Nothing at the path is no reason to delete the only copy.
        try FileManager.default.removeItem(at: file)
        #expect(notes.sweep().count == 1)
        #expect(FileManager.default.fileExists(atPath: staging.appendingPathComponent("b").path))
    }

    @Test func onlyRoomsOwnFoldersBesideTheFileAreTouched() throws {
        let f = Fixture()
        defer { f.remove() }
        let file = try f.file("b")
        let stranger = f.downloads.appendingPathComponent("not-room")
        try FileManager.default.createDirectory(at: stranger, withIntermediateDirectories: false)
        try Data(contentsOf: file).write(to: stranger.appendingPathComponent("b"))
        let elsewhere = try f.file("other/" + CopyShareJournal.prefix + "x/b")
        let notes = journal(f)
        #expect(notes.add(staging: stranger, path: file, process: 0))
        #expect(notes.add(staging: elsewhere.deletingLastPathComponent(), path: file, process: 0))
        #expect(notes.sweep().count == 2)
        #expect(FileManager.default.fileExists(atPath: stranger.appendingPathComponent("b").path))
        #expect(FileManager.default.fileExists(atPath: elsewhere.path))
    }

    @Test func aFolderAlreadyGoneOrEmptyIsForgotten() throws {
        let f = Fixture()
        defer { f.remove() }
        let file = try f.file("b")
        let empty = file.deletingLastPathComponent().appendingPathComponent(CopyShareJournal.prefix + "empty")
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: false)
        let notes = journal(f)
        #expect(notes.add(staging: empty, path: file, process: 0))
        #expect(notes.add(staging: file.deletingLastPathComponent().appendingPathComponent(CopyShareJournal.prefix + "gone"),
                          path: file, process: 0))
        #expect(notes.sweep().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: empty.path))
    }

    @Test func aRoomStillRunningOrADiskNotThereIsLeftForLater() throws {
        let f = Fixture()
        defer { f.remove() }
        let file = try f.file("b")
        let live = try leftover(f, beside: file, bytes: try Data(contentsOf: file))
        let notes = journal(f)
        // This test's own process is running, as another Room mid-share would be.
        #expect(notes.add(staging: live, path: file))
        let away = URL(fileURLWithPath: "/Volumes/Room-\(UUID().uuidString)/Project", isDirectory: true)
        #expect(notes.add(staging: away.appendingPathComponent(CopyShareJournal.prefix + "x"),
                          path: away.appendingPathComponent("b"), process: 0))
        #expect(notes.sweep().isEmpty)
        #expect(FileManager.default.fileExists(atPath: live.appendingPathComponent("b").path))
        #expect(notes.entries.count == 2)
    }

    @Test func anUnreadableJournalIsSetAsideNotOverwritten() throws {
        let f = Fixture()
        defer { f.remove() }
        let file = try f.file("b")
        let notes = journal(f)
        try FileManager.default.createDirectory(at: notes.file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("not a journal".utf8).write(to: notes.file)
        #expect(notes.add(staging: file.deletingLastPathComponent().appendingPathComponent(CopyShareJournal.prefix + "y"),
                          path: file, process: 0))
        let names = try FileManager.default.contentsOfDirectory(atPath: notes.file.deletingLastPathComponent().path)
        #expect(names.contains { $0.hasPrefix("share-staging.unreadable-") })
        #expect(notes.entries.count == 1)
    }

    @Test func aShareNotesItsFolderWhileItRunsAndForgetsItAfter() async throws {
        let f = Fixture()
        defer { f.remove() }
        let a = try f.file("a")
        let b = try f.file("b")
        let sharing = CopySharing(home: f.root, records: f.root.appendingPathComponent("receipts"))
        let report = await ExactCopyScanner.scan(in: f.downloads)
        let pair = try #require(await sharing.plan(in: f.downloads, groups: report.groups).pairs.first)
        let notes = sharing.journal
        var during: [CopyShareJournal.Entry] = []
        let outcome = CopyShareTransaction.perform(pair, stop: .init(), swap: { from, to, name in
            during = notes.entries
            return renameatx_np(from, name, to, name, UInt32(RENAME_SWAP)) == 0
        }, journal: notes, authorize: { true })
        guard case .shared = outcome else { Issue.record("Share did not finish"); return }
        #expect(during.count == 1)
        #expect(during.first?.path == pair.file.url.roomWithoutSystemAliases.path)
        #expect(notes.entries.isEmpty)
        #expect(try Data(contentsOf: a) == Data(contentsOf: b))
        #expect(try FileManager.default.contentsOfDirectory(atPath: f.downloads.path).sorted() == ["a", "b"])
    }
}
#endif
