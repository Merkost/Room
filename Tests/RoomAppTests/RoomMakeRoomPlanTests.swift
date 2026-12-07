import Darwin
import Foundation
import Synchronization
import Testing
@testable import RoomApp
@testable import RoomCore

struct RoomMakeRoomPlanTests {
    private let gb: Int64 = 1_000_000_000
    private typealias Candidate = RoomMakeRoomPlan.Candidate

    private func item(_ id: String, _ size: Int64, _ kind: Candidate.Kind = .cache(.init(loss: .rebuilds, proof: .rule)),
                      _ readiness: Candidate.Readiness = .ready, tickable: Bool = true) -> Candidate {
        .init(id: id, bytes: size * gb, kind: kind, readiness: readiness, tickable: tickable)
    }

    @Test func cheapestTierAndLargestWithinItComeFirst() {
        let input = [item("large build", 40, .oldBuild), item("installer", 9, .oldInstaller),
                     item("redownload", 7, .cache(.init(loss: .downloadsAgain, proof: .rule))),
                     item("small rebuild", 2), item("large rebuild", 5)]
        let plan = RoomMakeRoomPlan.plan(from: input, target: 23 * gb)
        #expect(plan.groups.map(\.tier) == [.rebuilds, .downloadsAgain, .oldInstallers, .oldBuilds])
        #expect(plan.groups.map { $0.items.map(\.id) } == [["large rebuild", "small rebuild"], ["redownload"], ["installer"], []])
        #expect(plan.total == 23 * gb)
    }

    @Test func trimsRedundantPicksFromTheLastTiersSmallestFirst() {
        let input = [item("rebuild", 6), item("small installer", 1, .oldInstaller), item("installer", 2, .oldInstaller),
                     item("build", 10, .oldBuild)]
        let plan = RoomMakeRoomPlan.plan(from: input, target: 12 * gb)
        #expect(plan.pickedIDs == ["rebuild", "build"])
        #expect(plan.total == 16 * gb)
    }

    @Test func leavesHeldRecentOpenDisposableUnknownAndPersonalItemsAlone() {
        let input = [item("known", 1), item("held", 20, .oldInstaller, .held),
                     item("recent", 20, .oldBuild, .recent), item("open", 20, .oldInstaller, .openApp),
                     item("read only", 20, .oldBuild, tickable: false),
                     item("logs", 20, .cache(.init(loss: .goneForGood, proof: .rule))),
                     item("unknown", 20, .cache(.init(loss: .unknown))),
                     item("guess", 20, .cache(.init(loss: .rebuilds, proof: .guess))),
                     item("personal", 20, .other), item("unused app", 20, .other), item("app data", 20, .other)]
        let plan = RoomMakeRoomPlan.plan(from: input, target: 20 * gb)
        #expect(plan.pickedIDs == ["known"])
        #expect(plan.shortfall == 19 * gb)
    }

    @Test func replacesManagedTicksAndKeepsOtherTicks() {
        let plan = RoomMakeRoomPlan.plan(from: [item("picked", 5), item("smaller", 3), item("personal", 10, .other),
                                               item("recent", 5, .oldBuild, .recent)], target: 5 * gb)
        #expect(plan.replacingTicks(["smaller", "personal", "recent"]) == ["picked", "personal", "recent"])
    }

    @Test func zeroAndImpossibleTargetsHaveAnExactShortfallAndSpaceAfter() {
        let input = [item("cache", 5), item("zero bytes", 0)]
        let disk = RoomVolumeCapacity(capacityBytes: 22 * gb, freeBytes: 19 * gb, device: 14)
        let zero = RoomMakeRoomPlan.plan(from: input, target: 0, disk: disk)
        #expect(zero.pickedIDs.isEmpty)
        #expect(zero.shortfall == 0)
        #expect(zero.freeAfter == 19 * gb)

        let impossible = RoomMakeRoomPlan.plan(from: input, target: Int64.max, disk: disk)
        #expect(impossible.pickedIDs == ["cache"])
        #expect(impossible.shortfall == Int64.max - 5 * gb)
        #expect(impossible.freeNow == 19 * gb)
        #expect(impossible.freeAfter == nil)
        #expect(impossible.spaceLine == nil)
        #expect(RoomMakeRoomPlan.plan(from: input, target: -1).freeAfter == nil)
    }

