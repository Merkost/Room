import Foundation
import Testing
@testable import RoomApp

struct RoomFreeSpaceTrendTests {
    private let gb: Int64 = 1_000_000_000
    private let start = Date(timeIntervalSinceReferenceDate: 700_000_000)

    private func trend(_ readings: [(minutes: Double, free: Int64)], volume: String? = "disk") -> RoomFreeSpaceTrend {
        var trend = RoomFreeSpaceTrend()
        for reading in readings {
            trend.record(free: reading.free, volume: volume, at: start.addingTimeInterval(reading.minutes * 60))
        }
        return trend
    }

    @Test func aFastFallFromTheHoursPeakIsNoticed() {
        let fell = trend([(0, 40 * gb), (10, 41 * gb), (25, 38 * gb), (30, 35 * gb)])
        let drop = fell.drop(now: start.addingTimeInterval(30 * 60))
        #expect(drop?.bytes == 6 * gb)
        #expect(drop?.minutes == 20)
        #expect(drop?.line(hidden: false) == "Free space fell 6 GB in 20 minutes")
        #expect(drop?.line(hidden: true) == "Free space is falling fast")
    }

    @Test func smallFallsRecoveriesAndStaleReadingsSayNothing() {
        #expect(trend([(0, 40 * gb), (20, 39 * gb)]).drop(now: start.addingTimeInterval(20 * 60)) == nil)
        // Free space came back: the latest reading is the peak.
        #expect(trend([(0, 40 * gb), (10, 30 * gb), (20, 41 * gb)]).drop(now: start.addingTimeInterval(20 * 60)) == nil)
        // The last reading is too old to describe now.
        #expect(trend([(0, 40 * gb), (10, 30 * gb)]).drop(now: start.addingTimeInterval(30 * 60)) == nil)
        // Readings older than the hour are forgotten.
        #expect(trend([(0, 40 * gb), (70, 37 * gb), (80, 36 * gb)]).drop(now: start.addingTimeInterval(80 * 60)) == nil)
    }

    @Test func anotherDiskStartsOver() {
        var mixed = trend([(0, 40 * gb)], volume: "a")
        mixed.record(free: 10 * gb, volume: "b", at: start.addingTimeInterval(60))
        #expect(mixed.points.count == 1)
        #expect(mixed.drop(now: start.addingTimeInterval(60)) == nil)
    }
}
