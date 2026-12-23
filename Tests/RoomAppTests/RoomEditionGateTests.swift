import Foundation
import Testing
@testable import RoomApp
@testable import RoomCore

/// What Room suggests moving (Clean Up's groups and files, Developer) exists only in the direct edition.
/// What the person picks (Disk Map, receipts, Put Back) moves in both.
@MainActor
struct RoomEditionGateTests {
    @Test func suggestedFolderMovesAreOnlyAvailableInTheDirectEdition() {
        #if ROOM_APP_STORE
        #expect(!RoomFolderTrashModel.isAvailable)
        #else
        #expect(RoomFolderTrashModel.isAvailable)
        #endif
    }

    @Test func pickedItemsMoveInBothEditions() {
        #expect(RoomFolderTrashModel.movesPicked)
    }

    @Test func aReviewAsksForEachExactParentOnce() {
        let requests = ["/Users/a/Movies/One", "/Users/a/Movies/Two", "/Users/a/Downloads/big.dmg"].map {
            FolderTrashRequest(url: URL(fileURLWithPath: $0), bytes: 1, device: 1, inode: 1)
        }
        let review = RoomFolderTrashModel.Review(requests: requests, names: ["One", "Two", "big.dmg"])
        #expect(RoomFolderTrashModel.parents(of: review).map(\.path) == ["/Users/a/Downloads", "/Users/a/Movies"])
    }

    @Test func putBackAsksForTheOriginalFolderAndTheExactItemInTrash() throws {
        var item = FolderTrashItem(originalPath: "/Users/a/Movies/One", trashPath: "/Users/a/.Trash/One", bytes: 1,
                                   device: 4, inode: 9, status: .trashed, message: nil)
        #expect(RoomFolderTrashModel.storeRestoreNeeds([item]) == nil, "without the mode Room cannot ask for the exact item")
        item.trashMode = 0o040755
        let needs = try #require(RoomFolderTrashModel.storeRestoreNeeds([item]))
        #expect(needs.parents.map(\.path) == ["/Users/a/Movies"])
        #expect(needs.trash.map(\.url.path) == ["/Users/a/.Trash/One"])
        #expect(needs.trash.first?.identity == .recorded(device: 4, inode: 9, mode: 0o040755))
    }

    @Test func putBackAsksOnlyForItemsWhoseSavedAccessFails() throws {
        let names = ["One", "Two", "Three", "Four", "Five", "Six", "Seven", "Eight", "Nine", "Ten"]
        let items = names.enumerated().map { index, name in
            var item = FolderTrashItem(originalPath: "/Users/a/Movies/\(name)", trashPath: "/Users/a/.Trash/\(name)", bytes: 1,
                                       device: 4, inode: UInt64(index + 1), status: .trashed, message: nil)
            item.trashMode = 0o040755
            return item
        }
        let lost: Set<String> = ["/Users/a/.Trash/Three", "/Users/a/.Trash/Seven"]
        let needs = try #require(RoomFolderTrashModel.storeRestoreNeeds(items) { !lost.contains($0.trashPath ?? "") })
        #expect(needs.parents.map(\.path) == ["/Users/a/Movies"])
        #expect(needs.trash.map(\.url.lastPathComponent) == ["Three", "Seven"])
    }
}
