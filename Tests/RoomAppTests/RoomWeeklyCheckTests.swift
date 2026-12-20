#if !ROOM_APP_STORE
import Foundation
import Synchronization
import Testing
@testable import RoomCore
@testable import RoomApp

struct RoomWeeklyCheckTests {
    let day: TimeInterval = 86_400
    let base = Date(timeIntervalSince1970: 1_600_000_000)

    private func record(_ days: Int, bytes: Int64, partial: Bool = false, scope: String = "quick") -> RoomWeeklyCheckRecord {
        RoomWeeklyCheckRecord(at: base.addingTimeInterval(day * Double(days)), eligibleBytes: bytes, partial: partial, scope: scope)
    }

    @MainActor @Test func hideOmitsTheSizeFromTheNotificationTitle() {
        let shown = RoomWeeklyCheckScheduler.title(growth: 7_000_000_000, hideSizes: false)
        let hidden = RoomWeeklyCheckScheduler.title(growth: 7_000_000_000, hideSizes: true)
        #expect(shown.contains(RoomFormat.gb(7_000_000_000)))
        #expect(!hidden.contains(where: \.isNumber) && !hidden.contains("GB"))
    }

    @Test func onlyMatchingCompleteWeeklyMeasurementsCanNotify() {
        let previous = record(0, bytes: 10)
        #expect(RoomWeeklyCheck.growthToReport(previous: nil, current: record(7, bytes: 15), thresholdBytes: 5) == nil)
        #expect(RoomWeeklyCheck.growthToReport(previous: previous, current: record(7, bytes: 15), thresholdBytes: 5) == 5)
        #expect(RoomWeeklyCheck.growthToReport(previous: previous, current: record(14, bytes: 15), thresholdBytes: 5) == 5)
        #expect(RoomWeeklyCheck.growthToReport(previous: previous, current: record(15, bytes: 15), thresholdBytes: 5) == nil)
        #expect(RoomWeeklyCheck.growthToReport(previous: previous, current: record(5, bytes: 15), thresholdBytes: 5) == nil)
        #expect(RoomWeeklyCheck.growthToReport(previous: previous, current: record(7, bytes: 14), thresholdBytes: 5) == nil)
        #expect(RoomWeeklyCheck.growthToReport(previous: previous, current: record(7, bytes: 50, partial: true), thresholdBytes: 5) == nil)
        #expect(RoomWeeklyCheck.growthToReport(previous: previous, current: record(7, bytes: 50, scope: "full"), thresholdBytes: 5) == nil)
        #expect(RoomWeeklyCheck.nextRecord(previous: previous, current: record(7, bytes: 50, partial: true)) == previous)
    }

    private func free(_ days: Int, _ bytes: Int64?, volume: String? = "home") -> RoomWeeklySpaceReading? {
        let disk = RoomVolumeCapacity(capacityBytes: 100, freeBytes: bytes, volumeID: volume)
        return RoomWeeklySpaceReading(at: base.addingTimeInterval(day * Double(days)), disk: disk)
    }

    @Test func freeSpaceLostNeedsTwoComparableChecksAndAFallOverTheThreshold() {
        let previous = free(0, 50)
        #expect(RoomWeeklyCheck.freeSpaceLost(previous: nil, current: free(7, 40), thresholdBytes: 5) == nil)
        #expect(RoomWeeklyCheck.freeSpaceLost(previous: previous, current: free(7, 44), thresholdBytes: 5) == 6)
        #expect(RoomWeeklyCheck.freeSpaceLost(previous: previous, current: free(7, 45), thresholdBytes: 5) == 5)
        #expect(RoomWeeklyCheck.freeSpaceLost(previous: previous, current: free(7, 46), thresholdBytes: 5) == nil)
        #expect(RoomWeeklyCheck.freeSpaceLost(previous: previous, current: free(7, 80), thresholdBytes: 5) == nil)
        #expect(RoomWeeklyCheck.freeSpaceLost(previous: previous, current: free(5, 10), thresholdBytes: 5) == nil)
        #expect(RoomWeeklyCheck.freeSpaceLost(previous: previous, current: free(15, 10), thresholdBytes: 5) == nil)
        #expect(RoomWeeklyCheck.freeSpaceLost(previous: previous, current: free(7, 10, volume: "new disk"), thresholdBytes: 5) == nil)
        #expect(RoomWeeklyCheck.freeSpaceLost(previous: free(0, nil), current: free(7, 10), thresholdBytes: 5) == nil)
        #expect(RoomWeeklyCheck.freeSpaceLost(previous: previous, current: free(7, nil), thresholdBytes: 5) == nil)
    }

