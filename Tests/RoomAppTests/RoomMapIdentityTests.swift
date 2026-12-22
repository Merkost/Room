import Foundation
@testable import RoomApp
@testable import RoomCore
import Testing

extension RoomTreeNode.ScannedID {
    /// What a fresh scan of `url` would record.
    static func live(_ url: URL) -> Self? {
        FolderTrashEngine.identity(of: url).map { .init(device: $0.device, inode: $0.inode) }
    }
}

/// A Disk Map move is tied to what the map scanned, not to whatever sits at the path now.
@MainActor
struct RoomMapIdentityTests {
    @Test func aFolderReplacedSinceTheScanIsLeftOutOfTheReview() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("MapIdentity-\(UUID().uuidString)").resolvingSymlinksInPath()
        let home = base.appendingPathComponent("home", isDirectory: true)
        let folder = home.appendingPathComponent("Renders", isDirectory: true)
        let kept = home.appendingPathComponent("Kept", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: kept, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let model = RoomFolderTrashModel(home: home, directory: base.appendingPathComponent("receipts")) { _ in
            Issue.record("a review never moves anything")
            throw CocoaError(.fileWriteNoPermission)
        }
        let scanned = try #require(RoomTreeNode.ScannedID.live(folder))
        try FileManager.default.removeItem(at: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        #expect(RoomTreeNode.ScannedID.live(folder) != scanned, "the stand-in is another folder")

        let review = try #require(model.review([(url: folder, name: "Renders", bytes: 1, scanned: scanned),
                                                (url: kept, name: "Kept", bytes: 1, scanned: .live(kept))]))
        #expect(review.dropped == ["Renders"])
        #expect(review.requests.map(\.url) == [kept])
    }

    @Test func aMapSavedBeforeRoomKeptIdentitiesCannotMoveAnything() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("MapIdentityOld-\(UUID().uuidString)").resolvingSymlinksInPath()
        let home = base.appendingPathComponent("home", isDirectory: true)
        let folder = home.appendingPathComponent("Renders", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let model = RoomFolderTrashModel(home: home, directory: base.appendingPathComponent("receipts"))
        #expect(model.review([(url: folder, name: "Renders", bytes: 1, scanned: nil)]) == nil)
    }

    @Test func savedMapsWithoutIdentitiesStillOpen() throws {
        var node = RoomTreeNode(name: "a", relativePath: "a", allocatedBytes: 1, fileCount: 1, kindBytes: [:],
                                isPartial: false, isDirectory: true, children: [], other: nil)
        let old = try JSONEncoder().encode(node)
        #expect(try JSONDecoder().decode(RoomTreeNode.self, from: old).scannedID == nil)
        node.scannedID = .init(device: 3, inode: 9)
        let saved = try JSONDecoder().decode(RoomTreeNode.self, from: JSONEncoder().encode(node))
        #expect(saved.scannedID == .init(device: 3, inode: 9))
    }
}
