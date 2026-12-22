import Darwin
import Foundation
@testable import RoomCore
import Synchronization
import Testing
@testable import RoomApp

/// The real scanner over a made-up home, saved and read back by the real store.
@Suite("Home comparison", .serialized) @MainActor
struct RoomHomeComparisonTests {
    @Test func aNormalHomeShowsWhatGrew() async throws {
        let home = try MadeUpHome()
        defer { home.remove() }
        let store = RoomTreeStore(state: RoomStateStore(directory: home.state))
        await home.record(await home.scan(), in: store)
        try home.write("Library/Developer/build/more.o", bytes: 3_000_000)
        try await aSecondLater()
        await home.record(await home.scan(), in: store)
        await store.flush()

        let reopened = RoomTreeStore(state: RoomStateStore(directory: home.state))
        let pair = try #require(await reopened.homeEntry())
        #expect(RoomCompare.isAvailable(current: pair.current, previous: pair.previous))
        let rows = RoomOverviewHistoryGrowth.largest(pair.previous, pair.current,
                                                     volume: pair.current.volumeUUID, now: Date())
        #expect(rows.map(\.path) == ["Library/Developer/build"])
    }

    @Test func openingAFolderForTheFirstTimeIsNotGrowth() async throws {
        let home = try MadeUpHome()
        defer { home.remove() }
        let earlier = try await home.map(at: 1)
        try home.unlock("Library/Mail")
        try home.write("Library/Mail/archive", bytes: 3_000_000)
        let current = try await home.map(at: 2)

        #expect(RoomCompare.isAvailable(current: current, previous: earlier))
        #expect(RoomOverviewHistoryGrowth.ranked(earlier, current, volume: current.volumeUUID, now: current.scannedAt)
            .isEmpty, "neither Library/Mail nor Library, which now holds its bytes, was read in full both times")

        // Compare is still offered, at the top and inside a folder Room never reads whole.
        let model = RoomDiskMapModel()
        model.restore(current, previous: earlier, root: .init(location: home.location, lastUsed: current.scannedAt),
                      url: home.root)
        #expect(model.canCompare)
        #expect(model.go(to: "Library"))
        #expect(model.canCompare)
        let rows = RoomCompare.rows(then: try #require(earlier.tree.descendant(at: "Library")),
                                    now: try #require(model.level))
        let mail = try #require(rows.first { $0.name == "Mail" })
        #expect(mail.now != nil && mail.change == nil)
    }

    @Test func aNewFolderShowsInTheFolderAboveIt() async throws {
        let home = try MadeUpHome()
        defer { home.remove() }
        let earlier = try await home.map(at: 1)
        try home.write("Projects/new/big", bytes: 3_000_000)
        let current = try await home.map(at: 2)

        let rows = RoomOverviewHistoryGrowth.largest(earlier, current, volume: current.volumeUUID, now: current.scannedAt)
        #expect(rows.map(\.path) == ["Projects"])
    }

    @Test(arguments: [false, true])
    func aStoppedOrLostScanLeavesTheLastFinishedMap(lost: Bool) async throws {
        let home = try MadeUpHome()
        defer { home.remove() }
        let app = try home.app()
        defer { app.remove() }
        let model = app.model()
        try await home.scanHome(model)
        try await aSecondLater()
        try await home.scanHome(model)
        let finished = try #require(model.homeTree)
        #expect(finished.isFinished && finished.tree.isPartial, "links and left-out folders still mark the map")
        #expect(await model.previousHomeTreeForHistory() != nil)
        #expect(!model.largeFilesForReview().isEmpty)

        try await aSecondLater()
        if lost { try home.lock("") }
        model.scanHome()
        if !lost { model.cancelDiskScan() }
        #expect(await RoomTestWait.until(timeout: .seconds(10)) { !model.isScanningDisk })
        await model.treeStore.flush()
        if lost { try home.unlock("") }

        let shown = try #require(model.diskMap.current)
        #expect(!shown.isFinished && shown.scannedAt > finished.scannedAt)
        #expect(shown.cancelled != lost && (shown.lostRoot == true) == lost)
        #expect(model.homeTree?.scannedAt == finished.scannedAt)
        let saved = try #require(await RoomTreeStore(state: RoomStateStore(directory: home.state)).home())
        #expect(abs(saved.scannedAt.timeIntervalSince(finished.scannedAt)) < 1, "still the finished one")
    }

