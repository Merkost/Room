import Foundation
import Testing
@testable import RoomApp
@testable import RoomCore

/// The memory graph, its measured readings, and the process lists.
struct RoomMemoryPageTests {
    private let end = Date(timeIntervalSince1970: 1_800_000_000)

    private func sample(_ secondsAgo: Double, _ level: RoomPressureLevel? = .normal) -> RoomMemorySampleRing.Sample {
        .init(at: end.addingTimeInterval(-secondsAgo), bytes: 9_000_000_000, level: level)
    }

    @Test func onlyTheLastHourCounts() {
        #expect(RoomMemoryPage.recent([sample(5_000), sample(1_800), sample(0)]).count == 2)
        #expect(RoomMemoryPage.recent([]).isEmpty)
    }

    @Test func chartReadsRealSamplesAndNeverInterpolatesGaps() {
        let samples = [sample(300), sample(280, .critical), sample(20), sample(0)]
        #expect(RoomMemoryPage.timeAxis([]) == nil)
        #expect(RoomMemoryPage.timeAxis([sample(20), sample(0)]) == sample(300).at...end)
        #expect(RoomMemoryPage.timeAxis([sample(400), sample(0)]) == sample(400).at...end)
        #expect(RoomMemoryPage.reading(samples, at: 0) == sample(300))
        #expect(RoomMemoryPage.reading(samples, at: 0.06)?.level == .critical)
        #expect(RoomMemoryPage.reading(samples, at: 0.5) == nil)
        #expect(RoomMemoryPage.reading(samples, at: 1) == sample(0))
        #expect(RoomMemoryPage.reading([sample(20), sample(0)], at: 0.6) == nil)
        #expect(RoomMemoryPage.reading(samples, at: -0.1) == nil)
        #expect(RoomMemoryPage.reading([], at: 0.2) == nil)
    }

    @Test func pressureSentenceNamesTheWorstLevelAndTheTimeReallyCovered() {
        let twelve = (0...36).reversed().map { sample(Double($0) * 20) }
        #expect(RoomMemoryPage.pressureSentence(twelve) == "Pressure stayed normal over the last 12 min")
        let hot = [sample(120, .critical)] + (0...5).reversed().map { sample(Double($0) * 20) }
        #expect(RoomMemoryPage.pressureSentence(hot) == "Pressure reached critical over the last 2 min")
        let asleep = [sample(2_460), sample(2_440), sample(2_420), sample(2_400), sample(20), sample(0)]
        #expect(RoomMemoryPage.pressureSentence(asleep) == "Pressure stayed normal in 1 min of readings",
                "forty minutes without a reading are not claimed")
        #expect(RoomMemoryPage.pressureSentence([sample(0)]) == "Pressure is normal so far")
        #expect(RoomMemoryPage.pressureSentence([sample(40, nil), sample(0, nil)]) == "macOS didn’t report pressure")
        #expect(RoomMemoryPage.pressureSentence([]) == "Waiting for the first reading")
    }

    @Test func curveSitsInTimeAndBreaksAcrossASleep() {
        let samples = [sample(300), sample(280), sample(20), sample(0)]
        let runs = RoomMemoryPage.runs(samples, size: CGSize(width: 300, height: 100))
        #expect(runs.count == 2, "a gap longer than three readings is not drawn across")
        #expect(runs.first?.first?.x == 0)
        #expect(runs.last?.last?.x == 300)
        let short = RoomMemoryPage.runs([sample(20), sample(0)], size: CGSize(width: 300, height: 100))
        #expect(short.first?.first?.x == 280, "unmeasured time stays empty")
        let longer = RoomMemoryPage.runs([sample(840), sample(800), sample(0)], size: CGSize(width: 300, height: 100))
        #expect(longer.first?.first?.x == 0, "the first reading starts the line at the left edge")
    }

    @Test func backgroundIsEverythingThatCannotBeQuitHere() {
        let processes = [MemoryProcess(id: 1, name: "Xcode", residentBytes: 3),
                         MemoryProcess(id: 2, name: "java", residentBytes: 2)]
        #expect(RoomMemoryPage.background(processes, apps: [1]).map(\.name) == ["java"])
    }

    @Test func adviceOnlyWhenPressureAsksForIt() {
        let calm = MemoryEngine.recommendations(pressure: .normal, totalBytes: 16, swapUsedBytes: 5, processes: [])
        let high = [sample(60, .elevated), sample(40, .critical), sample(20, .elevated), sample(0, .critical)]
        #expect(RoomMemoryPage.advice(calm, samples: high, now: end).isEmpty)
        let tight = MemoryEngine.recommendations(pressure: .critical, totalBytes: 16, swapUsedBytes: 5, processes: [])
        #expect(RoomMemoryPage.advice(tight, samples: high, now: end).map(\.id) == ["pressure"])
        #expect(RoomMemoryPage.advice(tight, samples: [sample(0, .critical)], now: end).isEmpty)
        #expect(RoomMemoryPage.advice(tight, samples: high, now: end.addingTimeInterval(90)).isEmpty)
        #expect(RoomMemoryPage.advice(tight, samples: [sample(80, .critical), sample(0, .critical)], now: end).isEmpty)
        #expect(RoomMemoryPage.advice(tight, samples: high + [sample(0)], now: end).isEmpty)
    }

    @Test func chartNamesObservedTimeGapsAndStaleReadings() {
        let samples = [sample(900), sample(880), sample(40), sample(20), sample(0)]
        #expect(RoomMemoryPage.chartCaption(samples, now: end) == "1 min observed · gap in readings")
        #expect(RoomMemoryPage.chartCaption([sample(40), sample(0)], now: end) == "40 sec observed")
        #expect(RoomMemoryPage.chartCaption([sample(40), sample(0)], now: end.addingTimeInterval(90)) == "40 sec observed · paused")
        #expect(RoomMemoryPage.chartCaption([sample(0)], now: end) == nil)
        #expect(RoomMemoryPage.chartCaption([], now: end) == nil)
    }

    @Test func aMissingReadingIsNeverZero() {
        let measured = RoomMemoryWords.parts(used: 9, total: 16, compressed: 1, wired: 2)
        #expect(measured.map(\.part) == [.apps, .system, .compressed, .free])
        #expect(measured.map(\.bytes) == [6, 2, 1, 7])
        let unwired = RoomMemoryWords.parts(used: 9, total: 16, compressed: 0, wired: nil)
        #expect(unwired.map(\.part) == [.apps, .free] && unwired.map(\.bytes) == [9, 7])
        #expect(RoomMemoryWords.parts(used: 0, total: 16, compressed: 0, wired: nil).isEmpty)
        #expect(RoomMemoryWords.make(usedBytes: 0, totalBytes: 16, pressureRaw: nil).headline.figure == nil)
    }

    @Test func nothingHidesBehindMoreDetail() throws {
        let views = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/RoomApp/Views/RoomMemoryView.swift")
        let text = try String(contentsOf: views, encoding: .utf8)
        #expect(!text.contains("DisclosureGroup"))
        #expect(!text.contains("Text(\"Memory\")"), "the toolbar names the screen")
    }
}
