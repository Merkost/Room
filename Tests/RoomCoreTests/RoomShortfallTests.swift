import Foundation
import Testing
@testable import RoomCore

struct RoomShortfallTests {
    private func entry(stage: RoomMakeRoomEntry.Stage, gone: Int64, gain: Int64, freeAtMove: Int64? = 50_000_000_000,
                       uncertain: Bool = false) -> RoomMakeRoomEntry {
        RoomMakeRoomEntry(id: UUID(), movedAt: Date(), movedBytes: max(gone, 1), itemCount: 1, freeAtMove: freeAtMove,
                          volumeDevice: 1, lastFree: freeAtMove, lastChecked: Date(), lastChangedAt: Date(),
                          goneBytes: gone, observedGain: gain, attributionUncertain: uncertain, stage: stage)
    }

    @Test func laterReadingsCanNarrowAGapOnlyOnTheSameDisk() {
        let old = entry(stage: .emptiedNoGain, gone: 20_000_000_000, gain: 0)
        func check(_ amount: Int64, _ device: UInt64 = 1, _ delay: TimeInterval = 90) -> Int64? {
            RoomShortfall.missing(old, latest: .init(freeBytes: amount, device: device,
                                                    at: old.lastChecked.addingTimeInterval(delay)))
        }
        #expect(check(40_000_000_000) == old.goneBytes)
        #expect(check(65_000_000_000) == 5_000_000_000)
        #expect(check(70_000_000_000) == nil)
        #expect(check(70_000_000_000, 2) == old.goneBytes)
        #expect(check(70_000_000_000, 1, -1) == old.goneBytes)
    }

    @Test func aLargeGapAfterEmptyingIsNamed() {
        #expect(RoomShortfall.missing(entry(stage: .emptiedNoGain, gone: 20_000_000_000, gain: 0)) == 20_000_000_000)
        #expect(RoomShortfall.missing(entry(stage: .emptied, gone: 20_000_000_000, gain: 12_000_000_000)) == 8_000_000_000)
        #expect(RoomShortfall.missing(entry(stage: .partlyEmptied, gone: 6_000_000_000, gain: 0)) == 6_000_000_000)
    }

    @Test func spaceThatCameBackDuringALongEmptyingIsNotCalledMissing() {
        var slow = entry(stage: .emptiedNoGain, gone: 20_000_000_000, gain: 0)
        slow.lastFree = 50_000_000_000 + 19_000_000_000
        #expect(RoomShortfall.missing(slow) == nil)
        slow.lastFree = 50_000_000_000 + 5_000_000_000
        #expect(RoomShortfall.missing(slow) == 15_000_000_000)
    }

    @Test func smallOrUnwatchedGapsAreNotExplained() {
        #expect(RoomShortfall.missing(entry(stage: .emptied, gone: 20_000_000_000, gain: 17_000_000_000)) == nil, "within a fifth")
        #expect(RoomShortfall.missing(entry(stage: .emptied, gone: 900_000_000, gain: 0)) == nil, "too small to see")
        #expect(RoomShortfall.missing(entry(stage: .inTrash, gone: 0, gain: 0)) == nil)
        #expect(RoomShortfall.missing(entry(stage: .emptiedNoGain, gone: 20_000_000_000, gain: 0, freeAtMove: nil)) == nil)
        #expect(RoomShortfall.missing(entry(stage: .emptiedNoGain, gone: 20_000_000_000, gain: 0, uncertain: true)) == nil,
                "Room was closed, so it can't say what came back")
    }

    @Test func snapshotsAreNamedOnlyWhenTheyMayBeThere() {
        #expect(RoomShortfall.reasons(snapshots: 3).first?.contains("3 local Time Machine snapshots") == true)
        #expect(RoomShortfall.reasons(snapshots: 1).first?.contains("1 local Time Machine snapshot,") == true)
        #expect(!RoomShortfall.reasons(snapshots: 0).contains { $0.contains("snapshot") })
        #expect(RoomShortfall.reasons(snapshots: nil).first?.contains("snapshots can still keep") == true)
        #expect(RoomShortfall.headline(missing: 8, format: { "\($0) GB" }) == "8 GB has not shown up as free space")
    }
}
