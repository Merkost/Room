import Darwin
import Foundation
import Synchronization
import Testing
@testable import RoomApp
@testable import RoomCore

struct RoomMakeRoomPlanTests {
    private let gb: Int64 = 1_000_000_000
    private var displayedDisk: RoomVolumeCapacity? { RoomVolumeCapacity(capacityBytes: 100 * gb, freeBytes: 20 * gb, device: 14) }
    private typealias Candidate = RoomMakeRoomPlan.Candidate

    private func item(_ id: String, _ size: Int64, _ kind: Candidate.Kind = .cache(.init(loss: .rebuilds, proof: .rule)),
                      _ readiness: Candidate.Readiness = .ready, tickable: Bool = true, scannedDevice: UInt64? = 14) -> Candidate {
        .init(id: id, bytes: size * gb, kind: kind, readiness: readiness, tickable: tickable, scannedDevice: scannedDevice)
    }

    @Test func dependencyPreservingGoalExcludesDownloadsAndOnlyCountsRebuildableProjectPaths() throws {
        var build = DeveloperBuildFolder(url: URL(fileURLWithPath: "/tmp/app/.next"), name: ".next",
            kind: .node, bytes: 2 * gb, partial: false, sharesFiles: false)
        build.scannedDevice = 14
        var packages = DeveloperBuildFolder(url: URL(fileURLWithPath: "/tmp/app/node_modules"), name: "node_modules",
            kind: .node, bytes: 9 * gb, partial: false, sharesFiles: false)
        packages.scannedDevice = 14
        let mixed = Candidate.project(id: "build:/tmp/app", folders: [packages, build])
        let options = [mixed, item("npm", 8, .cache(.init(loss: .downloadsAgain, proof: .rule))), item("compiler", 1)]
        let disk = try #require(RoomVolumeCapacity(capacityBytes: 100 * gb, freeBytes: gb, volumeID: "A", device: 14))
        let plan = RoomMakeRoomPlan.plan(from: options, target: 5 * gb, disk: disk, keepDependencies: true)
        #expect(plan.total == 3 * gb && plan.shortfall == 2 * gb)
        #expect(plan.pickedIDs == [mixed.id, "compiler"])
        #expect(plan.groups.flatMap(\.items).flatMap(\.paths) == [build.url.path])
        #expect(plan.revalidated(from: options, disk: disk) == plan)
        #expect(plan.replacingTicks(["npm"]) == plan.pickedIDs)
        #expect(RoomMakeRoomPlan.plan(from: options, target: 5 * gb, disk: disk).total == 8 * gb)
    }

    @Test func keepDependenciesCannotOverrideAHeldProjectOrAnIncompleteBuild() {
        var folder = DeveloperBuildFolder(url: URL(fileURLWithPath: "/tmp/app/.next"), name: ".next",
            kind: .node, bytes: 2 * gb, partial: false, sharesFiles: false)
        folder.scannedDevice = 14
        for status in [Candidate.Readiness.openApp, .held, .recent, .ready] {
            var project = Candidate.project(id: "build:/tmp/app", folders: [folder])
            project.readiness = status
            if status == .ready { project.tickable = false }
            let plan = RoomMakeRoomPlan.plan(from: [project], target: gb, disk: displayedDisk, keepDependencies: true)
            #expect(plan.pickedIDs.isEmpty && plan.total == 0)
        }
        let partial = DeveloperBuildFolder(url: folder.url, name: folder.name, kind: .node, bytes: gb, partial: true, sharesFiles: false)
        let shared = DeveloperBuildFolder(url: folder.url, name: folder.name, kind: .node, bytes: gb, partial: false, sharesFiles: true)
        for unsafe in [partial, shared] {
            let project = Candidate.project(id: "build:/tmp/app", folders: [unsafe])
            #expect(project.tier == nil)
            #expect(project.preservingDependencies == nil)
        }
    }

