import Foundation
import Testing
@testable import RoomApp
@testable import RoomCore

struct RoomPlanningRegressionTests {
    let gb: Int64 = 1_000_000_000

    func disk(_ free: Int64 = 8, volume: String = "sample", device: UInt64 = 14) throws -> RoomVolumeCapacity {
        try #require(RoomVolumeCapacity(capacityBytes: 512 * gb, freeBytes: free * gb, volumeID: volume, device: device))
    }

    private func installer(_ size: Int64) -> RoomMakeRoomPlan.Candidate {
        .init(id: "tools", bytes: size * gb, kind: .oldInstaller, scannedDevice: 14)
    }

    @Test @MainActor func tallReviewsKeepBothButtonsInsideTheWindow() {
        #expect(RoomSheetPlacement().top(available: 760, card: 300) == RoomTokens.Screen2.sheetTop)
        for height: CGFloat in [620, 702, 720, 760] {
            for card: CGFloat in [400, 570, height - 2 * RoomTokens.Space.group] {
                let top = RoomSheetPlacement().top(available: height, card: card)
                #expect(top >= RoomTokens.Space.group)
                #expect(top + card <= height - RoomTokens.Space.group)
            }
        }
    }

    @Test func typingAnAmountRespectsTheRulerRangeAndTheLocalDecimalSeparator() {
        #expect(RoomGoalRulerBridge.typedAmount(" 20 ") == 20 * gb)
        #expect(RoomGoalRulerBridge.typedAmount("12,5", separator: ",") == 12_500_000_000)
        #expect(RoomGoalRulerBridge.typedAmount("0.125", separator: ".") == 125_000_000)
        #expect(RoomGoalRulerBridge.typedAmount("200") == 200 * gb)
        for invalid in ["-5", "1e2", "200.1", "5.3.1", "1,850", "", "nan", "0.0000000001"] {
            #expect(RoomGoalRulerBridge.typedAmount(invalid, separator: ".") == nil)
        }
    }

    @Test func aLargeOneTimeTargetStaysEditableWithoutChangingTheMenuGoal() {
        let limit = RoomGoalRulerBridge.amountLimit(capacityBytes: 510 * gb, requested: 450 * gb)
        #expect(limit == 510)
        #expect(RoomGoalRulerBridge.amountLimit(capacityBytes: 80 * gb, requested: 60 * gb) == 200)
        #expect(RoomGoalRulerBridge.amountLimit(capacityBytes: 80 * gb, requested: 750 * gb) == 750)
        #expect(RoomGoalRulerBridge.amountLimit(capacityBytes: .max, requested: .max) == 100_000)
        let large: Int64 = 450 * gb + 500_000_000
        #expect(RoomGoalRulerBridge.typedAmount("450.5 GB", separator: ".", maximum: 510 * gb) == large)
        #expect(RoomGoalRulerBridge.typedAmount("999 GB", maximum: 510 * gb) == nil)
        #expect(RoomGoalRulerBridge.stepAmount(large, key: .left, maximum: 510 * gb) == large - gb)
        #expect(RoomGoalRulerBridge.stepAmount(large, key: .end, maximum: 510 * gb) == 510 * gb)
        #expect(RoomGoalRulerBridge.amountBytes(450.1, limit: limit) == 450 * gb)
        #expect(RoomGoalRuler.restingGB(currentGB: 430, releaseVelocityPtPerMS: 0, capacityGB: 510, amountLimit: limit) == 430)
        #expect(RoomGoalRulerBridge.storedBytes(restingGB: 450, capacityGB: 510) == 200 * gb)
        #expect(RoomMakeRoomPlan.initialTarget(remembered: large, goal: nil, freeNow: nil) == large)
    }

