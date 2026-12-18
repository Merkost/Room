import Foundation
import Testing
@testable import RoomApp

@MainActor
struct RoomRegrowthTests {
    private let mb: Int64 = 1_000_000
    private let gb: Int64 = 1_000_000_000
    private let start = Date(timeIntervalSinceReferenceDate: 700_000_000)

    private func receipt(_ path: String, bytes: Int64, at date: Date, restored: Bool = false) -> RoomActivity {
        let item = RoomActivityItem(id: UUID(), name: "Cache", path: path, message: "", isRestored: restored,
                                    canRestore: true, bytes: bytes)
        return RoomActivity(id: UUID(), date: date, bytes: bytes, itemCount: 1, restoredCount: restored ? 1 : 0,
                            errorCount: 0, canRestore: true, title: "Caches", details: [item])
    }

    @Test func aLaterScanThatFindsAFairShareAgainIsEvidence() {
        let moved = receipt("/Users/example/Library/Caches/Yarn", bytes: 3 * gb, at: start)
        let scanned = start.addingTimeInterval(36 * 3_600)
        let found = RoomRegrowth.observe([moved], found: ["/Users/example/Library/Caches/Yarn": gb], scannedAt: scanned)
        #expect(found.count == 1)
        #expect(found.first?.days == 2)
        #expect(found.first?.label == "Back within 2 days")
        #expect(found.first?.isFast == true)
    }

    @Test func littleBackRestoredItemsAndEarlierScansAreNotEvidence() {
        let path = "/Users/example/Library/Caches/Yarn"
        let later = start.addingTimeInterval(86_400)
        #expect(RoomRegrowth.observe([receipt(path, bytes: 3 * gb, at: start)], found: [path: 200 * mb], scannedAt: later).isEmpty)
        #expect(RoomRegrowth.observe([receipt(path, bytes: 3 * gb, at: start, restored: true)], found: [path: 3 * gb],
                                     scannedAt: later).isEmpty)
        #expect(RoomRegrowth.observe([receipt(path, bytes: 3 * gb, at: later)], found: [path: 3 * gb], scannedAt: start).isEmpty)
        #expect(RoomRegrowth.observe([receipt(path, bytes: 3 * gb, at: start)], found: [:], scannedAt: later).isEmpty)
    }

    @Test func theStoreKeepsTheLatestMoveAndForgetsOldEvidence() throws {
        let defaults = try #require(UserDefaults(suiteName: "RoomRegrowthTests-\(UUID().uuidString)"))
        let store = RoomRegrowthStore(defaults: defaults)
        let path = "/Users/example/Library/Caches/npm"
        let first = RoomRegrowth(path: path, movedAt: start, movedBytes: gb, seenAt: start.addingTimeInterval(86_400), seenBytes: gb)
        store.record([first], now: first.seenAt)
        #expect(store.fastest([path])?.days == 1)
        #expect(RoomRegrowthStore(defaults: defaults).fastest([path]) == first)
        let slow = RoomRegrowth(path: path, movedAt: start.addingTimeInterval(10 * 86_400), movedBytes: gb,
                                seenAt: start.addingTimeInterval(30 * 86_400), seenBytes: gb)
        store.record([slow], now: slow.seenAt)
        #expect(store.byPath[path] == slow)
        #expect(store.fastest([path]) == nil)
        store.record([], now: start.addingTimeInterval(200 * 86_400))
        #expect(store.byPath.isEmpty)
    }

    @Test func makeRoomTriesWhatComesBackFastLast() {
        func cache(_ id: String, _ bytes: Int64, back: Int? = nil) -> RoomMakeRoomPlan.Candidate {
            .init(id: id, bytes: bytes, kind: .cache(.init(loss: .rebuilds, proof: .rule)), paths: ["/tmp/\(id)"],
                  scannedDevice: 14, returnsWithin: back)
        }
        let quick = cache("yarn", 9 * gb, back: 2)
        #expect(quick.tier == .growsBack)
        #expect(cache("slow", gb, back: 30).tier == .rebuilds)
        let small = RoomMakeRoomPlan.plan(from: [quick, cache("xcode", 5 * gb)], target: 4 * gb)
        #expect(small.pickedIDs == ["xcode"])
        let large = RoomMakeRoomPlan.plan(from: [quick, cache("xcode", 5 * gb)], target: 12 * gb)
        #expect(large.pickedIDs == ["xcode", "yarn"])
        #expect(large.groups.last?.tier == .growsBack)
    }
}
