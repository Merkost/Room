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

    @Test(arguments: ["tool/work/.git/HEAD", "tool/Thesis.docx", "tool/Made.app/Contents/Info.plist"])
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

    @Test func aMoveMacOSDoesNotAnswerForIsStillRecorded() async throws {
        let box = try Box()
        defer { box.remove() }
        try box.file("Movies/Old/clip")
        let folder = box.home.appendingPathComponent("Movies/Old", isDirectory: true)
        let away = box.trash.appendingPathComponent("gone")
        let engine = FolderTrashEngine(home: box.home, directory: box.receipts) { source in
            try FileManager.default.moveItem(at: source, to: away)
            throw CocoaError(.fileWriteUnknown)
        }
        let id = try #require(FolderTrashEngine.identity(of: folder))
        let receipt = try await engine.move([FolderTrashRequest(url: folder, bytes: 64, device: id.device, inode: id.inode)])
        #expect(receipt.items.first?.status == .trashed, "it left its place, whatever macOS said")
        #expect(receipt.items.first?.trashPath == nil && !receipt.canRestore)
        #expect(receipt.items.first?.message == "Moved, but macOS did not say where to. Put it back from Trash in Finder.")
        #expect(await engine.history().first?.movedCount == 1)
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