    @Test func largeOneTimeAmountsRoundTripThroughTheEditor() {
        let english = Locale(identifier: "en_AU")
        let german = Locale(identifier: "de_DE")
        let bytes = 1_001 * gb + 125_000_000
        let maximum = 2_000 * gb
        #expect(RoomFormat.planAmount(bytes, locale: english) == "1.001125 TB")
        #expect(RoomFormat.planAmount(bytes, locale: german) == "1,001125 TB")
        #expect(RoomGoalRulerBridge.typedAmount("1.001125 TB", separator: ".", maximum: maximum) == bytes)
        #expect(RoomGoalRulerBridge.typedAmount("1,001125 tb", separator: ",", maximum: maximum) == bytes)
        #expect(RoomGoalRulerBridge.typedAmount("0.125 TB", separator: ".") == 125 * gb)
        #expect(RoomGoalRulerBridge.typedAmount("2.001 TB", separator: ".", maximum: maximum) == nil)
        #expect(RoomGoalRulerBridge.typedAmount("2 TB", maximum: maximum) == maximum)
        #expect(RoomGoalRulerBridge.typedAmount("2 TiB", maximum: maximum) == nil)
        #expect(RoomFormat.planFree(bytes + 999_999) == RoomFormat.planAmount(bytes))
        #expect(RoomFormat.planAmount(1_001 * gb, locale: english) == "1.001 TB")
    }

    @Test func anImpossibleTargetUsesTheRightLimitForEachMode() throws {
        let current = try #require(RoomVolumeCapacity(capacityBytes: 300 * gb, freeBytes: 60 * gb))
        #expect(!RoomMakeRoomPlan.plan(from: [], target: 300 * gb, disk: current, mode: .freeSpace).exceedsCapacity)
        #expect(RoomMakeRoomPlan.plan(from: [], target: 301 * gb, disk: current, mode: .freeSpace).exceedsCapacity)
        #expect(!RoomMakeRoomPlan.plan(from: [], target: 240 * gb, disk: current, mode: .additional).exceedsCapacity)
        #expect(RoomMakeRoomPlan.plan(from: [], target: 241 * gb, disk: current, mode: .additional).exceedsCapacity)
    }

    @Test func pastedFinderSizesRespectUnitsAndTheMaximum() {
        #expect(RoomGoalRulerBridge.typedAmount(" 23.5\u{a0}GB ", separator: ".") == 23_500_000_000)
        #expect(RoomGoalRulerBridge.typedAmount("512 MB") == 512_000_000)
        #expect(RoomGoalRulerBridge.typedAmount("1,25 mb", separator: ",") == 1_250_000)
        #expect(RoomGoalRulerBridge.typedAmount("200000MB") == 200 * gb)
        for invalid in ["201 GB", "1 GiB", "5 g b", "200001 MB", "0.0000001 MB", "MB", "4 GB free", "2 GB MB"] {
            #expect(RoomGoalRulerBridge.typedAmount(invalid, separator: ".") == nil)
        }
    }

