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

    @Test func aLargeBaselineFitsTheGrowthStateFileWithoutSavingFolderNames() throws {
        var snapshot = state(hoursAgo: 0, free: 30)
        snapshot.places = (0..<3_000).map {
            SizedPlace(id: "/private/user/\($0)", name: "Local data", bytes: 20 * gb, complete: true,
                       ownerKey: String(repeating: "x", count: 20) + String($0))
        }
        snapshot.prepareForStorage()
        let data = try JSONEncoder().encode(snapshot)
        #expect(!snapshot.places.isEmpty && snapshot.baselineLimited == true)
        #expect(data.count + 4_096 < RoomStateFile.growth.maxBytes)
        let json = String(decoding: data, as: UTF8.self)
        #expect(!json.contains("Local data") && !json.contains("private"))
        #expect(try JSONDecoder().decode(RoomGrowthState.self, from: data) == snapshot)
    }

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
        #expect(RoomGrowth.body(news, hidden: false, format: format) == "Open Room to see what is using space.")
    }

    private final class Mac: @unchecked Sendable {
        var free: Int64 = 60_000_000_000
        var disk = "sample-home-volume"
        var capacity: RoomVolumeCapacity? {
            RoomVolumeCapacity(capacityBytes: 500_000_000_000, freeBytes: free, volumeID: disk)
        }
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
            RoomGrowthScheduler(defaults: defaults, writer: writer, requestPermission: { true }, readCapacity: { mac.capacity },
                                measure: { mac.sizes }, post: { title, _ in mac.posted.append(title) }, now: { mac.time })
        }
        mac.sizes = [SizedPlace(id: "/x", name: "Xcode build data", bytes: 2 * gb, complete: true)]
        let first = scheduler()
        await first.run()
        #expect(mac.posted.isEmpty, "nothing to compare with yet")
        await writer.flush(deadline: .seconds(5))
        let saved = await writer.store.load(RoomGrowthState.self, from: .growth).value
        let baseline = try #require(saved?.places.first)
        #expect(baseline.name.isEmpty && baseline.id != "/x")
        #expect(baseline.bytes == 2 * gb)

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

    @Test func aTemporaryBuildThatDisappearsDuringMeasurementDoesNotTriggerAnAlert() async throws {
        let suite = roomTestSuite("GrowthRecovered-\(UUID())")
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: RoomGrowthScheduler.enabledKey)
        let directory = try reserveStateFixture()
        defer { try? FileManager.default.removeItem(at: directory) }
        let writer = RoomStateWriter(store: RoomStateStore(directory: directory), debounce: .zero)
        let mac = Mac()
        let scheduler = RoomGrowthScheduler(defaults: defaults, writer: writer, readCapacity: { mac.capacity }, measure: {
            await MainActor.run { mac.free = 60_000_000_000 }
            return mac.sizes
        }, post: { title, _ in mac.posted.append(title) }, now: { mac.time })
        await scheduler.run()
        mac.free = 40 * gb
        await scheduler.run()
        #expect(mac.posted.isEmpty && scheduler.news == nil)
        await writer.flush(deadline: .seconds(5))
    }

    @Test func theExistingDiskMonitorCanPromptAnOptedInCheckWithoutAddingAPoll() async throws {
        let suite = roomTestSuite("GrowthSamples-\(UUID())")
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: RoomGrowthScheduler.enabledKey)
        let directory = try reserveStateFixture()
        defer { try? FileManager.default.removeItem(at: directory) }
        let writer = RoomStateWriter(store: RoomStateStore(directory: directory), debounce: .zero)
        let mac = Mac()
        let walk = Walk()
        let scheduler = RoomGrowthScheduler(defaults: defaults, writer: writer, readCapacity: { mac.capacity }, measure: {
            await MainActor.run { walk.count += 1 }
            return []
        }, post: { title, _ in mac.posted.append(title) }, now: { mac.time })
        let monitor = RoomInsightsModel(volumeHistory: RoomVolumeHistory(writer: writer), capacityReader: {
            mac.capacity
        })
        monitor.onFreeSpaceSample = scheduler.observedFreeSpace
        await scheduler.run()
        mac.free = 59 * gb
        monitor.refreshDiskCapacity()
        #expect(walk.count == 1)
        mac.free = 34 * gb
        monitor.refreshDiskCapacity()
        monitor.refreshDiskCapacity()
        #expect(await RoomTestWait.until { mac.posted.count == 1 })
        #expect(walk.count == 2)
        mac.free = 4 * gb
        monitor.refreshDiskCapacity()
        await Task.yield()
        #expect(mac.posted.count == 1 && walk.count == 2)
        scheduler.forget()
        monitor.refreshDiskCapacity()
        scheduler.setEnabled(false)
        monitor.refreshDiskCapacity()
        await Task.yield()
        #expect(mac.posted.count == 1 && walk.count == 2 && scheduler.news == nil)
        await writer.flush(deadline: .seconds(5))
    }

    @Test func aCriticallyLowDiskCanWarnBeforeTheWalkAndExplainItWithoutAnotherAlert() async throws {
        let suite = roomTestSuite("GrowthUrgent-\(UUID())")
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: RoomGrowthScheduler.enabledKey)
        let directory = try reserveStateFixture()
        defer { try? FileManager.default.removeItem(at: directory) }
        let writer = RoomStateWriter(store: RoomStateStore(directory: directory), debounce: .zero)
        let mac = Mac()
        mac.free = 3 * gb
        mac.sizes = [SizedPlace(id: "/x", name: "Canvas", bytes: gb, complete: true)]
        let walk = Walk()
        let scheduler = RoomGrowthScheduler(defaults: defaults, writer: writer, readCapacity: { mac.capacity }, measure: {
            await MainActor.run {
                walk.count += 1
                if walk.count == 2 { #expect(mac.posted.count == 1) }
                return mac.sizes
            }
        }, post: { title, _ in mac.posted.append(title) }, now: { mac.time })
        await scheduler.run()
        mac.free = gb / 2
        mac.sizes = [SizedPlace(id: "/x", name: "Canvas", bytes: 3 * gb, complete: true)]
        await scheduler.run()
        await scheduler.run()
        #expect(mac.posted == ["Only \(RoomFormat.gb(gb / 2)) free"])
        #expect(scheduler.news?.causes == [GrowthCause(name: "Canvas", grew: 2 * gb)])
        #expect(walk.count == 2)
        await writer.flush(deadline: .seconds(5))
    }

    @Test func aCriticalSampleDuringASlowCheckCanWarnWithoutStartingAnotherWalk() async throws {
        let suite = roomTestSuite("GrowthInFlight-\(UUID())")
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: RoomGrowthScheduler.enabledKey)
        let directory = try reserveStateFixture()
        defer { try? FileManager.default.removeItem(at: directory) }
        let writer = RoomStateWriter(store: RoomStateStore(directory: directory), debounce: .zero)
        let mac = Mac()
        let walk = Walk()
        let scheduler = RoomGrowthScheduler(defaults: defaults, writer: writer, readCapacity: { mac.capacity }, measure: {
            let number = await MainActor.run { walk.count += 1; return walk.count }
            while number > 1, !Task.isCancelled, await !walk.released { try? await Task.sleep(for: .milliseconds(4)) }
            return [SizedPlace(id: "x", name: "Canvas", bytes: Int64(number) * 2_000_000_000, complete: true)]
        }, post: { title, _ in mac.posted.append(title) }, now: { mac.time })
        await scheduler.run()
        mac.free = 38 * gb
        let check = Task { await scheduler.run() }
        #expect(await RoomTestWait.until { walk.count == 2 })
        mac.free = gb / 4
        scheduler.observedFreeSpace(try #require(mac.capacity))
        scheduler.observedFreeSpace(try #require(mac.capacity))
        #expect(await RoomTestWait.until { mac.posted.count == 1 })
        #expect(mac.posted.first == "Only \(RoomFormat.gb(gb / 4)) free")
        walk.released = true
        await check.value
        #expect(walk.count == 2 && mac.posted.count == 1)
        #expect(scheduler.news?.causes.first?.grew == 2 * gb)
        await writer.flush(deadline: .seconds(5))
    }

    @Test func aDifferentHomeDiskStartsItsOwnComparisonAndACheckCannotSpanDisks() async throws {
        let suite = roomTestSuite("GrowthVolume-\(UUID())")
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: RoomGrowthScheduler.enabledKey)
        let directory = try reserveStateFixture()
        defer { try? FileManager.default.removeItem(at: directory) }
        let writer = RoomStateWriter(store: RoomStateStore(directory: directory), debounce: .zero)
        let mac = Mac()
        let scheduler = RoomGrowthScheduler(defaults: defaults, writer: writer, readCapacity: { mac.capacity }, measure: {
            await MainActor.run {
                if mac.disk == "second" && mac.free < 20_000_000_000 { mac.disk = "third" }
            }
            return []
        }, post: { title, _ in mac.posted.append(title) }, now: { mac.time })
        await scheduler.run()
        mac.disk = "second"
        mac.free = 33 * gb
        await scheduler.run()
        #expect(scheduler.news == nil && mac.posted.isEmpty)
        await writer.flush(deadline: .seconds(5))
        let saved = try #require(await writer.store.load(RoomGrowthState.self, from: .growth).value)
        #expect(saved.baselineFree == 33 * gb && saved.volumeKey != nil && saved.volumeKey != mac.disk)
        mac.free = 14 * gb
        await scheduler.run()
        #expect(scheduler.news == nil && mac.posted.isEmpty)
        await scheduler.run()
        await writer.flush(deadline: .seconds(5))
        let last = try #require(await writer.store.load(RoomGrowthState.self, from: .growth).value)
        #expect(last.baselineFree == mac.free && last.volumeKey != saved.volumeKey)
        #expect(mac.posted.isEmpty)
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
            readCapacity: { mac.capacity },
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
                                            readCapacity: { read = true; return nil }, measure: { [] }, post: { _, _ in })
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