    @Test func recordsKeptBeforeFreeSpaceWasAddedStillLoad() throws {
        let old = #"{"at":0,"eligibleBytes":10,"partial":false,"scope":"quick"}"#
        let decoded = try JSONDecoder().decode(RoomWeeklyCheckRecord.self, from: Data(old.utf8))
        #expect(decoded.areaBytes == nil && decoded.eligibleBytes == 10)
    }

    @MainActor @Test func theNoticeSaysTheMostUsefulThingAndNothingOnAQuietWeek() {
        let big: Int64 = 7_000_000_000, lost: Int64 = 9_000_000_000
        #expect(RoomWeeklyCheckScheduler.notice(growth: nil, freeLost: nil, hideSizes: false) == nil)
        let both = RoomWeeklyCheckScheduler.notice(growth: big, freeLost: lost, hideSizes: false)
        #expect(both?.id == RoomWeeklyCheckScheduler.notificationID)
        #expect(both?.title.contains(RoomFormat.gb(big)) == true && both?.body.contains(RoomFormat.gb(lost)) == true)
        let freeOnly = RoomWeeklyCheckScheduler.notice(growth: nil, freeLost: lost, hideSizes: false)
        #expect(freeOnly?.id == RoomWeeklyCheckScheduler.freeNotificationID && freeOnly?.title.contains(RoomFormat.gb(lost)) == true)
        for hidden in [RoomWeeklyCheckScheduler.notice(growth: big, freeLost: lost, hideSizes: true),
                       RoomWeeklyCheckScheduler.notice(growth: nil, freeLost: lost, hideSizes: true)] {
            let text = (hidden?.title ?? "") + (hidden?.body ?? "")
            #expect(!text.isEmpty && !text.contains(where: \.isNumber) && !text.contains("GB"))
        }
    }

    @Test func newWeeklyStorageCanReadTheOldEnvelopeWithoutEnablingFreeSpaceAlerts() throws {
        struct OldRecord: Codable, Sendable {
            let at: Date
            let eligibleBytes: Int64
            let partial: Bool
            let scope: String
            let freeBytes: Int64
        }
        let old = OldRecord(at: base, eligibleBytes: 81, partial: false, scope: "quick", freeBytes: 19)
        let file = RoomStoredFile(schema: 1, writtenAt: base, appVersion: "1.4.0", payload: old)
        let encoded = try RoomStateCodec.encoder().encode(file)
        let result = RoomStateCodec.decode(encoded, as: RoomWeeklyHistory.self, file: .weeklyCheck, migrate: RoomWeeklyHistory.migrate)
        #expect(result.value?.caches?.eligibleBytes == 81)
        #expect(result.value?.space == nil)
        #expect(result.value?.lastNotice == nil)
    }

    @Test func weeklyTimingUsesTheCalendarAndDoesNotDriftOnRelaunch() throws {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = try #require(TimeZone(secondsFromGMT: 0))
        let monday = RoomSizeLog.weekStart(containing: base, calendar: utc)
        #expect(RoomWeeklyCheck.isDue(since: nil, now: base, calendar: utc))
        #expect(!RoomWeeklyCheck.isDue(since: monday, now: monday.addingTimeInterval(6.75 * day), calendar: utc))
        #expect(!RoomWeeklyCheck.isDue(since: monday.addingTimeInterval(3 * day), now: monday.addingTimeInterval(7 * day), calendar: utc))
        #expect(RoomWeeklyCheck.isDue(since: monday, now: monday.addingTimeInterval(7 * day), calendar: utc))
        #expect(RoomWeeklyCheck.isDue(since: monday, now: monday.addingTimeInterval(25 * day), calendar: utc))
        #expect(RoomWeeklyCheck.isDue(since: base.addingTimeInterval(day), now: base, calendar: utc))
    }

