import Testing
@testable import RoomApp

/// What each screen puts in the dock, state by state.
@MainActor
struct RoomDockPlanTests {
    @Test func overviewScansThenStopsThenGoesOnToWhatWasFound() {
        #expect(RoomOverviewDock.make(scanning: false, couldGo: 0, ticked: 0) == .init(main: .scan))
        #expect(RoomOverviewDock.make(scanning: false, couldGo: 0, ticked: 0, waiting: 9) == .init(main: .trash, rescan: true))
        #expect(RoomOverviewDock.make(scanning: true, couldGo: 5, ticked: 3) == .init(main: .stop))
        #expect(RoomOverviewDock.make(scanning: false, couldGo: 5, ticked: 3) == .init(main: .review(bytes: 3), rescan: true))
        #expect(RoomOverviewDock.make(scanning: false, couldGo: 5, ticked: 0) == .init(main: .cleanUp, rescan: true))
        #expect(RoomOverviewDock.make(scanning: false, couldGo: 5, ticked: 0, waiting: 9) == .init(main: .cleanUp, rescan: true))
    }

    @Test func cachesOfferTheFolderPickerWhenNoApprovedFolderCanBeRead() {
        let input = RoomCachesDock.Input(unreadableFolders: true, hasReport: true)
        #expect(RoomCachesDock.make(input) == .init(main: .chooseFolder))
    }

    @Test func cachesChecksThenReviews() {
        var input = RoomCachesDock.Input()
        #expect(RoomCachesDock.make(input) == .init(main: .check))
        input.needsFolder = true
        #expect(RoomCachesDock.make(input) == .init(main: .chooseFolder))
        input.needsFolder = false
        input.scanning = true
        #expect(RoomCachesDock.make(input) == .init(main: .stop))
        input.scanning = false
        input.hasReport = true
        input.reviewBytes = 7
        #expect(RoomCachesDock.make(input) == .init(main: .review(bytes: 7), checkAgain: true))
        input.partial = true
        #expect(RoomCachesDock.make(input) == .init(main: .check), "a partial result is checked again, not reviewed")
        input.partial = false
        input.reviewBytes = 0
        input.movedWithNothingLeft = true
        #expect(RoomCachesDock.make(input) == .init(main: .check), "nothing left to review after a move")
        input.reviewBytes = nil
        #expect(RoomCachesDock.make(input) == .init(main: .check))
        input.waitingBytes = 33
        #expect(RoomCachesDock.make(input) == .init(main: .trash, checkAgain: true), "the space still to get is in Trash")
        input.reviewBytes = 7
        #expect(RoomCachesDock.make(input) == .init(main: .review(bytes: 7), checkAgain: true), "something ticked comes first")
    }

    @Test func diskMapMapsThenRescansThenMovesWhatIsTicked() {
        var input = RoomDiskDock.Input()
        #expect(RoomDiskDock.make(input) == .init(main: .chooseFolder))
        input.offersHome = true
        #expect(RoomDiskDock.make(input) == .init(main: .scanHome), "the home folder first; any other folder is on the screen")
        input.pendingFolder = true
        #expect(RoomDiskDock.make(input) == .init(main: .mapPending, side: .chooseAnother))
        input.hasMap = true
        #expect(RoomDiskDock.make(input) == .init(main: .rescan, side: .mapAnother))
        input.cancelled = true
        #expect(RoomDiskDock.make(input) == .init(main: .mapAgain, side: .mapAnother))
        input.tickedBytes = 9
        #expect(RoomDiskDock.make(input) == .init(main: .moveToTrash(bytes: 9), side: .rescan))
        input.lostAccess = true
        #expect(RoomDiskDock.make(input) == .init(main: .chooseAgain), "a map without access cannot be moved or rescanned")
        input.showsMap = false
        #expect(RoomDiskDock.make(input) == .init(main: .none))
        input.scanning = true
        #expect(RoomDiskDock.make(input) == .init(main: .stop))
    }

    @Test func developerScansAndAsksOnlyForTheHomeWhenItMust() {
        #expect(RoomDeveloperDock.make(scanning: false, needsHome: true, hasResults: false) == .init(main: .allowHome))
        #expect(RoomDeveloperDock.make(scanning: false, needsHome: false, hasResults: false) == .init(main: .scan(again: false)))
        #expect(RoomDeveloperDock.make(scanning: false, needsHome: true, hasResults: true) == .init(main: .scan(again: true)))
        #expect(RoomDeveloperDock.make(scanning: true, needsHome: false, hasResults: true) == .init(main: .stop))
    }
}
