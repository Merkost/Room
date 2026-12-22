import Foundation
import Testing
@testable import RoomApp
@testable import RoomCore

struct RoomPlanningRegressionTests {
    let gb: Int64 = 1_000_000_000

    func disk(_ free: Int64 = 8, volume: String = "sample", device: UInt64 = 14) throws -> RoomVolumeCapacity {
        try #require(RoomVolumeCapacity(capacityBytes: 512 * gb, freeBytes: free * gb, volumeID: volume, device: device))
    }

    private func installer(_ size: Int64) -> RoomMakeRoomPlan.Candidate {
        .init(id: "tools", bytes: size * gb, kind: .oldInstaller, scannedDevice: 14)
    }

    @Test @MainActor func tallReviewsKeepBothButtonsInsideTheWindow() {
        #expect(RoomSheetPlacement().top(available: 760, card: 300) == RoomTokens.Screen2.sheetTop)
        for height: CGFloat in [620, 702, 720, 760] {
            for card: CGFloat in [400, 570, height - 2 * RoomTokens.Space.group] {
                let top = RoomSheetPlacement().top(available: height, card: card)
                #expect(top >= RoomTokens.Space.group)
                #expect(top + card <= height - RoomTokens.Space.group)
            }
        }
    }

    @Test func typingAnAmountRespectsTheRangeAndTheLocalDecimalSeparator() {
        #expect(RoomGoalRulerBridge.typedAmount(" 20 ") == 20 * gb)
        #expect(RoomGoalRulerBridge.typedAmount("12,5", separator: ",") == 12_500_000_000)
        #expect(RoomGoalRulerBridge.typedAmount("0.125", separator: ".") == 125_000_000)
        #expect(RoomGoalRulerBridge.typedAmount("200") == 200 * gb)
        for invalid in ["-5", "1e2", "200.1", "5.3.1", "1,850", "", "nan", "0.0000000001"] {
            #expect(RoomGoalRulerBridge.typedAmount(invalid, separator: ".") == nil)
        }
    }

    @Test func aLargeAmountStaysEditableWithoutChangingTheMenuGoal() {
        let large: Int64 = 450 * gb + 500_000_000
        #expect(RoomGoalRulerBridge.typedAmount("450.5 GB", separator: ".", maximum: 510 * gb) == large)
        #expect(RoomGoalRulerBridge.typedAmount("999 GB", maximum: 510 * gb) == nil)
        #expect(RoomGoalRulerBridge.stepAmount(large, key: .left, maximum: 510 * gb) == large - gb)
        #expect(RoomGoalRulerBridge.stepAmount(large, key: .end, maximum: 510 * gb) == 510 * gb)
        #expect(RoomGoalRulerBridge.storedBytes(restingGB: 450, capacityGB: 510) == 200 * gb)
    }

    @Test func largeOneTimeAmountsRoundTripThroughTheEditor() {
        let english = Locale(identifier: "en_AU")
        let german = Locale(identifier: "de_DE")
        let bytes = 1_001 * gb + 125_000_000
        let maximum = 2_000 * gb
        #expect(RoomFormat.planAmount(bytes, locale: english) == "1.001125 TB")
        #expect(RoomFormat.planAmount(bytes, locale: german) == "1,001125 TB")
        #expect(RoomGoalRulerBridge.typedAmount("1.001125 TB", separator: ".", maximum: maximum) == bytes)
        #expect(RoomGoalRulerBridge.typedAmount("1,001125 tb", separator: ",", maximum: maximum) == bytes)
        #expect(RoomGoalRulerBridge.typedAmount("0.125 TB", separator: ".") == 125 * gb)
        #expect(RoomGoalRulerBridge.typedAmount("2.001 TB", separator: ".", maximum: maximum) == nil)
        #expect(RoomGoalRulerBridge.typedAmount("2 TB", maximum: maximum) == maximum)
        #expect(RoomGoalRulerBridge.typedAmount("2 TiB", maximum: maximum) == nil)
        #expect(RoomFormat.planFree(bytes + 999_999) == RoomFormat.planAmount(bytes))
        #expect(RoomFormat.planAmount(1_001 * gb, locale: english) == "1.001 TB")
    }