    @Test func growthAreasRespectIgnoredFilesAndNeverPersistPaths() async throws {
        let home = URL(fileURLWithPath: "/private/tmp/Confidential Customer")
        func group(_ id: String, _ amount: Int64) -> CacheGroup {
            let root = home.appendingPathComponent(id)
            let entry = CacheEntry(id: UUID(), url: root.appendingPathComponent("Secret name"), name: "Secret name",
                                   byteCount: amount, modifiedAt: base, eligibility: .eligible, fileCount: 1)
            return CacheGroup(id: id, title: "Secret project", subtitle: "", symbol: "folder", category: "developer",
                              rootURL: root, consequence: "", entries: [entry], issues: [])
        }
        func report(_ dayNumber: Int, size: Int64) -> ScanReport {
            ScanReport(id: UUID(), scannedAt: base.addingTimeInterval(day * Double(dayNumber)),
                       groups: [group("xcode-derived", size), group("gradle", 12), group("npm", 61)],
                       protectedData: [], issues: [], volume: .init(totalBytes: 1000, availableBytes: 400), cancelled: false)
        }
        let rules = [RoomIgnoreRule(id: UUID(), path: home.appendingPathComponent("npm/Secret name").path,
                                    accessFolderID: nil, addedAt: base)]
        let first = await RoomWeeklyCheck.measure(report: report(0, size: 20), rules: rules, volumeID: "PRIVATE-DISK")
        let sample = await RoomWeeklyCheck.measure(report: report(7, size: 38), rules: rules, volumeID: "private-disk")
        let current = try #require(sample)
        #expect(current.eligibleBytes == 50)
        #expect(RoomWeeklyCheck.biggestIncrease(previous: first, current: current) == .init(area: .xcode, bytes: 18))
        let different = await RoomWeeklyCheck.measure(report: report(0, size: 1), rules: [], volumeID: "private-disk")
        #expect(RoomWeeklyCheck.biggestIncrease(previous: different, current: current) == nil)
        let remounted = await RoomWeeklyCheck.measure(report: report(0, size: 20), rules: rules, volumeID: "other")
        #expect(RoomWeeklyCheck.growthToReport(previous: remounted, current: current, thresholdBytes: 1) == nil)
        let serialized = String(decoding: try JSONEncoder().encode(current), as: UTF8.self)
        for name in ["Confidential", "Secret", "private-disk", "xcode-derived"] {
            #expect(!serialized.contains(name))
        }
    }

    @MainActor @Test func diskOnlyIsIndependentOfCachesAndStaysQuietUntilNextWeek() async throws {
        let f = try WeeklyFixture()
        defer { f.remove() }
        let scheduler = f.makeScheduler()
        scheduler.setEnabled(true, for: .space)
        await scheduler.waitForAuthorization()
        #expect(scheduler.isOn(.space) && !scheduler.isOn(.caches))
        await scheduler.runIfDue()
        f.free -= 8 * f.gb
        f.advance(1)
        await scheduler.runIfDue()
        #expect(f.alerts.isEmpty && f.reads == 1 && f.scans == 0)
        f.advance(6)
        let relaunched = f.makeScheduler()
        await relaunched.runIfDue()
        await relaunched.runIfDue()
        #expect(f.alerts.map(\.id) == [RoomWeeklyCheckScheduler.freeNotificationID])
        #expect(f.scans == 0 && f.reads == 2)
        f.advance(7)
        f.disk = "a different disk"
        f.free -= 19 * f.gb
        await relaunched.runIfDue()
        #expect(f.alerts.count == 1 && f.scans == 0)
    }

