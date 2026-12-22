import Darwin
import Foundation
import Testing
@testable import RoomCore

struct FolderTrashEngineTests {
    private func sandbox() throws -> (home: URL, trash: URL, receipts: URL, root: URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("FolderTrash-\(UUID().uuidString)", isDirectory: true)
            .resolvingSymlinksInPath()
        let home = root.appendingPathComponent("home", isDirectory: true)
        let trash = root.appendingPathComponent("trash", isDirectory: true)
        let receipts = root.appendingPathComponent("receipts", isDirectory: true)
        for url in [home, trash, receipts] { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
        return (home, trash, receipts, root)
    }

    private func engine(_ box: (home: URL, trash: URL, receipts: URL, root: URL)) -> FolderTrashEngine {
        let trash = box.trash
        return FolderTrashEngine(home: box.home, directory: box.receipts) { source in
            let destination = trash.appendingPathComponent(source.lastPathComponent + "-" + UUID().uuidString, isDirectory: true)
            try FileManager.default.moveItem(at: source, to: destination)
            return destination
        }
    }

    private func folder(_ name: String, in parent: URL) throws -> URL {
        let url = parent.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try Data(repeating: 1, count: 64).write(to: url.appendingPathComponent("file"))
        return url
    }

    private func request(_ url: URL, bytes: Int64 = 1_000) throws -> FolderTrashRequest {
        let id = try #require(FolderTrashEngine.identity(of: url))
        return FolderTrashRequest(url: url, bytes: bytes, device: id.device, inode: id.inode)
    }

    @Test func savedAccessMustPointAtTheSameItem() throws {
        let box = try sandbox()
        defer { try? FileManager.default.removeItem(at: box.root) }
        // A bookmark resolves to the /private spelling of a temporary folder. The real Trash has no such alias.
        let trash = box.trash.roomWithoutSystemAliases
        let inTrash = try folder("One", in: trash)
        let id = try #require(FolderTrashEngine.identity(of: inTrash))
        var item = FolderTrashItem(originalPath: box.home.appendingPathComponent("One").path, trashPath: inTrash.path,
                                   bytes: 1, device: id.device, inode: id.inode, status: .trashed, message: nil)
        #expect(!FolderTrashEngine.savedTrashAccessWorks(item), "nothing was saved")
        // Made the way the App Store edition makes it as the item reaches Trash.
        item.trashAccessBookmark = try inTrash.bookmarkData(options: [.withSecurityScope],
            includingResourceValuesForKeys: nil, relativeTo: nil)
        #expect(FolderTrashEngine.savedTrashAccessWorks(item))
        var other = item
        other.inode += 1
        #expect(!FolderTrashEngine.savedTrashAccessWorks(other), "the receipt names another item")

        try FileManager.default.moveItem(at: inTrash, to: trash.appendingPathComponent("Renamed"))
        #expect(!FolderTrashEngine.savedTrashAccessWorks(item), "it is no longer at its place in Trash")
        _ = try folder("One", in: trash)
        #expect(!FolderTrashEngine.savedTrashAccessWorks(item), "another item took the path")
    }

    @Test(arguments: [false, true])
    func sortDoesNotObserveThroughADatalessParent(failedRead: Bool) throws {
        let box = try sandbox()
        defer { try? FileManager.default.removeItem(at: box.root) }
        let parent = try folder("Cloud", in: box.home)
        let child = parent.appendingPathComponent("file")
        let originalPolicy = getiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD)
        var readPaths: [String] = []
        var remaining = 20
        let observed = FolderTrashEngine.observe(child, offering: nil, under: box.home, remaining: &remaining,
            readStat: { path in
                readPaths.append(path)
                #expect(getiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD)
                        == IOPOL_MATERIALIZE_DATALESS_FILES_OFF)
                var info = stat()
                guard lstat(path, &info) == 0 else { return nil }
                if path == parent.path {
                    if failedRead { return nil }
                    info.st_flags |= UInt32(SF_DATALESS)
                }
                return info
            })
        #expect(observed == nil)
        #expect(readPaths.contains(parent.path))
        #expect(!readPaths.contains(child.path))
        #expect(getiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD) == originalPolicy)
    }

    @Test func aDatalessRegularFileMakesAnOtherwiseLocalFolderIneligibleForSort() throws {
        let box = try sandbox()
        defer { try? FileManager.default.removeItem(at: box.root) }
        let local = try folder("Local", in: box.home)
        let cloud = local.appendingPathComponent("Cloud.mov")
        try Data([1]).write(to: cloud)
        let cloudInode = try #require(FolderTrashEngine.identity(of: cloud)).inode
        var remaining = 20
        let observation = FolderTrashEngine.observe(local, offering: .untouched, under: box.home, remaining: &remaining,
            readStat: { path in
                var info = stat()
                guard lstat(path, &info) == 0 else { return nil }
                if info.st_ino == cloudInode { info.st_flags |= UInt32(SF_DATALESS) }
                return info
            })
        #expect(observation == nil)
    }

    @Test(arguments: [false, true])
    func sortRejectsAFailedReadOfTheDateAdded(installer: Bool) throws {
        let box = try sandbox()
        defer { try? FileManager.default.removeItem(at: box.root) }
        let file = box.home.appendingPathComponent(installer ? "Setup.dmg" : "Clip.mov")
        try Data([1]).write(to: file)
        var remaining = 20
        let observation = FolderTrashEngine.observe(file, offering: installer ? .installer : .untouched,
            under: box.home, remaining: &remaining, readDateAdded: { _ in throw CocoaError(.fileReadNoPermission) })
        #expect(observation == nil)
    }

    @Test(arguments: [false, true])
    func anUntouchedRequestRefusesAnEmptyFolder(stamped: Bool) async throws {
        let box = try sandbox()
        defer { try? FileManager.default.removeItem(at: box.root) }
        let folder = box.home.appendingPathComponent("Movies/Empty", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let id = try #require(FolderTrashEngine.identity(of: folder))
        let stamp = try #require(FolderTrashEngine.stamp(of: folder))
        let engine = FolderTrashEngine(home: box.home, directory: box.receipts, trash: { source in
            let destination = box.trash.appendingPathComponent(source.lastPathComponent)
            try FileManager.default.moveItem(at: source, to: destination)
            return destination
        }, now: { Date().addingTimeInterval(400 * 86_400) })
        let receipt = try await engine.move([.init(url: folder, bytes: 1, device: id.device, inode: id.inode,
                                                  offer: .untouched, expectedStamp: stamped ? stamp : nil)])
        #expect(receipt.items.first?.status == .failed)
        #expect(FileManager.default.fileExists(atPath: folder.path))
    }

    @Test func protectedRoomsHaveNoTick() {
        let home = URL(fileURLWithPath: "/Users/someone", isDirectory: true)
        func p(_ path: String) -> FolderProtection? { FolderTrashEngine.protection(for: URL(fileURLWithPath: path), home: home) }
        #expect(p("/Users/someone/Movies/Old renders") == nil, "inside a standard folder stays selectable")
        #expect(p("/Users/someone/Developer/old-project") == nil)
        #expect(p("/Users/someone") == .home)
        #expect(p("/Users/someone/Library") == .library)
        #expect(p("/Users/someone/Library/Application Support/Foo") == .library)
        #expect(p("/Users/someone/Applications") == .library)
        for name in ["Desktop", "Documents", "Downloads", "Movies", "Music", "Pictures", "Public", "movies"] {
            #expect(p("/Users/someone/\(name)") == .standardFolder, "\(name) at the home root never moves")
        }
        #expect(p("/Users/someone/Dropbox") == .cloud)
        #expect(p("/Users/someone/OneDrive - Work") == .cloud)
        #expect(p("/Users/someone/Google Drive") == .cloud)
        #expect(p("/Users/someone/Dropbox/old") == nil, "contents of a synced folder can still be reviewed")
        #expect(p("/Users/someone/library") == .library, "case does not matter on APFS")
        #expect(p("/USERS/SOMEONE/Developer") == nil, "a case variant of home is still home")
        #expect(p("/Users/someone/.config") == .hidden)
        #expect(p("/Users/someone/Pictures/Photos Library.photoslibrary") == .package)
        #expect(p("/Users/someone/Desktop/Tool.app") == .package)
        #expect(p("/Users/other/Movies") == .outsideHome)
        #expect(p("/Applications/Xcode.app") == .outsideHome)
        #expect(p("/Users/someonelse/Movies") == .outsideHome, "a prefix is not a parent")
        #expect(FolderProtection.library.sentence(name: "Library") == "Room will not move Library")
    }

    @Test func movesToTrashWithAReceiptAndRestores() async throws {
        let box = try sandbox()
        defer { try? FileManager.default.removeItem(at: box.root) }
        let movies = try folder("Old renders", in: box.home)
        let engine = engine(box)
        let receipt = try await engine.move([try request(movies, bytes: 88_000_000_000)])
        #expect(receipt.items.first?.status == .trashed)
        #expect(receipt.trashedBytes == 88_000_000_000 && receipt.canRestore)
        #expect(!FileManager.default.fileExists(atPath: movies.path))
        #expect(await engine.history().map(\.id) == [receipt.id], "the receipt is saved")

        let restored = try #require(await engine.restore(receiptID: receipt.id))
        #expect(restored.items.first?.status == .restored)
        #expect(FileManager.default.fileExists(atPath: movies.appendingPathComponent("file").path))
        #expect(!restored.canRestore)
    }

    @Test func interruptedFolderReceiptRemainsRecoverableUntilSaved() async throws {
        let box = try sandbox()
        defer { try? FileManager.default.removeItem(at: box.root) }
        let original = try folder("Build", in: box.home)
        let blocked = URL(fileURLWithPath: box.receipts.path, isDirectory: false)
        let mover = FolderTrashEngine(home: box.home, directory: box.receipts) { source in
            let destination = box.trash.appendingPathComponent("Build")
            try FileManager.default.moveItem(at: source, to: destination)
            try FileManager.default.moveItem(at: box.receipts, to: box.root.appendingPathComponent("parked"))
            try Data("unwritable".utf8).write(to: blocked)
            return destination
        }
        let receipt = try await mover.move([try request(original)])
        try #require(receipt.receiptWriteFailed && receipt.movedCount == 1)
        let recovery = engine(box)
        #expect(await recovery.history() == [receipt])
        try FileManager.default.removeItem(at: blocked)
        let saved = try #require(await recovery.restore(receiptID: receipt.id, scope: .only(receipt.items)))
        #expect(saved.restoredCount == 1 && !saved.receiptWriteFailed)
        #expect(FileManager.default.fileExists(atPath: original.path))
        #expect(await mover.history().first?.restoredCount == 1)
        try FileManager.default.removeItem(at: box.receipts)
        #expect(await mover.history().isEmpty)
    }

    @Test func vanishedOrDamagedReceiptsDoNotLeaveDeadRestoreLinks() async throws {
        let box = try sandbox()
        defer { try? FileManager.default.removeItem(at: box.root) }
        let original = try folder("Build", in: box.home)
        let window = engine(box)
        let receipt = try await window.move([try request(original)])
        let item = try #require(receipt.items.first)
        let trash = try #require(item.trashPath)
        let record = box.receipts.appendingPathComponent(receipt.id.uuidString + ".json")
        let saved = try Data(contentsOf: record)
        #expect(await window.history().map(\.id) == [receipt.id])
        try FileManager.default.removeItem(at: record)
        #expect(await window.history().isEmpty)
        #expect(await window.restore(receiptID: receipt.id, scope: .only([item])) == nil)
        try saved.write(to: record)
        #expect(await window.history().map(\.id) == [receipt.id])
        try Data("{".utf8).write(to: record, options: .atomic)
        #expect(await window.history().isEmpty)
        #expect(await window.restore(receiptID: receipt.id, scope: .only([item])) == nil)
        #expect(!FileManager.default.fileExists(atPath: original.path))
        #expect(FileManager.default.fileExists(atPath: trash))
    }

    @Test(arguments: [false, true])
    func refusesChangedTrashParentEvenWhenTheSameItemIsAtTheSamePath(link: Bool) async throws {
        let box = try sandbox()
        defer { try? FileManager.default.removeItem(at: box.root) }
        let bin = box.home.appendingPathComponent(".Trash", isDirectory: true)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: false)
        let source = try folder("Export", in: box.home)
        let inTrash = bin.appendingPathComponent("Export", isDirectory: true)
        let mover = FolderTrashEngine(home: box.home, directory: box.receipts) {
            try FileManager.default.moveItem(at: $0, to: inTrash)
            return inTrash
        }
        let receipt = try await mover.move([try request(source)])
        let item = try #require(receipt.items.first)
        try #require(item.trashParentInode != nil)
        let reader = FolderTrashEngine(home: box.home, directory: box.receipts)
        #expect(await reader.recoveryOptions(receipt)[item.originalPath] == .ready)
        let archive = box.root.appendingPathComponent("Archive", isDirectory: true)
        try FileManager.default.moveItem(at: bin, to: archive)
        if link {
            try FileManager.default.createSymbolicLink(at: bin, withDestinationURL: archive)
        } else {
            try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: false)
            try FileManager.default.moveItem(at: archive.appendingPathComponent("Export"), to: inTrash)
        }
        #expect(FolderTrashEngine.observation(receipt) == nil)
        #expect(await reader.verifiedTrashURL(receiptID: receipt.id, item: item) == nil)
        #expect(await reader.recoveryOptions(receipt)[item.originalPath] == .unavailable)
        let attempt = try #require(await reader.restore(receiptID: receipt.id, scope: .only([item])))
        #expect(attempt.restoredCount == 0)
        #expect(FileManager.default.fileExists(atPath: inTrash.appendingPathComponent("file").path))
        #expect(!FileManager.default.fileExists(atPath: source.path))
    }

    @Test func olderHomeTrashReceiptsRestoreButAnUnrelatedDirectoryIsNeverTrash() async throws {
        let box = try sandbox()
        defer { try? FileManager.default.removeItem(at: box.root) }
        let source = try folder("Export", in: box.home)
        var receipt = try await engine(box).move([try request(source)])
        let file = box.receipts.appendingPathComponent(receipt.id.uuidString + ".json")
        receipt.items[0].trashParentInode = nil
        let misplaced = try #require(receipt.items.first?.trashPath)
        let reader = FolderTrashEngine(home: box.home, directory: box.receipts)
        try JSONEncoder().encode(receipt).write(to: file, options: .atomic)
        let wrong = try #require(await reader.restore(receiptID: receipt.id, scope: .only(receipt.items)))
        #expect(wrong.restoredCount == 0)
        #expect(FileManager.default.fileExists(atPath: misplaced))
        let bin = box.home.appendingPathComponent(".Trash", isDirectory: true)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: false)
        let moved = bin.appendingPathComponent("Export", isDirectory: true)
        try FileManager.default.moveItem(at: URL(fileURLWithPath: misplaced), to: moved)
        receipt.items[0].trashPath = moved.path
        let data = try JSONEncoder().encode(receipt)
        #expect(!String(decoding: data, as: UTF8.self).contains("trashParentInode"))
        try data.write(to: file, options: .atomic)
        let restored = try #require(await reader.restore(receiptID: receipt.id, scope: .only(receipt.items)))
        #expect(restored.restoredCount == 1)
        #expect(FileManager.default.fileExists(atPath: source.appendingPathComponent("file").path))
    }

    @Test func chosenFolderUsesItsFullPathAndSurvivesAnotherRestore() async throws {
        let box = try sandbox()
        defer { try? FileManager.default.removeItem(at: box.root) }
        let a = try folder("Build", in: box.home.appendingPathComponent("First"))
        let b = try folder("Build", in: box.home.appendingPathComponent("Second"))
        let window = engine(box)
        let receipt = try await window.move([try request(a), try request(b)])
        try #require(receipt.movedCount == 2)
        let first = try #require(receipt.items.first { $0.originalPath == a.path })
        let second = try #require(receipt.items.first { $0.originalPath == b.path })
        var wrong = second
        wrong.trashPath = first.trashPath
        for selection in [[], [second, second], [wrong], [first, wrong]] {
            #expect(await window.restore(receiptID: receipt.id, scope: .only(selection)) == nil)
        }
        let restored = try #require(await engine(box).restore(receiptID: receipt.id, scope: .only([second])))
        #expect(!FileManager.default.fileExists(atPath: a.path))
        #expect(FileManager.default.fileExists(atPath: b.path))
        #expect(restored.items.first { $0.originalPath == a.path } == first)
        #expect(restored.restoredCount == 1 && restored.canRestore)
        #expect(await window.restore(receiptID: receipt.id, scope: .only([second])) == nil)
        let both = try #require(await window.restore(receiptID: receipt.id, scope: .only([first])))
        #expect(both.restoredCount == 2 && !both.canRestore)
        #expect(await engine(box).history().first?.restoredCount == 2)
    }

    @Test func refusesAFolderThatChangedSinceTheReview() async throws {
        let box = try sandbox()
        defer { try? FileManager.default.removeItem(at: box.root) }
        let docs = try folder("Notes", in: box.home)
        let before = try request(docs)
        try FileManager.default.removeItem(at: docs)
        _ = try folder("Notes", in: box.home)      // same name, a different folder now
        let receipt = try await engine(box).move([before])
        #expect(receipt.items.first?.status == .failed)
        #expect(FileManager.default.fileExists(atPath: docs.path), "nothing moved")
    }

    @Test func refusesProtectedOutsideAndLinkedFolders() async throws {
        let box = try sandbox()
        defer { try? FileManager.default.removeItem(at: box.root) }
        let library = try folder("Library", in: box.home)
        let outside = try folder("Elsewhere", in: box.root)
        let link = box.home.appendingPathComponent("Shortcut", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
        #expect(FolderTrashEngine.identity(of: link) == nil, "a link is not a folder Room can verify")
        let receipt = try await engine(box).move([try request(library), try request(outside)])
        #expect(receipt.items.allSatisfy { $0.status == .failed })
        #expect(FileManager.default.fileExists(atPath: library.path) && FileManager.default.fileExists(atPath: outside.path))
    }

    @Test func restoreLeavesTheFolderWhenSomethingTookItsPlace() async throws {
        let box = try sandbox()
        defer { try? FileManager.default.removeItem(at: box.root) }
        let downloads = try folder("Exports", in: box.home)
        let engine = engine(box)
        let receipt = try await engine.move([try request(downloads)])
        let path = try #require(receipt.items.first?.originalPath)
        #expect(await engine.recoveryOptions(receipt)[path] == .ready)
        _ = try folder("Exports", in: box.home)
        #expect(await engine.recoveryOptions(receipt)[path] == .occupied)
        let restored = try #require(await engine.restore(receiptID: receipt.id))
        #expect(restored.items.first?.status == .trashed, "the trashed folder stays in Trash")
        #expect(restored.items.first?.message?.contains("Something else") == true)
    }

    @Test func noReceiptNoMove() async throws {
        let box = try sandbox()
        defer { try? FileManager.default.removeItem(at: box.root) }
        let renders = try folder("Renders", in: box.home)
        let blocked = box.root.appendingPathComponent("blocked")
        try Data().write(to: blocked)                     // a file where the receipt folder should be
        let engine = FolderTrashEngine(home: box.home, directory: blocked) { _ in throw CocoaError(.fileWriteUnknown) }
        await #expect(throws: FolderTrashError.receiptNotSaved) { try await engine.move([try self.request(renders)]) }
        #expect(FileManager.default.fileExists(atPath: renders.path), "nothing moved without a receipt")
    }

    @Test func aFolderHoldingALibraryStays() async throws {
        let box = try sandbox()
        defer { try? FileManager.default.removeItem(at: box.root) }
        let archive = try folder("Archive", in: box.home)
        try FileManager.default.createDirectory(at: archive.appendingPathComponent("2019/Photos Library.photoslibrary/database"),
                                                withIntermediateDirectories: true)
        #expect(FolderTrashEngine.containsLibrary(archive) == true)
        #expect(FolderTrashEngine.containsLibrary(archive, limit: 1) == nil, "too large to finish counts as unverified")
        let receipt = try await engine(box).move([try request(archive)])
        #expect(receipt.items.first?.status == .failed)
        #expect(receipt.movedBytes == 0, "failed items never count as moved")
        #expect(FileManager.default.fileExists(atPath: archive.path))
    }

    @Test func restoreRefusesAParentThatBecameALink() async throws {
        let box = try sandbox()
        defer { try? FileManager.default.removeItem(at: box.root) }
        let work = try folder("Work", in: box.home)
        let project = try folder("Project", in: work)
        let engine = engine(box)
        let receipt = try await engine.move([try request(project)])
        #expect(receipt.items.first?.status == .trashed)
        let elsewhere = try folder("Elsewhere", in: box.root)
        try FileManager.default.removeItem(at: work)
        try FileManager.default.createSymbolicLink(at: work, withDestinationURL: elsewhere)
        let restored = try #require(await engine.restore(receiptID: receipt.id))
        #expect(restored.items.first?.status == .trashed, "it stays in Trash")
        #expect(!FileManager.default.fileExists(atPath: elsewhere.appendingPathComponent("Project").path))
    }
}
