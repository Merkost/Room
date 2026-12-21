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
            trash = root.appendingPathComponent("trash", isDirectory: true)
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
        #expect(!FileManager.default.fileExists(atPath: box.folder.path))
        #expect(model.storeReviewLocations.isEmpty, "approvals end with the review")

        let plan = try #require(model.activity.first?.restorePlan)
        model.prepareStoreRestore(plan)
        let inTrash = box.trash.appendingPathComponent("Renders", isDirectory: true)
        #expect(Set(model.storeReviewLocations.map(\.path)) == [parent.path, inTrash.path])
        #expect(await model.restore(plan) == nil, "Put Back waits for both")
        model.prepareStoreRestore(plan)
        for url in [parent, inTrash] {
            picker.selected = url
            await model.allowStoreReviewLocation(url)
        }
        #expect(model.storeAllowsRestore(plan))
        let restored = try #require(await model.restore(plan))
        #expect(restored.restoredCount == 1)
        #expect(FileManager.default.fileExists(atPath: box.folder.appendingPathComponent("clip.mov").path))
    }
}
#endif