    @Test func onlyPicksOnTheDisplayedDeviceContributeToACappedForecast() {
        let disk = RoomVolumeCapacity(capacityBytes: 22 * gb, freeBytes: 19 * gb, device: 14)
        var cache = item("cache", 5)
        cache.paths = ["/Volumes/sample/cache"]
        cache.scannedDevice = 14
        let sameDisk = RoomMakeRoomPlan.plan(from: [cache], target: 4 * gb, disk: disk)
        #expect(sameDisk.freeAfter == 22 * gb)
        #expect(sameDisk.spaceLine == "19 GB free now. Up to 22 GB once you empty Trash")

        var external = item("other", 2)
        external.paths = ["/sample/mounted/cache"]
        external.scannedDevice = 12
        let mixed = RoomMakeRoomPlan.plan(from: [cache, external], target: 6 * gb, disk: disk)
        #expect(mixed.total == 7 * gb)
        #expect(mixed.spaceLine == nil)
    }

    @Test func amountStartsAtTheGapThenRemembersTheLastChoice() {
        #expect(RoomMakeRoomPlan.initialTarget(remembered: -1, goal: 50 * gb, freeNow: 43 * gb) == 7 * gb)
        #expect(RoomMakeRoomPlan.initialTarget(remembered: -1, goal: 50 * gb, freeNow: 51 * gb) == 20 * gb)
        #expect(RoomMakeRoomPlan.initialTarget(remembered: 11 * gb, goal: 50 * gb, freeNow: 43 * gb) == 11 * gb)
        #expect(RoomMakeRoomPlan.initialTarget(remembered: 0, goal: 50 * gb, freeNow: 43 * gb) == 0)
    }

    @Test func hideMasksSpokenAmountsAndRemovesTheDotGeometry() {
        let plan = RoomMakeRoomPlan.plan(from: [item("cache", 15)], target: 20 * gb)
        #expect(plan.spokenBreakdown(hide: .init(isOn: true)) == "Sizes hidden")
        #expect(plan.spokenBreakdown(hide: .off).contains("5 GB short"))
        #expect(plan.dotBar(hidden: true) == nil)
    }

    @Test func theSameDotUnitSurvivesChangesToTheTarget() throws {
        let input = [item("cache", 20), item("installer", 10, .oldInstaller)]
        let first = try #require(RoomMakeRoomPlan.plan(from: input, target: 20 * gb).dotBar(hidden: false))
        let next = try #require(RoomMakeRoomPlan.plan(from: input, target: 25 * gb).dotBar(hidden: false))
        #expect(first.unit == next.unit)
        #expect(first.filledTiers.count < next.filledTiers.count)
        #expect(Set(first.filledTiers) == [.rebuilds])
        #expect(next.filledTiers.first == .rebuilds)
        #expect(next.filledTiers.last == .oldInstallers)
        #expect(first.goal < next.goal)
        #expect(next.goal > Double(next.count) / 2, "the bar uses the scan's range around the requested amount")
    }

