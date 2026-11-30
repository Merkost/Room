#if !ROOM_APP_STORE
import Foundation
import RoomCore
import Testing
@testable import RoomApp

/// The disk-filling alert: when Room looks, when it speaks and what it says.
@MainActor
struct RoomGrowthAlertTests {
    private let gb: Int64 = 1_000_000_000
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func state(hoursAgo: Double, free: Int64, alertedHoursAgo: Double? = nil) -> RoomGrowthState {
        RoomGrowthState(baselineAt: now.addingTimeInterval(-hoursAgo * 3600), baselineFree: free * gb, places: [],
                        news: alertedHoursAgo.map { RoomGrowthNews(at: now.addingTimeInterval(-$0 * 3600), free: free * gb,
                                                                    dropped: nil, causes: []) })
    }

    private func step(_ state: RoomGrowthState?, free: Int64) -> RoomGrowthStep {
        RoomGrowth.step(state, free: free * gb, floor: 10 * gb, now: now)
    }

    @Test func itStartsByMeasuringAndMeasuresAgainADayLater() {
        #expect(step(nil, free: 50) == .measure)
        #expect(step(state(hoursAgo: 2, free: 50), free: 49) == .nothing)
        #expect(step(state(hoursAgo: 25, free: 50), free: 49) == .measure)
    }

