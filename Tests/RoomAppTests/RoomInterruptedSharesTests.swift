#if !ROOM_APP_STORE
import Foundation
import Testing
@testable import RoomApp

@MainActor
struct RoomInterruptedSharesTests {
    @Test func showsWhatKeptFoldersHoldAndForgetsThemOnceGone() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let kept = root.appendingPathComponent(".room-share-a", isDirectory: true)
        let gone = root.appendingPathComponent(".room-share-b", isDirectory: true)
        try FileManager.default.createDirectory(at: kept, withIntermediateDirectories: true)
        try Data("older".utf8).write(to: kept.appendingPathComponent("photo.png"))
        let shares = RoomInterruptedShares()
        shares.kept = [kept, gone]
        #expect(shares.files.map(\.lastPathComponent) == ["photo.png"])
        shares.prune()
        #expect(shares.kept == [kept])
        try FileManager.default.removeItem(at: kept)
        shares.prune()
        #expect(shares.kept.isEmpty)
    }
}
#endif