    @Test func choosesTheSmallestSufficientPlanAtEqualCostAndCount() {
        let choices = [item("large", 60), item("match", 8), item("unknown", 80, scannedDevice: nil)]
        let exact = RoomMakeRoomPlan.plan(from: choices, target: 8 * gb, disk: displayedDisk)
        #expect(exact.pickedIDs == ["match"])
        #expect(exact.resultLine == "8 GB planned")
        let both = RoomMakeRoomPlan.plan(from: choices, target: 61 * gb, disk: displayedDisk)
        #expect(both.total == 68 * gb)
        #expect(both.shortfall == 0)
        let short = RoomMakeRoomPlan.plan(from: choices, target: 69 * gb, disk: displayedDisk)
        #expect(short.total == 68 * gb)
        #expect(short.shortfall == gb)
        let pair = RoomMakeRoomPlan.plan(from: [item("a", 18), item("b", 14), item("c", 7), item("d", 6)],
                                         target: 20 * gb, disk: displayedDisk)
        #expect(pair.pickedIDs == ["b", "d"])
    }

    @Test func everyThreeCachePlanPicksTheClosestTotalAtTheLowestCount() {
        let sizes: [Int64] = [1, 2, 4, 8, 12, 16, 24, 32, 48, 60]
        var checked = 0
        for a in sizes {
            for b in sizes where b > a {
                for c in sizes where c > b {
                    let choices = [item("a", a), item("b", b), item("c", c)]
                    // All non-empty subsets, ordered by number of picks then size.
                    let amounts = [a, b, c, a + b, a + c, b + c, a + b + c]
                    for goal in [5, 10, 20, 40] as [Int64] {
                        let plan = RoomMakeRoomPlan.plan(from: choices, target: goal * gb, disk: displayedDisk)
                        let index = amounts.firstIndex { $0 >= goal } ?? 6
                        let count = index == 6 ? 3 : index < 3 ? 1 : 2
                        #expect(plan.pickedIDs.count == count)
                        #expect(plan.total == amounts[index] * gb)
                        #expect(plan.shortfall == max(0, goal - amounts[index]) * gb)
                        checked += 1
                    }
                }
            }
        }
        #expect(checked == 480)
    }

    @Test func aCloserFitCannotOverlapAnotherPickOrEscalateCost() {
        var a = item("a", 9), b = item("b", 7), c = item("c", 4)
        a.paths = ["/tmp/cache"]
        b.paths = ["/tmp/other"]
        c.paths = ["/private/tmp/Cache/nested"]
        let plan = RoomMakeRoomPlan.plan(from: [a, b, c, item("installer", 13, .oldInstaller)],
                                         target: 13 * gb, disk: displayedDisk)
        #expect(plan.pickedIDs == ["a", "b"])
    }

    @Test func recheckBindsTheDisplayedVolumeAndIdenticalSelection() throws {
        let original = try #require(RoomVolumeCapacity(capacityBytes: 100 * gb, freeBytes: gb, volumeID: "A", device: 14))
        let plan = RoomMakeRoomPlan.plan(from: [item("local", 8)], target: 8 * gb, disk: original)
        let all = [item("local", 8), item("external", 12, scannedDevice: 42), item("unknown", 14, scannedDevice: nil)]
        let changedFree = RoomVolumeCapacity(capacityBytes: 100 * gb, freeBytes: 2 * gb, volumeID: "A", device: 14)
        #expect(plan.revalidated(from: all, disk: changedFree)?.pickedIDs == ["local"])
        #expect(plan.revalidated(from: all, disk: nil) == nil)
        #expect(plan.revalidated(from: [item("other", 8)], disk: original) == nil)
        let remounted = RoomVolumeCapacity(capacityBytes: 100 * gb, freeBytes: gb, volumeID: "B", device: 14)
        #expect(plan.revalidated(from: all, disk: remounted) == nil)
    }

