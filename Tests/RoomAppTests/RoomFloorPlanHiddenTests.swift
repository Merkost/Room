import Testing
import RoomCore
@testable import RoomApp

@Suite("The Hidden files room says what it holds")
struct RoomFloorPlanHiddenTests {
    @Test("Dot folders are named as files, not as something Room hides")
    func hiddenRoomIsExplained() {
        let plan = RoomOverviewFloorPlan.make(kinds: [("hidden", 12), ("developer", 30)], notMappedBytes: 0,
                                              freeBytes: 50_000_000_000, capacityBytes: 100_000_000_000)
        let hidden = plan.rooms.first { $0.id == "hidden" }
        #expect(hidden?.title == "Hidden files")
        let help = hidden.flatMap(RoomOverviewFloorPlan.explanation)
        #expect(help?.contains("start with a dot") == true)
        #expect(help?.contains("Room still measures them") == true)
    }

    @Test("Only the room that could mislead has a sentence")
    func otherRoomsAreQuiet() {
        let plan = RoomOverviewFloorPlan.make(kinds: [("hidden", 12), ("developer", 30)], notMappedBytes: 0,
                                              freeBytes: 50_000_000_000, capacityBytes: 100_000_000_000)
        for room in plan.rooms where room.id != "hidden" { #expect(RoomOverviewFloorPlan.explanation(room) == nil) }
    }
}
