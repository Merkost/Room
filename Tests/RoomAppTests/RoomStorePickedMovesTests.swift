#if ROOM_APP_STORE
import Foundation
@testable import RoomApp
@testable import RoomCore
import Testing

/// The App Store edition moves what the person picks only after macOS has allowed each exact folder for that review.
@MainActor
struct RoomStorePickedMovesTests {
    @MainActor private final class Picker {
        var selected: URL?
        var asked: [URL] = []
    }

    private struct Box {
        let root: URL, home: URL, folder: URL, trash: URL
        init() throws {
            root = FileManager.default.temporaryDirectory.appendingPathComponent("StorePicked-\(UUID().uuidString)")
                .resolvingSymlinksInPath()
            home = root.appendingPathComponent("home", isDirectory: true)
            folder = home.appendingPathComponent("Movies/Renders", isDirectory: true)
            // A bookmark resolves to the /private spelling of a temporary folder. The real Trash has no such alias.
            trash = root.appendingPathComponent("trash", isDirectory: true).roomWithoutSystemAliases
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
            try Data(repeating: 1, count: 64).write(to: folder.appendingPathComponent("clip.mov"))
        }
        func remove() { try? FileManager.default.removeItem(at: root) }

        @MainActor func model(_ picker: Picker) -> RoomFolderTrashModel {
            let trash = trash
            let model = RoomFolderTrashModel(home: home, directory: root.appendingPathComponent("receipts")) { source in
                let destination = trash.appendingPathComponent(source.lastPathComponent, isDirectory: true)
                try FileManager.default.moveItem(at: source, to: destination)
                return destination
            }
            model.storeAccess = RoomStoreFolderReview(picker: { expected, _ in picker.asked.append(expected); return picker.selected },
                                                      beginScope: { _ in false }, endScope: { _ in })
            return model
        }
    }

    @Test func nothingMovesUntilEveryFolderIsAllowed() async throws {
        let box = try Box()
        defer { box.remove() }
        let picker = Picker()
        let model = box.model(picker)
        let review = try #require(model.review([(url: box.folder, name: "Renders", bytes: 64, scanned: .live(box.folder))]))
        model.prepareStoreMove(review)
        #expect(model.storeReviewLocations.map(\.path) == [box.folder.deletingLastPathComponent().path])
        #expect(!model.storeAllows(review))
        #expect(await model.move(review) == nil)
        #expect(model.message == RoomStoreAccessError.approvalRequired.errorDescription)
        #expect(FileManager.default.fileExists(atPath: box.folder.path))
    }

    @Test func aLookalikeFolderIsNotAnApproval() async throws {
        let box = try Box()
        defer { box.remove() }
        let picker = Picker()
        let model = box.model(picker)
        let review = try #require(model.review([(url: box.folder, name: "Renders", bytes: 64, scanned: .live(box.folder))]))
        model.prepareStoreMove(review)
        picker.selected = box.home
        await model.allowStoreReviewLocation(box.folder.deletingLastPathComponent())
        #expect(!model.storeAllows(review), "the parent of the folder shown is not the folder shown")
        #expect(model.message == RoomStoreAccessError.exactFolderRequired.errorDescription)
    }

    @Test func anAllowedReviewMovesAndPutsBack() async throws {
        let box = try Box()
        defer { box.remove() }
        let picker = Picker()
        let model = box.model(picker)
        let parent = box.folder.deletingLastPathComponent()
        let review = try #require(model.review([(url: box.folder, name: "Renders", bytes: 64, scanned: .live(box.folder))]))
        model.prepareStoreMove(review)
        picker.selected = parent
        await model.allowStoreReviewLocation(parent)
        #expect(model.storeAllows(review))
        let receipt = try #require(await model.move(review))
        #expect(receipt.movedCount == 1)
        #expect(model.lastMoved?.movedBytes == 64, "a rating may be asked for after a picked move too")
        #expect(!FileManager.default.fileExists(atPath: box.folder.path))
        #expect(model.storeReviewLocations.isEmpty, "approvals end with the review")

        let plan = try #require(model.activity.first?.restorePlan)
        model.prepareStoreRestore(plan)
        #expect(model.storeReviewLocations.map(\.path) == [parent.path], "the saved access covers the item in Trash")
        #expect(model.storeTrashPaths.isEmpty)
        #expect(await model.restore(plan) == nil, "Put Back waits for the folder")
        model.prepareStoreRestore(plan)
        // The same folder, allowed for a move instead, is no approval to put back: that review drops the list.
        model.prepareStoreMove(review)
        picker.selected = parent
        await model.allowStoreReviewLocation(parent)
        #expect(model.storeAllows(review))
        #expect(!model.storeAllowsRestore(plan))
        model.prepareStoreRestore(plan)
        picker.asked = []
        picker.selected = parent
        await model.allowStoreReviewLocation(parent)
        #expect(picker.asked.map(\.path) == [parent.path], "one approval")
        #expect(model.storeAllowsRestore(plan))
        let restored = try #require(await model.restore(plan))
        #expect(restored.restoredCount == 1)
        #expect(FileManager.default.fileExists(atPath: box.folder.appendingPathComponent("clip.mov").path))
    }