    @Test @MainActor func theCacheReviewNamesOnlyThePlannedEntries() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        func group(_ id: String, bytes: Int64, eligibility: Eligibility = .eligible) -> CacheGroup {
            let url = home.appendingPathComponent(id)
            return CacheGroup(id: id, title: id, subtitle: "", symbol: "folder", category: "developer",
                              rootURL: url, consequence: "", entries: [
                                CacheEntry(id: UUID(), url: url.appendingPathComponent("sample-\(id)"),
                                           name: "sample-\(id)", byteCount: bytes, modifiedAt: Date(),
                                           eligibility: eligibility, fileCount: 1)
                              ], issues: [])
        }
        let groups = [group("go-build", bytes: 6 * gb), group("ccache", bytes: 3 * gb),
                      group("npm", bytes: 16 * gb, eligibility: .recent("Recent")),
                      group("test-unknown", bytes: 25 * gb)]
        let engine = CacheEngine(configuration: CacheConfiguration(roots: [], homeDirectory: home),
                                activityDirectory: home, processProvider: { [] }, trashProvider: { _ in throw CocoaError(.featureUnsupported) })
        let cache = RoomViewModel(engine: engine)
        cache.debugInstall(ScanReport(id: UUID(), scannedAt: Date(), groups: groups, protectedData: [], issues: [],
                                      volume: .init(totalBytes: 200 * gb, availableBytes: 20 * gb), cancelled: false))
        let recentID = RoomCacheRow.recentKey("npm")
        cache.setSelection(id: recentID, selected: true)
        let scan = RoomSpacePlanScan(caches: try #require(cache.spacePlanReportID), projects: nil)
        let plan = RoomMakeRoomPlan.plan(from: cache.spacePlanCandidates, target: 6 * gb, scan: scan)
        cache.applySpacePlan(plan)
        #expect(cache.selection == ["go", recentID, "test-unknown"])
        let review = try #require(cache.makeSpacePlanCacheReview(plan))
        let approvedIDs: Set<UUID> = [groups[0].entries[0].id]
        #expect(review.rows.map(\.name) == ["sample-go-build"])
        #expect(cache.isCurrentSpacePlanReview(review, entryIDs: approvedIDs))
        #expect(!cache.isCurrentSpacePlanReview(review, entryIDs: cache.selectedEntryIDs))
        cache.debugInstall(ScanReport(id: UUID(), scannedAt: Date(), groups: groups, protectedData: [], issues: [],
                                      volume: .init(totalBytes: 200 * gb, availableBytes: 20 * gb), cancelled: false))
        #expect(!cache.isCurrentSpacePlanReview(review, entryIDs: approvedIDs))
        #expect(cache.makeSpacePlanCacheReview(plan) == nil, "a new report cannot renew the old proposal")
    }