    @Test func cheapestTierAndLargestWithinItComeFirst() {
        let input = [item("large build", 40, .oldBuild), item("installer", 9, .oldInstaller),
                     item("redownload", 7, .cache(.init(loss: .downloadsAgain, proof: .rule))),
                     item("small rebuild", 2), item("large rebuild", 5)]
        let plan = RoomMakeRoomPlan.plan(from: input, target: 23 * gb)
        #expect(plan.groups.map(\.tier) == [.rebuilds, .downloadsAgain, .oldInstallers, .oldBuilds, .growsBack])
        #expect(plan.groups.map { $0.items.map(\.id) } == [["large rebuild", "small rebuild"], ["redownload"], ["installer"], [], []])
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
        let plan = RoomMakeRoomPlan.plan(from: input, target: 20 * gb, disk: displayedDisk)
        #expect(plan.pickedIDs == ["known"])
        #expect(plan.shortfall == 19 * gb)
    }

    private func additions(_ items: [Candidate], missing: Int64, keepDependencies: Bool = false,
                           taken: [String] = []) throws -> Set<String> {
        RoomMakeRoomPlan.additions(from: items, missing: missing * gb, disk: try #require(displayedDisk),
                                   keepDependencies: keepDependencies, taken: taken)
    }

    @Test func additionsFollowTodaysOrderAndStop() throws {
        let input = [item("large build", 40, .oldBuild), item("installer", 9, .oldInstaller),
                     item("redownload", 7, .cache(.init(loss: .downloadsAgain, proof: .rule))),
                     item("small rebuild", 2), item("large rebuild", 5)]
        #expect(try additions(input, missing: 14) == ["large rebuild", "small rebuild", "redownload"])
        // The same fitting as a plan: what turns out not to be needed is left alone.
        #expect(try additions(input, missing: 10) == ["large rebuild", "redownload"])
    }

    @Test func nothingMissingAddsNothing() throws {
        #expect(try additions([item("cache", 8)], missing: 0).isEmpty)
        #expect(try additions([item("cache", 8)], missing: -1).isEmpty)
    }

    @Test func aTickedParentBlocksItsChild() throws {
        var child = item("child", 9), same = item("same", 7), sibling = item("sibling", 2)
        child.paths = ["/private/tmp/Room/nested/deeper"]
        same.paths = ["/tmp/room"]
        sibling.paths = ["/tmp/room-other"]
        #expect(try additions([child, same, sibling], missing: 20, taken: ["/tmp/room"]) == ["sibling"])
        #expect(try additions([child, same, sibling], missing: 20, taken: ["/tmp/room/"]) == ["sibling"])
    }

    @Test func aTickedChildBlocksItsParent() throws {
        var parent = item("parent", 9), pair = item("pair", 7), sibling = item("sibling", 2)
        parent.paths = ["/tmp/room"]
        pair.paths = ["/tmp/elsewhere", "/tmp/room/nested"]
        sibling.paths = ["/tmp/room-other"]
        #expect(try additions([parent, pair, sibling], missing: 20, taken: ["/tmp/room/nested/file"]) == ["sibling"])
    }

    @Test func anotherDisksItemsAreNeverAdded() throws {
        let input = [item("local", 1), item("external", 30, scannedDevice: 42), item("unknown", 30, scannedDevice: nil)]
        #expect(try additions(input, missing: 20) == ["local"])
    }

    @Test func keepDependenciesAddsOnlyWhatRebuildsOffline() throws {
        var build = DeveloperBuildFolder(url: URL(fileURLWithPath: "/tmp/app/.next"), name: ".next",
            kind: .node, bytes: 2 * gb, partial: false, sharesFiles: false)
        build.scannedDevice = 14
        var packages = DeveloperBuildFolder(url: URL(fileURLWithPath: "/tmp/app/node_modules"), name: "node_modules",
            kind: .node, bytes: 9 * gb, partial: false, sharesFiles: false)
        packages.scannedDevice = 14
        let mixed = Candidate.project(id: "build:/tmp/app", folders: [packages, build])
        var download = item("npm", 8, .cache(.init(loss: .downloadsAgain, proof: .rule)))
        download.paths = ["/tmp/npm"]
        let input = [mixed, download, item("compiler", 1)]
        #expect(try additions(input, missing: 20, keepDependencies: true) == [mixed.id, "compiler"])
        #expect(try additions(input, missing: 20) == [mixed.id, "npm", "compiler"])
        #expect(try additions(input, missing: 20, keepDependencies: true, taken: [build.url.path]) == ["compiler"])
    }

