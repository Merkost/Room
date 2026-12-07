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
        #expect(first.lit < next.lit)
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
        let scan = RoomSpacePlanScan(caches: try #require(cache.spacePlanReportID), projects: nil)
        let plan = RoomMakeRoomPlan.plan(from: offered, target: gb, scan: scan)
        let review = try #require(cache.makeSpacePlanCacheReview(plan))
        #expect(await cache.canStartSpacePlanReview(review, entryIDs: review.entryIDs))
        running.withLock { $0 = ["sampletool"] }
        #expect(await cache.liveSpacePlanCandidates().isEmpty)
        #expect(!(await cache.canStartSpacePlanReview(review, entryIDs: review.entryIDs)))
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
        let path = folder.standardizedFileURL.path
        let candidate = Candidate(id: "folder", bytes: gb, kind: .oldBuild, paths: [path])
        let review = RoomPlannedFolderReview(folders: folders, caches: caches, scan: scan,
            folderCandidates: [candidate], checks: .init(rules: [path: .found(ownerNames: [])]),
            cache: cache, currentScan: { cache.spacePlanReportID.map { .init(caches: $0, projects: nil) } },
            currentCandidates: { [candidate] })

        #expect(await review.canStart(using: trash, accepting: [[]]))
        cache.debugInstall(await engine.scan())
        #expect(!(await review.canStart(using: trash, accepting: [[]])))
        #expect(FileManager.default.fileExists(atPath: folder.path))
        #expect(FileManager.default.fileExists(atPath: cacheRoot.path))
    }

    @Test(arguments: ["project", "build", "recent at scan", "neither"]) @MainActor
    func eachPlannedBuildIsRecheckedAfterThePreviousMove(changed: String) async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            .resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let project = home.appendingPathComponent("Project", isDirectory: true)
        let first = project.appendingPathComponent("node_modules", isDirectory: true)
        let second = project.appendingPathComponent(".next", isDirectory: true)
        let manifest = project.appendingPathComponent("package.json")
        let nextConfig = project.appendingPathComponent("next.config.js")
        let source = project.appendingPathComponent("work.txt")
        let firstFile = first.appendingPathComponent("output")
        let secondFile = second.appendingPathComponent("BUILD_ID")
        for folder in [first, second] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        let old = Date().addingTimeInterval(-60 * 86_400)
        for file in [manifest, nextConfig, source, firstFile, secondFile] { try Data([1]).write(to: file) }
        for url in [manifest, nextConfig, source, firstFile, secondFile, first, second, project] {
            try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: url.path)
        }
        if changed == "recent at scan" {
            try FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: secondFile.path)
        }
        let scannedAt = Date()
        let changedURL = changed == "build" ? secondFile : source
        let destination = home.appendingPathComponent("Sample Trash", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let model = RoomFolderTrashModel(home: home, directory: home.appendingPathComponent("Receipts"), trash: { url in
            let target = destination.appendingPathComponent(url.lastPathComponent)
            try FileManager.default.moveItem(at: url, to: target)
            if url == first, changed == "build" || changed == "project" { try Data([2, 3]).write(to: changedURL) }
            return target
        })
        let review = try #require(model.review(buildFolders: [(first, project, "Node", gb), (second, project, "Next", gb)]))
        try #require(review.requests.map(\.url) == [first, second])
        let rule = RoomPlannedFolderChecks.Rule.build(project: project, scannedAt: scannedAt,
                                                       buildPaths: [first.path, second.path])
        let checks = RoomPlannedFolderChecks(rules: [first.path: rule, second.path: rule])
        let receipt = try #require(await model.move(review, checks: checks))
        #expect(receipt.items.map(\.status) == [.trashed, changed == "neither" ? .trashed : .failed])
        #expect(FileManager.default.fileExists(atPath: changedURL.path))
    }

    @Test @MainActor func aFoundFoldersOwnerIsCheckedAgainBetweenMoves() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            .resolvingSymlinksInPath()
        let first = home.appendingPathComponent("First", isDirectory: true)
        let second = home.appendingPathComponent("Second", isDirectory: true)
        let destination = home.appendingPathComponent("Sample Trash", isDirectory: true)
        for folder in [first, second, destination] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        defer { try? FileManager.default.removeItem(at: home) }
        let running = Mutex<[RoomRunningApp]>([])
        let model = RoomFolderTrashModel(home: home, directory: home.appendingPathComponent("Receipts"), trash: { url in
            let target = destination.appendingPathComponent(url.lastPathComponent)
            try FileManager.default.moveItem(at: url, to: target)
            if url == first { running.withLock { $0 = [.init(bundleID: "com.example.tool", name: "Tool")] } }
            return target
        })
        let review = try #require(model.review([(first, "First", gb), (second, "Second", gb)]))
        let checks = RoomPlannedFolderChecks(rules: [first.path: .found(ownerNames: ["first"]),
                                                     second.path: .found(ownerNames: ["com.example.tool"])],
                                              running: { running.withLock { $0 } })
        let receipt = try #require(await model.move(review, checks: checks))
        #expect(receipt.items.map(\.status) == [.trashed, .failed])
        #expect(FileManager.default.fileExists(atPath: second.path))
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
        let candidates = cleanUp.spacePlanCandidates(cache: cache, developer: developer, folderTrash: trash, keeps: [])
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