    @Test func pastedFinderSizesRespectUnitsAndTheMaximum() {
        #expect(RoomGoalRulerBridge.typedAmount(" 23.5\u{a0}GB ", separator: ".") == 23_500_000_000)
        #expect(RoomGoalRulerBridge.typedAmount("512 MB") == 512_000_000)
        #expect(RoomGoalRulerBridge.typedAmount("1,25 mb", separator: ",") == 1_250_000)
        #expect(RoomGoalRulerBridge.typedAmount("200000MB") == 200 * gb)
        for invalid in ["201 GB", "1 GiB", "5 g b", "200001 MB", "0.0000001 MB", "MB", "4 GB free", "2 GB MB"] {
            #expect(RoomGoalRulerBridge.typedAmount(invalid, separator: ".") == nil)
        }
    }

    @Test func thePlanAndTheTargetStopAtThePhysicalCapacityOfTheDisk() throws {
        let small = try #require(RoomVolumeCapacity(capacityBytes: 22 * gb, freeBytes: 19 * gb,
                                                   volumeID: "sample", device: 14))
        let plan = RoomMakeRoomPlan.plan(from: [installer(5)], target: 4 * gb, disk: small)
        #expect(plan.total == 5 * gb)
        #expect(plan.shortfall == gb)
        #expect(plan.freeAfter == 22 * gb)
        let goal = try #require(RoomSpacePlanGoal(disk: small, freeTarget: 23 * gb))
        let measured = RoomReviewReclaim([.init(allocated: 5 * gb, comesBackNow: 5 * gb, complete: true)],
                                          snapshots: 0, scannedBytes: 5 * gb, onDisk: true)
        #expect(goal.status(disk: small, reclaim: measured) == .short(plan.shortfall))
    }

    @Test func aFractionalFreeSpaceReadingIsNotRoundedAway() throws {
        let disk = try #require(RoomVolumeCapacity(capacityBytes: 200 * gb, freeBytes: 8_750_000_000,
                                                  volumeID: "sample", device: 14))
        let now = RoomFormat.planAmount(8_750_000_000)
        let reached = try #require(RoomSpacePlanGoal(disk: disk, freeTarget: 8_500_000_000))
        #expect(reached.progress(on: disk) == "\(now) free now. Target reached.")
        let short = try #require(RoomSpacePlanGoal(disk: disk, freeTarget: 20_500_000_000))
        #expect(short.progress(on: disk) == "\(now) free now. \(RoomFormat.planAmount(11_750_000_000)) still needed.")
    }

    @Test func oneCandidateCannotClaimTheSameSpaceTwice() throws {
        for paths in [["/tmp/demo", "/private/tmp/demo/build"], ["/tmp/demo", "/tmp/DEMO"]] {
            var group = installer(12)
            group.paths = paths
            let plan = RoomMakeRoomPlan.plan(from: [group], target: 12 * gb, disk: try disk())
            #expect(plan.pickedIDs.isEmpty)
            #expect(plan.shortfall == 12 * gb)
        }
    }

    @Test func aFractionalTargetRetainsTheGapInTheReview() throws {
        let requested = try #require(RoomGoalRulerBridge.typedAmount("23.5", separator: "."))
        let goal = try #require(RoomSpacePlanGoal(disk: try disk(), freeTarget: requested))
        let measured = RoomReviewReclaim([.init(allocated: 14 * gb, comesBackNow: 14 * gb, complete: true)],
            snapshots: 0, scannedBytes: 14 * gb, onDisk: true)
        let status = goal.status(disk: try disk(), reclaim: measured)
        #expect(status == .short(1_500_000_000))
        #expect(status?.text == RoomFormat.planAmount(1_500_000_000) + " short")
        #expect(RoomFormat.planAmount(goal.freeTarget, locale: Locale(identifier: "de_DE")) == "23,5 GB")
        #expect(RoomFormat.planAmount(125_125_000_000, locale: Locale(identifier: "en_AU")) == "125.125 GB")
        #expect(RoomFormat.planAmount(20 * gb) == "20 GB")
        #expect(RoomFormat.planAmount(125_000_000) == "125 MB")
    }

    @Test func aTargetNeedsADiskItCanBeCheckedAgainst() throws {
        let unnamed = try #require(RoomVolumeCapacity(capacityBytes: 512 * gb, freeBytes: 8 * gb, device: 14))
        let unplaced = try #require(RoomVolumeCapacity(capacityBytes: 512 * gb, freeBytes: 8 * gb, volumeID: "sample"))
        for disk in [nil, unnamed, unplaced] { #expect(RoomSpacePlanGoal(disk: disk, freeTarget: 20 * gb) == nil) }
        #expect(RoomSpacePlanGoal(disk: try disk(), freeTarget: 20 * gb)?.freeTarget == 20 * gb)
    }

    @Test func targetFollowsMeasuredReclaimAndRefusesStaleDisks() throws {
        let original = try disk()
        let goal = try #require(RoomSpacePlanGoal(disk: original, freeTarget: 20 * gb))
        let shared = RoomReviewReclaim([.init(allocated: 12 * gb, comesBackNow: 3 * gb, complete: true)],
                                       snapshots: 0, scannedBytes: 12 * gb, onDisk: true)
        #expect(goal.status(disk: original, reclaim: shared) == .short(9 * gb))
        #expect(goal.status(disk: try disk(10), reclaim: shared) == .short(7 * gb))
        #expect(goal.status(disk: try disk(18), reclaim: shared) == .projected)
        #expect(goal.status(disk: try disk(20), reclaim: shared) == .reached)
        #expect(goal.status(disk: try disk(volume: "other"), reclaim: shared) == nil)
        #expect(goal.status(disk: try disk(device: 15), reclaim: shared) == nil)
        #expect(goal.status(disk: nil, reclaim: shared) == nil)
        #expect(goal.status(disk: original, reclaim: .empty) == .unknown)
        #expect(goal.status(disk: original, reclaim: .empty, hasSelection: false) == .short(12 * gb))
        let uncertain = RoomReviewReclaim([nil], snapshots: 0, scannedBytes: 12 * gb, onDisk: true)
        #expect(goal.status(disk: original, reclaim: uncertain) == .unknown)
        let snapshots = RoomReviewReclaim([.init(allocated: 12 * gb, comesBackNow: 3 * gb, complete: true)],
                                          snapshots: 1, scannedBytes: 12 * gb, onDisk: true)
        #expect(goal.status(disk: original, reclaim: snapshots) == .unknown)
    }

    @Test func receiptNeedsSameFolderAndAnAfterCleanupBaselineToClaimRegrowth() throws {
        let now = Date(timeIntervalSinceReferenceDate: 700_000_000)
        let home = URL(fileURLWithPath: "/Users/example", isDirectory: true)
        let item = RoomActivityItem(name: "Builds", path: "/Users/example/Builds", message: "",
                                    isRestored: false, canRestore: true, bytes: 12 * gb, device: 14)
        func receipt(_ seconds: TimeInterval, restored: Bool = false) -> RoomActivity {
            .init(id: UUID(), date: now.addingTimeInterval(seconds), bytes: 12 * gb, itemCount: 1,
                  restoredCount: restored ? 1 : 0, errorCount: 0, canRestore: true, title: "Builds", details: [item])
        }
        func growth(_ path: String) -> RoomOverviewHistoryGrowth {
            .init(name: path, bytes: gb, measuredAt: now.addingTimeInterval(60), path: path, comparedFrom: now)
        }
        let unrelated = growth("Downloads")
        let builds = growth("Builds")
        let rows = [unrelated, growth("Builds2"), growth("Pictures"), builds]
        let index = RoomReceiptGrowth(usage: rows, home: home)
        let across = index.details(for: receipt(30), device: 14)
        #expect(across?.title == "Folder changes")
        #expect(across?.changes == Array(rows.prefix(3)))
        let after = index.details(for: receipt(-60), device: 14)
        #expect(after?.title == "What grew back?")
        #expect(after?.changes == [builds])
        #expect(RoomReceiptGrowth(usage: [unrelated], home: home).details(for: receipt(-60), device: 14) == nil)
        #expect(index.details(for: receipt(-60, restored: true), device: 14) == nil)
        #expect(index.details(for: receipt(61), device: 14) == nil)
        #expect(index.details(for: receipt(30), device: 3) == nil)
        let goal = try #require(RoomSpacePlanGoal(disk: try disk(), freeTarget: 20 * gb))
        let record = receipt(-60)
        let progress = RoomSpacePlanProgress(goal: goal, receipts: [record.id])
        #expect(progress.line(in: [record], disk: try disk())?.contains("12 GB still needed") == true)
        #expect(progress.line(in: [record], disk: try disk(20))?.contains("Target reached") == true)
        #expect(progress.line(in: [record], disk: try disk(device: 22)) == nil)
        #expect(progress.line(in: [], disk: try disk()) == nil)
        let restored = receipt(-60, restored: true)
        #expect(RoomSpacePlanProgress(goal: goal, receipts: [restored.id]).line(in: [restored], disk: try disk()) == nil)
    }
}
