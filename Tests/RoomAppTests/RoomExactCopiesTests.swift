import Foundation
import RoomCore
import Testing
@testable import RoomApp

@MainActor struct RoomExactCopiesTests {
    @Test func comparisonNeedsExplicitKeeperAndClearsConflictingTicks() async throws {
        let home = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let downloads = home.appendingPathComponent("Downloads", isDirectory: true)
        try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
        for name in ["one", "two", "three"] {
            try Data(repeating: 23, count: 128).write(to: downloads.appendingPathComponent(name))
        }
        let result = await ExactCopyScanner.scan(in: downloads)
        let group = try #require(result.groups.first)
        let first = group.files[0]
        let second = group.files[1]
        var choice = RoomCopySelection()
        choice.toggle(second, in: group)
        #expect(choice.selected.isEmpty)
        choice.keep(first, in: group)
        choice.toggle(first, in: group)
        #expect(choice.selected.isEmpty)
        choice.toggle(second, in: group)
        #expect(choice.selected == [second.url])
        let trash = RoomFolderTrashModel(home: home, directory: home.appendingPathComponent("receipts"))
        #if ROOM_APP_STORE
        #expect(await choice.review(groups: [group], trash: trash, protected: []) == nil)
        #else
        let review = try #require(await choice.review(groups: [group], trash: trash, protected: []))
        #expect(review.requests.map(\.url) == [second.url])
        #expect(review.requests[0].copyKeeper == first)
        let held = [RoomProtectionPath(second.url.path), RoomProtectionPath(group.files[2].url.path)]
        #expect(RoomCopySelection.reviewable(group, trash: trash, protected: held).isEmpty)
        #expect(RoomCopySelection.reviewable(group, trash: trash, protected: []).count == 3)
        #expect(await choice.review(groups: [group], trash: trash, protected: [RoomProtectionPath(downloads.path)]) == nil)
        try Data(repeating: 3, count: 128).write(to: first.url)
        #expect(await choice.review(groups: [group], trash: trash, protected: []) == nil)
        #endif
        choice.keep(second, in: group)
        #expect(choice.selected.isEmpty)
    }
}