    @Test func replacesManagedTicksAndKeepsOtherTicks() {
        let plan = RoomMakeRoomPlan.plan(from: [item("picked", 5), item("smaller", 3), item("personal", 10, .other),
                                               item("recent", 5, .oldBuild, .recent)], target: 5 * gb)
        #expect(plan.replacingTicks(["smaller", "personal", "recent"]) == ["picked", "personal", "recent"])
    }

    @Test func zeroAndImpossibleTargetsHaveAnExactShortfallAndSpaceAfter() {
        let input = [item("cache", 5, scannedDevice: nil), item("zero bytes", 0)]
        let disk = RoomVolumeCapacity(capacityBytes: 22 * gb, freeBytes: 19 * gb, device: 14)
        let zero = RoomMakeRoomPlan.plan(from: input, target: 0, disk: disk)
        #expect(zero.pickedIDs.isEmpty)
        #expect(zero.shortfall == 0)
        #expect(zero.freeAfter == 19 * gb)

        let impossible = RoomMakeRoomPlan.plan(from: input, target: Int64.max, disk: disk)
        #expect(impossible.pickedIDs.isEmpty)
        #expect(impossible.shortfall == Int64.max)
        #expect(impossible.freeNow == 19 * gb)
        #expect(impossible.freeAfter == 19 * gb)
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
        #expect(mixed.pickedIDs == ["cache"])
        #expect(mixed.spaceLine == sameDisk.spaceLine)

        external.scannedDevice = nil
        let unplaced = RoomMakeRoomPlan.plan(from: [cache, external], target: 6 * gb, disk: disk)
        #expect(unplaced.pickedIDs == ["cache"])
        #expect(unplaced.spaceLine == sameDisk.spaceLine)
    }

    @Test(arguments: [UInt64(12), nil])
    func picksWithoutMatchingDeviceEvidenceDoNotReachTheGoal(_ otherDevice: UInt64?) throws {
        let disk = try #require(RoomVolumeCapacity(capacityBytes: 22 * gb, freeBytes: 12 * gb, device: 14))
        var local = item("local", 5)
        local.scannedDevice = 14
        var other = item("other", 3)
        other.scannedDevice = otherDevice
        let plan = RoomMakeRoomPlan.plan(from: [local, other], target: 7 * gb, disk: disk)
        #expect(plan.pickedIDs == ["local"])
        #expect(plan.shortfall == 2 * gb)
        #expect(plan.resultLine == "2 GB short")
        let bar = try #require(plan.dotBar(hidden: false))
        #expect(Double(bar.filledTiers.count) < bar.goal)
        #expect(RoomMakeRoomPlan.plan(from: [local, other], target: 7 * gb).shortfall == 7 * gb)
    }

    @Test func aThingOnAnotherDiskIsLeftOutOfThePlan() throws {
        let disk = try #require(RoomVolumeCapacity(capacityBytes: 100 * gb, freeBytes: 10 * gb, device: 14))
        let input = [item("elsewhere", 10, scannedDevice: 12), item("here", 10)]
        let plan = RoomMakeRoomPlan.plan(from: input, target: 10 * gb, disk: disk)
        #expect(plan.pickedIDs == ["here"])
        #expect(plan.shortfall == 0)
        #expect(plan.replacingTicks(["elsewhere"]) == ["elsewhere", "here"])
    }

