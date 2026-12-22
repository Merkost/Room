import Foundation
import Testing
@testable import RoomCore

/// What was true at the check is asked again at the move.
struct FolderRecheckTests {
    private struct Box {
        let root: URL, home: URL, trash: URL, receipts: URL

        init() throws {
            root = FileManager.default.temporaryDirectory.appendingPathComponent("Recheck-\(UUID().uuidString)", isDirectory: true)
                .resolvingSymlinksInPath()
            home = root.appendingPathComponent("home", isDirectory: true)
            trash = root.appendingPathComponent("trash", isDirectory: true)
            receipts = root.appendingPathComponent("receipts", isDirectory: true)
            for url in [home, trash, receipts] { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
        }

        func remove() { try? FileManager.default.removeItem(at: root) }

        @discardableResult
        func file(_ path: String) throws -> URL {
            let url = home.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(repeating: 1, count: 64).write(to: url)
            return url
        }

        func engine(now: Date = Date()) -> FolderTrashEngine {
            let trash = trash
            return FolderTrashEngine(home: home, directory: receipts, trash: { source in
                let destination = trash.appendingPathComponent(source.lastPathComponent + "-" + UUID().uuidString)
                try FileManager.default.moveItem(at: source, to: destination)
                return destination
            }, now: { now })
        }

        func request(_ url: URL, _ offer: FolderOffer) throws -> FolderTrashRequest {
            let id = try #require(FolderTrashEngine.identity(of: url))
            return FolderTrashRequest(url: url, bytes: 64, device: id.device, inode: id.inode,
                                      accepted: Set(FolderCaution.allCases), offer: offer)
        }
    }

    @Test(arguments: ["tool/work/.git/HEAD", "tool/Thesis.docx", "tool/Made.app/Contents/Info.plist",
                      "tool/work/terraform.tfstate.backup", "tool/.ssh/id_ed25519", "tool/recovery/report.md.swp",
                      "tool/exports/data.sql.ZST", "tool/user/notes.db.zip", "tool/schema.sql",
                      "tool/local/model.GGUF", "tool/work/adapter.safetensors",
                      "tool/credentials", "tool/work/.env.local", "tool/Archives/Build.xcarchive/Info.plist",
                      "tool/deploy/key.p8", "tool/android/release.keystore", "tool/android/old.jks", "tool/id_ecdsa_sk"])
    func aFolderThatGainedSomeonesWorkStays(_ added: String) async throws {
        let box = try Box()
        defer { box.remove() }
        try box.file("Library/Caches/tool/blob.bin")
        let folder = box.home.appendingPathComponent("Library/Caches/tool", isDirectory: true)
        let request = try box.request(folder, .folder(.appCaches))
        try box.file("Library/Caches/" + added)
        let receipt = try await box.engine().move([request])
        #expect(receipt.items.first?.status == .failed, "accepting the review's cautions does not accept this")
        #expect(receipt.items.first?.message == "Something changed inside it since the check, so it stays.")
        #expect(FileManager.default.fileExists(atPath: folder.path))
        #expect(FileManager.default.fileExists(atPath: box.home.appendingPathComponent("Library/Caches/" + added).path))
        #expect(try FileManager.default.contentsOfDirectory(atPath: box.trash.path).isEmpty)
    }

    @Test func scanIdentityAllowsOnlyMacOSAliasesAndNeverUserLinks() throws {
        let base = URL(fileURLWithPath: "/tmp", isDirectory: true).appendingPathComponent("Alias-\(UUID())", isDirectory: true)
        let real = base.appendingPathComponent("real", isDirectory: true)
        let file = real.appendingPathComponent("example.bin")
        let alias = base.appendingPathComponent("alias", isDirectory: true)
        let manager = FileManager.default
        try manager.createDirectory(at: real, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: base) }
        try Data([1, 2, 3]).write(to: file)
        try manager.createSymbolicLink(at: alias, withDestinationURL: real)
        let result = try #require(FileIdentity.scanRoot(file))
        #expect(FileIdentity.scanRoot(file.roomWithoutSystemAliases) == result)
        #expect(FileIdentity.scanRoot(alias) == nil)
        #expect(FileIdentity.scanRoot(alias.appendingPathComponent("example.bin")) == nil)
    }

