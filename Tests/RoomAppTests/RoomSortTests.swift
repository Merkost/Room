import Foundation
import CoreGraphics
@testable import RoomCore
import Testing
@testable import RoomApp

struct RoomSortTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test @MainActor func keepDropsOverlappingTicksAndAllowsLaterManualTicks() {
        let home = URL(fileURLWithPath: "/sample")
        let kept = item("Café", root: home)
        let paths = ["Downloads", "Downloads/CAFE\u{301}", "Downloads/Café/child", "Downloads/Café copy"]
        let own = paths.map { UntouchedItem(url: home.appendingPathComponent($0), bytes: 1, changedAt: now, isDirectory: false) }
        let found = own.map {
            RoomFoundRow(item: .init(url: $0.url, place: .appCaches, name: $0.url.lastPathComponent,
                                     bytes: 1, files: 1, modifiedAt: now, reason: nil), category: .cache, tickable: true)
        }
        let cleanUp = RoomCleanUpModel()
        cleanUp.debugInstall(own)
        own.forEach { cleanUp.toggle($0.id) }
        let cache = RoomViewModel()
        found.forEach { cache.found.toggle($0) }
        let diskMap = RoomDiskMapModel()
        diskMap.begin(url: home)
        for path in paths.suffix(2) { diskMap.ticks.toggle(.init(path: path, name: path, bytes: 1, protection: nil)) }
        #expect(cleanUp.ticked.count == 4)
        cleanUp.untick(overlapping: kept.id, cache: cache, diskMap: diskMap, developer: RoomDeveloperModel())
        #expect(cleanUp.ticked == [own[3].id])
        #expect(cache.found.ticked == [found[3].id])
        #expect(diskMap.ticks.ticked == [paths[3]])