    @Test func itSpeaksOnceADayAtMost() {
        #expect(step(state(hoursAgo: 2, free: 50), free: 38) == .alert(.dropped(12 * gb)))
        #expect(step(state(hoursAgo: 30, free: 50), free: 38) == .alert(.dropped(12 * gb)),
                "the drop is looked at before the sizes are taken again")
        #expect(step(state(hoursAgo: 2, free: 50, alertedHoursAgo: 3), free: 38) == .nothing)
        #expect(step(state(hoursAgo: 2, free: 12), free: 9) == .alert(.belowFloor))
    }

    /// Sizes from long ago would turn two months of ordinary use into "grew recently".
    @Test func anOldBaselineIsReplacedWithoutSpeaking() {
        #expect(step(state(hoursAgo: 24 * 60, free: 80), free: 38) == .measure)
        #expect(step(state(hoursAgo: 71, free: 50), free: 38) == .alert(.dropped(12 * gb)))
    }

    private func format(_ bytes: Int64) -> String { "\(bytes / gb) GB" }

    @Test func theNoticeNamesTheCause() {
        let news = RoomGrowthNews(at: now, free: 8 * gb, dropped: 16 * gb,
                                  causes: [GrowthCause(name: "Xcode build data", grew: 14 * gb)])
        #expect(RoomGrowth.title(news, hidden: false, format: format) == "Disk is filling: Xcode build data grew 14 GB")
        #expect(RoomGrowth.body(news, hidden: false, format: format) == "8 GB free. Open Room to see what is using space.")
        #expect(RoomGrowth.title(news, hidden: true, format: format) == "Disk is filling")
        #expect(RoomGrowth.body(news, hidden: true, format: format) == "Open Room to see what is using space.")
    }

    @Test func withoutACauseItSaysOnlyWhatItKnows() {
        var news = RoomGrowthNews(at: now, free: 30 * gb, dropped: 12 * gb, causes: [])
        #expect(RoomGrowth.title(news, hidden: false, format: format) == "Disk is filling: 12 GB less free than before")
        news.dropped = nil
        #expect(RoomGrowth.title(news, hidden: false, format: format) == "Only 30 GB free")
    }

    private final class Mac: @unchecked Sendable {
        var free: Int64 = 60_000_000_000
        var sizes: [SizedPlace] = []
        var time = Date(timeIntervalSince1970: 1_800_000_000)
        var posted: [String] = []
    }

    @Test func itMeasuresThenNamesWhatGrewAndRemembersAcrossLaunches() async throws {
        let suite = roomTestSuite("RoomGrowth-\(UUID())")
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: RoomGrowthScheduler.enabledKey)
        let directory = try reserveStateFixture()
        defer { try? FileManager.default.removeItem(at: directory) }
        let writer = RoomStateWriter(store: RoomStateStore(directory: directory), debounce: .zero)
        let mac = Mac()
        func scheduler() -> RoomGrowthScheduler {
            RoomGrowthScheduler(defaults: defaults, writer: writer, requestPermission: { true }, readFree: { mac.free },
                                measure: { mac.sizes }, post: { title, _ in mac.posted.append(title) }, now: { mac.time })
        }
        mac.sizes = [SizedPlace(id: "/x", name: "Xcode build data", bytes: 2 * gb, complete: true)]
        let first = scheduler()
        await first.run()
        #expect(mac.posted.isEmpty, "nothing to compare with yet")
        await writer.flush(deadline: .seconds(5))

        mac.time = mac.time.addingTimeInterval(2 * 3600)
        mac.free = 44 * gb
        mac.sizes = [SizedPlace(id: "/x", name: "Xcode build data", bytes: 16 * gb, complete: true)]
        let later = scheduler()
        await later.run()
        #expect(mac.posted == ["Disk is filling: Xcode build data grew \(RoomFormat.gb(14 * gb))"])
        #expect(later.news?.causes.first?.name == "Xcode build data")

        mac.free = 20 * gb
        await later.run()
        #expect(mac.posted.count == 1, "once a day")
        later.forget()
        #expect(later.news == nil)
    }

    @MainActor private final class Walk {
        var count = 0
        var released = false
        var cancelled = false
        var priority: TaskPriority?
    }

    @Test(arguments: [true, false])
    func forgettingOrSwitchingOffStopsTheMeasurement(forgets: Bool) async throws {
        let suite = roomTestSuite("RoomGrowth-\(UUID())")
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: RoomGrowthScheduler.enabledKey)
        let directory = try reserveStateFixture()
        defer { try? FileManager.default.removeItem(at: directory) }
        let writer = RoomStateWriter(store: RoomStateStore(directory: directory), debounce: .zero)
        let mac = Mac()
        let walk = Walk()
        let scheduler = RoomGrowthScheduler(defaults: defaults, writer: writer, requestPermission: { true },
            readFree: { mac.free },
            measure: {
                let priority = Task.currentPriority
                let number = await MainActor.run {
                    walk.count += 1
                    walk.priority = priority
                    return walk.count
                }
                // The first walk makes the baseline; the second stays until it is cancelled or let go.
                while number > 1, !Task.isCancelled, await !walk.released { try? await Task.sleep(for: .milliseconds(2)) }
                if Task.isCancelled { await MainActor.run { walk.cancelled = true } }
                return []
            }, post: { title, _ in mac.posted.append(title) }, now: { mac.time })
        await scheduler.run()
        await writer.flush(deadline: .seconds(5))
        #expect(walk.priority == .utility)

        mac.free = 20 * gb
        let run = Task { await scheduler.run() }
        #expect(await RoomTestWait.until { walk.count == 2 })
        if forgets {
            scheduler.forget()
            await writer.store.remove(.growth)
        } else {
            scheduler.setEnabled(false)
        }
        #expect(await RoomTestWait.until(timeout: .seconds(2)) { walk.cancelled })
        walk.released = true
        await run.value
        await writer.flush(deadline: .seconds(5))

        #expect(mac.posted.isEmpty)
        #expect(scheduler.news == nil)
        let stored = await writer.store.load(RoomGrowthState.self, from: .growth).value
        if forgets { #expect(stored == nil) }
        else { #expect(stored?.baselineFree == 60 * gb) }
    }

    @Test func switchedOffItDoesNothing() async throws {
        let suite = roomTestSuite("RoomGrowth-\(UUID())")
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var read = false
        let scheduler = RoomGrowthScheduler(defaults: defaults, requestPermission: { false },
                                            readFree: { read = true; return 1 }, measure: { [] }, post: { _, _ in })
        await scheduler.run()
        #expect(!read)
        scheduler.setEnabled(true)
        await scheduler.waitForAuthorization()
        #expect(!scheduler.enabled && scheduler.permissionDenied)
    }

    @Test func overviewKeepsTheLineForTwoDays() {
        var news = RoomGrowthNews(at: now.addingTimeInterval(-3600), free: 30 * gb, dropped: 12 * gb,
                                  causes: [GrowthCause(name: "Gradle", grew: 11 * gb)])
        #expect(RoomGrowth.overviewLine(news, now: now, hidden: false, format: format) == "Gradle grew 11 GB recently")
        #expect(RoomGrowth.overviewLine(news, now: now, hidden: true, format: format) == "Something grew recently")
        news.at = now.addingTimeInterval(-49 * 3600)
        #expect(RoomGrowth.overviewLine(news, now: now, hidden: false, format: format) == nil)
        news.at = now
        news.causes = []
        #expect(RoomGrowth.overviewLine(news, now: now, hidden: false, format: format) == nil)
    }
}
#endif
