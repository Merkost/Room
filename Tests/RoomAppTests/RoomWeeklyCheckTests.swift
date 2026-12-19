#if !ROOM_APP_STORE
import Foundation
import Testing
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

    private func free(_ days: Int, _ bytes: Int64?, scope: String = "quick") -> RoomWeeklyCheckRecord {
        RoomWeeklyCheckRecord(at: base.addingTimeInterval(day * Double(days)), eligibleBytes: 0, partial: false, scope: scope, freeBytes: bytes)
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
        #expect(RoomWeeklyCheck.freeSpaceLost(previous: previous, current: free(7, 10, scope: "full"), thresholdBytes: 5) == nil)
        #expect(RoomWeeklyCheck.freeSpaceLost(previous: free(0, nil), current: free(7, 10), thresholdBytes: 5) == nil)
        #expect(RoomWeeklyCheck.freeSpaceLost(previous: previous, current: free(7, nil), thresholdBytes: 5) == nil)
    }

    @Test func recordsKeptBeforeFreeSpaceWasAddedStillLoad() throws {
        let old = #"{"at":0,"eligibleBytes":10,"partial":false,"scope":"quick"}"#
        let decoded = try JSONDecoder().decode(RoomWeeklyCheckRecord.self, from: Data(old.utf8))
        #expect(decoded.freeBytes == nil && decoded.eligibleBytes == 10)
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
#endif
