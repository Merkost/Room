import Foundation
import Testing
@testable import RoomApp

/// Disk Map while it scans: which rooms are drawn, and what is still to read.
@MainActor
struct RoomScanningPlanTests {
    private let start = Date(timeIntervalSinceReferenceDate: 100)

    @Test func roomsArriveOnceASecondAndOnlyWhenRead() {
        var scan = RoomBlueprint(topLevelTotal: 3)
        scan.progress(files: 12, bytes: 32_768)
        #expect(RoomScanningPlan.make(scan).tiles.isEmpty)
        #expect(RoomScanningPlan.make(scan).leftShare == 1, "nothing read yet: what is left fills the picture")
        let first = scan.completed(name: "Projects", bytes: 4096, kind: "developer", at: start)
        let second = scan.completed(name: "Downloads", bytes: 8192, kind: "documents", at: start + 0.5)
        #expect(first && !second)
        #expect(RoomScanningPlan.make(scan).tiles.map(\.name) == ["Projects"])
        #expect(RoomScanningPlan.make(scan).left == 2)
        let early = scan.tick(start + 0.99), due = scan.tick(start + 1)
        #expect(!early && due)
        #expect(RoomScanningPlan.make(scan).tiles.map(\.name) == ["Downloads", "Projects"])
        scan.completed(name: "Music", bytes: 10, kind: nil, at: start + 3)
        #expect(RoomScanningPlan.make(scan).leftShare == 0, "everything is read, so nothing waits")
    }

    @Test func aRescanKeepsTheLastMapDimUntilItIsRead() {
        var scan = RoomBlueprint(earlier: ["Done": (4096, nil), "Waiting": (8192, nil)], earlierDate: start)
        scan.completed(name: "Done", bytes: 2048, kind: nil, at: start + 5)
        let plan = RoomScanningPlan.make(scan)
        #expect(plan.tiles.map(\.name) == ["Waiting", "Done"])
        #expect(plan.tiles.map(\.isEarlier) == [true, false])
        #expect(plan.tiles.last?.bytes == 2048)
        #expect(plan.leftShare == 0)
    }

    @Test func stoppingKeepsWhatWasRead() {
        var scan = RoomBlueprint(topLevelTotal: 3)
        scan.completed(name: "First", bytes: 1024, kind: nil, at: start)
        scan.completed(name: "Second", bytes: 2048, kind: nil, at: start + 0.5)
        scan.stop(at: start + 0.6)
        #expect(RoomScanningPlan.make(scan).tiles.count == 2)
        #expect(RoomScanningPlan.make(scan).left == 1)
        #expect(scan.totalIsLowerBound)
        #expect(scan.stoppedSummary == "Scan stopped · 2 of 3 rooms scanned")
    }

    @Test func smallRoomsAreDrawnAsOne() {
        var scan = RoomBlueprint(topLevelTotal: 20)
        for index in 1...20 { scan.completed(name: "Room \(index)", bytes: Int64(index * index * index), kind: nil, at: start + Double(index * 2)) }
        let plan = RoomScanningPlan.make(scan)
        #expect(plan.tiles.count <= RoomDiskRoomsLayout.maxRooms)
        #expect(plan.tiles.last?.folded == 20 - plan.tiles.count + 1)
        let drawn: Int64 = plan.tiles.map(\.bytes).reduce(0, +)
        let scanned: Int64 = (1...20).map { Int64($0 * $0 * $0) }.reduce(0, +)
        #expect(drawn == scanned)
    }
}
