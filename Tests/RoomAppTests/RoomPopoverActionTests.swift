import Foundation
import Testing
@testable import RoomApp
@testable import RoomCore

@Suite("Popover navigation") @MainActor
struct RoomPopoverActionTests {
    @Test(arguments: [false, true])
    func openCachesNeverChangesScanState(_ alreadyScanning: Bool) async throws {
        let fixture = try PopoverActionFixture()
        defer { fixture.remove() }
        if alreadyScanning { fixture.cache.scan() }
        let wasScanning = fixture.cache.isScanning
        var opened = 0
        let view = RoomMenuBarView(insights: fixture.insights, cacheModel: fixture.cache,
                                   rooms: fixture.rooms, openRoom: { opened += 1 }, showSettings: {})
        view.openCaches()
        #expect(fixture.cache.isScanning == wasScanning)
        #expect(fixture.insights.requestedDestination == .clean && opened == 1)
        fixture.cache.cancelScan()
        let deadline = ContinuousClock.now.advanced(by: .seconds(15))
        while fixture.cache.isScanning, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        #expect(!fixture.cache.isScanning)
    }

    @Test func reviewOpensTheSelectionShownOnTheButtonExactlyOnce() throws {
        let fixture = try PopoverActionFixture()
        defer { fixture.remove() }
        let cache = fixture.cache
        let entries = fixture.installCheck()
        cache.toggleEntrySelection(id: entries[0].id, sourceID: "go")
        let target = try #require(cache.menuReviewTarget)
        #expect(target.bytes == entries[1].byteCount)
        let navigation = RoomWindowNavigation(defaults: fixture.defaults)
        let view = RoomMenuBarView(insights: fixture.insights, cacheModel: cache, rooms: fixture.rooms,
                                   openRoom: {}, showSettings: {})
        view.openCaches(target)
        let pending = try #require(navigation.consumeRequest(from: fixture.insights))
        let snapshot = try #require(cache.menuReview(matching: pending))
        #expect(snapshot.rows.flatMap(\.entryIDs) == [entries[1].id])
        #expect(navigation.destination == .clean)
        #expect(navigation.consumeRequest(from: fixture.insights) == nil)
        #expect(!cache.isScanning && !cache.isWorking)

        // The size alone cannot identify the review. Swap two same-sized files.
        cache.toggleEntrySelection(id: entries[0].id, sourceID: "go")
        cache.toggleEntrySelection(id: entries[1].id, sourceID: "go")
        #expect(cache.selectedBytes == target.bytes)
        #expect(cache.menuReview(matching: pending) == nil)
        view.openCaches(target)
        #expect(fixture.insights.requestedDestination == .clean)
    }

    @Test func selectingNothingOrInvalidatingTheScanDropsTheReviewShortcut() throws {
        let fixture = try PopoverActionFixture()
        defer { fixture.remove() }
        let cache = fixture.cache
        _ = fixture.installCheck()
        let target = try #require(cache.menuReviewTarget)
        cache.setSelection(id: "go", selected: false)
        #expect(cache.menuReviewTarget == nil)
        cache.selectRecommended()
        _ = fixture.installCheck()
        #expect(cache.menuReview(matching: target) == nil)
        let scan = try #require(cache.lastScanned)
        cache.cachesCheckStore.save(RoomCachesCheck(at: scan, bytes: cache.selectedBytes, partial: true))
        #expect(cache.menuReviewTarget == nil)
        cache.cachesCheckStore.save(RoomCachesCheck(at: scan.addingTimeInterval(-1), bytes: cache.selectedBytes, partial: false))
        #expect(cache.menuReviewTarget == nil)
        _ = fixture.installCheck(at: Date().addingTimeInterval(-86_401))
        #expect(cache.menuReviewTarget == nil)
        _ = fixture.installCheck(at: Date().addingTimeInterval(60))
        #expect(cache.menuReviewTarget == nil)
        _ = fixture.installCheck()
        cache.cachesCheckStore.invalidate(at: Date().addingTimeInterval(1))
        #expect(cache.menuReviewTarget == nil)
    }

    @Test func aBusyWindowDropsAReviewWithoutChangingTheScreenOrQueueingIt() throws {
        let fixture = try PopoverActionFixture()
        defer { fixture.remove() }
        _ = fixture.installCheck()
        let target = try #require(fixture.cache.menuReviewTarget)
        let navigation = RoomWindowNavigation(defaults: fixture.defaults)
        navigation.select(.developer)
        fixture.insights.requestedDestination = .reviewCaches(target)
        #expect(navigation.consumeRequest(from: fixture.insights, allowReview: false) == nil)
        #expect(fixture.insights.requestedDestination == nil)
        #expect(navigation.consumeRequest(from: fixture.insights) == nil)
        #expect(navigation.destination == .developer)
        fixture.insights.requestedDestination = .disk
        #expect(navigation.consumeRequest(from: fixture.insights, allowReview: false) == nil)
        #expect(navigation.destination == .disk)
    }

