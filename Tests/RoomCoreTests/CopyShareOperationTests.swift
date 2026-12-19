#if !ROOM_APP_STORE
import Darwin
import Foundation
import Synchronization
import Testing
@testable import RoomCore

@Suite("APFS copy transactions")
struct CopyShareOperationTests {
    typealias Fixture = ExactCopyScannerTests.Fixture

    private func engine(_ f: Fixture) -> CopySharing {
        CopySharing(home: f.root, records: f.root.appendingPathComponent("receipts"))
    }

    private func plan(_ f: Fixture) async -> CopySharePlan {
        let report = await ExactCopyScanner.scan(in: f.downloads)
        return await engine(f).plan(in: f.downloads, groups: report.groups)
    }

    @Test func onlyReviewedCopiesShareBlocksAndEachRemainsIndependentlyEditable() async throws {
        let f = Fixture()
        defer { f.remove() }
        let bytes = Data(repeating: 98, count: 1_326_333)
        let a = try f.file("a", bytes: bytes)
        let b = try f.file("b", bytes: bytes)
        let c = try f.file("c", bytes: bytes)
        let before = try #require(readSortStat(b.path))
        let first = try #require(readSortStat(a.path))
        let untouched = try #require(readSortStat(c.path))
        let review = await plan(f)
        let result = await engine(f).share(review, selected: [b])
        #expect(result.shared == 1)
        #expect(result.bytes == before.st_blocks * 512)
        #expect(result.skipped == 0)
        #expect(result.recovery == nil)
        let after = try #require(readSortStat(b.path))
        #expect(after.st_ino != first.st_ino)
        #expect(after.st_ino != before.st_ino)
        #expect(after.st_nlink == 1)
        #expect(readSortStat(a.path)?.st_ino == first.st_ino)
        #expect(readSortStat(c.path)?.st_ino == untouched.st_ino)
        #expect(Reclaim.privateBytes(of: b.roomWithoutSystemAliases) == 0)
        #expect(Reclaim.privateBytes(of: a.roomWithoutSystemAliases) == 0)
        #expect(try Data(contentsOf: b) == bytes)
        let handle = try FileHandle(forWritingTo: b)
        try handle.write(contentsOf: [0x58, 0x59])
        try handle.close()
        #expect(try Data(contentsOf: a) == bytes)
        #expect(try Data(contentsOf: b).prefix(2) == Data([0x58, 0x59]))
        #expect(try Set(FileManager.default.contentsOfDirectory(atPath: f.downloads.path)) == ["a", "b", "c"])
    }

