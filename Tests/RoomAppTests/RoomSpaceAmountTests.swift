import Foundation
import Testing
@testable import RoomApp

struct RoomSpaceAmountTests {
    private let gb: Int64 = 1_000_000_000
    private var disk: RoomVolumeCapacity {
        RoomVolumeCapacity(capacityBytes: 500 * gb, freeBytes: 64 * gb, device: 14)!
    }

    private func item(_ id: String, _ part: RoomCleanUpItem.Part, _ going: Int64, device: UInt64? = 14) -> RoomCleanUpItem {
        RoomCleanUpItem(id: id, part: part, name: id, note: "", url: nil, bytes: max(going, gb), goingBytes: going,
                        kind: .developer, scannedDevice: device)
    }

    private var ticked: [RoomCleanUpItem] {
        [item("cache", .caches, 9_000_000_000), item("small cache", .caches, 100_000_000),
         item("builds", .builds, 3_300_000_000), item("file", .untouched, 0),
         item("external", .untouched, 5 * gb, device: 42), item("unknown", .builds, 5 * gb, device: nil)]
    }

    @Test func theReadingCountsOnlyThisDisk() {
        let reading = RoomSpaceAmount(wanted: 100 * gb).reading(disk: disk, items: ticked, waiting: 0)
        #expect(reading.needed == 36 * gb)
        #expect(reading.parts == [.caches: 9_100_000_000, .builds: 3_300_000_000])
        #expect(reading.waiting == 0)
        #expect(reading.missing == 23_600_000_000)
        #expect(!reading.isEnough)
    }

    @Test func whatWaitsInTrashIsntPickedAgain() {
        let reading = RoomSpaceAmount(wanted: 100 * gb).reading(disk: disk, items: ticked, waiting: 20 * gb)
        #expect(reading.waiting == 20 * gb)
        #expect(reading.missing == 3_600_000_000)
        let covered = RoomSpaceAmount(wanted: 100 * gb).reading(disk: disk, items: ticked, waiting: 30 * gb)
        #expect(covered.missing == 0 && !covered.isEnough)
    }

    @Test func enoughAlreadyNeedsNothing() {
        for wanted in [64 * gb, 10 * gb, 0, Int64.min] {
            let reading = RoomSpaceAmount(wanted: wanted).reading(disk: disk, items: [], waiting: 0)
            #expect(reading.needed == 0 && reading.missing == 0)
            #expect(reading.parts.isEmpty)
            #expect(reading.isEnough)
        }
    }

    @Test func aFullerRingNeverGoesNegative() {
        let over = RoomSpaceAmount(wanted: 70 * gb).reading(disk: disk, items: ticked, waiting: 4 * gb)
        #expect(over.needed == 6 * gb && over.missing == 0)
        let negative = RoomSpaceAmount(wanted: 70 * gb).reading(disk: disk, items: [], waiting: -4 * gb)
        #expect(negative.waiting == 0 && negative.missing == 6 * gb)
        let huge = RoomSpaceAmount(wanted: .max).reading(
            disk: disk, items: [item("a", .caches, .max), item("b", .builds, .max)], waiting: .max)
        #expect(huge.missing == 0)
    }
}