    @Test func aNewLayoutCancelsAnEarlierOfferEvenWhenTheDirectoryIsTheSame() async throws {
        let box = try Box()
        defer { box.remove() }
        let folder = try box.file("Library/Caches/org.swift.swiftpm/repositories/index.json")
            .deletingLastPathComponent().deletingLastPathComponent()
        let query = FolderEvidence.Request(url: folder, place: .appCaches, bytes: 64, files: 1, modifiedAt: nil)
        let before = try #require(FolderEvidence.subjects(for: [query], home: box.home, owners: [:])[folder])
        let previous = FolderDescription(kind: .cache, regenerates: .yes)
        #expect(FolderCategory.mayOffer(previous, before))
        let request = try box.request(folder, .folder(.appCaches))
        let extra = try box.file("Library/Caches/org.swift.swiftpm/manifests/entry.json")
        let after = try #require(FolderEvidence.subjects(for: [query], home: box.home, owners: [:])[folder])
        #expect(before.identity == after.identity)
        #expect(FolderDescriber.byRules(after).kind == .downloads)
        #expect(FolderCategory.holdReason(previous, after) == .uncertain)
        let receipt = try await box.engine().move([request])
        #expect(receipt.items.first?.status == .failed)
        #expect(FileManager.default.fileExists(atPath: extra.path))
        #expect(try FileManager.default.contentsOfDirectory(atPath: box.trash.path).isEmpty)
    }

    @Test func aMigrationAddedAfterReviewBlocksTheMove() async throws {
        let box = try Box()
        defer { box.remove() }
        let tag = try box.file("Code/API/migrations/CACHEDIR.TAG")
        try Data(FolderEvidence.cacheTagSignature.utf8).write(to: tag)
        // Keep the actual script outside both the first-level names and the six reported file types.
        for ext in ["aaa", "bbb", "ccc", "ddd", "eee", "fff"] {
            for index in 1...2 { try box.file("Code/API/migrations/older/\(index).\(ext)") }
        }
        let folder = tag.deletingLastPathComponent()
        let check = FolderEvidence.Request(url: folder, place: .projectFolder, bytes: 64, files: 1, modifiedAt: nil)
        let before = try #require(FolderEvidence.subjects(for: [check], home: box.home, owners: [:])[folder])
        #expect(FolderCategory.mayOffer(FolderDescriber.byRules(before), before))
        let request = try box.request(folder, .folder(.projectFolder))
        let script = try box.file("Code/API/migrations/20261125_profiles/migration.sql")
        let after = try #require(FolderEvidence.subjects(for: [check], home: box.home, owners: [:])[folder])
        #expect(after.types["sql"] == nil)
        #expect(FolderDescriber.byRules(after).kind == .userData)
        let receipt = try await box.engine().move([request])
        #expect(receipt.items.first?.status == .failed)
        #expect(receipt.items.first?.message == "Something changed inside it since the check, so it stays.")
        #expect(FileManager.default.fileExists(atPath: script.path))
        #expect(try FileManager.default.contentsOfDirectory(atPath: box.trash.path).isEmpty)
    }

    @Test func losingTheOnlyCacheTagAfterReviewCancelsTheMove() async throws {
        let box = try Box()
        defer { box.remove() }
        let tag = try box.file("Code/site/out/CACHEDIR.TAG")
        try Data(FolderEvidence.cacheTagSignature.utf8).write(to: tag)
        let folder = tag.deletingLastPathComponent()
        let request = try box.request(folder, .folder(.projectFolder))
        try FileManager.default.removeItem(at: tag)
        let file = try box.file("Code/site/out/data.bin")
        let receipt = try await box.engine().move([request])
        #expect(receipt.items.first?.status == .failed)
        #expect(FileManager.default.fileExists(atPath: file.path))
        #expect(try FileManager.default.contentsOfDirectory(atPath: box.trash.path).isEmpty)
    }

