import Foundation
import Testing
@testable import RoomApp
@testable import RoomCore

/// nav-v3 screen hierarchy: one headline with the number first, one supporting line, sizes through RoomFormat.gb.
@MainActor
struct RoomScreenHierarchyTests {
    @Test func overviewLeadsWithFreeSpaceAndTheGoalDistance() {
        let above = RoomOverviewWords.make(freeBytes: 64_000_000_000, capacityBytes: 494_000_000_000, goalBytes: 50_000_000_000,
                                           change: .since(label: "Monday", usedBytes: -8_000_000_000))
        #expect(above.headline == RoomHeadline(figure: "64 GB", words: "free"))
        #expect(above.supporting == "of 494 GB, 14 GB above your goal")
        #expect(above.changeNote == "8 GB more free than Monday")
        #expect(RoomOverviewWords.reviewPromise == "Nothing moves without a review")

        let below = RoomOverviewWords.make(freeBytes: 30_000_000_000, capacityBytes: 494_000_000_000, goalBytes: 50_000_000_000,
                                           change: .tracking)
        #expect(below.supporting == "of 494 GB, 20 GB below your goal")
        #expect(below.changeNote == nil)

        let unread = RoomOverviewWords.make(freeBytes: nil, capacityBytes: nil, goalBytes: nil, change: .tracking)
        #expect(unread.headline.figure == nil, "a missing measurement is never a zero")
        #expect(unread.supporting == nil)
        #expect(unread.changeNote == nil)
    }

    @Test func floorPlanSortsKindsAndKeepsFreeLast() {
        let plan = RoomOverviewFloorPlan.make(kinds: [("media", 88), ("developer", 120), ("apps", 96), ("documents", 74),
                                                      ("system", 52), ("archives", 3)],
                                              notMappedBytes: 0, freeBytes: 64_000_000_000, capacityBytes: 494_000_000_000)
        #expect(plan.rooms.map(\.title) == ["Developer", "Apps", "Media", "Documents", "System", "Other", "Free"])
        #expect(plan.rooms.last?.isFree == true)
        #expect(plan.percent(of: plan.rooms[0]) == 24)
        let unmapped = RoomOverviewFloorPlan.make(kinds: nil, notMappedBytes: 0, freeBytes: 64, capacityBytes: 494)
        #expect(unmapped.rooms.map(\.title) == ["Used", "Free"], "no map: Room does not guess what is inside")
    }

    @Test func floorPlanRoomsFillThePlanWithFreeLastAndNoneTooSmall() {
        let gigabytes: [Int64] = [120, 109, 96, 91, 1]
        let rooms = gigabytes.enumerated().map { index, size in
            RoomOverviewFloorPlan.Room(fill: .kind("kind-\(index)"), title: "Kind \(index)", bytes: size * 1_000_000_000)
        } + [RoomOverviewFloorPlan.Room(fill: .free, title: "Free", bytes: 64_000_000_000)]
        for size in [CGSize(width: 650, height: 240), CGSize(width: 1046, height: 360)] {
            let frames = RoomOverviewFloorPlan.frames(rooms, in: size, gap: 6)
            #expect(frames.count == 6)
            #expect(frames.values.allSatisfy { $0.width > 50 && $0.height > 50 }, "\(frames)")
            #expect(frames.values.allSatisfy { CGRect(origin: .zero, size: size).insetBy(dx: -0.5, dy: -0.5).contains($0) })
            #expect(frames["free"].map { abs($0.maxX - size.width) < 0.5 && abs($0.maxY - size.height) < 0.5 } == true)
        }
    }

    @Test func whatCouldGoNeverExceedsItsRoom() {
        let plan = RoomOverviewFloorPlan.make(kinds: [("developer", 10), ("media", 88)], notMappedBytes: 0,
                                              freeBytes: 64_000_000_000, capacityBytes: 494_000_000_000,
                                              couldGo: ["developer": 15_000_000_000, "media": 9_000_000_000])
        #expect(plan.rooms.map(\.couldGo) == [9_000_000_000, 10_000_000_000, 0])
        #expect(plan.dots(1) == 1, "anything at all is at least one dot")
        #expect(plan.dots(0) == 0)
    }

    @Test func leftoverKindsGetTheirOwnRoomBesideSystem() {
        let kinds: [(String, Double)] = [("developer", 120), ("system", 100), ("documents", 90), ("apps", 80),
                                         ("media", 70), ("archives", 14), ("hidden", 6)]
        let plan = RoomOverviewFloorPlan.make(kinds: kinds, notMappedBytes: 0, freeBytes: 64_000_000_000,
                                              capacityBytes: 544_000_000_000)
        #expect(Set(plan.rooms.map(\.id)).count == plan.rooms.count, "a shared identity draws one room twice")
        #expect(plan.rooms.filter { $0.title == "Other" }.map(\.bytes) == [20_000_000_000])
        #expect(plan.rooms.filter { $0.title == "System" }.count == 1)
    }