    @Test func amountStartsAtTheGapThenRemembersTheLastChoice() {
        #expect(RoomMakeRoomPlan.initialTarget(remembered: -1, goal: 50 * gb, freeNow: 43 * gb) == 7 * gb)
        #expect(RoomMakeRoomPlan.initialTarget(remembered: -1, goal: 50 * gb, freeNow: 51 * gb) == 20 * gb)
        #expect(RoomMakeRoomPlan.initialTarget(remembered: 11 * gb, goal: 50 * gb, freeNow: 43 * gb) == 11 * gb)
        #expect(RoomMakeRoomPlan.initialTarget(remembered: 0, goal: 50 * gb, freeNow: 43 * gb) == 0)
    }

    @Test func hideMasksSpokenAmountsAndRemovesTheDotGeometry() {
        let plan = RoomMakeRoomPlan.plan(from: [item("cache", 15)], target: 20 * gb, disk: displayedDisk)
        #expect(plan.spokenBreakdown(hide: .init(isOn: true)) == "Sizes hidden")
        #expect(plan.spokenBreakdown(hide: .off).contains("5 GB short"))
        #expect(plan.dotBar(hidden: true) == nil)
    }

    @Test func theSameDotUnitSurvivesChangesToTheTarget() throws {
        let input = [item("cache", 20), item("installer", 10, .oldInstaller)]
        let first = try #require(RoomMakeRoomPlan.plan(from: input, target: 20 * gb, disk: displayedDisk).dotBar(hidden: false))
        let next = try #require(RoomMakeRoomPlan.plan(from: input, target: 25 * gb, disk: displayedDisk).dotBar(hidden: false))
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

    @Test @MainActor func untickingAPlanEntryKeepsTheOtherTicksInCleanUp() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let writer = RoomStateWriter(store: RoomStateStore(directory: home))
        let keeps = RoomSortStore(writer: writer)
        func entry(_ name: String, _ bytes: Int64) -> CacheEntry {
            .init(id: UUID(), url: home.appendingPathComponent(name), name: name, byteCount: bytes,
                  modifiedAt: .now, eligibility: .eligible, fileCount: 1)
        }
        let first = entry("First", 4 * gb), second = entry("Second", 3 * gb), unrelated = entry("Unrelated", gb)
        func group(_ source: String, _ entries: [CacheEntry]) -> CacheGroup {
            .init(id: source, title: source, subtitle: "", symbol: "folder", category: "developer",
                  rootURL: home, consequence: "", entries: entries, issues: [])
        }
        let model = RoomViewModel(engine: CacheEngine(configuration: .init(roots: [], homeDirectory: home),
                                                      activityDirectory: home, processProvider: { [] },
                                                      trashProvider: { _ in throw CocoaError(.featureUnsupported) }),
                                  sortKeeps: keeps)
        let id = UUID()
        model.debugInstall(.init(id: id, scannedAt: .now, groups: [group("go-build", [first, second]), group("ccache", [unrelated])],
                                 protectedData: [], issues: [], volume: .init(totalBytes: 20 * gb, availableBytes: gb), cancelled: false))
        let plan = RoomMakeRoomPlan.plan(from: model.spacePlanCandidates, target: 6 * gb, scan: .init(caches: id, projects: nil))
        let review = try #require(model.makeSpacePlanCacheReview(plan))
        let row = try #require(review.rows.first { $0.entryIDs == [first.id] })
        #expect(review.entryIDs == [first.id, second.id])
        model.applySpacePlan(plan)
        model.setSelection(id: "ccache", selected: true)
        model.setSpacePlanReviewSelection(review, row: row, selected: false)
        #expect(model.selectedEntryIDs == [second.id, unrelated.id])
        model.setSpacePlanReviewSelection(review, row: row, selected: true)
        #expect(model.selectedEntryIDs == [first.id, second.id, unrelated.id])

        #if !ROOM_APP_STORE
        let kept = RoomSortItem(url: first.url, bytes: first.byteCount, changedAt: .now, fileCount: 1,
                                kind: .documents, installer: false,
                                stamp: .init(device: 1, inode: 2, modifiedAt: .init(seconds: 100),
                                             changedAt: .init(seconds: 100), isDirectory: false))
        await keeps.load()
        keeps.remember(kept, at: .now)
        model.selectRecommended()
        #expect(model.selectedEntryIDs == [second.id, unrelated.id])
        let options = RoomCleanUpModel().spacePlanCandidates(cache: model, developer: RoomDeveloperModel(),
                                                             folderTrash: nil, keeps: keeps.records, found: [])
        #expect(options.map(\.id) == ["ccache"])
        await writer.flush(deadline: .seconds(5))
        #endif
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
        insights.requestedSpacePlan = .free(20_000_000_000)
        #expect(insights.takeSpacePlanRequest(whenAvailable: false) == nil)
        #expect(insights.requestedSpacePlan == .free(20_000_000_000))
        #expect(insights.takeSpacePlanRequest(whenAvailable: true) == .free(20_000_000_000))
        #expect(insights.requestedSpacePlan == nil)
        #expect(insights.takeSpacePlanRequest(whenAvailable: true) == nil)
    }

