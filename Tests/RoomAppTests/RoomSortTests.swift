import Foundation
@testable import RoomCore
import Testing
@testable import RoomApp

struct RoomSortTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func item(_ name: String, bytes: Int64 = 60_000_000, installer: Bool = false,
                      root: URL = URL(fileURLWithPath: "/sample")) -> RoomSortItem {
        let url = root.appendingPathComponent("Downloads").appendingPathComponent(name)
        return RoomSortItem(url: url, bytes: bytes, changedAt: now.addingTimeInterval(-100 * 86_400),
                            fileCount: 1, kind: .media, installer: installer,
                            stamp: .init(device: 1, inode: 2, modifiedAt: .init(seconds: 100), changedAt: .init(seconds: 100), isDirectory: false))
    }

    @Test func biggestFirstAndInstallersAppearOnce() {
        let own = item("Setup.dmg", bytes: 90_000_000)
        let installer = item("Setup.dmg", bytes: 80_000_000, installer: true)
        let a = item("A.mov"), b = item("B.mov")
        #expect(RoomSortSession([b, own, a, installer]).queue == [installer, a, b])
    }

    @Test func undoAndLaterPassPreserveThePile() {
        let a = item("A"), b = item("B"), c = item("C")
        var session = RoomSortSession([c, a, b])
        session.choose(.trash)
        session.choose(.later)
        session.choose(.keep)
        #expect(session.current == nil)
        #expect(session.pile == [a])
        #expect(session.kept == [c])
        #expect(session.later == [b])
        #expect(session.undo()?.item == c)
        #expect(session.current == c)
        #expect(session.undo()?.item == b)
        #expect(session.current == b)
        session.choose(.later)
        session.choose(.keep)
        session.retryLater()
        #expect(session.current == b)
        session.choose(.trash)
        #expect(session.pile == [a, b])
        #expect(session.later.isEmpty)
        #expect(session.undo()?.item == b)
        #expect(session.pile == [a])
    }

    @Test func keepExpiresAndAnyStampChangeOffersItAgain() {
        let original = item("A")
        let record = RoomSortKeep(original, keptAt: now)
        #expect(record.matches(original, now: now.addingTimeInterval(179 * 86_400)))
        #expect(!record.matches(original, now: now.addingTimeInterval(180 * 86_400)))
        var edited = original
        edited.stamp = .init(device: 1, inode: 2, modifiedAt: .init(seconds: 101), changedAt: .init(seconds: 100), isDirectory: false)
        #expect(!record.matches(edited, now: now))
        edited.stamp = .init(device: 1, inode: 3, modifiedAt: .init(seconds: 100), changedAt: .init(seconds: 100), isDirectory: false)
        #expect(!record.matches(edited, now: now))
    }

    @Test @MainActor func persistedKeepAndUndo() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let state = RoomStateStore(directory: root)
        let store = RoomSortStore(state: state)
        let original = item("A")
        await store.load()
        await store.remember(original, at: now).value
        let reopened = RoomSortStore(state: state)
        await reopened.load()
        #expect(reopened.records.first?.matches(original, now: now) == true)
        await store.forget(original, at: now).value
        #expect((await state.load([RoomSortKeep].self, from: .sortKeeps)).value == [])
    }

    @Test @MainActor func reviewContainsOnlyThePileAndMovedItemsLeaveIt() throws {
        guard RoomFolderTrashModel.isAvailable else { return }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let model = RoomFolderTrashModel(home: root, directory: root.appendingPathComponent("receipts"))
        let original = item("A.dmg", installer: true, root: root)
        let kept = item("B", root: root), later = item("C", root: root), failed = item("D", root: root)
        var session = RoomSortSession([original, kept, later, failed])
        session.choose(.trash)
        session.choose(.keep)
        session.choose(.later)
        session.choose(.trash)
        let review = try #require(model.review(sortPile: session.pile))
        #expect(review.requests.map(\.url) == [failed.url, original.url])
        #expect(review.requests.map(\.offer) == [.untouched, .installer])
        #expect(review.requests.map(\.expectedStamp) == [failed.stamp, original.stamp])
        let receipt = FolderTrashReceipt(id: UUID(), date: now, items: [
            .init(originalPath: original.id, trashPath: "/sample-trash/A", bytes: original.bytes,
                  device: 1, inode: 2, status: .trashed, message: nil),
            .init(originalPath: failed.id, trashPath: nil, bytes: failed.bytes,
                  device: 1, inode: 2, status: .failed, message: "It changed."),
        ], origin: nil)
        var foundTicks = RoomFoundSelection()
        foundTicks.toggle(original.installerRow)
        foundTicks.toggle(later.installerRow)
        foundTicks.removeMoved(receipt)
        #expect(foundTicks.ticked == [later.id])
        session.apply(receipt)
        #expect(!session.queue.contains(original))
        #expect(session.pile == [failed])
        #expect(session.failures[failed.id] == "It changed.")
        #expect(session.undo()?.item == failed)
        #expect(session.undo()?.item == later)
        #expect(session.undo()?.item == kept)
        #expect(session.undo() == nil)
    }

    @Test func privacyAndEditionUseTheSamePresentationAsTheScreen() {
        let file = item("A.mov")
        let hidden = RoomHideState(isOn: true)
        #expect(file.previewURL(hide: hidden) == nil)
        #expect(file.previewURL(hide: .init(isOn: true, isPeeking: true)) == nil)
        #expect(file.spoken(home: URL(fileURLWithPath: "/sample"), now: now, hide: hidden) == "File, hidden")
        #expect(file.spoken(home: URL(fileURLWithPath: "/sample"), now: now, hide: .off).contains("A.mov"))
        let commands = RoomCommandBar.items(values: .init())
        #expect(commands.contains { $0.target == .action(.sortThrough) } == RoomFolderTrashModel.isAvailable)
    }

    @Test func searchLeavesOutNeverSuggestKeptAndTrashedItems() throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        let movies = root.appendingPathComponent("Movies")
        try FileManager.default.createDirectory(at: movies, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let names = ["fresh-to-sort.mov", "kept.mov", "ignored.mov", "trashed.mov", "too-small.mov"]
        let urls = try names.map { name in
            let url = movies.appendingPathComponent(name)
            try Data([1]).write(to: url)
            return url
        }
        let now = Date().addingTimeInterval(400 * 86_400)
        func node(_ path: String, bytes: Int64, children: [RoomTreeNode] = []) -> RoomTreeNode {
            .init(name: (path as NSString).lastPathComponent, relativePath: path, allocatedBytes: bytes,
                  fileCount: 1, kindBytes: [:], isPartial: false, isDirectory: !children.isEmpty, children: children, other: nil)
        }
        let files = names.enumerated().map { index, name in
            node("Movies/" + name, bytes: index < 4 ? 60_000_000 : 30_000_000)
        }
        let tree = node("", bytes: 270_000_000, children: [node("Movies", bytes: 270_000_000, children: files)])
        let stamp = try #require(FolderTrashEngine.stamp(of: urls[1]))
        let kept = RoomSortKeep(.init(url: urls[1], bytes: 60_000_000, changedAt: now, fileCount: 1,
                                      kind: .media, installer: false, stamp: stamp), keptAt: now)
        let rule = RoomIgnoreRule(id: UUID(), path: urls[2].path, accessFolderID: nil, addedAt: now)
        func find() -> [URL] {
            RoomSortSearch.find(in: tree, root: root, rules: [rule], trashed: [urls[3].path], keeps: [kept], now: now)
                .map(\.url)
        }
        #expect(find() == [urls[0]])
        #expect(UntouchedFinder.find(in: tree, root: root, now: now).isEmpty)
        try Data([3, 4]).write(to: urls[1])
        #expect(Set(find()) == [urls[0], urls[1]])
    }

    @Test func aChangedDescendantFailsAndTheOtherItemCanBeRestored() async throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("Movies/Renders", isDirectory: true)
        let inside = folder.appendingPathComponent("Day one.mov")
        let other = root.appendingPathComponent("Movies/Day two.mov")
        let trash = root.appendingPathComponent("Sample Trash", isDirectory: true)
        for directory in [folder, trash] { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
        try Data([1]).write(to: inside)
        try Data([2]).write(to: other)
        let requests = try [folder, other].map { url in
            let stamp = try #require(FolderTrashEngine.stamp(of: url))
            return FolderTrashRequest(url: url, bytes: 1, device: stamp.device, inode: stamp.inode,
                                      offer: .untouched, expectedStamp: stamp)
        }
        let attributes: [FileAttributeKey: Any] = [.modificationDate: Date(timeIntervalSince1970: 1_500_000_000)]
        try FileManager.default.setAttributes(attributes, ofItemAtPath: inside.path)
        let engine = FolderTrashEngine(home: root, directory: root.appendingPathComponent("receipts"), trash: { source in
            let destination = trash.appendingPathComponent(source.lastPathComponent)
            try FileManager.default.moveItem(at: source, to: destination)
            return destination
        }, now: { Date().addingTimeInterval(400 * 86_400) })
        let receipt = try await engine.move(requests)
        #expect(receipt.items.map(\.status) == [.failed, .trashed])
        #expect(receipt.items.first?.message == "It changed since you sorted it. It stays.")
        #expect(FileManager.default.fileExists(atPath: inside.path))
        #expect(await engine.restore(receiptID: receipt.id)?.restoredCount == 1)
        #expect(FileManager.default.fileExists(atPath: other.path))
    }
}