    @Test func menuGoalIsAnExactOneTimeRequest() throws {
        let fixture = try PopoverActionFixture()
        defer { fixture.remove() }
        let view = RoomMenuBarView(insights: fixture.insights, cacheModel: fixture.cache,
                                   rooms: fixture.rooms, openRoom: {}, showSettings: {})
        view.openMakeRoom(goal: 50_000_000_000)
        #expect(fixture.insights.requestedSpacePlan == .free(50_000_000_000))
        #expect(fixture.insights.requestedDestination == nil)
        #expect(!fixture.cache.isScanning)
    }

    @Test func gearOpensSettingsWithoutOpeningMainWindow() throws {
        let fixture = try PopoverActionFixture()
        defer { fixture.remove() }
        var opened = false
        var settingsOpened = false
        let view = RoomMenuBarView(insights: fixture.insights, cacheModel: fixture.cache,
                                   rooms: fixture.rooms, openRoom: { opened = true }, showSettings: { settingsOpened = true })
        view.openSettings()
        #expect(settingsOpened && !opened)
        #expect(!fixture.insights.requestedSettings)
        #expect(!fixture.cache.isScanning)
    }

    @Test func pinnedRoomRequestsItsRouteWithoutScanning() async throws {
        let fixture = try PopoverActionFixture()
        defer { fixture.remove() }
        fixture.rooms.pin(url: fixture.root)
        let id = try #require(fixture.rooms.pinnedRoom?.id)
        var opened = false
        let view = RoomMenuBarView(insights: fixture.insights, cacheModel: fixture.cache,
                                   rooms: fixture.rooms, openRoom: { opened = true }, showSettings: {})
        view.openPinnedRoom()
        #expect(opened && fixture.insights.requestedPinnedRoom == id)
        #expect(fixture.insights.diskURL == nil && !fixture.insights.isScanningDisk)
        let deadline = ContinuousClock.now.advanced(by: .seconds(15))
        fixture.rooms.cancelMeasurement()
        while fixture.rooms.isMeasuring, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        #expect(!fixture.rooms.isMeasuring)
    }
}

@MainActor private struct PopoverActionFixture {
    let suite: String
    let root: URL
    let defaults: UserDefaults
    let cache: RoomViewModel
    let insights: RoomInsightsModel
    let rooms: RoomRoomsModel

    init() throws {
        suite = "RoomPopoverActionTests-\(UUID().uuidString)"
        defaults = try #require(UserDefaults(suiteName: roomTestSuite(suite)))
        root = URL(fileURLWithPath: "/private/tmp/\(suite)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let access = RoomFileAccess(defaults: defaults)
        cache = RoomViewModel(engine: CacheEngine(configuration: CacheConfiguration(roots: [], homeDirectory: root),
            activityDirectory: root.appendingPathComponent("activity")), cachesCheckStore: RoomCachesCheckStore(defaults: defaults))
        insights = RoomInsightsModel(access: access, folderPicker: { _, _, _, _ in nil })
        rooms = RoomRoomsModel(store: RoomRoomsStore(directory: root.appendingPathComponent("State")), access: access,
            measurer: RoomRoomMeasurer(measure: { _ in .measured(RoomSizePoint(at: Date(), bytes: 4096, partial: false)) }))
    }

    func installCheck(at now: Date = Date()) -> [CacheEntry] {
        let entries = ["one", "two"].map { name in
            CacheEntry(id: UUID(), url: root.appendingPathComponent(name), name: name, byteCount: 3_000_000_000,
                       modifiedAt: now, eligibility: .eligible, fileCount: 1)
        }
        let group = CacheGroup(id: "go-build", title: "Go", subtitle: "", symbol: "folder", category: "developer",
                               rootURL: root, consequence: "", entries: entries, issues: [])
        cache.debugInstall(ScanReport(id: UUID(), scannedAt: now, groups: [group], protectedData: [], issues: [],
                                      volume: .init(totalBytes: 200_000_000_000, availableBytes: 20_000_000_000), cancelled: false))
        cache.cachesCheckStore.save(.init(at: now, bytes: cache.clearableBytes, partial: false))
        return entries
    }

    func remove() {
        defaults.removePersistentDomain(forName: roomTestSuite(suite))
        try? FileManager.default.removeItem(at: root)
    }
}
