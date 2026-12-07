import RoomCore
import Testing
@testable import RoomApp

struct RoomReclaimTests {
    @Test func theReviewUsesOnlyPrivateBytesAndQualifiesTheHeadlineWhenSpaceIsHeld() {
        let ordinary = ReclaimEstimate(allocated: 2_000_000_000, comesBackNow: 2_000_000_000, complete: true)
        let shared = ReclaimEstimate(allocated: 3_000_000_000, comesBackNow: 1_400_000_000, complete: true)
        let free: Int64 = 5_000_000_000

        #expect(RoomReviewReclaim([ordinary]).afterTrash(freeBytes: free) == "\(RoomFormat.gb(7_000_000_000)) once you empty Trash")
        #expect(RoomReviewReclaim([ordinary, shared]).afterTrash(freeBytes: free) == "Up to \(RoomFormat.gb(8_000_000_000)) once you empty Trash")
    }

    @Test func theReviewOmitsTheFutureFigureWhenPartOfTheSelectionIsUnmeasured() {
        let ordinary = ReclaimEstimate(allocated: 2_000_000_000, comesBackNow: 2_000_000_000, complete: true)
        let partial = ReclaimEstimate(allocated: 500_000_000, comesBackNow: 500_000_000, complete: false)
        #expect(RoomReviewReclaim([ordinary, nil]).afterTrash(freeBytes: 5_000_000_000) == nil)
        #expect(RoomReviewReclaim([ordinary, partial]).afterTrash(freeBytes: 5_000_000_000) == nil)
    }

    @Test func theItemNoteOnlyShowsKnownMaterialLossAndRespectsHide() {
        let shared = ReclaimEstimate(allocated: 3_000_000_000, comesBackNow: 1_200_000_000, complete: true)
        let partial = ReclaimEstimate(allocated: shared.allocated, comesBackNow: shared.comesBackNow, complete: false)
        #expect(RoomReclaimWords.note(shared, hidden: false)?.contains(RoomFormat.gb(1_200_000_000, hero: true)) == true)
        #expect(RoomReclaimWords.note(shared, hidden: false)?.contains("may come back") == true)
        #expect(RoomReclaimWords.note(shared, hidden: true) == nil)
        #expect(RoomReclaimWords.note(partial, hidden: false) == nil)
    }

    @Test func aReviewDoesNotCountNestedSelectionsTwice() {
        #expect(RoomReviewReclaim.distinctRoots(["/a/folder/file", "/a/folder", "/a/folder", "/a/folder-other"])
                == ["/a/folder", "/a/folder-other"])
    }
}