    @Test @MainActor func menuRequestWaitsForTheCleanUpScanAndTheOverviewBoard() {
        let board = RoomScanEverything()
        board.sources = [.caches: .init(unavailable: { nil }, start: {}, stop: {}, read: { _ in .init(finished: true) })]
        RoomScanEverything.debugInjected = board
        defer { board.dismiss(); RoomScanEverything.debugInjected = nil }
        let insights = RoomInsightsModel()
        func window(_ model: RoomViewModel) -> RoomRootView {
            #if ROOM_APP_STORE
            RoomRootView(model: model, insights: insights, memoryActions: MemoryActionsModel(),
                         rooms: RoomRoomsModel(), navigation: RoomWindowNavigation())
            #else
            RoomRootView(model: model, insights: insights, memoryActions: MemoryActionsModel(),
                         rooms: RoomRoomsModel(), navigation: RoomWindowNavigation(), agentWork: AgentWorkModel())
            #endif
        }
        insights.requestedSpacePlan = .standard
        let busy = RoomViewModel()
        busy.debugScanning(done: 1, total: 2)
        #expect(!window(busy).canPresentSpacePlan)
        let idle = window(RoomViewModel())
        board.start()
        #expect(board.isPresented && !board.isRunning)
        #expect(insights.takeSpacePlanRequest(whenAvailable: idle.canPresentSpacePlan) == nil)
        #expect(insights.requestedSpacePlan == .standard)
        board.dismiss()
        #expect(insights.takeSpacePlanRequest(whenAvailable: idle.canPresentSpacePlan) == .standard)
    }

    #if !ROOM_APP_STORE
    @Test(arguments: [false, true]) @MainActor
    func ordinaryReviewMovesOnlyNamedEntriesAndRefusesAReplacementScan(_ replacesScan: Bool) async throws {
        let home = URL(fileURLWithPath: "/private/tmp", isDirectory: true).appendingPathComponent(UUID().uuidString, isDirectory: true)
        let trash = home.appendingPathComponent("Sample Trash", isDirectory: true)
        let urls = [home.appendingPathComponent("First", isDirectory: true), home.appendingPathComponent("Second", isDirectory: true)]
        for folder in urls + [trash] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        defer { try? FileManager.default.removeItem(at: home) }
        for folder in urls { try Data(repeating: 1, count: 8192).write(to: folder.appendingPathComponent("entry")) }
        let roots = zip(["go-build", "ccache"], urls).map { id, url in
            CacheRoot(id: id, title: url.lastPathComponent, subtitle: "", symbol: "folder", category: "developer",
                      url: url, consequence: "", minimumAge: 0, scope: .folderItself)
        }
        let engine = CacheEngine(configuration: .init(roots: roots, homeDirectory: home),
                                 activityDirectory: home.appendingPathComponent("Receipts"), processProvider: { [] },
                                 fixtureTrashDirectory: trash, trashProvider: { original in
            let destination = trash.appendingPathComponent(original.lastPathComponent)
            try FileManager.default.moveItem(at: original, to: destination)
            return destination
        })
        let suite = roomTestSuite(UUID().uuidString)
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = RoomViewModel(engine: engine, cachesCheckStore: RoomCachesCheckStore(defaults: defaults))
        let report = await engine.scan()
        model.debugInstall(report)
        model.setSelection(id: "ccache", selected: false)
        let snapshot = try #require(model.cacheReviewSnapshot)
        let named = RoomCleanupReview(rows: snapshot.rows, selected: snapshot.selected, store: false)
        let sheet = RoomCleanupReviewSheet(model: model, cacheSnapshot: snapshot)
        try #require(named.selectedEntryIDs.count == 1)

        if replacesScan {
            model.debugInstall(.init(id: UUID(), scannedAt: .now, groups: report.groups,
                                     protectedData: report.protectedData, issues: report.issues,
                                     volume: report.volume, cancelled: false))
            try #require(named.selectedEntryIDs.isSubset(of: model.selectedEntryIDs))
            #expect(await sheet.moveCaches(named) == nil)
            #expect(urls.allSatisfy { FileManager.default.fileExists(atPath: $0.path) })
            return
        }
        model.setSelection(id: "ccache", selected: true)
        let receipt = try #require(await sheet.moveCaches(named))
        #expect(Set(receipt.items.filter { $0.status == .trashed }.map(\.id)) == named.selectedEntryIDs)
        #expect(FileManager.default.fileExists(atPath: urls[1].path))
    }

