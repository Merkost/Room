import Foundation
import Testing
@testable import RoomApp

@Suite struct RoomReviewAskTests {
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()
    private let day: TimeInterval = 86_400
    private let start = Date(timeIntervalSince1970: 1_790_000_000)

    @Test func asksAfterACleanupOnALaterDay() {
        let ask = RoomReviewAsk(firstOpened: start)
        #expect(ask.shouldAsk(afterMovingBytes: 500_000_000, version: "1.3.0", now: start + 2 * day, calendar: calendar))
    }

    @Test func neverAsksOnTheFirstDayOrWithoutAMove() {
        let ask = RoomReviewAsk(firstOpened: start)
        #expect(!ask.shouldAsk(afterMovingBytes: 500_000_000, version: "1.3.0", now: start + 3_600, calendar: calendar))
        #expect(!ask.shouldAsk(afterMovingBytes: 0, version: "1.3.0", now: start + 2 * day, calendar: calendar))
        #expect(!RoomReviewAsk().shouldAsk(afterMovingBytes: 1, version: "1.3.0", now: start, calendar: calendar))
    }

    @Test func asksOncePerVersionAndWaitsBetweenAsks() {
        var ask = RoomReviewAsk(firstOpened: start)
        ask.noteAsked(version: "1.3.0", now: start + 2 * day)
        #expect(!ask.shouldAsk(afterMovingBytes: 1, version: "1.3.0", now: start + 300 * day, calendar: calendar))
        #expect(!ask.shouldAsk(afterMovingBytes: 1, version: "1.4.0", now: start + 30 * day, calendar: calendar))
        #expect(ask.shouldAsk(afterMovingBytes: 1, version: "1.4.0", now: start + 123 * day, calendar: calendar))
    }

    @Test func keepsTheFirstOpenedDateAndRoundTrips() throws {
        let suite = "RoomReviewAskTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var ask = RoomReviewAsk.load(defaults)
        ask.noteOpened(now: start)
        ask.noteOpened(now: start + day)
        ask.save(defaults)
        #expect(RoomReviewAsk.load(defaults).firstOpened == start)
    }
}