    @Test func anotherDiskAtTheSamePathIsNotCompared() async throws {
        let home = try MadeUpHome()
        defer { home.remove() }
        var earlier = try await home.map(at: 1)
        let current = try await home.map(at: 2)
        #expect(RoomCompare.isAvailable(current: current, previous: earlier))
        earlier.volumeUUID = "another disk"
        #expect(!RoomCompare.isAvailable(current: current, previous: earlier))
    }

    @Test func writingDuringTheScanStillFinishes() async throws {
        let home = try MadeUpHome()
        defer { home.remove() }
        let earlier = try await home.map(at: 1)
        let written = Mutex(false)
        let late = home.url("late")
        let mapped = await DiskMapEngine(progressInterval: 0).scanTree(url: home.root, policy: home.policy) { progress in
            guard progress.visitedFiles > 0,
                  !written.withLock({ value in defer { value = true }; return value }) else { return }
            try? Data([1]).write(to: late)
        }
        #expect(mapped.report.issues.contains { $0.message.hasPrefix("The selected folder changed") })
        let current = try home.map(mapped, at: 2)
        #expect(current.isFinished)
        #expect(RoomCompare.isAvailable(current: current, previous: earlier))
    }

    @Test func aFolderRescanCarriesItsNewMarkUp() async throws {
        let home = try MadeUpHome()
        defer { home.remove() }
        try home.write("Library/Developer/build/cache/item")
        let earlier = try await home.map(at: 1)
        try home.write("Library/Developer/build/more.o", bytes: 3_000_000)
        let current = try await home.map(at: 2)
        let model = RoomDiskMapModel()
        model.install(current, url: home.root)
        #expect(RoomOverviewHistoryGrowth.largest(earlier, current, volume: current.volumeUUID, now: current.scannedAt)
            .map(\.path) == ["Library/Developer/build"])

