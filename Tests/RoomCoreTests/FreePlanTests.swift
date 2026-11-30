import Testing
@testable import RoomCore

/// One list toward a goal, cheapest to lose first. It orders and counts; it never ticks anything.
struct FreePlanTests {
    private let gb: Int64 = 1_000_000_000

    private func item(_ name: String, _ gigabytes: Int64, _ loss: RoomLoss, ready: Bool = false, ticked: Bool = false) -> FreePlanItem {
        FreePlanItem(id: name, name: name, bytes: gigabytes * gb, label: RoomLossLabel(loss: loss), ready: ready, ticked: ticked)
    }

    @Test func roomsOwnComeFirstThenCheapestToLoseThenLargest() {
        let plan = FreePlan.make(target: 20 * gb, items: [
            item("logs", 9, .goneForGood), item("big download", 8, .downloadsAgain), item("small build", 1, .rebuilds),
            item("big build", 4, .rebuilds), item("rule", 2, .downloadsAgain, ready: true), item("mystery", 30, .unknown),
        ])
        #expect(plan.ready.map(\.name) == ["rule"])
        #expect(plan.yours.map(\.name) == ["big build", "small build", "big download", "logs", "mystery"])
    }

    @Test func itCountsOnlyWhatIsTicked() {
        let plan = FreePlan.make(target: 10 * gb, items: [
            item("a", 4, .rebuilds, ready: true, ticked: true), item("b", 3, .rebuilds, ready: true),
            item("c", 2, .downloadsAgain, ticked: true),
        ])
        #expect(plan.tickedBytes == 6 * gb)
        #expect(plan.shortfall == 4 * gb)
        #expect(FreePlan.make(target: 5 * gb, items: plan.ready + plan.yours).shortfall == 0)
    }

    /// The fewest rows, taken from the top, that would reach the goal.
    @Test func itSaysHowFarDownTheListTheGoalIs() {
        let items = [item("a", 4, .rebuilds, ready: true), item("b", 5, .rebuilds), item("c", 6, .downloadsAgain)]
        #expect(FreePlan.make(target: 9 * gb, items: items).enoughAt == "b")
        #expect(FreePlan.make(target: 3 * gb, items: items).enoughAt == "a")
        #expect(FreePlan.make(target: 99 * gb, items: items).enoughAt == nil)
        #expect(FreePlan.make(target: 99 * gb, items: items).everythingBytes == 15 * gb)
    }

    @Test func theGoalStartsAtWhatIsMissingOrAtTwentyGigabytes() {
        #expect(FreePlan.suggestedTarget(free: 42 * gb, goal: 60 * gb) == 18 * gb)
        #expect(FreePlan.suggestedTarget(free: 80 * gb, goal: 60 * gb) == 20 * gb)
        #expect(FreePlan.suggestedTarget(free: 42 * gb, goal: nil) == 20 * gb)
        #expect(FreePlan.suggestedTarget(free: 59_500_000_000, goal: 60 * gb) == gb, "never less than a gigabyte")
    }
}