    @MainActor @Test func olderCacheOptInNeverEnablesFreeSpaceNotifications() async throws {
        let f = try WeeklyFixture()
        defer { f.remove() }
        f.defaults.set(true, forKey: RoomWeeklyCheckScheduler.enabledKey)
        let scheduler = f.makeScheduler()
        #expect(scheduler.isOn(.caches) && !scheduler.isOn(.space))
        await scheduler.runIfDue()
        f.advance(7)
        f.free -= 30 * f.gb
        await scheduler.runIfDue()
        #expect(f.alerts.isEmpty && f.scans == 2 && f.reads == 0)
        f.advance(7)
        f.cached += 5 * f.gb
        await scheduler.runIfDue()
        #expect(f.alerts.first?.body.contains("Xcode") == true)
        #expect(f.alerts.first?.id == RoomWeeklyCheckScheduler.notificationID)
    }

    @MainActor @Test func partialCachesDoNotSuppressSpaceOrReplaceTheLastCompleteCheck() async throws {
        let f = try WeeklyFixture()
        defer { f.remove() }
        let scheduler = f.makeScheduler()
        scheduler.setEnabled(true)
        await scheduler.waitForAuthorization()
        scheduler.setEnabled(true, for: .space)
        await scheduler.runIfDue()
        f.advance(7)
        f.partial = true
        f.cached += 10 * f.gb
        f.free -= 6 * f.gb
        await scheduler.runIfDue()
        let reading = await f.history()
        #expect(reading?.caches?.eligibleBytes == 3 * f.gb)
        #expect(reading?.space?.bytes == f.free)
        #expect(f.alerts.map(\.id) == [RoomWeeklyCheckScheduler.freeNotificationID])
        f.partial = false
        f.advance(1)
        await scheduler.runIfDue()
        let updated = await f.history()
        #expect(updated?.caches?.eligibleBytes == f.cached)
        #expect(f.alerts.count == 1)
    }

    @MainActor @Test func combinedNoticeAndHideAreDecidedAtDeliveryTime() async throws {
        let f = try WeeklyFixture()
        defer { f.remove() }
        let scheduler = f.makeScheduler()
        scheduler.setEnabled(true, for: .space)
        await scheduler.waitForAuthorization()
        scheduler.setEnabled(true)
        await scheduler.runIfDue()
        f.advance(7)
        f.cached += 11 * f.gb
        f.free -= 7 * f.gb
        await scheduler.runIfDue()
        let alert = try #require(f.alerts.first)
        #expect(f.alerts.count == 1 && alert.id == RoomWeeklyCheckScheduler.notificationID)
        #expect(alert.body.contains("Xcode") && alert.body.contains("7 GB"))
        f.advance(7)
        f.onScan = { [weak f] in f?.defaults.set(true, forKey: RoomHideControl.preferenceKey) }
        f.cached += 5 * f.gb
        f.free -= 6 * f.gb
        await scheduler.runIfDue()
        let hidden = try #require(f.alerts.last)
        #expect(f.alerts.count == 2 && !hidden.body.contains("Xcode"))
        let hasDigits = (hidden.title + hidden.body).contains(where: \.isNumber)
        #expect(!hasDigits)
    }

    @MainActor @Test func stoppingOrForgettingDuringACheckCancelsItsPublication() async throws {
        let f = try WeeklyFixture()
        defer { f.remove() }
        let scheduler = f.makeScheduler()
        scheduler.setEnabled(true)
        await scheduler.waitForAuthorization()
        await scheduler.runIfDue()
        let initial = await f.history()
        f.advance(7)
        f.cached += 12 * f.gb
        f.onScan = { scheduler.suspendHistory(true) }
        await scheduler.runIfDue()
        scheduler.suspendHistory(false)
        f.onScan = { scheduler.setEnabled(false) }
        await scheduler.runIfDue()
        let after = await f.history()
        #expect(after == initial && f.alerts.isEmpty)
        f.onScan = nil
        scheduler.setEnabled(true)
        await scheduler.waitForAuthorization()
        await scheduler.runIfDue()
        #expect(f.alerts.isEmpty)
        let restarted = await f.history()
        #expect(restarted?.caches?.eligibleBytes == f.cached)
    }

