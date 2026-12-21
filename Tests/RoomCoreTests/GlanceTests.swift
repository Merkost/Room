import Testing
@testable import RoomCore

@Suite struct GlanceTests {
    @Test func hideAndUnknownSayNoSize() {
        #expect(Glance.reading(free: 64_000_000_000, capacity: 494_000_000_000, hidden: true) == .hidden)
        #expect(Glance.reading(free: 64_000_000_000, capacity: 494_000_000_000, hidden: nil) == .waiting)
        for reading in [Glance.Reading.hidden, .waiting, .unreadable] {
            #expect(Glance.usedFraction(reading) == nil)
            let caption = Glance.caption(reading)
            #expect(caption.allSatisfy { !$0.isNumber }, "\(caption)")
        }
    }

    @Test func impossibleNumbersAreUnreadable() {
        #expect(Glance.reading(free: nil, capacity: 1, hidden: false) == .unreadable)
        #expect(Glance.reading(free: 1, capacity: 0, hidden: false) == .unreadable)
        #expect(Glance.reading(free: 2, capacity: 1, hidden: false) == .unreadable)
        #expect(Glance.reading(free: -1, capacity: 1, hidden: false) == .unreadable)
    }

    @Test func aMeasuredReadingShowsFreeOfCapacity() {
        let reading = Glance.reading(free: 64_000_000_000, capacity: 494_000_000_000, hidden: false)
        #expect(reading == .measured(free: 64_000_000_000, capacity: 494_000_000_000))
        #expect(Glance.caption(reading) == "free of 494 GB")
        let used = try! #require(Glance.usedFraction(reading))
        #expect(abs(used - 430.0 / 494.0) < 0.0001)
    }

    @Test func sizesUseWholeUnitsLikeFinder() {
        #expect(Glance.size(63_700_000_000) == "64 GB")
        #expect(Glance.size(480_000_000) == "480 MB")
        #expect(Glance.size(1_200_000_000_000) == "1.2 TB")
        #expect(Glance.size(0) == "0 KB")
    }
}