        try home.lock("Library/Developer/build/cache")
        defer { try? home.unlock("Library/Developer/build/cache") }
        #expect(model.replaceSubtree(at: "Library/Developer/build", with: await home.scan("Library/Developer/build")))
        let spliced = try #require(model.current)
        for path in ["", "Library", "Library/Developer", "Library/Developer/build"] {
            #expect(spliced.tree.descendant(at: path)?.readInFull == false)
        }
        #expect(spliced.isFinished)
        #expect(RoomOverviewHistoryGrowth.ranked(earlier, spliced, volume: spliced.volumeUUID, now: spliced.scannedAt)
            .isEmpty)
    }

    /// The new size goes into Monday's map under Monday's date, and that map is what Thursday is compared with.
    @Test func refillingAFolderScannedOnItsOwnIsNotGrowth() async throws {
        let home = try MadeUpHome()
        defer { home.remove() }
        let store = RoomTreeStore(state: RoomStateStore(directory: home.state))
        let build = "Library/Developer/build", file = "Library/Developer/build/more.o"
        try home.write(file, bytes: 10_000_000)
        let monday = try await home.record(at: 1, in: store)
        try home.write(file, bytes: 2_000_000)
        try await home.rescan(build, in: store)
        try home.write(file, bytes: 10_000_000)
        try await home.record(at: 4, in: store)

        var pair = try #require(await store.homeEntry())
        var previous = try #require(pair.previous)
        #expect(previous.scannedAt == monday.scannedAt, "three days on, Monday's map is the reference")
        #expect(RoomOverviewHistoryGrowth.largest(previous, pair.current,
            volume: pair.current.volumeUUID, now: Date()).isEmpty)

        // The next full scans compare as usual.
        try home.write(file, bytes: 13_000_000)
        try await home.record(at: 7, in: store)
        pair = try #require(await store.homeEntry())
        previous = try #require(pair.previous)
        #expect(RoomOverviewHistoryGrowth.largest(previous, pair.current,
            volume: pair.current.volumeUUID, now: Date()).map(\.path) == [build])
    }

    /// Monday to Tuesday, as the popover would say: what happened on Friday isn't part of it.
    @Test func growthAfterTheLastScanIsNotDatedByIt() async throws {
        let home = try MadeUpHome()
        defer { home.remove() }
        let store = RoomTreeStore(state: RoomStateStore(directory: home.state))
        try await home.record(at: 1, in: store)
        try home.write("Projects/app/assets", bytes: 3_000_000)
        try await home.record(at: 2, in: store)
        try home.write("Library/Developer/build/more.o", bytes: 5_000_000)
        try await home.rescan("Library/Developer/build", in: store)

        let pair = try #require(await store.homeEntry())
        let previous = try #require(pair.previous)
        let rows = RoomOverviewHistoryGrowth.largest(previous, pair.current,
            volume: pair.current.volumeUUID, now: Date())
        #expect(rows.map(\.path) == ["Projects/app"], "beside the folder scanned on its own")
    }

    @Test func removingOneNameOfALinkedFileIsNotGrowth() async throws {
        let home = try MadeUpHome()
        defer { home.remove() }
        let (one, two) = try home.foldersInReadOrder("Projects", "one", "two")
        try home.write("\(one)/lib", bytes: 5_000_000)
        try home.link("\(one)/lib", as: "\(two)/lib")
        let earlier = try await home.map(at: 1)
        #expect(try #require(earlier.tree.descendant(at: one)).allocatedBytes >= 5_000_000, "read first")
        try FileManager.default.removeItem(at: home.url(one))
        let current = try await home.map(at: 2)

        #expect(try #require(current.tree.descendant(at: two)).allocatedBytes >= 5_000_000)
        #expect(RoomOverviewHistoryGrowth.ranked(earlier, current, volume: current.volumeUUID, now: current.scannedAt)
            .isEmpty)
    }

    @Test func scanningOneFolderOfALinkedPairAloneIsNotGrowth() async throws {
        let home = try MadeUpHome()
        defer { home.remove() }
        let (one, two) = try home.foldersInReadOrder("Projects", "one", "two")
        try home.write("\(one)/lib", bytes: 5_000_000)
        try home.link("\(one)/lib", as: "\(two)/lib")
        let earlier = try await home.map(at: 1)
        let current = try await home.map(at: 2)
        #expect(current.tree.descendant(at: "Projects")?.readInFull == true, "it holds both names")
        let model = RoomDiskMapModel()
        model.install(current, url: home.root)

        #expect(model.replaceSubtree(at: two, with: await home.scan(two)))
        let spliced = try #require(model.current)
        #expect(try #require(spliced.tree.descendant(at: two)).allocatedBytes >= 5_000_000)
        #expect(RoomOverviewHistoryGrowth.ranked(earlier, spliced, volume: spliced.volumeUUID, now: spliced.scannedAt)
            .isEmpty)
        for path in ["", "Projects", two] { #expect(spliced.tree.descendant(at: path)?.readInFull == false) }
    }

    @Test func aNewNameInAFolderReadEarlierIsNotGrowth() async throws {
        let home = try MadeUpHome()
        defer { home.remove() }
        let (early, late) = try home.foldersInReadOrder("Projects", "one", "two")
        try home.write("\(early)/notes")
        try home.write("\(late)/lib", bytes: 5_000_000)
        let earlier = try await home.map(at: 1)
        try home.link("\(late)/lib", as: "\(early)/lib")
        let current = try await home.map(at: 2)

        #expect(try #require(current.tree.descendant(at: early)).allocatedBytes >= 5_000_000, "read first")
        #expect(RoomOverviewHistoryGrowth.ranked(earlier, current, volume: current.volumeUUID, now: current.scannedAt)
            .isEmpty)
    }

    @Test func aFolderHoldingBothNamesStillShowsWhatGrew() async throws {
        let home = try MadeUpHome()
        defer { home.remove() }
        try home.write("Library/Developer/target/debug/lib", bytes: 5_000_000)
        try home.link("Library/Developer/target/debug/lib", as: "Library/Developer/target/release/lib")
        let earlier = try await home.map(at: 1)
        try home.write("Library/Developer/target/new.o", bytes: 3_000_000)
        let current = try await home.map(at: 2)

        let rows = RoomOverviewHistoryGrowth.largest(earlier, current, volume: current.volumeUUID, now: current.scannedAt)
        #expect(rows.map(\.path) == ["Library/Developer/target"])
    }

    @Test func aMapFrom14StaysUsefulButIsNotCompared() async throws {
        let home = try MadeUpHome()
        defer { home.remove() }
        let app = try home.app()
        defer { app.remove() }
        func unmarked(_ node: RoomTreeNode) -> RoomTreeNode {
            var copy = node
            copy.readInFull = nil
            copy.children = node.children.map(unmarked)
            return copy
        }
        var older = try await home.map(at: 1)
        older.tree = unmarked(older.tree)
        var old = try await home.map(at: 2)
        old.tree = unmarked(old.tree)
        #expect(old.isFinished && old.tree.isPartial)
        #expect(!RoomCompare.isAvailable(current: old, previous: older))

        // Saved under the identifiers the app gives this folder.
        let model = app.model()
        try await home.scanHome(model)
        let scanned = try #require(model.homeTree)
        await model.clearDiskHistory()
        old.rootID = scanned.rootID
        let location = try #require(app.location)
        await model.treeStore.record(old, location: location, isHome: true)
        await model.treeStore.flush()
        await model.refreshHomeMap()
        model.recordCapacityOnLaunch()
        #expect(model.homeTree == old)
        #expect(!model.largeFilesForReview().isEmpty)

        model.scanHome()
        model.cancelDiskScan()
        #expect(await RoomTestWait.until(timeout: .seconds(10)) { !model.isScanningDisk })
        await model.treeStore.flush()
        #expect(model.homeTree == old)
        #expect(await model.treeStore.home() == old)

        model.diskMap.install(old, url: home.root, isHome: true)
        #expect(model.diskMap.replaceSubtree(at: "Projects", with: await home.scan("Projects")))
        older.rootID = scanned.rootID
        #expect(!RoomCompare.isAvailable(current: try #require(model.diskMap.current), previous: older))
    }

    @Test func compareShowsTwoSizesAndNoChangeForAPartlyReadFolder() {
        func folder(_ name: String, gigabytes: Int64, readInFull: Bool = true) -> RoomTreeNode {
            var node = RoomTreeNode(name: name, relativePath: name, allocatedBytes: gigabytes * 1_000_000_000,
                fileCount: 1, kindBytes: [:], isPartial: !readInFull, isDirectory: true, children: [], other: nil)
            node.readInFull = readInFull
            return node
        }
        func level(_ children: [RoomTreeNode]) -> RoomTreeNode {
            var node = folder("", gigabytes: 0)
            node.children = children
            return node
        }
        let rows = RoomCompare.rows(
            then: level([folder("Mail", gigabytes: 1, readInFull: false), folder("Developer", gigabytes: 2)]),
            now: level([folder("Mail", gigabytes: 4), folder("Developer", gigabytes: 3)]))

        #expect(rows.map(\.name) == ["Developer", "Mail"], "a row with no change comes last")
        #expect(rows.map(\.change) == [1_000_000_000, nil])
        let format: (Int64) -> String = { "\($0 / 1_000_000_000) GB" }
        #expect(RoomCompare.readout(rows[1], thenLabel: "Mon", format: format) == "Mail: 1 GB on Mon → 4 GB now")
    }
}