    @Test func equalSizedCacheRowsKeepOneOrder() {
        let browser = (agents: false, bytes: Int64(2), name: "Browser caches", id: "b")
        let homebrew = (agents: false, bytes: Int64(2), name: "Homebrew downloads", id: "a")
        #expect(RoomViewModel.listsBefore(browser, homebrew))
        #expect(!RoomViewModel.listsBefore(homebrew, browser))
    }

    @Test func cachesSayWhatCanGoOrAllClear() {
        var input = RoomCachesWords.Input()
        input.hasReport = true
        input.foundBytes = 31_400_000_000
        input.selectedBytes = 22_400_000_000
        input.freeBytes = 64_000_000_000
        input.disk = RoomVolumeCapacity(capacityBytes: 70_000_000_000, freeBytes: input.freeBytes, device: 42)
        let found = RoomCachesWords.make(input)
        #expect(found.headline == RoomHeadline(figure: "22 GB", words: "chosen"))
        #expect(found.supporting == "Review what you’ve chosen")
        #expect(found.note == "Nothing moves without a review. Everything goes to Trash.")
        input.selectedDevice = 7
        #expect(RoomCachesWords.make(input).supporting == "Review what you’ve chosen")
        input.selectedDevice = 42
        #expect(RoomCachesWords.make(input).supporting == "64 GB free now. Up to 70 GB once you empty Trash")

        input.selectedBytes = 0
        #expect(RoomCachesWords.make(input).headline == RoomHeadline(figure: "31 GB", words: "could go"))

        input.foundBytes = 0
        #expect(RoomCachesWords.make(input).headline == .words("All clear"))

        input.unreadable = 2
        #expect(RoomCachesWords.make(input).note == "2 places could not be read. Room left them alone.")

        var scanning = RoomCachesWords.Input()
        scanning.scanning = true
        scanning.checked = 3
        scanning.toCheck = 11
        #expect(RoomCachesWords.make(scanning).supporting == "3 of 11 places scanned")
        #expect(RoomCachesWords.make(RoomCachesWords.Input()).headline == .words("Find what can go"))
    }

    @Test func memoryLeadsWithTheNumberInUse() {
        let gib: Int64 = 1_073_741_824
        let words = RoomMemoryWords.make(usedBytes: 9 * gib, totalBytes: 16 * gib, pressureRaw: "normal")
        #expect(words.headline == RoomHeadline(figure: "9", words: "of 16 GB in use"))
        #expect(words.supporting == "Pressure is normal")
        #expect(RoomMemoryWords.make(usedBytes: nil, totalBytes: nil, pressureRaw: nil).headline.figure == nil)
    }

    @Test func diskMapNamesTheLevel() {
        let now = Date(timeIntervalSince1970: 2_000_000)
        let home = RoomDiskMapWords.make(levelName: "kosta", atRoot: true, rootIsHome: true, bytes: 430_000_000_000,
                                         partial: false, folders: 12, scannedAt: now.addingTimeInterval(-3 * 86_400), now: now)
        #expect(home.headline == RoomHeadline(figure: "430 GB", words: "in your home"))
        #expect(home.supporting == "12 folders, scanned 3 days ago")
        let inside = RoomDiskMapWords.make(levelName: "Developer", atRoot: false, rootIsHome: true, bytes: 120_000_000_000,
                                           partial: false, folders: 4, scannedAt: now, now: now)
        #expect(inside.headline.words == "in Developer" && inside.headline.masksWords, "Hide masks the folder name")
        #expect(inside.supporting == "4 folders inside")
    }

    @Test func mappingCountsOnceUnderItsHeadline() {
        let home = RoomDiskMapWords.mapping(name: nil, stopped: false, measured: 5, total: 11, files: 12,
                                            bytes: 86_000_000_000, hidden: false)
        #expect(home.headline == .words("Scanning your home folder"))
        #expect(home.supporting == "5 of 11 folders · 12 files · 86 GB so far")
        let folder = RoomDiskMapWords.mapping(name: "Studio", stopped: false, measured: 0, total: nil, files: 0,
                                              bytes: 0, hidden: true)
        #expect(folder.headline.words == "Studio" && folder.headline.masksWords, "Hide masks the folder name")
        #expect(folder.supporting == "Scanning folders", "Hide leaves no size or file count")
        let stopped = RoomDiskMapWords.mapping(name: nil, stopped: true, measured: 4, total: 11, files: 12,
                                               bytes: 86_000_000_000, hidden: false)
        #expect(stopped.headline == .words("Scan stopped"))
        #expect(stopped.supporting == "4 of 11 folders scanned · 86 GB so far")
    }