        cleanUp.toggle(own[1].id)
        cache.found.toggle(found[1])
        diskMap.ticks.toggle(.init(path: paths[0], name: paths[0], bytes: 1, protection: nil))
        #expect(cleanUp.ticked == [own[1].id, own[3].id])
        #expect(cache.found.ticked == [found[1].id, found[3].id])
        #expect(diskMap.ticks.ticked == [paths[0]])
    }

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
        #expect(RoomSortSession([b, own, a, installer]).choices.map(\.item) == [installer, a, b])
    }

    @Test @MainActor func aReceiptThatCouldNotFinishWritingSurvivesHistoryReload() async throws {
        guard RoomFolderTrashModel.isAvailable else { return }
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let receipts = root.appendingPathComponent("receipts")
        let source = root.appendingPathComponent("Movies/A.mov")
        let trash = root.appendingPathComponent("Sample Trash", isDirectory: true)
        let writable: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
        defer { try? FileManager.default.setAttributes(writable, ofItemAtPath: receipts.path) }
        for folder in [source.deletingLastPathComponent(), trash] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        try Data([1]).write(to: source)
        let model = RoomFolderTrashModel(home: root, directory: receipts, trash: { url in
            // Leave the pending receipt on disk and make its atomic replacement fail after the move.
            try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: receipts.path)
            let destination = trash.appendingPathComponent(url.lastPathComponent)
            try FileManager.default.moveItem(at: url, to: destination)
            return destination
        })
        let review = try #require(model.review([(url: source, name: "A.mov", bytes: 1, scanned: .live(source))]))
        let receipt = try #require(await model.move(review))
        #expect(receipt.receiptWriteFailed)
        #expect(receipt.canRestore)
        await model.load()
        #expect(model.receipts.first { $0.id == receipt.id } == receipt)
        #expect(model.activity.first { $0.id == receipt.id }?.canRestore == true)
        try FileManager.default.setAttributes(writable, ofItemAtPath: receipts.path)
        _ = await model.restore(receipt.id)
        #expect(FileManager.default.fileExists(atPath: source.path))
    }

    @Test @MainActor func cancelledReviewStopsBeforeReadingCautions() async throws {
        guard RoomFolderTrashModel.isAvailable else { return }
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("Movies/Archive", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data([1]).write(to: folder.appendingPathComponent("key.pem"))
        let model = RoomFolderTrashModel(home: root, directory: root.appendingPathComponent("receipts"))
        let review = try #require(model.review([(url: folder, name: "Archive", bytes: 1, scanned: .live(folder))]))
        let cautions = await Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await model.cautions(for: review)
        }.value
        #expect(cautions.isEmpty)
    }

    @Test @MainActor func terminationFlushWritesKeepAndUndo() async {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let state = RoomStateStore(directory: root)
        let writer = RoomStateWriter(store: state, debounce: .seconds(60))
        let store = RoomSortStore(writer: writer)
        await store.load()
        let original = item("A")
        store.remember(original, at: now)
        #expect(writer.hasPendingWrites)
        await writer.flush(deadline: .seconds(5))
        #expect((await state.load([RoomSortKeep].self, from: .sortKeeps)).value?.map(\.path) == [original.id])
        store.forget(original, at: now)
        #expect(writer.hasPendingWrites)
        await writer.flush(deadline: .seconds(5))
        #expect((await state.load([RoomSortKeep].self, from: .sortKeeps)).value == [])
    }

    @Test @MainActor func repeatedReviewNamesShowTheirParents() {
        let root = URL(fileURLWithPath: "/sample")
        let urls = ["Movies/June/Shot.mov", "Movies/July/Shot.mov", "Movies/Other.mov"].map { root.appendingPathComponent($0) }
        let review = RoomFolderTrashModel.Review(requests: urls.map {
            FolderTrashRequest(url: $0, bytes: 1, device: 1, inode: 1)
        }, names: urls.map(\.lastPathComponent))
        #expect(review.repeatedNameParents.map { $0?.lastPathComponent } == ["June", "July", nil])
    }

    @Test func largePreviewRequestsPixelsForTheLongerEdge() {
        #expect(RoomThumbnail.pixelSize(for: CGSize(width: 396, height: 276), scale: 2, limit: 1024) == 792)
        #expect(RoomThumbnail.pixelSize(for: CGSize(width: 276, height: 396), scale: 2, limit: 1024) == 792)
    }

    @Test func undoTakesChoicesBackNewestFirst() {
        let a = item("A"), b = item("B"), c = item("C")
        var session = RoomSortSession([c, a, b])
        session.choose(.trash)
        session.choose(.later)
        session.choose(.keep)
        #expect(session.current == nil && session.left == 0)
        #expect(session.choices.map(\.item) == [a, b, c])
        #expect(session.choices.map(\.choice) == [.trash, .later, .keep])
        #expect(session.undo() == .init(item: c, choice: .keep))
        #expect(session.current == c)
        #expect(session.undo() == .init(item: b, choice: .later))
        #expect(session.current == b && session.left == 2)
        session.choose(.trash)
        #expect(session.current == c && session.left == 1)
        #expect(session.undo() == .init(item: b, choice: .trash))
        #expect(session.undo() == .init(item: a, choice: .trash))
        #expect(session.current == a && !session.canUndo && session.undo() == nil)
    }

    @Test func aKeepEndsAfterItsTimeOrAnEditButNotByOpeningTheFile() {
        let original = item("A")
        let record = RoomSortKeep(original, keptAt: now)
        #expect(record.matches(original, now: now.addingTimeInterval(179 * 86_400)))
        #expect(!record.matches(original, now: now.addingTimeInterval(180 * 86_400)))
        // macOS writes down the day a file was opened, which moves the later of the two times.
        var opened = original
        opened.stamp = .init(device: 1, inode: 2, modifiedAt: .init(seconds: 100), changedAt: .init(seconds: 200), isDirectory: false)
        #expect(record.matches(opened, now: now))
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
        let writer = RoomStateWriter(store: state)
        let store = RoomSortStore(writer: writer)
        let original = item("A")
        await store.load()
        store.remember(original, at: now)
        await writer.flush(deadline: .seconds(5))
        let reopened = RoomSortStore(writer: writer)
        await reopened.load()
        #expect(reopened.records.first?.matches(original, now: now) == true)
        store.forget(original, at: now)
        await writer.flush(deadline: .seconds(5))
        #expect((await state.load([RoomSortKeep].self, from: .sortKeeps)).value == [])
    }

    @Test func privacyAndEditionUseTheSamePresentationAsTheScreen() {
        let file = item("A.mov")
        let hidden = RoomHideState(isOn: true)
        #expect(file.previewURL(hide: hidden) == nil)
        #expect(file.previewURL(hide: .init(isOn: true, isPeeking: true)) == nil)
        #expect(file.spoken(home: URL(fileURLWithPath: "/sample"), now: now, hide: hidden) == "File, hidden")
        #expect(file.spoken(home: URL(fileURLWithPath: "/sample"), now: now, hide: .off).contains("A.mov"))
        #expect(RoomCommandBar.items(values: .init()).contains { $0.title == "One by one" } == RoomFolderTrashModel.isAvailable)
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
        #expect(receipt.items.first?.message == "It changed since you chose it. It stays.")
        #expect(FileManager.default.fileExists(atPath: inside.path))
        #expect(await engine.restore(receiptID: receipt.id)?.restoredCount == 1)
        #expect(FileManager.default.fileExists(atPath: other.path))
    }
}