/// Saved dates keep whole seconds, so two scans in one second would look like one.
private func aSecondLater() async throws { try await Task.sleep(for: .seconds(1.1)) }

/// What every real home has: a link, folders Room leaves out, and one that macOS won't open.
@MainActor
private struct MadeUpHome {
    let base = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        .appendingPathComponent("RoomHomeComparison-\(UUID().uuidString)", isDirectory: true)
    var root: URL { base.appendingPathComponent("Home", isDirectory: true) }
    var state: URL { base.appendingPathComponent("State", isDirectory: true) }
    var location: RoomTreeLocation { RoomTreeLocation(approvalID: "home", relativePath: "") }
    var policy: DiskScanPolicy {
        DiskScanPolicy(skipApplicationContainers: true, separatelyMappedFolders: [url("Pictures"), url("Music")])
    }

    init() throws {
        for path in ["Library/Containers/app/data", "Pictures/photo", "Music/song", "Library/Mail/inbox",
                     "Library/Developer/build/first.o", "Projects/app/main.swift"] {
            try write(path)
        }
        try FileManager.default.createSymbolicLink(at: url("link"), withDestinationURL: url("Projects"))
        try lock("Library/Mail")
    }

    func url(_ path: String) -> URL { path.isEmpty ? root : root.appendingPathComponent(path) }

    func write(_ path: String, bytes: Int = 4_096) throws {
        let file = url(path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 0x5A, count: bytes).write(to: file)
    }

