import Foundation
import SwiftUI
import Testing
@testable import RoomApp
@testable import RoomCore

@MainActor
struct RoomDiskMapRoomsTests {
    private func room(_ path: String, _ gb: Int64, _ protection: FolderProtection? = nil) -> RoomMapSelection.Room {
        .init(path: path, name: path, bytes: gb * 1_000_000_000, protection: protection)
    }

    @Test func tickingSelectsSeveralAndCountsTheShare() {
        let rooms = [room("Developer", 120), room("Library", 96, .library), room("Movies", 88), room("Downloads", 14)]
        var selection = RoomMapSelection()
        #expect(selection.toggle(rooms[2]) == nil)
        #expect(selection.toggle(rooms[3]) == nil)
        #expect(selection.count == 2)
        #expect(selection.bytes(in: rooms) == 102_000_000_000)
        #expect(selection.line(in: rooms, levelBytes: 430_000_000_000, place: "your home") == "2 selected, 102 GB, 24% of your home")
        #expect(selection.toggle(rooms[1]) == .library, "Library never ticks")
        #expect(!selection.contains("Library"))
        selection.toggle(rooms[2])
        #expect(selection.ticked == ["Downloads"], "a second tick unticks")
        selection.keep(only: ["Developer"])
        #expect(selection.isEmpty)
    }

    @Test func aTickNeverCarriesToAnotherMap() {
        var selection = RoomMapSelection()
        selection.shows(map: "A")
        selection.toggle(room("data", 4))
        selection.shows(map: "A")
        #expect(selection.contains("data"), "the same map keeps it")
        selection.shows(map: "B")
        #expect(selection.isEmpty, "B's data is another folder")
    }

    @Test func columnsFollowTheMockup() {
        #expect(RoomDiskRoomsLayout.columns(count: 7) == [[0], [1, 2], [3, 4], [5, 6]])
        #expect(RoomDiskRoomsLayout.columns(count: 8) == [[0], [1, 2], [3, 4], [5, 6, 7]], "a lone last room joins the column before")
        #expect(RoomDiskRoomsLayout.columns(count: 2) == [[0], [1]])
        #expect(RoomDiskRoomsLayout.columns(count: 0).isEmpty)
    }

    @Test func framesFillTheMapAndGiveZoomOrigins() {
        let bytes: [Int64] = [120, 96, 88, 74, 30, 14, 8].map { $0 * 1_000_000_000 }
        let size = CGSize(width: 800, height: 300)
        let frames = RoomDiskRoomsLayout.frames(bytes, in: size, gap: 6, minimum: CGSize(width: 96, height: 34))
        #expect(frames.count == 7)
        #expect(frames.allSatisfy { $0.minX >= 0 && $0.maxX <= 800.5 && $0.minY >= 0 && $0.maxY <= 300.5 })
        #expect(frames.allSatisfy { $0.width >= 95.9 && $0.height >= 33.9 }, "every room can hold a label")
        #expect(abs(frames[0].height - 300) < 0.5, "the largest room has the first column")
        let anchor = RoomDiskRoomsLayout.anchor(of: frames[0], in: size)
        #expect(anchor.x < 0.25 && abs(anchor.y - 0.5) < 0.01, "stepping into the first room zooms from its centre")
    }

    @Test func arrowsMoveToTheRoomThatWayAndStopAtTheEdges() {
        // Columns [[0], [1, 2], [3, 4], [5, 6]].
        let bytes: [Int64] = [120, 96, 88, 74, 30, 14, 8].map { $0 * 1_000_000_000 }
        let frames = RoomDiskRoomsLayout.frames(bytes, in: CGSize(width: 800, height: 300), gap: 6,
                                                minimum: CGSize(width: 96, height: 34))
        func move(_ index: Int, _ direction: RoomDiskRoomsLayout.Direction) -> Int {
            RoomDiskRoomsLayout.neighbour(of: index, in: frames, toward: direction)
        }
        #expect(move(0, .right) == 1, "the next column, not one further on")
        #expect(move(1, .down) == 2 && move(2, .up) == 1)
        #expect(move(1, .left) == 0 && move(2, .left) == 0)
        #expect(move(1, .right) == 3)
        #expect(move(2, .right) == 4, "the room level with this one")
        #expect(move(6, .left) == 4)
        #expect(move(0, .left) == 0 && move(0, .up) == 0 && move(0, .down) == 0)
        #expect(move(2, .down) == 2, "down never jumps to another column")
        #expect(move(5, .right) == 5)
    }

    @Test func arrowsReachEveryRoom() {
        for count in 1...RoomDiskRoomsLayout.maxRooms {
            let bytes = (0..<count).map { Int64(count - $0) * 1_000_000_000 }
            let frames = RoomDiskRoomsLayout.frames(bytes, in: CGSize(width: 880, height: 300), gap: 6,
                                                    minimum: RoomDiskRoomsLayout.minimumTile)
            var reached: Set<Int> = [0]
            var queue = [0]
            while let index = queue.popLast() {
                for direction in RoomDiskRoomsLayout.Direction.allCases {
                    let next = RoomDiskRoomsLayout.neighbour(of: index, in: frames, toward: direction)
                    if reached.insert(next).inserted { queue.append(next) }
                }
            }
            #expect(reached == Set(0..<count), "\(count) rooms")
        }
        #expect(RoomDiskRoomsLayout.neighbour(of: 3, in: [], toward: .right) == 3)
    }

