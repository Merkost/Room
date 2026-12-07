import Foundation
import Testing
@testable import RoomApp
@testable import RoomCore

struct RoomMakeRoomPlanTests {
    private let gb: Int64 = 1_000_000_000
    private typealias Candidate = RoomMakeRoomPlan.Candidate

    private func item(_ id: String, _ size: Int64, _ kind: Candidate.Kind = .cache(.init(loss: .rebuilds, proof: .rule)),
                      _ readiness: Candidate.Readiness = .ready, tickable: Bool = true) -> Candidate {
        .init(id: id, bytes: size * gb, kind: kind, readiness: readiness, tickable: tickable)
    }

    @Test func cheapestTierAndLargestWithinItComeFirst() {
        let input = [item("large build", 40, .oldBuild), item("installer", 9, .oldInstaller),
                     item("redownload", 7, .cache(.init(loss: .downloadsAgain, proof: .rule))),
                     item("small rebuild", 2), item("large rebuild", 5)]
        let plan = RoomMakeRoomPlan.plan(from: input, target: 23 * gb)
        #expect(plan.groups.map(\.tier) == [.rebuilds, .downloadsAgain, .oldInstallers, .oldBuilds])
        #expect(plan.groups.map { $0.items.map(\.id) } == [["large rebuild", "small rebuild"], ["redownload"], ["installer"], []])
        #expect(plan.total == 23 * gb)
    }

    @Test func trimsRedundantPicksFromTheLastTiersSmallestFirst() {
        let input = [item("rebuild", 6), item("small installer", 1, .oldInstaller), item("installer", 2, .oldInstaller),
                     item("build", 10, .oldBuild)]
        let plan = RoomMakeRoomPlan.plan(from: input, target: 12 * gb)
        #expect(plan.pickedIDs == ["rebuild", "build"])
        #expect(plan.total == 16 * gb)
    }

    @Test func leavesHeldRecentOpenDisposableUnknownAndPersonalItemsAlone() {
        let input = [item("known", 1), item("held", 20, .oldInstaller, .held),
                     item("recent", 20, .oldBuild, .recent), item("open", 20, .oldInstaller, .openApp),
                     item("read only", 20, .oldBuild, tickable: false),
                     item("logs", 20, .cache(.init(loss: .goneForGood, proof: .rule))),
                     item("unknown", 20, .cache(.init(loss: .unknown))),
                     item("guess", 20, .cache(.init(loss: .rebuilds, proof: .guess))),
                     item("personal", 20, .other), item("unused app", 20, .other), item("app data", 20, .other)]
        let plan = RoomMakeRoomPlan.plan(from: input, target: 20 * gb)
        #expect(plan.pickedIDs == ["known"])
        #expect(plan.shortfall == 19 * gb)
    }

    @Test func replacesManagedTicksAndKeepsOtherTicks() {
        let plan = RoomMakeRoomPlan.plan(from: [item("picked", 5), item("smaller", 3), item("personal", 10, .other),
                                               item("recent", 5, .oldBuild, .recent)], target: 5 * gb)
        #expect(plan.replacingTicks(["smaller", "personal", "recent"]) == ["picked", "personal", "recent"])
    }

    @Test func zeroAndImpossibleTargetsHaveAnExactShortfallAndSpaceAfter() {
        let input = [item("cache", 5), item("zero bytes", 0)]
        let zero = RoomMakeRoomPlan.plan(from: input, target: 0, freeNow: 19 * gb)
        #expect(zero.pickedIDs.isEmpty)
        #expect(zero.shortfall == 0)
        #expect(zero.freeAfter == 19 * gb)

        let impossible = RoomMakeRoomPlan.plan(from: input, target: Int64.max, freeNow: 19 * gb)
        #expect(impossible.pickedIDs == ["cache"])
        #expect(impossible.shortfall == Int64.max - 5 * gb)
        #expect(impossible.freeNow == 19 * gb)
        #expect(impossible.freeAfter == 24 * gb)
        #expect(impossible.spaceLine?.contains("Up to") == true)
        #expect(RoomMakeRoomPlan.plan(from: input, target: -1).freeAfter == nil)
    }

    @Test func amountStartsAtTheGapThenRemembersTheLastChoice() {
        #expect(RoomMakeRoomPlan.initialTarget(remembered: -1, goal: 50 * gb, freeNow: 43 * gb) == 7 * gb)
        #expect(RoomMakeRoomPlan.initialTarget(remembered: -1, goal: 50 * gb, freeNow: 51 * gb) == 20 * gb)
        #expect(RoomMakeRoomPlan.initialTarget(remembered: 11 * gb, goal: 50 * gb, freeNow: 43 * gb) == 11 * gb)
        #expect(RoomMakeRoomPlan.initialTarget(remembered: 0, goal: 50 * gb, freeNow: 43 * gb) == 0)
    }