    func link(_ path: String, as other: String) throws {
        try FileManager.default.createDirectory(at: url(other).deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.linkItem(at: url(path), to: url(other))
    }

    /// Two folders in `parent`, in the order a scan reads them, which the file system decides.
    func foldersInReadOrder(_ parent: String, _ a: String, _ b: String) throws -> (String, String) {
        for name in [a, b] {
            try FileManager.default.createDirectory(at: url("\(parent)/\(name)"), withIntermediateDirectories: true)
        }
        let paths = try FileManager.default.contentsOfDirectory(atPath: url(parent).path)
            .filter { $0 == a || $0 == b }.map { "\(parent)/\($0)" }
        return (paths[0], paths[1])
    }

    func lock(_ path: String) throws { try #require(chmod(url(path).path, 0) == 0) }
    func unlock(_ path: String) throws { try #require(chmod(url(path).path, 0o700) == 0) }

    func remove() {
        _ = chmod(root.path, 0o700)
        _ = chmod(url("Library/Mail").path, 0o700)
        try? FileManager.default.removeItem(at: base)
    }

    func scan(_ path: String = "") async -> DiskTreeReport {
        await DiskMapEngine().scanTree(url: url(path), policy: policy)
    }

    /// A finished walk as the app saves it, `day` days apart from its neighbours.
    func map(at day: Int) async throws -> RoomStoredTree { try map(await scan(), at: day) }

    func map(_ mapped: DiskTreeReport, at day: Int) throws -> RoomStoredTree {
        let model = RoomDiskMapModel()
        model.record(mapped, rootID: "home", displayPath: "~", isHome: true)
        var map = try #require(model.current)
        map.scannedAt = Date(timeIntervalSince1970: 1_795_000_000 + Double(day) * 86_400)
        return map
    }

    @discardableResult
    func record(at day: Int, in store: RoomTreeStore) async throws -> RoomStoredTree {
        let map = try await map(at: day)
        await store.record(map, location: location, isHome: true)
        return map
    }

    /// Scan this folder again, into the saved map.
    func rescan(_ path: String, in store: RoomTreeStore) async throws {
        let current = try #require(await store.homeEntry()).current
        let result = await scan(path)
        try #require(await store.splice(replacing: current, at: path, with: result) != nil)
    }

    func app() throws -> MadeUpApp { try MadeUpApp(home: self) }

    func scanHome(_ model: RoomInsightsModel) async throws {
        model.scanHome()
        #expect(await RoomTestWait.until(timeout: .seconds(10)) { !model.isScanningDisk })
        await model.treeStore.flush()
        model.recordCapacityOnLaunch()
    }

    /// The same steps a finished walk takes in the app.
    func record(_ mapped: DiskTreeReport, in store: RoomTreeStore) async {
        let model = RoomDiskMapModel()
        model.record(mapped, rootID: "home", displayPath: "~", isHome: true)
        guard let map = model.current else { return }
        await store.record(map, location: location, isHome: true)
    }
}

/// The app model over the made-up home, with its access already given.
@MainActor
private struct MadeUpApp {
    private let home: MadeUpHome
    private let suite = "RoomHomeComparison-\(UUID().uuidString)"
    private let defaults: UserDefaults
    private let access: RoomFileAccess
    /// The approved form of the home folder's path, which the app scans.
    private let root: URL

    init(home: MadeUpHome) throws {
        self.home = home
        defaults = try #require(UserDefaults(suiteName: roomTestSuite(suite)))
        access = RoomFileAccess(defaults: defaults)
        root = try access.remember(home.root)
    }

    var location: RoomTreeLocation? {
        access.folders.first.map { RoomTreeLocation(approvalID: $0.id, relativePath: "") }
    }

    func model() -> RoomInsightsModel {
        let root = root
        return RoomInsightsModel(access: access, treeStore: RoomTreeStore(state: RoomStateStore(directory: home.state)),
            folderPicker: { _, _, _, _ in
                Issue.record("A previously approved test folder must not need another approval.")
                return nil
            },
            capacityReader: {
                let volume = try root.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString
                return RoomVolumeCapacity(capacityBytes: 2_000_000_000, freeBytes: 1_000_000_000, volumeID: volume)
            },
            diskFallbackConfiguration: { _, root in CacheConfiguration(roots: [], homeDirectory: root) },
            homeDirectory: root)
    }

    func remove() { defaults.removePersistentDomain(forName: roomTestSuite(suite)) }
}