    @Test func protectionsComeFromTheEngineAndStoreHasNoTicks() {
        let model = RoomFolderTrashModel(home: URL(fileURLWithPath: "/Users/someone", isDirectory: true),
                                         directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        #if ROOM_APP_STORE
        #expect(!RoomFolderTrashModel.isAvailable)
        #expect(model.protection(for: URL(fileURLWithPath: "/Users/someone/Movies/Old renders")) == .unverified, "Store never offers the tick")
        #else
        #expect(RoomFolderTrashModel.isAvailable)
        #expect(model.protection(for: URL(fileURLWithPath: "/Users/someone/Movies/Old renders")) == nil)
        #expect(model.protection(for: URL(fileURLWithPath: "/Users/someone/Movies")) == .standardFolder)
        #expect(model.protection(for: URL(fileURLWithPath: "/Users/someone/Library")) == .standardFolder)
        #expect(model.protection(for: URL(fileURLWithPath: "/Users/someone/Library/Caches/com.example")) == nil)
        #expect(model.protection(for: URL(fileURLWithPath: "/Users/someone/.gradle")) == nil)
        #expect(model.protection(for: URL(fileURLWithPath: "/Users/someone/Downloads/setup.dmg")) == nil)
        #endif
        #expect(model.protection(for: nil) == .unverified, "a room Room cannot locate is not movable")
    }

    @Test func folderReceiptsShowInHistory() async throws {
        #if !ROOM_APP_STORE
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("FolderModel-\(UUID().uuidString)").resolvingSymlinksInPath()
        let home = base.appendingPathComponent("home", isDirectory: true)
        let trash = base.appendingPathComponent("trash", isDirectory: true)
        let movies = home.appendingPathComponent("Renders", isDirectory: true)
        try FileManager.default.createDirectory(at: movies, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let model = RoomFolderTrashModel(home: home, directory: base.appendingPathComponent("receipts")) { source in
            let destination = trash.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.moveItem(at: source, to: destination)
            return destination
        }
        let missing = home.appendingPathComponent("Gone", isDirectory: true)
        let review = try #require(model.review([(url: movies, name: "Renders", bytes: 88_000_000_000),
                                                (url: missing, name: "Gone", bytes: 1)]))
        #expect(review.dropped == ["Gone"], "a room Room cannot verify drops out and the review says so")
        #expect(review.bytes == 88_000_000_000)
        let receipt = try #require(await model.move(review))
        #expect(model.owns(receipt.id))
        #expect(model.activity.first?.title == "1 item from Disk Map")
        #expect(model.activity.first?.details.first?.source == "diskMap")
        #expect(model.lastMovedID == receipt.id)
        await model.restore(receipt.id)
        #expect(FileManager.default.fileExists(atPath: movies.path))
        #endif
    }

    @Test func aReviewSaysWhatIsRiskyAndMovesOnlyOnceItIsAccepted() async throws {
        #if !ROOM_APP_STORE
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("FolderWarn-\(UUID().uuidString)").resolvingSymlinksInPath()
        let home = base.appendingPathComponent("home", isDirectory: true)
        let trash = base.appendingPathComponent("trash", isDirectory: true)
        let cache = home.appendingPathComponent("Library/Caches/com.example.app", isDirectory: true)
        let installer = home.appendingPathComponent("Downloads/setup.dmg")
        for url in [cache, installer.deletingLastPathComponent(), trash] {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }
        try Data(repeating: 1, count: 8).write(to: installer)
        defer { try? FileManager.default.removeItem(at: base) }
        let model = RoomFolderTrashModel(home: home, directory: base.appendingPathComponent("receipts")) { source in
            let destination = trash.appendingPathComponent(UUID().uuidString)
            try FileManager.default.moveItem(at: source, to: destination)
            return destination
        }
        let review = try #require(model.review([(url: cache, name: "com.example.app", bytes: 5_000),
                                                (url: installer, name: "setup.dmg", bytes: 8)]))
        #expect(review.requests.count == 2, "a single file can be reviewed")
        let cautions = await model.cautions(for: review)
        #expect(cautions == [[.library], []])
        #expect(!RoomFolderReviewSheet.canMove(cautions: nil, accepted: true), "still checking")
        #expect(!RoomFolderReviewSheet.canMove(cautions: cautions, accepted: false))
        #expect(RoomFolderReviewSheet.canMove(cautions: cautions, accepted: true))
        #expect(RoomFolderReviewSheet.canMove(cautions: [[], []], accepted: false), "nothing risky, nothing to accept")

        let receipt = try #require(await model.move(review.accepting(cautions)))
        #expect(receipt.movedCount == 2)
        #expect(model.activity.first?.title == "2 items from Disk Map")
        #endif
    }

    @Test func failedMovesNeverCountAsSpaceMade() {
        func item(_ status: ActivityStatus, _ bytes: Int64) -> FolderTrashItem {
            FolderTrashItem(originalPath: "/x/\(UUID())", trashPath: status == .trashed ? "/t/\(UUID())" : nil, bytes: bytes,
                            device: 1, inode: 1, status: status, message: "Trash refused")
        }
        let receipt = FolderTrashReceipt(id: UUID(), date: Date(), items: [item(.trashed, 10), item(.failed, 90)])
        #expect(receipt.movedBytes == 10 && receipt.movedCount == 1)
        #expect(RoomFolderTrashModel.summary(receipt) == "1 item did not move. It is where it was.")
        let nothing = FolderTrashReceipt(id: UUID(), date: Date(), items: [item(.failed, 90)])
        #expect(nothing.movedCount == 0 && !nothing.canRestore)
        let partial = FolderTrashReceipt(id: UUID(), date: Date(), items: [item(.restored, 10), item(.trashed, 5)])
        #expect(RoomFolderTrashModel.restoreOutcome(partial) == "1 of 2 put back. Trash refused")
        let full = FolderTrashReceipt(id: UUID(), date: Date(), items: [item(.restored, 10), item(.failed, 5)])
        #expect(RoomFolderTrashModel.restoreOutcome(full) == "Put back", "failed items were never moved, so not missing")

        let lost = FolderTrashItem(originalPath: "/x/lost", trashPath: nil, bytes: 5, device: 1, inode: 1, status: .trashed,
                                   message: "Look for it in Trash.")
        let stranded = FolderTrashReceipt(id: UUID(), date: Date(), items: [item(.restored, 10), lost])
        #expect(RoomFolderTrashModel.summary(stranded) == "Look for it in Trash.", "said, though nothing failed")
        let activity = RoomActivity(id: stranded.id, date: stranded.date, bytes: 15, itemCount: 2, restoredCount: 1,
                                    errorCount: 0, canRestore: false, stranded: RoomFolderTrashModel.stranded(stranded),
                                    title: "", details: [])
        #expect(RoomHistoryScreen.settledWord(activity) == "In Trash", "never Restored while one is left behind")
    }

    @Test func toastReportsWhatRestoreDid() {
        var toast = RoomMadeToastState(receiptID: UUID(), bytes: 22_000_000_000)
        toast.restored = true
        #expect(toast.text == "Putting back…", "never claims success before the result")
        toast.outcome = RoomMadeToastState.cacheOutcome(itemCount: 4, restoredCount: 3, stillRestorable: true)
        #expect(toast.text == "3 of 4 put back. The rest stays in Trash.")
        #expect(RoomMadeToastState.cacheOutcome(itemCount: 4, restoredCount: 4, stillRestorable: false) == "Put back")
        #expect(RoomMadeToastState.cacheOutcome(itemCount: 4, restoredCount: 0, stillRestorable: true).hasPrefix("Nothing came back"))
    }

    @Test func oneCleanupAtATime() {
        let folders = RoomFolderTrashModel(home: URL(fileURLWithPath: "/Users/someone", isDirectory: true),
                                           directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        var cacheBusy = true
        folders.otherCleanupBusy = { cacheBusy }
        #expect(!folders.canMove, "a cache move or restore blocks folder moves")
        cacheBusy = false
        #expect(folders.canMove == RoomFolderTrashModel.isAvailable)
        let caches = RoomViewModel(engine: CacheEngine(configuration: .standard, activityDirectory:
            FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)))
        #expect(!caches.isWorking)
        caches.externalCleanupBusy = true
        #expect(caches.isWorking, "a folder move blocks cache cleanups, restores and the menu bar")
        #expect(!caches.canReviewCleanup)
    }
}