    @Test(arguments: ["nested/notes.sqlite", "nested/data.db-wal", "worker.pipe"])
    func newDatabaseOrCommunicationChannelBlocksATaggedCache(_ added: String) async throws {
        let box = try Box()
        defer { box.remove() }
        let base = "Library/Caches/Example"
        let tag = try box.file(base + "/CACHEDIR.TAG")
        try Data(FolderEvidence.cacheTagSignature.utf8).write(to: tag)
        let folder = tag.deletingLastPathComponent()
        let request = try box.request(folder, .folder(.appCaches))
        let file = folder.appendingPathComponent(added)
        if added.hasSuffix(".pipe") {
            try #require(mkfifo(file.path, 0o600) == 0)
        } else {
            try box.file(base + "/" + added)
        }
        let receipt = try await box.engine().move([request])
        #expect(receipt.items.first?.status == .failed)
        #expect(FileManager.default.fileExists(atPath: file.path))
        #expect(try FileManager.default.contentsOfDirectory(atPath: box.trash.path).isEmpty)
    }

    @Test func anUnchangedFolderStillMoves() async throws {
        let box = try Box()
        defer { box.remove() }
        try box.file("Library/Caches/tool/blob.bin")
        let folder = box.home.appendingPathComponent("Library/Caches/tool", isDirectory: true)
        let receipt = try await box.engine().move([try box.request(folder, .folder(.appCaches))])
        #expect(receipt.items.first?.status == .trashed)
    }

    @Test func anInstallerThatIsNoLongerOldStays() async throws {
        let box = try Box()
        defer { box.remove() }
        let installer = try box.file("Downloads/Tool.dmg")
        let fresh = try await box.engine().move([try box.request(installer, .installer)])
        #expect(fresh.items.first?.message == "It changed since the check, so it stays.", "written a moment ago")
        let later = try await box.engine(now: Date().addingTimeInterval(40 * 86_400))
            .move([try box.request(installer, .installer)])
        #expect(later.items.first?.status == .trashed)
    }

    @Test func aMoveMacOSDoesNotAnswerForIsFoundInTrashAndCanGoBack() async throws {
        let box = try Box()
        defer { box.remove() }
        try box.file("Movies/Old/clip")
        let folder = box.home.appendingPathComponent("Movies/Old", isDirectory: true)
        let userTrash = box.home.appendingPathComponent(".Trash", isDirectory: true)
        try FileManager.default.createDirectory(at: userTrash, withIntermediateDirectories: true)
        try Data().write(to: userTrash.appendingPathComponent("someone else's"))
        let away = userTrash.appendingPathComponent("Old 2")
        let engine = FolderTrashEngine(home: box.home, directory: box.receipts) { source in
            try FileManager.default.moveItem(at: source, to: away)
            throw CocoaError(.fileWriteUnknown)
        }
        let id = try #require(FolderTrashEngine.identity(of: folder))
        let receipt = try await engine.move([FolderTrashRequest(url: folder, bytes: 64, device: id.device, inode: id.inode)])
        let item = try #require(receipt.items.first)
        #expect(item.status == .trashed && item.trashPath == away.path && receipt.canRestore)
        #expect(item.message == "macOS reported a problem, but this reached Trash. Put it back from History.")
        let back = try #require(await engine.restore(receiptID: receipt.id))
        #expect(back.items.first?.status == .restored)
        #expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent("clip").path))
    }

    @Test func somethingGoneWithoutTraceIsNotCountedAsMoved() async throws {
        let box = try Box()
        defer { box.remove() }
        try box.file("Movies/Old/clip")
        let folder = box.home.appendingPathComponent("Movies/Old", isDirectory: true)
        try FileManager.default.createDirectory(at: box.home.appendingPathComponent(".Trash"), withIntermediateDirectories: true)
        let elsewhere = box.trash.appendingPathComponent("gone")
        let engine = FolderTrashEngine(home: box.home, directory: box.receipts) { source in
            try FileManager.default.moveItem(at: source, to: elsewhere)
            throw CocoaError(.fileWriteUnknown)
        }
        let id = try #require(FolderTrashEngine.identity(of: folder))
        let receipt = try await engine.move([FolderTrashRequest(url: folder, bytes: 64, device: id.device, inode: id.inode)])
        #expect(receipt.items.first?.status == .failed, "Room does not claim a move it can't find")
        #expect(receipt.items.first?.trashPath == nil && !receipt.canRestore)
        #expect(receipt.items.first?.message == "This is no longer where it was, and Room can’t tell where it went. Check Trash in Finder.")
        #expect(await engine.history().first?.movedCount == 0)
        #expect(receipt.movedBytes == 0)
    }