    @Test @MainActor func planRechecksCacheOwnersWhenOfferingAndWhenPicking() async throws {
        let home = URL(fileURLWithPath: "/private/tmp", isDirectory: true).appendingPathComponent(UUID().uuidString, isDirectory: true)
        let root = home.appendingPathComponent("Build cache", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        try Data([1]).write(to: root.appendingPathComponent("entry"))
        let running = Mutex<[String]>([])
        let catalog = CacheRoot(id: "go-build", title: "Build cache", subtitle: "", symbol: "folder", category: "developer",
                                url: root, consequence: "", minimumAge: 0, guardedProcesses: ["sampletool"], scope: .folderItself)
        let engine = CacheEngine(configuration: .init(roots: [catalog], homeDirectory: home),
                                 activityDirectory: home.appendingPathComponent("Receipts"),
                                 processProvider: { running.withLock { $0 } },
                                 trashProvider: { _ in throw CocoaError(.featureUnsupported) })
        let cache = RoomViewModel(engine: engine)
        let report = await engine.scan()
        try #require(report.issues.isEmpty)
        cache.debugInstall(report)
        let offered = await cache.liveSpacePlanCandidates()
        #expect(offered.map(\.id) == ["go"])
        let scannedDevice = try #require(Reclaim.rootStatus(root)).st_dev
        #expect(offered.first?.scannedDevice == UInt64(UInt32(bitPattern: scannedDevice)))
        running.withLock { $0 = ["sampletool"] }
        #expect(await cache.liveSpacePlanCandidates().isEmpty)
        try #require(FileManager.default.fileExists(atPath: root.path))
    }

    @Test @MainActor func mixedReviewMeasuresTheActualCacheEntries() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let url = home.appendingPathComponent("entry")
        let entry = CacheEntry(id: UUID(), url: url, name: "entry", byteCount: gb, modifiedAt: .distantPast,
                               eligibility: .eligible, fileCount: 1)
        let group = CacheGroup(id: "go-build", title: "Go", subtitle: "", symbol: "folder", category: "developer",
                               rootURL: home, consequence: "", entries: [entry], issues: [])
        let cache = RoomViewModel(engine: CacheEngine(configuration: .init(roots: [], homeDirectory: home),
                                                      activityDirectory: home.appendingPathComponent("Receipts")))
        cache.debugInstall(.init(id: UUID(), scannedAt: Date(), groups: [group], protectedData: [], issues: [],
                                 volume: .init(totalBytes: 10 * gb, availableBytes: gb), cancelled: false))
        let scan = RoomSpacePlanScan(caches: try #require(cache.spacePlanReportID), projects: nil)
        let plan = RoomMakeRoomPlan.plan(from: cache.spacePlanCandidates, target: gb, scan: scan)
        let review = try #require(cache.makeSpacePlanCacheReview(plan))
        let row = try #require(review.reclaimRows(in: cache).first)
        #expect(row.candidates.map(\.id) == [entry.id])
        #expect(row.candidates.map(\.url) == [url])
    }

    @Test func repeatedReviewNamesIncludeTheirParentsVisuallyAndWhenSpoken() {
        let first = URL(fileURLWithPath: "/sample/first", isDirectory: true)
        let second = URL(fileURLWithPath: "/sample/second", isDirectory: true)
        let parents = RoomReviewNames.parents(for: [("Shared", first), ("Shared", second), ("Unique", first)])
        #expect(parents == [first, second, nil])
        #expect(RoomReviewNames.spoken("Shared", parent: parents[0], hidden: false) == "Shared, /sample/first")
        #expect(RoomReviewNames.spoken("Shared", parent: parents[1], hidden: false) == "Shared, /sample/second")
        #expect(RoomReviewNames.spoken("Shared", parent: parents[1], hidden: true) == "Place, name hidden")
    }

    @Test @MainActor func menuRequestStaysPendingUntilTheSheetCloses() {
        let insights = RoomInsightsModel()
        insights.requestedSpacePlan = true
        #expect(!insights.takeSpacePlanRequest(whenAvailable: false))
        #expect(insights.requestedSpacePlan)
        #expect(insights.takeSpacePlanRequest(whenAvailable: true))
        #expect(!insights.requestedSpacePlan)
        #expect(!insights.takeSpacePlanRequest(whenAvailable: true))
    }

    #if !ROOM_APP_STORE
    @Test @MainActor func planAndHandTicksMakeTheSameMoveRequests() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            .resolvingSymlinksInPath()
        let project = home.appendingPathComponent("Project", isDirectory: true)
        let build = project.appendingPathComponent("node_modules", isDirectory: true)
        try FileManager.default.createDirectory(at: build, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        try Data("{}".utf8).write(to: project.appendingPathComponent("package.json"))
        let old = Date().addingTimeInterval(-60 * 86_400)
        let entry = CacheEntry(id: UUID(), url: home.appendingPathComponent("Go"), name: "Go", byteCount: gb,
                               modifiedAt: old, eligibility: .eligible, fileCount: 1)
        let group = CacheGroup(id: "go-build", title: "Go", subtitle: "", symbol: "folder", category: "developer",
                               rootURL: home, consequence: "", entries: [entry], issues: [])
        let cache = RoomViewModel(engine: CacheEngine(configuration: .init(roots: [], homeDirectory: home),
                                                      activityDirectory: home.appendingPathComponent("Cache receipts")))
        cache.debugInstall(.init(id: UUID(), scannedAt: Date(), groups: [group], protectedData: [], issues: [],
                                 volume: .init(totalBytes: 10 * gb, availableBytes: gb), cancelled: false))
        let developer = RoomDeveloperModel(home: home)
        let projects = DeveloperProjectScan(projects: [.init(url: project, kinds: [.node], buildFolders: [
            .init(url: build, name: "node_modules", kind: .node, bytes: gb, partial: false, sharesFiles: false)
        ], lastChanged: old)], partial: false)
        developer.debugInstall(projects: projects)
        let trash = RoomFolderTrashModel(home: home, directory: home.appendingPathComponent("Folder receipts"),
                                        trash: { _ in throw CocoaError(.featureUnsupported) })
        let cleanUp = RoomCleanUpModel()
        let candidates = cleanUp.spacePlanCandidates(cache: cache, developer: developer, folderTrash: trash,
                                                     keeps: [], found: [])
        let scan = RoomSpacePlanScan(caches: try #require(cache.spacePlanReportID), projects: projects.scannedAt)
        let plan = RoomMakeRoomPlan.plan(from: candidates, target: 2 * gb, scan: scan)
        cache.clearSelection()
        developer.toggleBuildFolders(project.path)
        let selection = cleanUp.folderSelection(cache: cache, developer: developer, found: [], picked: plan.pickedIDs)
        let plannedFolders = try #require(await selection.prepareReview(using: trash))
        let plannedCaches = try #require(cache.makeSpacePlanCacheReview(plan))

        cache.toggleSelection(id: "go")
        developer.toggleBuildFolders(project.path)
        let manual = try #require(cleanUp.folderSelection(cache: cache, developer: developer, found: []).review(using: trash))
        #expect(plannedFolders.requests == manual.requests)
        #expect(manual.requests.map(\.url) == [build])
        #expect(plannedCaches.entryIDs == cache.selectedEntryIDs)
        #expect(cache.selectedEntryIDs == [entry.id])
    }

    @Test @MainActor func mixedOutcomeNamesTheFailedCacheAndStaysOpen() async throws {
        let home = URL(fileURLWithPath: "/private/tmp", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let url = home.appendingPathComponent("Cache", isDirectory: true)
        let folder = home.appendingPathComponent("Folder", isDirectory: true)
        for directory in [url, folder] { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
        defer { try? FileManager.default.removeItem(at: home) }
        try Data(repeating: 1, count: 8192).write(to: url.appendingPathComponent("entry"))
        let root = CacheRoot(id: "go-build", title: "Cache", subtitle: "", symbol: "folder", category: "developer",
                             url: url, consequence: "", minimumAge: 0, scope: .folderItself)
        let engine = CacheEngine(configuration: .init(roots: [root], homeDirectory: home),
                                 activityDirectory: home.appendingPathComponent("Cache receipts"),
                                 processProvider: { [] }, trashProvider: { _ in throw CocoaError(.fileWriteNoPermission) })
        let suite = roomTestSuite(UUID().uuidString)
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let cache = RoomViewModel(engine: engine, cachesCheckStore: RoomCachesCheckStore(defaults: defaults))
        let report = await engine.scan()
        try #require(report.issues.isEmpty)
        cache.debugInstall(report)
        let ids = cache.selectedEntryIDs
        try #require(ids.count == 1)
        let cacheReceipt = try #require(await cache.cleanSelected(reviewedIDs: ids, showsAlert: false))
        let trash = RoomFolderTrashModel(home: home, directory: home.appendingPathComponent("Folder receipts"), trash: {
            let destination = home.appendingPathComponent("Sample Trash")
            try FileManager.default.moveItem(at: $0, to: destination)
            return destination
        })
        let review = try #require(trash.review([(folder, "Folder", gb)]))
        let folderReceipt = try #require(await trash.move(review))
        try #require(folderReceipt.movedCount == 1)

        let outcome = RoomFolderReviewSheet.Outcome(caches: cacheReceipt, folders: folderReceipt)
        #expect(!outcome.isComplete(cacheIDs: ids, folderCount: 1))
        #expect(outcome.cacheStatus(ids) == "Stayed")
        #expect(outcome.folderStayed(at: 0) == false)
        #expect(outcome.movedBytes == gb)
        #expect(FileManager.default.fileExists(atPath: url.path))
        #expect(!FileManager.default.fileExists(atPath: folder.path))
    }

    @Test @MainActor func mixedReviewRefusesANewScanBeforeEitherMove() async throws {
        let home = URL(fileURLWithPath: "/private/tmp", isDirectory: true).appendingPathComponent(UUID().uuidString, isDirectory: true)
        let folder = home.appendingPathComponent("Sample", isDirectory: true)
        let cacheRoot = home.appendingPathComponent("Cache", isDirectory: true)
        for url in [folder, cacheRoot] { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
        defer { try? FileManager.default.removeItem(at: home) }
        try Data([1]).write(to: cacheRoot.appendingPathComponent("entry"))
        let catalog = CacheRoot(id: "go-build", title: "Go", subtitle: "", symbol: "folder", category: "developer",
                                url: cacheRoot, consequence: "", minimumAge: 0, scope: .folderItself)
        let engine = CacheEngine(configuration: .init(roots: [catalog], homeDirectory: home),
                                 activityDirectory: home.appendingPathComponent("Receipts"),
                                 processProvider: { [] }, trashProvider: { _ in throw CocoaError(.featureUnsupported) })
        let cache = RoomViewModel(engine: engine)
        let report = await engine.scan()
        try #require(report.issues.isEmpty)
        cache.debugInstall(report)
        let scan = RoomSpacePlanScan(caches: try #require(cache.spacePlanReportID), projects: nil)
        let cachePlan = RoomMakeRoomPlan.plan(from: cache.spacePlanCandidates, target: gb, scan: scan)
        let caches = try #require(cache.makeSpacePlanCacheReview(cachePlan))
        let trash = RoomFolderTrashModel(home: home, directory: home.appendingPathComponent("Folder receipts"),
                                        trash: { _ in throw CocoaError(.featureUnsupported) })
        let folders = try #require(trash.review([(folder, "Sample", gb)]))
        let review = RoomPlannedFolderReview(folders: folders, caches: caches, scan: scan, currentScan: {
            cache.spacePlanReportID.map { .init(caches: $0, projects: nil) }
        })

        #expect(review.scanIsCurrent)
        cache.debugInstall(await engine.scan())
        #expect(!review.scanIsCurrent)
        #expect(FileManager.default.fileExists(atPath: folder.path))
        #expect(FileManager.default.fileExists(atPath: cacheRoot.path))
    }

    @Test @MainActor func onlyAnInstallerWithDownloadMetadataEntersAPlan() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            .resolvingSymlinksInPath()
        let downloads = home.appendingPathComponent("Downloads", isDirectory: true)
        try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let image = downloads.appendingPathComponent("Personal.dmg")
        let installer = downloads.appendingPathComponent("Tool.dmg")
        for url in [image, installer] { try Data([1]).write(to: url) }
        let attribute = "com.apple.metadata:kMDItemWhereFroms"
        let whereFrom = try PropertyListSerialization.data(fromPropertyList: ["https://example.com/tool.dmg"],
                                                            format: .binary, options: 0)
        let written = whereFrom.withUnsafeBytes { setxattr(installer.path, attribute, $0.baseAddress, $0.count, 0, 0) }
        try #require(written == 0)
        let old = Date().addingTimeInterval(-60 * 86_400)
        let found = [OldInstaller(url: image, bytes: gb, changedAt: old),
                     OldInstaller(url: installer, bytes: gb, changedAt: old)]
        let engine = CacheEngine(configuration: .init(roots: [], homeDirectory: home),
                                 activityDirectory: home.appendingPathComponent("Cache receipts"))
        let cache = RoomViewModel(engine: engine, findInstallers: { found })
        cache.debugInstall(.init(id: UUID(), scannedAt: Date(), groups: [], protectedData: [], issues: [],
                                 volume: .init(totalBytes: 10 * gb, availableBytes: gb), cancelled: false))
        await cache.refreshInstallers()
        let trash = RoomFolderTrashModel(home: home, directory: home.appendingPathComponent("Folder receipts"),
                                        trash: { _ in throw CocoaError(.featureUnsupported) })
        let cleanUp = RoomCleanUpModel()
        let developer = RoomDeveloperModel(home: home)
        let groups = await cache.foundGroupsInput(trash).readGroups()
        let candidates = cleanUp.spacePlanCandidates(cache: cache, developer: developer, folderTrash: trash, keeps: [],
                                                     found: groups.flatMap(\.rows))
        #expect(candidates.flatMap(\.paths) == [installer.path])
        #expect(Set(cache.foundGroups(trash).flatMap(\.rows).filter(\.tickable).map(\.item.url)) == [image, installer])
    }
    #endif

    @Test @MainActor func storePlannerUsesOnlyExistingCacheMoves() {
        let plan = RoomMakeRoomPlan.plan(from: [item("approved cache", 3),
            item("installer", 8, .oldInstaller, tickable: RoomFolderTrashModel.isAvailable),
            item("build", 9, .oldBuild, tickable: RoomFolderTrashModel.isAvailable)], target: 20 * gb)
        #if ROOM_APP_STORE
        #expect(plan.pickedIDs == ["approved cache"])
        #expect(plan.shortfall == 17 * gb)
        #else
        #expect(plan.pickedIDs == ["approved cache", "installer", "build"])
        #expect(plan.shortfall == 0)
        #endif
    }
}