@MainActor
struct RoomDiskRoomsFoldTests {
    @Test func tinyRoomsFoldIntoOtherSoNamesFit() {
        let gb: (Int64) -> Int64 = { $0 * 1_000_000_000 }
        // The sample home: Desktop (5) and Music (3) are under 2.5 % of 430 GB and join Other.
        let home = [120, 96, 88, 74, 30, 14, 5, 3].map(gb)
        #expect(RoomDiskRoomsLayout.kept(home) == 6)
        // A small level keeps every room, however small.
        #expect(RoomDiskRoomsLayout.kept([40, 20, 14, 1].map(gb)) == 4)
        // Never more than nine rooms, Other included.
        #expect(RoomDiskRoomsLayout.kept(Array(repeating: gb(10), count: 20)) == RoomDiskRoomsLayout.maxRooms - 1)
        #expect(RoomDiskRoomsLayout.kept(Array(repeating: gb(10), count: 9)) == 9)
        let frames = RoomDiskRoomsLayout.frames(Array(home.prefix(6)) + [gb(8)], in: CGSize(width: 880, height: 226),
                                                gap: 6, minimum: RoomDiskRoomsLayout.minimumTile)
        #expect(frames.allSatisfy { $0.width >= RoomDiskRoomsLayout.minimumTile.width - 0.1 })
    }
}