    @Test func hideMasksSpokenAmountsAndRemovesTheDotGeometry() {
        let plan = RoomMakeRoomPlan.plan(from: [item("cache", 15)], target: 20 * gb, freeNow: 44 * gb)
        #expect(plan.spokenBreakdown(hide: .init(isOn: true)) == "Sizes hidden")
        #expect(plan.spokenBreakdown(hide: .off).contains("5 GB short"))
        #expect(plan.dotBar(hidden: true) == nil)
    }

    @Test func theSameDotUnitSurvivesChangesToTheTarget() throws {
        let input = [item("cache", 20), item("installer", 10, .oldInstaller)]
        let first = try #require(RoomMakeRoomPlan.plan(from: input, target: 20 * gb).dotBar(hidden: false))
        let next = try #require(RoomMakeRoomPlan.plan(from: input, target: 25 * gb).dotBar(hidden: false))
        #expect(first.unit == next.unit)
        #expect(first.lit < next.lit)
        #expect(first.goal < next.goal)
        #expect(next.goal > Double(next.count) / 2, "the bar uses the scan's range around the requested amount")
    }

    @Test @MainActor func theCacheReviewNamesOnlyThePlannedEntries() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        func group(_ id: String, bytes: Int64, eligibility: Eligibility = .eligible) -> CacheGroup {
            let url = home.appendingPathComponent(id)
            return CacheGroup(id: id, title: id, subtitle: "", symbol: "folder", category: "developer",
                              rootURL: url, consequence: "", entries: [
                                CacheEntry(id: UUID(), url: url.appendingPathComponent("sample-\(id)"),
                                           name: "sample-\(id)", byteCount: bytes, modifiedAt: Date(),
                                           eligibility: eligibility, fileCount: 1)
                              ], issues: [])
        }
        let groups = [group("go-build", bytes: 6 * gb), group("ccache", bytes: 3 * gb),
                      group("npm", bytes: 16 * gb, eligibility: .recent("Recent")),
                      group("test-unknown", bytes: 25 * gb)]
        let engine = CacheEngine(configuration: CacheConfiguration(roots: [], homeDirectory: home),
                                activityDirectory: home, processProvider: { [] }, trashProvider: { _ in throw CocoaError(.featureUnsupported) })
        let cache = RoomViewModel(engine: engine)
        cache.debugInstall(ScanReport(id: UUID(), scannedAt: Date(), groups: groups, protectedData: [], issues: [],
                                      volume: .init(totalBytes: 200 * gb, availableBytes: 20 * gb), cancelled: false))
        let recentID = RoomCacheRow.recentKey("npm")
        cache.setSelection(id: recentID, selected: true)
        let plan = RoomMakeRoomPlan.plan(from: cache.spacePlanCandidates, target: 6 * gb)
        cache.applySpacePlan(plan)
        #expect(cache.selection == ["go", recentID, "test-unknown"])
        let review = try #require(cache.makeSpacePlanCacheReview(plan))
        let approvedIDs: Set<UUID> = [groups[0].entries[0].id]
        #expect(review.rows.map(\.name) == ["sample-go-build"])
        #expect(cache.isCurrentSpacePlanReview(review, entryIDs: approvedIDs))
        #expect(!cache.isCurrentSpacePlanReview(review, entryIDs: cache.selectedEntryIDs))
        cache.debugInstall(ScanReport(id: UUID(), scannedAt: Date(), groups: groups, protectedData: [], issues: [],
                                      volume: .init(totalBytes: 200 * gb, availableBytes: 20 * gb), cancelled: false))
        #expect(!cache.isCurrentSpacePlanReview(review, entryIDs: approvedIDs))
    }

    @Test @MainActor func storePlannerUsesOnlyExistingCacheMoves() {
        let plan = RoomMakeRoomPlan.plan(from: [item("approved cache", 3),
            item("installer", 8, .oldInstaller, tickable: RoomFolderTrashModel.isAvailable),
            item("build", 9, .oldBuild, tickable: RoomFolderTrashModel.isAvailable)], target: 20 * gb)
        #if ROOM_APP_STORE
        #expect(plan.pickedIDs == ["approved cache"])
        #expect(plan.shortfall == 17 * gb)
        #else
        #expect(plan.pickedIDs == ["approved cache", "installer", "build"])
        #expect(plan.shortfall == 0)
        #endif
    }
}
