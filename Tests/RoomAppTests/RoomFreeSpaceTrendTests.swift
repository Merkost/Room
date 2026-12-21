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

    @Test func theMinutesCoverTheFallNotTheHour() {
        // Steady near the peak, then a fast fall: the minutes start where free space left the peak.
        let jitter = trend([(0, 40 * gb), (10, 40 * gb + 100_000_000), (40, 40 * gb), (45, 34 * gb)])
        #expect(jitter.drop(now: start.addingTimeInterval(45 * 60))?.minutes == 5)
        // A one-minute download, then nothing: one minute, and gone once it has held for ten.
        let download = trend([(0, 40 * gb), (1, 37 * gb), (5, 37 * gb)])
        #expect(download.drop(now: start.addingTimeInterval(5 * 60))?.minutes == 1)
        #expect(download.drop(now: start.addingTimeInterval(5 * 60))?.line(hidden: false) == "Free space fell 3 GB in a minute")
        let held = trend([(0, 40 * gb), (1, 37 * gb), (5, 37 * gb), (11, 37 * gb), (12, 37 * gb)])
        #expect(held.drop(now: start.addingTimeInterval(12 * 60)) == nil)
        // Still falling: the minutes run to the latest reading.
        let falling = trend([(0, 40 * gb), (10, 38 * gb), (20, 35 * gb)])
        #expect(falling.drop(now: start.addingTimeInterval(20 * 60))?.minutes == 20)
    }

    @Test func anotherDiskStartsOver() {
        var mixed = trend([(0, 40 * gb)], volume: "a")
        mixed.record(free: 10 * gb, volume: "b", at: start.addingTimeInterval(60))
        #expect(mixed.points.count == 1)
        #expect(mixed.drop(now: start.addingTimeInterval(60)) == nil)
    }
}