    @Test func targetAndDotsStopAtThePhysicalCapacityOfTheDisk() throws {
        let small = try #require(RoomVolumeCapacity(capacityBytes: 22 * gb, freeBytes: 19 * gb,
                                                   volumeID: "sample", device: 14))
        for mode in [RoomSpacePlanMode.freeSpace, .additional] {
            let plan = RoomMakeRoomPlan.plan(from: [installer(5)], target: (mode == .freeSpace ? 23 : 4) * gb,
                                             disk: small, mode: mode)
            #expect(plan.total == 5 * gb)
            #expect(plan.shortfall == gb)
            #expect(plan.freeAfter == 22 * gb)
            #expect(plan.resultLine == "1 GB short")
            let bar = try #require(plan.dotBar(hidden: false))
            #expect(Double(bar.filledTiers.count) < bar.goal)
            let goal = try #require(plan.reviewGoal)
            let measured = RoomReviewReclaim([.init(allocated: 5 * gb, comesBackNow: 5 * gb, complete: true)],
                                              snapshots: 0, scannedBytes: 5 * gb, onDisk: true)
            #expect(goal.status(disk: small, reclaim: measured) == .short(plan.shortfall))
        }
    }

    @Test func aFractionalFreeSpaceReadingDoesNotContradictThePlan() throws {
        let disk = try #require(RoomVolumeCapacity(capacityBytes: 200 * gb, freeBytes: 8_750_000_000,
                                                  volumeID: "sample", device: 14))
        let plan = RoomMakeRoomPlan.plan(from: [installer(12)], target: 20_500_000_000, disk: disk, mode: .freeSpace)
        let now = RoomFormat.planAmount(8_750_000_000)
        let after = RoomFormat.planAmount(20_750_000_000)
        #expect(plan.spaceLine == "\(now) free now. Up to \(after) once you empty Trash")
        let reached = try #require(RoomSpacePlanGoal(disk: disk, mode: .freeSpace, requestedBytes: 8_500_000_000,
                                                     keepDependencies: false))
        #expect(reached.progress(on: disk) == "\(now) free now. Target reached.")
    }

    @Test func oneCandidateCannotClaimTheSameSpaceTwice() throws {
        for paths in [["/tmp/demo", "/private/tmp/demo/build"], ["/tmp/demo", "/tmp/DEMO"]] {
            var group = installer(12)
            group.paths = paths
            let plan = RoomMakeRoomPlan.plan(from: [group], target: 12 * gb, disk: try disk())
            #expect(plan.pickedIDs.isEmpty)
            #expect(plan.shortfall == 12 * gb)
        }
    }

    @Test func changingAMixedPlanKeepsEachWarningAndNameWithItsOriginalRequest() throws {
        let urls = ["First", "Second", "Third"].map { URL(fileURLWithPath: "/tmp/\($0)") }
        let requests = urls.enumerated().map { index, url in
            FolderTrashRequest(url: url, bytes: gb, device: 14, inode: UInt64(index + 1))
        }
        let review = RoomFolderTrashModel.Review(requests: requests, names: urls.map(\.lastPathComponent), origin: "cleanup")
        let choices = RoomReviewItems(review, caches: [], omitting: [.folder(0), .folder(2)])
        #expect(choices.folders.names == ["Second"])
        #expect(choices.folders.requests == [requests[1]])
        #expect(choices.folders.origin == review.origin)
        #expect(choices.bytes == gb)
        #expect(choices.cautions(from: [[.hidden], [.secrets], []]) == [[.secrets]])
        #expect(choices.cautions(from: [[.hidden]]) == nil)
        #expect(choices.cautions(from: nil) == nil)
        let none = RoomReviewItems(review, caches: [], omitting: [.folder(0), .folder(1), .folder(2)])
        #expect(none.isEmpty && none.bytes == 0)
        #expect(none.cautions(from: [[.hidden], [.secrets], []]) == [])
    }

    #if !ROOM_APP_STORE
    @Test @MainActor func aPartialProjectDoesNotRetickAnOmittedBuildFolderInCleanUp() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let cache = RoomViewModel(engine: CacheEngine(configuration: .init(roots: [], homeDirectory: home),
                                                      activityDirectory: home.appendingPathComponent("Receipts")))
        let project = home.appendingPathComponent("Project", isDirectory: true)
        let builds = ["node_modules", ".next"].map { name in
            DeveloperBuildFolder(url: project.appendingPathComponent(name, isDirectory: true), name: name,
                                 kind: .node, bytes: gb, partial: false, sharesFiles: false)
        }
        let developer = RoomDeveloperModel(home: home)
        let projects = DeveloperProjectScan(projects: [.init(url: project, kinds: [.node], buildFolders: builds,
            lastChanged: Date().addingTimeInterval(-60 * 86_400))], partial: false)
        developer.debugInstall(projects: projects)
        let requests = builds.enumerated().map { index, folder in
            FolderTrashRequest(url: folder.url, bytes: gb, device: 14, inode: UInt64(index + 1), project: project)
        }
        let scan = RoomSpacePlanScan(caches: UUID(), projects: projects.scannedAt)
        cache.debugInstall(.init(id: scan.caches, scannedAt: Date(), groups: [], protectedData: [], issues: [],
                                 volume: .init(totalBytes: 10 * gb, availableBytes: gb), cancelled: false))
        try #require(cache.canEditSelection)
        let folders = RoomFolderTrashModel.Review(requests: requests, names: builds.map(\.name), origin: "cleanup")
        let plan = RoomPlannedFolderReview(folders: folders, caches: nil, scan: scan, currentScan: { scan })
        #expect(developer.buildSelection == [project.path])
        plan.update(.folder(1), omitting: [.folder(1)], cache: cache, developer: developer)
        #expect(developer.buildSelection.isEmpty)
        plan.update(.folder(0), omitting: [.folder(0), .folder(1)], cache: cache, developer: developer)
        plan.update(.folder(1), omitting: [.folder(0)], cache: cache, developer: developer)
        #expect(developer.buildSelection.isEmpty)
        plan.update(.folder(0), omitting: [], cache: cache, developer: developer)
        #expect(developer.buildSelection == [project.path])
        let stale = RoomPlannedFolderReview(folders: folders, caches: nil, scan: scan, currentScan: { nil })
        stale.update(.folder(0), omitting: [.folder(0)], cache: cache, developer: developer)
        #expect(developer.buildSelection == [project.path])
    }

    @Test(arguments: [0, 1, 2, 3]) @MainActor
    func onlyRowsLeftCheckedInAMixedPlanMove(_ mask: Int) async throws {
        let files = FileManager.default
        let home = URL(fileURLWithPath: "/private/tmp", isDirectory: true).appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? files.removeItem(at: home) }
        let cache = home.appendingPathComponent("Cache", isDirectory: true)
        let first = home.appendingPathComponent("First", isDirectory: true)
        let second = home.appendingPathComponent("Second", isDirectory: true)
        let trash = home.appendingPathComponent("Fixture Trash", isDirectory: true)
        for folder in [cache, first, second, trash] { try files.createDirectory(at: folder, withIntermediateDirectories: true) }
        let keep = cache.appendingPathComponent("Keep", isDirectory: true)
        let change = cache.appendingPathComponent("Change", isDirectory: true)
        let roots = try zip(["go-build", "ccache"], [keep, change]).map { id, url in
            try files.createDirectory(at: url, withIntermediateDirectories: true)
            try Data(repeating: 9, count: 8192).write(to: url.appendingPathComponent("entry"))
            return CacheRoot(id: id, title: url.lastPathComponent, subtitle: "", symbol: "folder", category: "developer",
                             url: url, consequence: "", minimumAge: 0, scope: .folderItself)
        }
        let engine = CacheEngine(configuration: .init(roots: roots, homeDirectory: home),
                                 activityDirectory: home.appendingPathComponent("Cache Receipts"), processProvider: { [] },
                                 fixtureTrashDirectory: trash, trashProvider: { original in
            let destination = trash.appendingPathComponent(original.lastPathComponent)
            try FileManager.default.moveItem(at: original, to: destination)
            return destination
        })
        let suite = roomTestSuite(UUID().uuidString)
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = RoomViewModel(engine: engine, cachesCheckStore: RoomCachesCheckStore(defaults: defaults))
        model.debugInstall(await engine.scan())
        let rows: [RoomReviewedCaches.Row] = model.cleanupCandidates(matching: model.selectedEntryIDs).values.map {
            .init(id: $0.url.lastPathComponent, name: $0.name, url: $0.url, bytes: $0.bytes, candidates: [$0])
        }
        try #require(Set(rows.map(\.id)) == ["Keep", "Change"])
        let folders = RoomFolderTrashModel(home: home, directory: home.appendingPathComponent("Folder Receipts")) { original in
            let destination = trash.appendingPathComponent(original.lastPathComponent)
            try FileManager.default.moveItem(at: original, to: destination)
            return destination
        }
        let review = try #require(folders.review([(first, "First", gb, .live(first)), (second, "Second", gb, .live(second))]))
        let goal = try #require(RoomSpacePlanGoal(disk: disk(), mode: .freeSpace, requestedBytes: 11 * gb, keepDependencies: false))
        let sheet = RoomFolderReviewSheet(review: review, model: folders, caches: .init(rows: rows) { ids in
            await model.cleanSelected(reviewedIDs: ids, showsAlert: false)
        }, planGoal: goal) { _, _ in }
        let moveFolder = mask & 1 != 0, moveCache = mask & 2 != 0
        var omitted: Set<RoomReviewReclaim.RowID> = [.folder(0), .cache("Keep")]
        if !moveFolder { omitted.insert(.folder(1)) }
        if !moveCache { omitted.insert(.cache("Change")) }
        if mask == 3 {
            var stale = rows
            let index = try #require(stale.firstIndex { $0.id == "Change" })
            stale[index].expectedIDs = [UUID()]
            let changed = RoomFolderReviewSheet(review: review, model: folders, caches: .init(rows: stale) { _ in
                Issue.record("A mismatched cache must stop the move")
                return nil
            }, planGoal: goal) { _, _ in }
            #expect(await changed.moveReviewedItems(cautions: [[.hidden], []], omitting: omitted) == nil)
            #expect(files.fileExists(atPath: second.path) && files.fileExists(atPath: change.path))
        }
        let result = await sheet.moveReviewedItems(cautions: [[.hidden], []], omitting: omitted)
        #expect((result == nil) == (mask == 0))
        #expect((result?.folders?.movedCount ?? 0) == (moveFolder ? 1 : 0))
        #expect((result?.caches?.trashedCount ?? 0) == (moveCache ? 1 : 0))
        #expect(files.fileExists(atPath: first.path) && files.fileExists(atPath: keep.path))
        #expect(files.fileExists(atPath: second.path) != moveFolder)
        #expect(files.fileExists(atPath: change.path) != moveCache)
    }
    #endif

    @Test func preparedChoicesFollowFreeSpaceButStayWithTheirOriginalDisk() async throws {
        let initial = try disk()
        let scan = RoomSpacePlanScan(caches: UUID(), projects: nil, volumeID: "sample", device: 14)
        let download = RoomMakeRoomPlan.Candidate(id: "download", bytes: gb * 4,
            kind: .cache(.init(loss: .downloadsAgain, proof: .rule)), paths: ["/tmp/lib"], scannedDevice: 14)
        var external = installer(90)
        external.scannedDevice = 7
        let inputs = [installer(12), download, external]
        let prepared = await RoomMakeRoomPlan.prepare(from: inputs, disk: initial)
        #expect(prepared.hasDependencies)
        func plan(_ volume: RoomVolumeCapacity?, keep: Bool = false) -> RoomMakeRoomPlan? {
            prepared.plan(target: 20 * gb, disk: volume, scan: scan, keepDependencies: keep, mode: .freeSpace)
        }
        #expect(plan(initial)?.pickedIDs == ["tools"])
        #expect(plan(try disk(16))?.pickedIDs == ["download"])
        #expect(plan(try disk(16), keep: true)?.pickedIDs == ["tools"])
        #expect(plan(try disk(20))?.alreadyEnough == true)
        #expect(plan(try disk(1), keep: true)?.shortfall == 7 * gb)
        #expect(plan(try disk(device: 41)) == nil)
        #expect(plan(try disk(volume: "new")) == nil)
        #expect(plan(nil) == nil)
        let previous = try #require(plan(initial))
        let current = await RoomMakeRoomPlan.prepare(from: [download], disk: initial)
        #expect(previous.revalidated(against: current, disk: initial) == nil)
        #expect(previous.revalidated(against: prepared, disk: initial) == previous)
    }

    @Test @MainActor func aFreeSpaceTargetCanFinishBeforeTheFirstScan() throws {
        let enough = RoomMakeRoomPlan.plan(from: [], target: 20 * gb, disk: try disk(26), mode: .freeSpace)
        let short = RoomMakeRoomPlan.plan(from: [], target: 20 * gb, disk: try disk(), mode: .freeSpace)
        let extra = RoomMakeRoomPlan.plan(from: [], target: 20 * gb, disk: try disk(26))
        for needsAccess in [true, false] {
            let status = RoomMakeRoomSheet.Status.needsScan(chooseFolder: needsAccess)
            #expect(status.action(for: enough) == .done)
            #expect(status.action(for: enough, masked: true) == .scan(chooseFolder: needsAccess))
            #expect(status.action(for: short) == .scan(chooseFolder: needsAccess))
            #expect(status.action(for: extra) == .scan(chooseFolder: needsAccess))
        }
        let ready = RoomMakeRoomSheet.Status.ready
        #expect(ready.action(for: enough, changed: true) == .refresh)
        #expect(ready.action(for: enough, checking: true) == .checking)
        #expect(ready.action(for: enough) == .done)
        #expect(ready.action(for: short) == .review)
        #expect(RoomMakeRoomSheet.Status.scanning.action(for: enough) == .waiting)
    }

    @Test func aFractionalTargetRetainsTheGapInThePlanAndReview() throws {
        let requested = try #require(RoomGoalRulerBridge.typedAmount("23.5", separator: "."))
        let plan = RoomMakeRoomPlan.plan(from: [installer(14)], target: requested, disk: try disk(), mode: .freeSpace)
        let goal = try #require(plan.reviewGoal)
        let measured = RoomReviewReclaim([.init(allocated: 14 * gb, comesBackNow: 14 * gb, complete: true)],
            snapshots: 0, scannedBytes: 14 * gb, onDisk: true)
        #expect(plan.shortfall == 1_500_000_000)
        #expect(plan.resultLine == RoomFormat.gb(plan.shortfall, hero: true) + " short")
        #expect(goal.status(disk: try disk(), reclaim: measured)?.text == plan.resultLine)
        #expect(RoomFormat.planAmount(goal.freeTarget, locale: Locale(identifier: "de_DE")) == "23,5 GB")
        #expect(RoomFormat.planAmount(125_125_000_000, locale: Locale(identifier: "en_AU")) == "125.125 GB")
        #expect(RoomFormat.planAmount(20 * gb) == "20 GB")
        #expect(RoomFormat.planAmount(125_000_000) == "125 MB")
    }

    @Test func targetIsFreeSpaceOrAdditionalSpaceAndNeverCountsTrashAsFree() throws {
        let disk = try disk()
        let free = RoomMakeRoomPlan.plan(from: [installer(12)], target: 20 * gb, disk: disk, mode: .freeSpace)
        #expect(free.target == 12 * gb)
        #expect(free.shortfall == 0)
        #expect(free.freeAfter == 20 * gb)
        #expect(free.requestedBytes == 20 * gb)
        #expect(free.reviewGoal?.freeTarget == 20 * gb)
        let more = RoomMakeRoomPlan.plan(from: [installer(12)], target: 20 * gb, disk: disk)
        #expect(more.target == 20 * gb)
        #expect(more.shortfall == 8 * gb)
        #expect(more.reviewGoal?.freeTarget == 28 * gb)
        let enough = RoomMakeRoomPlan.plan(from: [installer(12)], target: 7 * gb, disk: disk, mode: .freeSpace)
        #expect(enough.pickedIDs.isEmpty && enough.total == 0)
        #expect(enough.resultLine == "Already enough space")
        #expect(RoomMakeRoomPlan.plan(from: [installer(12)], target: 20 * gb, mode: .freeSpace).pickedIDs.isEmpty)
        #expect(RoomMakeRoomPlan.plan(from: [], target: .max, disk: disk).reviewGoal?.freeTarget == .max)
    }

    @Test func targetFollowsMeasuredReclaimAndRefusesStaleDisks() throws {
        let original = try disk()
        let plan = RoomMakeRoomPlan.plan(from: [installer(12)], target: 20 * gb, disk: original, mode: .freeSpace)
        let goal = try #require(plan.reviewGoal)
        let shared = RoomReviewReclaim([.init(allocated: 12 * gb, comesBackNow: 3 * gb, complete: true)],
                                       snapshots: 0, scannedBytes: 12 * gb, onDisk: true)
        #expect(goal.status(disk: original, reclaim: shared) == .short(9 * gb))
        #expect(goal.status(disk: try disk(10), reclaim: shared) == .short(7 * gb))
        #expect(goal.status(disk: try disk(18), reclaim: shared) == .projected)
        #expect(goal.status(disk: try disk(20), reclaim: shared) == .reached)
        #expect(goal.status(disk: try disk(volume: "other"), reclaim: shared) == nil)
        #expect(goal.status(disk: try disk(device: 15), reclaim: shared) == nil)
        #expect(goal.status(disk: nil, reclaim: shared) == nil)
        #expect(goal.status(disk: original, reclaim: .empty) == .unknown)
        #expect(goal.status(disk: original, reclaim: .empty, hasSelection: false) == .short(12 * gb))
        let uncertain = RoomReviewReclaim([nil], snapshots: 0, scannedBytes: 12 * gb, onDisk: true)
        #expect(goal.status(disk: original, reclaim: uncertain) == .unknown)
        let snapshots = RoomReviewReclaim([.init(allocated: 12 * gb, comesBackNow: 3 * gb, complete: true)],
                                          snapshots: 1, scannedBytes: 12 * gb, onDisk: true)
        #expect(goal.status(disk: original, reclaim: snapshots) == .unknown)
        #expect(plan.revalidated(from: [installer(12)], disk: try disk(9))?.target == 11 * gb)
        #expect(plan.revalidated(from: [installer(12)], disk: try disk(20)) == nil)
        #expect(plan.revalidated(from: [installer(12)], disk: try disk(volume: "other")) == nil)
    }

    @Test func receiptNeedsSameFolderAndAnAfterCleanupBaselineToClaimRegrowth() throws {
        let now = Date(timeIntervalSinceReferenceDate: 700_000_000)
        let home = URL(fileURLWithPath: "/Users/example", isDirectory: true)
        let item = RoomActivityItem(name: "Builds", path: "/Users/example/Builds", message: "",
                                    isRestored: false, canRestore: true, bytes: 12 * gb, device: 14)
        func receipt(_ seconds: TimeInterval, restored: Bool = false) -> RoomActivity {
            .init(id: UUID(), date: now.addingTimeInterval(seconds), bytes: 12 * gb, itemCount: 1,
                  restoredCount: restored ? 1 : 0, errorCount: 0, canRestore: true, title: "Builds", details: [item])
        }
        func growth(_ path: String) -> RoomOverviewHistoryGrowth {
            .init(name: path, bytes: gb, measuredAt: now.addingTimeInterval(60), path: path, comparedFrom: now)
        }
        let unrelated = growth("Downloads")
        let builds = growth("Builds")
        let rows = [unrelated, growth("Builds2"), growth("Pictures"), builds]
        let index = RoomReceiptGrowth(usage: rows, home: home)
        let across = index.details(for: receipt(30), device: 14)
        #expect(across?.title == "Folder changes")
        #expect(across?.changes == Array(rows.prefix(3)))
        let after = index.details(for: receipt(-60), device: 14)
        #expect(after?.title == "What grew back?")
        #expect(after?.changes == [builds])
        #expect(RoomReceiptGrowth(usage: [unrelated], home: home).details(for: receipt(-60), device: 14) == nil)
        #expect(index.details(for: receipt(-60, restored: true), device: 14) == nil)
        #expect(index.details(for: receipt(61), device: 14) == nil)
        #expect(index.details(for: receipt(30), device: 3) == nil)
        let goal = try #require(RoomSpacePlanGoal(disk: try disk(), mode: .freeSpace, requestedBytes: 20 * gb, keepDependencies: true))
        let record = receipt(-60)
        let progress = RoomSpacePlanProgress(goal: goal, receipts: [record.id])
        #expect(progress.line(in: [record], disk: try disk())?.contains("12 GB still needed") == true)
        #expect(progress.line(in: [record], disk: try disk(20))?.contains("Target reached") == true)
        #expect(progress.line(in: [record], disk: try disk(device: 22)) == nil)
        #expect(progress.line(in: [], disk: try disk()) == nil)
        let restored = receipt(-60, restored: true)
        #expect(RoomSpacePlanProgress(goal: goal, receipts: [restored.id]).line(in: [restored], disk: try disk()) == nil)
    }
}