    @Test func aLostSavedAccessStillAsksForThatItem() async throws {
        let box = try Box()
        defer { box.remove() }
        let picker = Picker()
        let model = box.model(picker)
        let parent = box.folder.deletingLastPathComponent()
        let review = try #require(model.review([(url: box.folder, name: "Renders", bytes: 64, scanned: .live(box.folder))]))
        model.prepareStoreMove(review)
        picker.selected = parent
        await model.allowStoreReviewLocation(parent)
        let receipt = try #require(await model.move(review))
        let file = box.root.appendingPathComponent("receipts/\(receipt.id.uuidString).json")
        var saved = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        var items = try #require(saved["items"] as? [[String: Any]])
        let removed = items[0].removeValue(forKey: "trashAccessBookmark")
        #expect(removed is String, "there was saved access to lose")
        saved["items"] = items
        try JSONSerialization.data(withJSONObject: saved).write(to: file)
        await model.look()

        let plan = try #require(model.activity.first?.restorePlan)
        model.prepareStoreRestore(plan)
        let inTrash = box.trash.appendingPathComponent("Renders", isDirectory: true)
        #expect(Set(model.storeReviewLocations.map(\.path)) == [parent.path, inTrash.path])
        #expect(model.storeTrashPaths == [inTrash.path])
        picker.selected = parent
        await model.allowStoreReviewLocation(parent)
        #expect(!model.storeAllowsRestore(plan), "the item in Trash is still to be allowed")
        #expect(await model.restore(plan) == nil)
        picker.selected = inTrash
        await model.allowStoreReviewLocation(inTrash)
        #expect(model.storeAllowsRestore(plan))
        let restored = try #require(await model.restore(plan))
        #expect(restored.restoredCount == 1)
    }

    @Test func onlyTheItemThatLostItsSavedAccessIsAskedFor() async throws {
        let box = try Box()
        defer { box.remove() }
        let other = box.folder.deletingLastPathComponent().appendingPathComponent("Takes", isDirectory: true)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        try Data(repeating: 2, count: 64).write(to: other.appendingPathComponent("take.mov"))
        let picker = Picker()
        let model = box.model(picker)
        let parent = box.folder.deletingLastPathComponent()
        let review = try #require(model.review([
            (url: box.folder, name: "Renders", bytes: 64, scanned: .live(box.folder)),
            (url: other, name: "Takes", bytes: 64, scanned: .live(other)),
        ]))
        model.prepareStoreMove(review)
        picker.selected = parent
        await model.allowStoreReviewLocation(parent)
        let receipt = try #require(await model.move(review))
        #expect(receipt.movedCount == 2)
        let file = box.root.appendingPathComponent("receipts/\(receipt.id.uuidString).json")
        var saved = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        var items = try #require(saved["items"] as? [[String: Any]])
        let lost = try #require(items.firstIndex { ($0["originalPath"] as? String)?.hasSuffix("/Takes") == true })
        let removed = items[lost].removeValue(forKey: "trashAccessBookmark")
        #expect(removed is String, "there was saved access to lose")
        saved["items"] = items
        try JSONSerialization.data(withJSONObject: saved).write(to: file)
        await model.look()

        let plan = try #require(model.activity.first?.restorePlan)
        model.prepareStoreRestore(plan)
        let inTrash = box.trash.appendingPathComponent("Takes", isDirectory: true)
        #expect(Set(model.storeReviewLocations.map(\.path)) == [parent.path, inTrash.path])
        #expect(model.storeTrashPaths == [inTrash.path])
        #expect(await model.restore(plan) == nil, "neither is allowed yet")
        picker.selected = parent
        await model.allowStoreReviewLocation(parent)
        #expect(await model.restore(plan) == nil, "the item in Trash is still to be allowed")
        picker.selected = inTrash
        await model.allowStoreReviewLocation(inTrash)
        let restored = try #require(await model.restore(plan))
        #expect(restored.restoredCount == 2)
        for path in ["Renders/clip.mov", "Takes/take.mov"] {
            #expect(FileManager.default.fileExists(atPath: parent.appendingPathComponent(path).path))
        }
    }

    @Test func anExactCopyMovesOnceItsFolderIsAllowedAndTheKeeperStays() async throws {
        let box = try Box()
        defer { box.remove() }
        let downloads = box.home.appendingPathComponent("Downloads", isDirectory: true)
        try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
        for name in ["keep.zip", "copy.zip"] {
            try Data(repeating: 23, count: 128).write(to: downloads.appendingPathComponent(name))
        }
        let group = try #require(await ExactCopyScanner.scan(in: downloads).groups.first)
        let keeper = try #require(group.files.first { $0.url.lastPathComponent == "keep.zip" })
        let copy = try #require(group.files.first { $0.url.lastPathComponent == "copy.zip" })
        var choice = RoomCopySelection()
        choice.keep(keeper, in: group)
        choice.toggle(copy, in: group)
        let picker = Picker()
        let model = RoomFolderTrashModel(home: box.home, directory: box.root.appendingPathComponent("receipts")) { [trash = box.trash] source in
            let destination = trash.appendingPathComponent(source.lastPathComponent)
            try FileManager.default.moveItem(at: source, to: destination)
            return destination
        }
        model.storeAccess = RoomStoreFolderReview(picker: { _, _ in picker.selected }, beginScope: { _ in false }, endScope: { _ in })
        let review = try #require(await choice.review(groups: [group], trash: model, protected: []))
        #expect(review.requests.map(\.url) == [copy.url])
        model.prepareStoreMove(review)
        #expect(await model.move(review) == nil, "nothing moves before the folder is allowed")
        model.prepareStoreMove(review)
        picker.selected = downloads
        await model.allowStoreReviewLocation(downloads)
        let receipt = try #require(await model.move(review))
        #expect(receipt.movedCount == 1)
        #expect(FileManager.default.fileExists(atPath: keeper.url.path))
        #expect(!FileManager.default.fileExists(atPath: copy.url.path))
    }
}
#endif