    @Test func occupiedReceiptLeavesTrashBytesVisibleAndForecastCountsOnlyThisDisk() {
        let gb: Int64 = 1_000_000_000
        func receipt(_ device: UInt64?, _ state: RoomRestoreState) -> RoomActivity {
            RoomActivity(id: UUID(), date: .now, bytes: gb, itemCount: 1, restoredCount: 0, errorCount: 0, canRestore: true,
                seen: RoomTrashObservation(presentBytes: gb, goneBytes: 0, restoredBytes: 0, canObserve: true),
                title: "Cache", details: [.init(id: UUID(), name: "Cache", path: "/cache", message: "",
                    isRestored: false, canRestore: true, bytes: gb, device: device, restoreState: state)])
        }
        var offline = receipt(14, .unavailable)
        offline.seen = nil
        #expect(offline.waitingBytes == 0)
        #expect(offline.standing == .adrift)
        #expect(offline.restoreTitle == nil)
        let occupied = receipt(14, .occupied)
        #expect(occupied.waitingBytes == gb)
        #expect(occupied.restoreTitle == nil)
        #expect(occupied.recoveryNote?.contains("in use") == true)
        #expect(receipt(14, .ready).restoreTitle == "Restore")
        #expect(receipt(nil, .unavailable).restoreTitle == nil)
        let disk = RoomVolumeCapacity(capacityBytes: 100 * gb, freeBytes: 64 * gb, volumeID: "root", device: 14)
        let summary = RoomHistoryPresentation.make([occupied, receipt(43, .ready), receipt(nil, .unavailable)], disk: disk)
        #expect(summary.waitingBytes == 3 * gb)
        #expect(summary.supporting(freeBytes: 64 * gb) == "64 GB free now. Up to 65 GB once you empty Trash")
        #expect(summary.note?.contains("restore any") != true)
    }

    @Test func historySaysWhatIsStillInTrash() {
        let calendar = Calendar(identifier: .gregorian)
        let a = UUID(), b = UUID(), c = UUID()
        func receipt(_ id: UUID, _ month: Int, _ day: Int, gb: Int64, gone: Int64 = 0, restored: Bool = false) -> RoomActivity {
            RoomActivity(id: id, date: calendar.date(from: DateComponents(year: 2026, month: month, day: day))!, bytes: gb * 1_000_000_000,
                         itemCount: 1, restoredCount: restored ? 1 : 0, errorCount: 0, canRestore: !restored,
                         seen: RoomTrashObservation(presentBytes: (gb - gone) * 1_000_000_000, goneBytes: gone * 1_000_000_000,
                                                    restoredBytes: 0, canObserve: true),
                         title: "", details: [])
        }
        let presentation = RoomHistoryPresentation.make([
            receipt(a, 11, 24, gb: 14), receipt(b, 11, 3, gb: 14, gone: 14), receipt(c, 10, 20, gb: 6, restored: true)
        ], calendar: calendar)
        #expect(presentation.headline == RoomHeadline(figure: "14 GB", words: "in Trash"), "emptied and restored things wait for nothing")
        #expect(presentation.months.map(\.receiptIDs) == [[a, b], [c]])
        let entries = [receipt(a, 11, 24, gb: 14), receipt(b, 11, 3, gb: 14, gone: 14), receipt(c, 10, 20, gb: 6, restored: true)]
        #expect(entries.filter(RoomHistoryPresentation.Filter.waiting.includes).map(\.id) == [a])
        #expect(entries.filter(RoomHistoryPresentation.Filter.emptied.includes).map(\.id) == [b])
        #expect(entries.filter(RoomHistoryPresentation.Filter.restored.includes).map(\.id) == [c])
        #expect(entries.filter(RoomHistoryPresentation.Filter.unverified.includes).isEmpty)
        #expect(presentation.supporting(freeBytes: 64_000_000_000) == "64 GB free now", "Unknown devices cannot top up this disk")
        #expect(RoomHistoryScreen.settledWord(receipt(b, 11, 3, gb: 14, gone: 14)) == "Emptied")
        #expect(RoomHistoryPresentation.make([receipt(b, 11, 3, gb: 14, gone: 14)]).headline == .words("Nothing left in Trash"))
        #expect(RoomHistoryPresentation.make([]).headline == .words("Nothing moved yet"))
    }

    @Test func hideMasksHeadlineFiguresAndNamesInSpeech() {
        let headline = RoomHeadline(figure: "120 GB", words: "in Developer", masksWords: true)
        #expect(headline.spoken(hidden: true) == "Size hidden name hidden")
        #expect(headline.spoken(hidden: false) == "120 GB in Developer")
        let hidden = RoomHideState(isOn: true)
        #expect(!RoomHideMask.display("120 GB", kind: .figure, hide: hidden).contains("120"))
    }
}

@Suite("Developer row columns") @MainActor
struct RoomDeveloperColumnTests {
    @Test func theNameColumnGrowsWithTheWindowAndStopsAtItsLimits() {
        #expect(RoomDeveloperView.nameColumn(width: 340) == RoomTokens.Developer.nameColumnMin)
        let middle = RoomDeveloperView.nameColumn(width: RoomTokens.Developer.barsBreak)
        #expect(middle > RoomTokens.Developer.nameColumnMin && middle < RoomTokens.Developer.nameColumnMax)
        #expect(RoomDeveloperView.nameColumn(width: 600) == RoomTokens.Developer.nameColumnMax)
    }
}