    @Test func somethingSwappedInJustBeforeTheMoveGoesStraightBack() async throws {
        let box = try Box()
        defer { box.remove() }
        try box.file("Movies/Old/clip")
        let folder = box.home.appendingPathComponent("Movies/Old", isDirectory: true)
        let id = try #require(FolderTrashEngine.identity(of: folder))
        let away = box.trash.appendingPathComponent("Old")
        let engine = FolderTrashEngine(home: box.home, directory: box.receipts) { source in
            // Between Room's last check and the move, another folder takes the reviewed one's place.
            try FileManager.default.moveItem(at: source, to: box.root.appendingPathComponent("reviewed"))
            try FileManager.default.createDirectory(at: source, withIntermediateDirectories: false)
            try FileManager.default.moveItem(at: source, to: away)
            return away
        }
        let receipt = try await engine.move([FolderTrashRequest(url: folder, bytes: 64, device: id.device, inode: id.inode)])
        #expect(receipt.items.first?.status == .failed)
        #expect(receipt.items.first?.trashPath == nil)
        #expect(receipt.items.first?.message == "Something took its place just before it moved. Room put that back and moved nothing.")
        #expect(FileManager.default.fileExists(atPath: folder.path), "the stand-in is back where it was")
        #expect(!FileManager.default.fileExists(atPath: away.path))
    }

    @Test func aStandInThatCannotGoBackIsFollowedByTheReceipt() async throws {
        let box = try Box()
        defer { box.remove() }
        try box.file("Movies/Old/clip")
        let folder = box.home.appendingPathComponent("Movies/Old", isDirectory: true)
        let id = try #require(FolderTrashEngine.identity(of: folder))
        let away = box.trash.appendingPathComponent("Old")
        let engine = FolderTrashEngine(home: box.home, directory: box.receipts) { source in
            try FileManager.default.moveItem(at: source, to: box.root.appendingPathComponent("reviewed"))
            try FileManager.default.createDirectory(at: source, withIntermediateDirectories: false)
            try FileManager.default.moveItem(at: source, to: away)
            // Its place fills again before Room can put it back.
            try FileManager.default.createDirectory(at: source, withIntermediateDirectories: false)
            return away
        }
        let receipt = try await engine.move([FolderTrashRequest(url: folder, bytes: 64, device: id.device, inode: id.inode)])
        let item = try #require(receipt.items.first)
        let landed = try #require(FolderTrashEngine.identity(of: away))
        #expect(item.status == .trashed && item.trashPath == away.path)
        #expect(item.inode == landed.inode, "History can put back what is really in Trash")
        #expect(item.message == "Something took its place just before it moved, and that went to Trash. Put it back from History.")
    }

    @Test func aMoveCutShortShowsInHistory() async throws {
        let box = try Box()
        defer { box.remove() }
        try box.file("Movies/Gone/clip")
        try box.file("Movies/Still/clip")
        let gone = box.home.appendingPathComponent("Movies/Gone", isDirectory: true)
        let still = box.home.appendingPathComponent("Movies/Still", isDirectory: true)
        func item(_ url: URL) throws -> FolderTrashItem {
            let id = try #require(FolderTrashEngine.identity(of: url))
            return FolderTrashItem(originalPath: url.path, trashPath: nil, bytes: 64, device: id.device, inode: id.inode,
                                   status: .pending, message: nil)
        }
        let receipt = FolderTrashReceipt(id: UUID(), date: Date(), items: [try item(gone), try item(still)])
        try JSONEncoder().encode(receipt).write(to: box.receipts.appendingPathComponent(receipt.id.uuidString + ".json"))
        try FileManager.default.removeItem(at: gone)
        let shown = try #require(await box.engine().history().first)
        #expect(shown.items.map(\.status) == [.trashed, .failed])
        #expect(shown.items.map(\.message) == ["Room quit while moving this. Look for it in Trash.",
                                               "Room quit before this moved. It is where it was."])
        #expect(!shown.canRestore)
        let restored = try #require(await box.engine().restore(receiptID: receipt.id))
        #expect(restored.items.map(\.status) == [.trashed, .failed], "Restore sees what History sees")
        #expect(restored.movedCount == 1 && restored.restoredCount == 0)
    }
}
