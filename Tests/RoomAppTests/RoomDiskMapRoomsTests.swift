import Foundation
import SwiftUI
import Testing
@testable import RoomApp
@testable import RoomCore

@MainActor
struct RoomDiskMapRoomsTests {
    @Test func folderPreviewShowsMeasuredChildrenAndAccountsForTheTail() {
        func node(_ name: String, _ size: Int64, _ children: [RoomTreeNode] = []) -> RoomTreeNode {
            RoomTreeNode(name: name, relativePath: name, allocatedBytes: size, fileCount: 1, kindBytes: [:],
                         isPartial: false, isDirectory: true, children: children, other: nil)
        }
        let children = [node("Tiny", 3), node("Photos", 49), node("Files", 42)]
        let parts = RoomDiskPreview.parts(of: node("Home", 100, children))
        #expect(parts.map(\.name) == ["Photos", "Files", nil])
        #expect(parts.map(\.bytes) == [49, 42, 9])
        let afterMove = RoomDiskPreview.parts(of: node("Home", 100, children)) { $0 == "Photos" }
        #expect(afterMove.map(\.name) == ["Files", nil])
        #expect(afterMove.map(\.bytes) == [42, 58])
        #expect(RoomDiskPreview.parts(of: node("Empty", 0)).isEmpty)
        #expect(RoomDiskPreview.parts(of: node("Uncertain", 50, children)).isEmpty)
        let many = RoomDiskPreview.parts(of: node("More", 90, (1...9).map { node("Folder \($0)", 10) }))
        #expect(many.count == 6 && many.last?.bytes == 40)
    }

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
        selection.keep { $0 == "Developer" }
        #expect(selection.isEmpty)
    }

    @Test func aTickedFolderTakesWhatIsInIt() {
        var selection = RoomMapSelection()
        selection.toggle(room("Movies/Trip/a.mov", 4))
        selection.toggle(room("Movies 2", 1))
        selection.toggle(room("Movies", 88))
        #expect(selection.ticked == ["Movies 2", "Movies"], "the file inside is not counted beside its folder")
        #expect(selection.isCovered("Movies/Trip/a.mov") && !selection.isCovered("Movies 2"))
        selection.toggle(room("Movies/Trip", 10))
        #expect(selection.ticked == ["Movies 2", "Movies"], "it already goes with the folder")
    }

    @Test func aRoomKnowsHowMuchInsideItIsTicked() {
        let things = [room("Movies/a.mov", 12), room("Movies/Trip/b.mov", 4), room("Movies 2/c.mov", 1)]
        var selection = RoomMapSelection()
        things.forEach { selection.toggle($0) }
        #expect(selection.inside(["Movies", "Documents"], of: things) == ["Movies": 16_000_000_000])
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

    @Test func roomsFillTheMapAndEachHasSpaceForItsName() {
        let bytes: [Int64] = [120, 96, 88, 74, 30, 14, 8].map { $0 * 1_000_000_000 }
        for size in [CGSize(width: 458, height: 300), CGSize(width: 620, height: 560)] {
            let frames = RoomDiskRoomsLayout.frames(bytes, in: size, gap: 6)
            #expect(frames.count == 7)
            #expect(frames.allSatisfy { $0.minX >= 0 && $0.maxX <= size.width + 0.5 && $0.minY >= 0 && $0.maxY <= size.height + 0.5 })
            #expect(frames.allSatisfy { $0.width >= 100 && $0.height >= 40 }, "every room can hold a label")
            #expect(frames[0].minX == 0 && frames[0].minY == 0, "the largest room comes first")
        }
    }

    @Test func hideMakesEveryRoomAsBigAsTheNext() {
        let frames = RoomDiskRoomsLayout.frames([90, 5, 5, 1], in: CGSize(width: 400, height: 300), gap: 0, hidden: true)
        #expect(frames.allSatisfy { abs($0.width * $0.height - 30_000) < 1 })
    }

    @Test func arrowsStopAtTheEdges() {
        // Two columns: one room, then two.
        let frames = [CGRect(x: 0, y: 0, width: 100, height: 206), CGRect(x: 106, y: 0, width: 100, height: 100),
                      CGRect(x: 106, y: 106, width: 100, height: 100)]
        func move(_ index: Int, _ direction: RoomDiskRoomsLayout.Direction) -> Int {
            RoomDiskRoomsLayout.neighbour(of: index, in: frames, toward: direction)
        }
        #expect(move(1, .down) == 2 && move(2, .up) == 1)
        #expect(move(1, .left) == 0 && move(2, .left) == 0)
        #expect(move(0, .left) == 0 && move(0, .up) == 0 && move(0, .down) == 0)
        #expect(move(2, .down) == 2 && move(1, .right) == 1)
    }

    @Test func arrowsReachEveryRoom() {
        for count in 1...RoomDiskRoomsLayout.maxRooms {
            let bytes = (0..<count).map { Int64(count - $0) * 1_000_000_000 }
            let frames = RoomDiskRoomsLayout.frames(bytes, in: CGSize(width: 520, height: 300), gap: 6)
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
        #expect(model.activity.first?.title == "Renders", "a receipt says what moved")
        #expect(model.activity.first?.standing == .waiting(88_000_000_000))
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
        #expect(model.activity.first?.title == "com.example.app and setup.dmg")
        for path in try FileManager.default.contentsOfDirectory(at: trash, includingPropertiesForKeys: nil) {
            try FileManager.default.removeItem(at: path)
        }
        await model.look()
        #expect(model.activity.first?.standing == .emptied, "nothing to restore once Trash is empty")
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
        #expect(RoomHistoryScreen.settledWord(activity) == "Check Trash", "the missing path proves neither presence nor restore")
        #expect(activity.waitingBytes == 0 && activity.restoreTitle == nil)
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
    }
}

struct RoomDiskBiggestTests {
    private func node(_ path: String, _ gb: Int64 = 0, _ children: [RoomTreeNode] = [], folder: Bool = false) -> RoomTreeNode {
        let bytes = max(gb * 1_000_000_000, children.reduce(0) { $0 + $1.allocatedBytes })
        return RoomTreeNode(name: path.split(separator: "/").last.map(String.init) ?? "", relativePath: path, allocatedBytes: bytes,
                            fileCount: 1, kindBytes: [:], isPartial: false, isDirectory: folder || !children.isEmpty,
                            children: children, other: nil)
    }

    @Test func findsOneBigFileHoweverDeepAndKeepsAnEvenFolderWhole() {
        let clips = (1...8).map { node("Movies/Clips/\($0).mov", 1) }
        let home = [node("Movies", 0, [node("Movies/Trip", 0, [node("Movies/Trip/wedding.mov", 12), node("Movies/Trip/notes", 1)]),
                                       node("Movies/Clips", 0, clips)]),
                    node("old.dmg", 9)]
        let found = RoomDiskBiggest.find(in: home, openFirst: true).map(\.relativePath)
        #expect(found == ["Movies/Trip/wedding.mov", "old.dmg", "Movies/Clips", "Movies/Trip/notes"])
    }

    @Test func librariesAndAppsStayWhole() {
        let library = node("Pictures/Photos.photoslibrary", 0, [node("Pictures/Photos.photoslibrary/originals", 40)])
        #expect(RoomDiskBiggest.find(in: [library], openFirst: true).map(\.name) == ["Photos.photoslibrary"])
    }

    @Test func nothingListedHoldsAnythingElseListed() {
        let deep = node("a", 0, [node("a/b", 0, [node("a/b/c", 0, [node("a/b/c/d", 30), node("a/b/c/e", 2)]), node("a/b/f", 8)])])
        let found = RoomDiskBiggest.find(in: [deep, node("z", 3)], openFirst: false).map(\.relativePath)
        #expect(!found.contains { one in found.contains { $0.hasPrefix(one + "/") } })
        #expect(found.first == "a/b/c/d")
        #expect(RoomDiskBiggest.find(in: [deep], openFirst: false, limit: 1).count == 1)
    }

    @Test func listsWhatIsUntouchedInThisFolderOnly() {
        let movies = node("Movies", 0, [node("Movies/wedding.mov", 12), node("Movies/new.mov", 20)])
        let tree = node("", 0, [movies, node("old.dmg", 30)])
        let paths = ["/Users/me/Movies/wedding.mov", "/Users/me/old.dmg", "/Users/me/gone.zip", "/Volumes/other/old.dmg"]
        #expect(RoomDiskBiggest.untouched(paths, root: "/Users/me", level: tree, tree: tree).map(\.relativePath) == ["old.dmg", "Movies/wedding.mov"])
        #expect(RoomDiskBiggest.untouched(paths, root: "/Users/me", level: movies, tree: tree).map(\.name) == ["wedding.mov"])
    }

    @Test func saysWhereAThingIs() {
        #expect(RoomDiskBiggest.place(of: "Movies/Trip/wedding.mov", in: "") == "Trip")
        #expect(RoomDiskBiggest.place(of: "Movies/wedding.mov", in: "Movies") == nil)
        #expect(RoomDiskBiggest.place(of: "old.dmg", in: "") == nil)
    }
}

struct RoomLitDotsTests {
    @Test func listedThingsLightTheRoomTheyAreIn() {
        func thing(_ path: String, _ bytes: Int64) -> RoomMapSelection.Room {
            .init(path: path, name: path, bytes: bytes, protection: nil)
        }
        let other = RoomDiskRoomsLayout.other
        let shares = RoomDiskRoomsLayout.shares(
            [thing("Movies/Wedding.mov", 12), thing("Movies/Old/Trip.mov", 3), thing("Movies2", 5), thing("Pictures", 7)],
            in: ["Movies", "Pictures", other])
        // "Movies2" is not inside "Movies": it has no room of its own, so it is in Other.
        #expect(shares == ["Movies": 15, "Pictures": 7, other: 5])
        #expect(RoomDiskRoomsLayout.shares([thing("Desktop/a", 1)], in: ["Movies"]).isEmpty)
    }

    @Test func pointingLightsOneThingAndTicksKeepTheirs() {
        let wedding = RoomMapSelection.Room(path: "Movies/Wedding.mov", name: "Wedding.mov", bytes: 12, protection: nil)
        let trip = RoomMapSelection.Room(path: "Movies/Trip.mov", name: "Trip.mov", bytes: 3, protection: nil)
        let rooms = ["Movies", "Pictures"], about: [String: Int64] = ["Movies": 15, "Pictures": 7]
        var selection = RoomMapSelection()
        func lit(_ thing: RoomMapSelection.Room?, going: [String: Int64] = [:]) -> [String: Int64] {
            RoomDiskRoomsLayout.lit(going: going, about: about, pointedAt: thing, selection: selection, in: rooms)
        }
        #expect(lit(nil) == about)
        #expect(lit(wedding) == ["Movies": 12], "only what is pointed at")
        _ = selection.toggle(wedding)
        #expect(lit(nil, going: ["Movies": 12]) == ["Movies": 12])
        #expect(lit(trip, going: ["Movies": 12]) == ["Movies": 15], "added to what is ticked")
        #expect(lit(wedding, going: ["Movies": 12]) == ["Movies": 12], "a ticked thing is not counted twice")
    }

    @Test func aRowLightsOnlyWhatIsTicked() {
        #expect(RoomDotBar.lit(0, of: 100, dots: 10) == 0)
        #expect(RoomDotBar.lit(1, of: 100, dots: 10) == 1)
        #expect(RoomDotBar.lit(30, of: 100, dots: 10) == 3)
        #expect(RoomDotBar.lit(200, of: 100, dots: 10) == 10)
    }

    @Test func aReviewShowsTheDiskOnlyForWhatIsOnIt() {
        let disk = RoomVolumeCapacity(capacityBytes: 100, freeBytes: 20)
        #expect(RoomReviewGain.disk(disk, bytes: 5, hidden: false, onDisk: true) == disk)
        #expect(RoomReviewGain.disk(disk, bytes: 5, hidden: true, onDisk: true) == nil)
        #expect(RoomReviewGain.disk(disk, bytes: 0, hidden: false, onDisk: true) == nil)
        #expect(RoomReviewGain.disk(disk, bytes: 5, hidden: false, onDisk: false) == nil)
        #expect(RoomReviewWords.body(.caches).hasSuffix("until you empty Trash."))
    }
}