    @Test(arguments: [false, true]) @MainActor
    func mixedReviewRechecksFolderOwnersAfterTheCacheMove(_ ownerOpens: Bool) async throws {
        let home = URL(fileURLWithPath: "/private/tmp", isDirectory: true).appendingPathComponent(UUID().uuidString, isDirectory: true)
        let cache = home.appendingPathComponent("Cache", isDirectory: true)
        let found = home.appendingPathComponent("com.example.app", isDirectory: true)
        let trash = home.appendingPathComponent("Sample Trash", isDirectory: true)
        for folder in [cache, found, trash] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        defer { try? FileManager.default.removeItem(at: home) }
        try Data(repeating: 1, count: 8192).write(to: cache.appendingPathComponent("entry"))
        let root = CacheRoot(id: "go-build", title: "Cache", subtitle: "", symbol: "folder", category: "developer",
                             url: cache, consequence: "", minimumAge: 0, scope: .folderItself)
        let ownerIsOpen = Mutex(false)
        let engine = CacheEngine(configuration: .init(roots: [root], homeDirectory: home),
                                 activityDirectory: home.appendingPathComponent("Cache Receipts"), processProvider: { [] },
                                 fixtureTrashDirectory: trash, trashProvider: { original in
            ownerIsOpen.withLock { $0 = ownerOpens }
            let destination = trash.appendingPathComponent("Cache")
            try FileManager.default.moveItem(at: original, to: destination)
            return destination
        })
        let suite = roomTestSuite(UUID().uuidString)
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = RoomViewModel(engine: engine, cachesCheckStore: RoomCachesCheckStore(defaults: defaults))
        model.debugInstall(await engine.scan())
        let ids = model.selectedEntryIDs
        try #require(ids.count == 1)
        let folders = RoomFolderTrashModel(home: home, directory: home.appendingPathComponent("Folder Receipts"), trash: { original in
            let destination = trash.appendingPathComponent(original.lastPathComponent)
            try FileManager.default.moveItem(at: original, to: destination)
            return destination
        })
        let review = try #require(folders.review([(found, found.lastPathComponent, gb, .live(found))]))
        let rows: [RoomReviewedCaches.Row] = model.cleanupCandidates(matching: ids).values.map {
            .init(id: $0.name, name: $0.name, url: $0.url, bytes: $0.bytes, candidates: [$0])
        }
        try #require(rows.count == 1)
        let sheet = RoomFolderReviewSheet(review: review, model: folders, caches: RoomReviewedCaches(rows: rows) { selected in
            #expect(selected == ids)
            return await model.cleanSelected(reviewedIDs: selected, showsAlert: false)
        }, stillAllowed: { requests in
            #expect(requests.map(\.url) == [found])
            let item = RoomLeftItem(url: found, place: .appCaches, name: found.lastPathComponent, bytes: gb,
                                    files: 2, modifiedAt: .now, reason: nil)
            let running: [RoomRunningApp] = ownerIsOpen.withLock { $0 }
                ? [.init(bundleID: "com.example.app", name: "Example")] : []
            let groups = RoomFoundList.make(items: [item],
                words: { _ in .init(owner: "Example", kind: .cache, regenerates: .yes, certainty: .likely) },
                subject: { _ in .init(name: item.name, path: item.url.path, place: .appCaches, bytes: gb, files: 2) },
                protected: [], running: running, canMove: true)
            return RoomFoundList.stillTickable([found], in: groups)
        }) { _, _ in }
        try #require(await sheet.stillAllowed(review.requests))
        let outcome = try #require(await sheet.moveReviewedItems(cautions: [[]]))
        #expect(outcome.caches?.trashedCount == 1)
        #expect(outcome.isComplete(cacheIDs: ids, folderCount: 1) == !ownerOpens)
        #expect(outcome.foldersChanged == ownerOpens)
        #expect(outcome.folderStayed(at: 0) == ownerOpens)
        #expect(FileManager.default.fileExists(atPath: found.path) == ownerOpens)
    }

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
        let review = try #require(trash.review([(folder, "Folder", gb, .live(folder))]))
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
        let folders = try #require(trash.review([(folder, "Sample", gb, .live(folder))]))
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
            item("build", 9, .oldBuild, tickable: RoomFolderTrashModel.isAvailable)], target: 20 * gb, disk: displayedDisk)
        #if ROOM_APP_STORE
        #expect(plan.pickedIDs == ["approved cache"])
        #expect(plan.shortfall == 17 * gb)
        #else
        #expect(plan.pickedIDs == ["approved cache", "installer", "build"])
        #expect(plan.shortfall == 0)
        #endif
    }
}