    @MainActor @Test func failedSavesNeverPublishOrCompareWithAnOptedOutWeek() async throws {
        let refuse = Mutex(false)
        let f = try WeeklyFixture(disk: RoomFileStateDisk(beforeSwap: { _, _ in
            if refuse.withLock({ $0 }) { throw CocoaError(.fileWriteOutOfSpace) }
        }))
        defer { f.remove() }
        let scheduler = f.makeScheduler()
        scheduler.setEnabled(true, for: .space)
        await scheduler.waitForAuthorization()
        await scheduler.runIfDue()
        scheduler.setEnabled(false, for: .space)
        f.advance(7)
        f.free -= 20 * f.gb
        scheduler.setEnabled(true, for: .space)
        await scheduler.waitForAuthorization()
        refuse.withLock { $0 = true }
        await scheduler.runIfDue()
        let baseline = RoomWeeklyCheckScheduler.Topic.space.baselineKey
        #expect(f.defaults.bool(forKey: baseline))
        #expect(f.alerts.isEmpty)
        refuse.withLock { $0 = false }
        await scheduler.runIfDue()
        #expect(!f.defaults.bool(forKey: baseline))
        #expect(f.alerts.isEmpty)
        #expect(await f.history()?.space?.bytes == f.free)

        f.advance(7)
        f.free -= 12 * f.gb
        refuse.withLock { $0 = true }
        await scheduler.runIfDue()
        #expect(f.alerts.isEmpty)
        refuse.withLock { $0 = false }
        await scheduler.runIfDue()
        await scheduler.runIfDue()
        #expect(f.alerts.count == 1)
    }

    @MainActor @Test func deniedPermissionTurnsSwitchOff() async throws {
        let suite = "RoomWeeklyCheck-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: roomTestSuite(suite)))
        defer { defaults.removePersistentDomain(forName: roomTestSuite(suite)) }
        let directory = try reserveStateFixture()
        defer { try? FileManager.default.removeItem(at: directory) }
        let scheduler = RoomWeeklyCheckScheduler(defaults: defaults,
            writer: RoomStateWriter(store: RoomStateStore(directory: directory)), requestPermission: { false })
        #expect(!scheduler.enabled)
        scheduler.setEnabled(true)
        #expect(scheduler.permissionPending)
        await scheduler.waitForAuthorization()
        #expect(scheduler.permissionDenied && !scheduler.enabled && !scheduler.permissionPending)
        #expect(!defaults.bool(forKey: RoomWeeklyCheckScheduler.enabledKey))
    }
}

@MainActor
private final class WeeklyFixture {
    let suite = roomTestSuite("Room-Weekly-\(UUID())")
    let defaults: UserDefaults
    let directory: URL
    let writer: RoomStateWriter
    let gb: Int64 = 1_000_000_000
    var date = Date(timeIntervalSince1970: 1_600_000_000)
    var free: Int64 = 90_000_000_000
    var cached: Int64 = 3_000_000_000
    var partial = false
    var disk = "home"
    var reads = 0
    var scans = 0
    var onScan: (() -> Void)?
    var alerts: [RoomWeeklyCheckScheduler.Notice] = []

    init(disk: any RoomStateDisk = RoomFileStateDisk()) throws {
        defaults = try #require(UserDefaults(suiteName: suite))
        directory = try reserveStateFixture()
        writer = RoomStateWriter(store: RoomStateStore(directory: directory, disk: disk))
    }

    func advance(_ days: Int) { date = date.addingTimeInterval(86_400 * Double(days)) }

    func makeScheduler() -> RoomWeeklyCheckScheduler {
        RoomWeeklyCheckScheduler(defaults: defaults, writer: writer, requestPermission: { true }, readCapacity: { [self] in
            reads += 1
            return RoomVolumeCapacity(capacityBytes: 200 * gb, freeBytes: free, volumeID: disk)
        }, source: { [self] in
            scans += 1
            onScan?()
            return RoomWeeklyCheckRecord(at: date, eligibleBytes: cached, partial: partial, scope: "quick",
                                         areaBytes: ["xcode": cached])
        }, post: { [self] in alerts.append($0) }, now: { [self] in date })
    }

    func history() async -> RoomWeeklyHistory? {
        await writer.store.load(RoomWeeklyHistory.self, from: .weeklyCheck).value
    }

    func remove() {
        onScan = nil
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: directory)
    }
}
#endif