    @Test func preservesDatesModeOwnerAndAttributes() async throws {
        let f = Fixture()
        defer { f.remove() }
        let a = try f.file("a")
        let b = try f.file("b")
        for file in [a, b] {
            try #require(chmod(file.path, 0o640) == 0)
            try #require(setxattr(file.path, "org.example.RoomLabel", "Blue", 4, 0, 0) == 0)
        }
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_693_544_823)],
                                              ofItemAtPath: b.path)
        let before = try #require(readSortStat(b.path))
        // Finder's Date Added, as raw bytes.
        func added() -> [UInt8]? {
            var request = attrlist()
            request.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
            request.commonattr = UInt32(ATTR_CMN_ADDEDTIME)
            let count = 4 + MemoryLayout<timespec>.size
            var bytes = [UInt8](repeating: 0, count: count)
            guard getattrlist(b.path, &request, &bytes, count, 0) == 0,
                  bytes.withUnsafeBytes({ $0.loadUnaligned(as: UInt32.self) }) == count else { return nil }
            return Array(bytes.dropFirst(4))
        }
        let addedBefore = try #require(added())
        try await Task.sleep(for: .milliseconds(20))
        let result = await engine(f).share(await plan(f), selected: [b])
        #expect(result.shared == 1)
        // Finder's Date Added stays, though the clone was made in another folder.
        #expect(added() == addedBefore)
        let now = try #require(readSortStat(b.path))
        #expect(now.st_uid == before.st_uid && now.st_gid == before.st_gid)
        #expect(now.st_mode == before.st_mode && now.st_flags == before.st_flags)
        #expect(now.st_mtimespec.tv_sec == before.st_mtimespec.tv_sec)
        #expect(now.st_mtimespec.tv_nsec == before.st_mtimespec.tv_nsec)
        #expect(now.st_birthtimespec.tv_sec == before.st_birthtimespec.tv_sec)
        #expect(now.st_birthtimespec.tv_nsec == before.st_birthtimespec.tv_nsec)
        var label = [UInt8](repeating: 0, count: 4)
        #expect(getxattr(b.path, "org.example.RoomLabel", &label, 4, 0, 0) == 4)
        #expect(String(decoding: label, as: UTF8.self) == "Blue")
    }

    @Test func aBatchCanShareManyCopiesWithOneSourceAndRescanIsIdempotent() async throws {
        let f = Fixture()
        defer { f.remove() }
        let a = try f.file("a")
        let b = try f.file("b")
        let c = try f.file("sub/c")
        let original = try #require(readSortStat(a.path))
        let review = await plan(f)
        let result = await engine(f).share(review, selected: [b, c])
        #expect(result.shared == 2)
        #expect(result.bytes == review.bytes)
        #expect(readSortStat(a.path)?.st_ino == original.st_ino)
        #expect(await plan(f).pairs.isEmpty)
        let again = await engine(f).share(review, selected: [b, c])
        #expect(again.shared == 0 && again.bytes == 0)
        #expect(try FileManager.default.contentsOfDirectory(atPath: c.deletingLastPathComponent().path) == ["c"])
    }

    enum Change: CaseIterable {
        case editSource, editOther, replaceSource, replaceOther, addLink, linkedParent, alias, locked, open,
             protectedSource, protectedCopy, differentPermissions, differentAttribute, noSelection, unreviewed
    }

    @Test(arguments: Change.allCases)
    func changedOrUnavailableFilesStayExactlyWhereTheyAre(_ change: Change) async throws {
        let f = Fixture()
        defer { f.remove() }
        let a = try f.file("a")
        let b = try f.file("sub/b")
        if change == .differentAttribute {
            try #require(setxattr(b.path, "org.example.RoomLabel", "Blue", 4, 0, 0) == 0)
        } else if change == .differentPermissions {
            try #require(chmod(a.path, 0o644) == 0 && chmod(b.path, 0o600) == 0)
        }
        let reviewed = await plan(f)
        if change == .differentPermissions || change == .differentAttribute {
            #expect(reviewed.pairs.isEmpty)
        }
        let other = f.downloads.appendingPathComponent("other")
        let files = FileManager.default
        var protected: [RoomProtectionPath] = []
        var selection: Set<URL> = [b]
        var held: Int32 = -1
        defer { if held >= 0 { close(held) } }
        switch change {
        case .editSource, .editOther:
            try Data(repeating: 91, count: 256_000).write(to: change == .editSource ? a : b)
        case .replaceSource, .replaceOther:
            let url = change == .replaceSource ? a : b
            try Data(contentsOf: url).write(to: url, options: .atomic)
        case .addLink: try files.linkItem(at: b, to: other)
        case .linkedParent:
            try files.moveItem(at: b.deletingLastPathComponent(), to: other)
            try files.createSymbolicLink(at: b.deletingLastPathComponent(), withDestinationURL: other)
        case .alias:
            try files.moveItem(at: b, to: other)
            try files.createSymbolicLink(at: b, withDestinationURL: other)
        case .locked, .open:
            held = open(b.path, O_RDONLY | O_NONBLOCK | (change == .locked ? O_EXLOCK : 0))
            try #require(held >= 0)
        case .protectedSource, .protectedCopy: protected = [RoomProtectionPath(change == .protectedSource ? a.path : b.path)]
        case .differentPermissions, .differentAttribute: break
        case .noSelection: selection = []
        case .unreviewed: selection.insert(a)
        }
        let before = try #require(readSortStat(b.path))
        let original = try #require(readSortStat(a.path))
        let originalData = try Data(contentsOf: a)
        let copyData = try Data(contentsOf: b)
        let result = await engine(f).share(reviewed, selected: selection, protecting: protected)
        #expect(result.shared == 0 && result.bytes == 0)
        #expect(readSortStat(b.path)?.st_ino == before.st_ino)
        #expect(readSortStat(a.path)?.st_ino == original.st_ino)
        #expect(try Data(contentsOf: a) == originalData)
        #expect(try Data(contentsOf: b) == copyData)
    }

    @Test func noReviewForDatabasesKeysOrSyncedFolders() async throws {
        let f = Fixture()
        defer { f.remove() }
        _ = try f.file("a")
        _ = try f.file("b.sqlite")
        _ = try f.file("bundle.key")
        _ = try f.file("live.db-wal")
        _ = try f.file("Keychain.p12")
        #expect(await plan(f).pairs.isEmpty)
    }

    @Test func changingTheFileImmediatelyBeforeTheSwapLeavesNewDataAlone() async throws {
        let f = Fixture()
        defer { f.remove() }
        _ = try f.file("a")
        let b = try f.file("b")
        let pair = try #require(await plan(f).pairs.first)
        let edited = Data(repeating: 51, count: 256_000)
        let outcome = CopyShareTransaction.perform(pair, stop: .init()) {
            (try? edited.write(to: b, options: .atomic)) != nil
        }
        guard case .skipped = outcome else { Issue.record("Changed file was accepted"); return }
        #expect(try Data(contentsOf: b) == edited)
        #expect(try Set(FileManager.default.contentsOfDirectory(atPath: f.downloads.path)) == ["a", "b"])
    }

    @Test func detectsADocumentOpenedAfterTheFirstItemInABatch() async throws {
        let f = Fixture()
        defer { f.remove() }
        _ = try f.file("a")
        let b = try f.file("b")
        let c = try f.file("c")
        let inode = readSortStat(c.path)?.st_ino
        let held = Mutex<Int32>(-1)
        defer { held.withLock { if $0 >= 0 { close($0) } } }
        let review = await plan(f)
        let result = await engine(f).share(review, selected: [b, c]) { position in
            if position == 1 { held.withLock { $0 = open(c.path, O_RDWR) } }
        }
        #expect(held.withLock { $0 } >= 0)
        #expect(result.shared == 1 && result.skipped == 1)
        #expect(readSortStat(c.path)?.st_ino == inode)
    }

    @Test func rollbackNeverPromotesAnUnrecognizedStagedFile() async throws {
        let f = Fixture()
        defer { f.remove() }
        let a = try f.file("a")
        let b = try f.file("b")
        let pair = try #require(await plan(f).pairs.first)
        var exchanged = false
        let outcome = CopyShareTransaction.perform(pair, stop: .init(), swap: { from, to, name in
            guard renameatx_np(from, name, to, name, UInt32(RENAME_SWAP)) == 0 else { return false }
            if !exchanged {
                exchanged = true
                _ = renameat(from, name, from, "saved-original")
                let stranger = openat(from, name, O_CREAT | O_EXCL | O_WRONLY, 0o600)
                if stranger >= 0 { close(stranger) }
            }
            return true
        }, authorize: { true })
        #expect(exchanged)
        #expect(try Data(contentsOf: b) == Data(contentsOf: a))
        guard case let .recover(url) = outcome else { Issue.record("No recovery location"); return }
        #expect(try Data(contentsOf: url.deletingLastPathComponent().appendingPathComponent("saved-original"))
                == Data(contentsOf: a))
    }

    @Test func aNewCloneOfTheDestinationInvalidatesTheSavingsBeforeReplacement() async throws {
        let f = Fixture()
        defer { f.remove() }
        _ = try f.file("a")
        let b = try f.file("b")
        let c = f.downloads.appendingPathComponent("external")
        let inode = readSortStat(b.path)?.st_ino
        let pair = try #require(await plan(f).pairs.first)
        let outcome = CopyShareTransaction.perform(pair, stop: .init()) {
            clonefile(b.path, c.path, 0) == 0
        }
        #expect(FileManager.default.fileExists(atPath: c.path))
        #expect(readSortStat(b.path)?.st_ino == inode)
        guard case .skipped = outcome else { Issue.record("Counted blocks already shared elsewhere"); return }
    }

    enum Interruption: CaseIterable { case cancelled, rollbackRefused, newDestination, savedViaOldDescriptor }

    @Test(arguments: Interruption.allCases)
    func interruptedExchangeKeepsEveryVersion(_ interruption: Interruption) async throws {
        let f = Fixture()
        defer { f.remove() }
        let a = try f.file("a")
        let b = try f.file("b")
        let before = try #require(readSortStat(b.path))
        let pair = try #require(await plan(f).pairs.first)
        let stop = DeveloperProjectScanner.StopFlag()
        let saved = Data("An edit during replacement".utf8)
        var swapped = false
        let outcome = CopyShareTransaction.perform(pair, stop: stop, swap: { from, to, name in
            if swapped && interruption == .rollbackRefused { return false }
            guard renameatx_np(from, name, to, name, UInt32(RENAME_SWAP)) == 0 else { return false }
            if !swapped {
                swapped = true
                switch interruption {
                case .newDestination: try? saved.write(to: b, options: .atomic)
                case .savedViaOldDescriptor:
                    let fd = openat(from, name, O_WRONLY | O_TRUNC)
                    if fd >= 0 { _ = saved.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }; close(fd) }
                case .cancelled, .rollbackRefused: stop.stop()
                }
            }
            return true
        }, authorize: { true })
        #expect(swapped)
        if interruption == .rollbackRefused || interruption == .newDestination {
            guard case let .recover(url) = outcome else { Issue.record("Lost recovery location"); return }
            #expect(readSortStat(url.path)?.st_ino == before.st_ino)
            #expect(try Data(contentsOf: url) == Data(contentsOf: a))
            if interruption == .newDestination { #expect(try Data(contentsOf: b) == saved) }
        } else {
            guard case .skipped = outcome else { Issue.record("Failed to roll back"); return }
            #expect(readSortStat(b.path)?.st_ino == before.st_ino)
            if interruption == .savedViaOldDescriptor { #expect(try Data(contentsOf: b) == saved) }
            #expect(try Set(FileManager.default.contentsOfDirectory(atPath: f.downloads.path)) == ["a", "b"])
        }
    }

    @Test func cancellationBeforeWorkNeverTouchesAFile() async throws {
        let f = Fixture()
        defer { f.remove() }
        _ = try f.file("a")
        let b = try f.file("b")
        let before = try #require(readSortStat(b.path))
        let reviewed = await plan(f)
        let result = await Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await engine(f).share(reviewed, selected: [b])
        }.value
        #expect(result.cancelled)
        #expect(result.shared == 0 && result.bytes == 0)
        #expect(readSortStat(b.path)?.st_ino == before.st_ino)
    }
}
#endif