@MainActor
struct RoomCloudHandoffTests {
    private let file = CloudDownloadFinder.File(url: URL(fileURLWithPath: "/Samples/video.mov"), bytes: 72_000_000)

    @Test func revealsOnlyTheCheckedURLAndOnlyOnce() async {
        var shown: [URL] = []
        let expected = file
        let outcome = await RoomCloudHandoff.open(file, allowed: { true }, check: { $0 == expected },
                                                reveal: { shown.append($0) })
        #expect(outcome == .shown)
        #expect(shown == [file.url])
    }

    @Test func aChangedDownloadDoesNotOpenFinder() async {
        let outcome = await RoomCloudHandoff.open(file, allowed: { true }, check: { _ in false },
                                                 reveal: { _ in Issue.record("Stale file was revealed") })
        #expect(outcome == .changed)
    }

    @Test func hidePreventsEvenTheLookup() async {
        let outcome = await RoomCloudHandoff.open(file, allowed: { false }, check: { _ in
            Issue.record("Hidden file was checked")
            return true
        }, reveal: { _ in Issue.record("Hidden file was revealed") })
        #expect(outcome == .cancelled)
    }

    @Test func hideDuringTheCheckCancelsTheHandoff() async {
        @MainActor final class Privacy { var hidden = false }
        let privacy = Privacy()
        let outcome = await RoomCloudHandoff.open(file, allowed: { !privacy.hidden }, check: { _ in
            await MainActor.run { privacy.hidden = true }
            return true
        }, reveal: { _ in Issue.record("File was revealed after hiding") })
        #expect(outcome == .cancelled)
    }

    @Test func closingDuringTheCheckCancelsTheHandoff() async {
        let request = Task {
            await RoomCloudHandoff.open(file, allowed: { true }, check: { _ in
                withUnsafeCurrentTask { $0?.cancel() }
                return true
            }, reveal: { _ in Issue.record("Closed panel revealed a file") })
        }
        #expect(await request.value == .cancelled)
    }
}
