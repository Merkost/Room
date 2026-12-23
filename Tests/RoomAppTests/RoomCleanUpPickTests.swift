import Darwin
import Foundation
import Synchronization
import Testing
@testable import RoomApp
@testable import RoomCore

/// Keeps a project search running until it is stopped, and says which tools are open.
final class SearchHold: Sendable {
    let holds = Mutex(false)
    let running = Mutex<[String]>([])
    let installerSearches = Mutex(0)
}

/// A checked home in a temporary folder: two caches, and where this edition can tick them, an installer and a project.
@MainActor
final class PickWorld {
    static let gb: Int64 = 1_000_000_000
    let home: URL
    let engine: CacheEngine
    let cache: RoomViewModel
    let developer: RoomDeveloperModel
    let cleanUp = RoomCleanUpModel()
    let trash: RoomFolderTrashModel
    let installer: URL
    let project: URL
    let projects: DeveloperProjectScan
    private let suite = roomTestSuite(UUID().uuidString)
    let search = SearchHold()
    var free = PickWorld.gb
    var volume = "sample"
    private let device: UInt64

    var disk: RoomVolumeCapacity? {
        RoomVolumeCapacity(capacityBytes: 100 * Self.gb, freeBytes: free, volumeID: volume, device: device)
    }

    /// `stamped` gives the installer the facts a keep is matched by.
    init(stamped: Bool = false) async throws {
        let files = FileManager.default
        let home = URL(fileURLWithPath: "/private/tmp", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        self.home = home
        let goBuild = home.appendingPathComponent("go-build", isDirectory: true)
        let ccache = home.appendingPathComponent("ccache", isDirectory: true)
        let downloads = home.appendingPathComponent("Downloads", isDirectory: true)
        let inHome = home.appendingPathComponent("Project", isDirectory: true)
        let trashFolder = home.appendingPathComponent("Fixture Trash", isDirectory: true)
        for folder in [goBuild.appendingPathComponent("first"), goBuild.appendingPathComponent("second"),
                       ccache.appendingPathComponent("only"), downloads, inHome.appendingPathComponent("node_modules"), trashFolder] {
            try files.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        for folder in ["go-build/first", "go-build/second", "ccache/only"] {
            try Data(repeating: 1, count: 8192).write(to: home.appendingPathComponent(folder).appendingPathComponent("entry"))
        }
        try Data("{}".utf8).write(to: inHome.appendingPathComponent("package.json"))
        // Projects are read by their standardized paths, which drop "/private".
        let project = inHome.standardizedFileURL
        self.project = project
        let build = project.appendingPathComponent("node_modules", isDirectory: true)
        let installer = downloads.appendingPathComponent("Tool.dmg")
        self.installer = installer
        try Data([1]).write(to: installer)
        let origin = try PropertyListSerialization.data(fromPropertyList: ["https://example.com/tool.dmg"],
                                                        format: .binary, options: 0)
        let written = origin.withUnsafeBytes {
            setxattr(installer.path, "com.apple.metadata:kMDItemWhereFroms", $0.baseAddress, $0.count, 0, 0)
        }
        try #require(written == 0)
        var info = stat()
        try #require(stat(home.path, &info) == 0)
        let device = UInt64(UInt32(bitPattern: info.st_dev))
        self.device = device

        let roots = [("go-build", goBuild), ("ccache", ccache)].map { id, url in
            CacheRoot(id: id, title: id, subtitle: "", symbol: "folder", category: "developer",
                      url: url, consequence: "", minimumAge: 0, guardedProcesses: ["sampletool"])
        }
        let hold = search
        let move: @Sendable (URL) throws -> URL = {
            let destination = trashFolder.appendingPathComponent($0.lastPathComponent)
            try FileManager.default.moveItem(at: $0, to: destination)
            return destination
        }
        engine = CacheEngine(configuration: .init(roots: roots, homeDirectory: home),
                             activityDirectory: home.appendingPathComponent("Cache receipts"),
                             processProvider: { hold.running.withLock { $0 } },
                             fixtureTrashDirectory: trashFolder, trashProvider: move)
        let defaults = try #require(UserDefaults(suiteName: suite))
        let old = Date().addingTimeInterval(-60 * 86_400)
        var found = OldInstaller(url: installer, bytes: Self.gb, changedAt: old)
        found.scannedDevice = device
        if stamped { found.stamp = FolderTrashEngine.stamp(of: installer) }
        let installers = [found]
        cache = RoomViewModel(engine: engine, cachesCheckStore: RoomCachesCheckStore(defaults: defaults),
                              findInstallers: {
                                  hold.installerSearches.withLock { $0 += 1 }
                                  return installers
                              })
        var folder = DeveloperBuildFolder(url: build, name: "node_modules", kind: .node, bytes: Self.gb,
                                          partial: false, sharesFiles: false)
        folder.scannedDevice = device
        projects = DeveloperProjectScan(projects: [.init(url: project, kinds: [.node], buildFolders: [folder],
                                                         lastChanged: old)], partial: false)
        let searched = projects
        developer = RoomDeveloperModel(
            defaults: defaults, unreferencedStore: .init(directory: home), home: home,
            discovery: RoomDeveloperDiscovery(projects: { _, _ in .init(projects: [], partial: false) },
                                              buildFolders: { _, _, _ in
                                                  while hold.holds.withLock({ $0 }) && !Task.isCancelled {
                                                      try? await Task.sleep(for: .milliseconds(2))
                                                  }
                                                  return searched
                                              }),
            scanner: { _, _ in
                DeveloperResourcesReport(id: UUID(), scannedAt: Date(), androidDevices: [], gradleResources: [],
                                         projectWrappers: [], issues: [], cancelled: false, isPartial: false)
            })
        trash = RoomFolderTrashModel(home: home, directory: home.appendingPathComponent("Folder receipts"), trash: move)

        let report = await engine.scan()
        try #require(report.issues.isEmpty)
        cache.debugInstall(report)
        await cache.refreshInstallers()
        developer.debugInstall(projects: projects)
        untickAll()
        try #require(Set(cache.spacePlanCandidates.map(\.id)) == ["go", "ccache"])
    }

    func remove() {
        try? FileManager.default.removeItem(at: home)
        UserDefaults().removePersistentDomain(forName: suite)
    }

    /// Takes off Room's own ticks without counting as the person's doing.
    func untickAll() {
        cache.clearSelection()
        developer.untick(developer.buildSelection)
    }

    var rows: [RoomFoundRow] { cache.foundGroups(trash).flatMap(\.rows) }
    var row: RoomFoundRow? { rows.first { $0.item.url.path == installer.path } }
    var installerTicked: Bool { row.map(cache.found.isTicked) ?? false }
    var projectTicked: Bool { developer.buildSelection.contains(project.path) }

    var pickable: Set<String> {
        var ids: Set = ["go", "ccache"]
        #if !ROOM_APP_STORE
        ids.formUnion([RoomCleanUpModel.foundID(installer.path), "build:" + project.path])
        #endif
        return ids
    }

    /// Every tick there is, to compare before and after.
    var ticks: [Set<String>] {
        [Set(cache.selectedEntryIDs.map(\.uuidString)), cache.found.ticked, developer.buildSelection, cleanUp.ticked]
    }

    var nothingTicked: Bool { ticks.allSatisfy { $0.isEmpty } }

    /// More than everything here holds, so a pick takes all it may.
    func wantMuch() { cleanUp.setAmount(50 * Self.gb, disk: disk) }

    func pick() async {
        await cleanUp.pick(cache: cache, developer: developer, folderTrash: trash, home: home,
                           disk: { self.disk }, keeps: { [] }, waiting: { 0 })
    }

    var canUndo: Bool { cleanUp.canUndoPick(cache: cache, developer: developer) }
    func undo() { cleanUp.undoPick(cache: cache, developer: developer) }
    var canAdd: Bool {
        cleanUp.canAdd(cache: cache, developer: developer, folderTrash: trash, disk: disk, keeps: [], found: rows)
    }
    var holdsDependencies: Bool {
        cleanUp.holdsDependencies(cache: cache, developer: developer, folderTrash: trash, disk: disk, keeps: [], found: rows)
    }
    func question(keeps: [RoomSortKeep] = []) -> RoomCleanUpModel.AddQuestion? {
        cleanUp.addQuestion(cache: cache, developer: developer, folderTrash: trash, disk: disk, keeps: keeps, found: rows)
    }

    func rescan() async throws {
        cache.scan()
        try #require(await RoomTestWait.until { !self.cache.isScanning && self.cache.hasReport })
        await cache.refreshInstallers()
        #if ROOM_APP_STORE
        // A search there needs access to the home, which this temporary one has none of.
        developer.debugInstall(projects: projects)
        #else
        try await searchProjects()
        #endif
        untickAll()
    }

    #if !ROOM_APP_STORE
    /// A real project search, as a check runs it, finished or stopped part-way.
    func searchProjects(stopped: Bool = false) async throws {
        search.holds.withLock { $0 = stopped }
        developer.scanForBuilds()
        try #require(developer.isScanning)
        if stopped { developer.stop() }
        try #require(await RoomTestWait.until { !self.developer.isScanning })
        try #require(developer.buildFoldersState == (stopped ? .stopped : .done))
    }
    #endif
}

@MainActor
struct RoomCleanUpPickTests {
    private let gb = PickWorld.gb

    @Test func pickAddsAndNeverUnticks() async throws {
        let world = try await PickWorld()
        defer { world.remove() }
        world.cache.toggleSelection(id: "ccache")
        world.wantMuch()
        await world.pick()
        #expect(world.cache.selection == ["go", "ccache"])
        #expect(world.cleanUp.lastPick == world.pickable.subtracting(["ccache"]))
        #if !ROOM_APP_STORE
        #expect(world.installerTicked && world.projectTicked)
        #endif
        #expect(!world.cleanUp.isPicking)

        // Nothing is missing any more, and nothing is taken back.
        let ticks = world.ticks
        world.cleanUp.setAmount(world.free, disk: world.disk)
        await world.pick()
        #expect(world.ticks == ticks)
    }

    @Test func aPickStopsAtWhatIsMissing() async throws {
        let world = try await PickWorld()
        defer { world.remove() }
        world.cleanUp.setAmount(world.free + 1, disk: world.disk)
        await world.pick()
        #expect(world.cleanUp.lastPick.count == 1)
    }

    @Test func aTickWhilePickingThatCoversTheAmountLeavesNothingToAdd() async throws {
        let world = try await PickWorld()
        defer { world.remove() }
        world.cleanUp.setAmount(world.free + 1, disk: world.disk)
        world.cleanUp.duringPick = { world.cache.toggleSelection(id: "ccache") }
        await world.pick()
        #expect(world.cleanUp.lastPick.isEmpty)
        #expect(world.cache.selection == ["ccache"])
        #expect(!world.installerTicked && !world.projectTicked)
    }

    @Test func whatWasUntickedByHandStaysUnticked() async throws {
        let world = try await PickWorld()
        defer { world.remove() }
        world.cache.toggleSelection(id: "go")
        world.cache.toggleSelection(id: "go")
        // Unticking in a review is by hand too.
        world.cache.toggleSelection(id: "ccache")
        let review = try #require(world.cache.cacheReviewSnapshot)
        #expect(world.cache.setReviewSelection(in: review, id: "ccache", selected: false))
        #expect(world.cache.untickedByHand == ["go", "ccache"])
        #if !ROOM_APP_STORE
        let row = try #require(world.row)
        world.cache.found.toggle(row)
        world.cache.found.toggle(row)
        world.developer.toggleBuildFolders(world.project.path)
        world.developer.toggleBuildFolders(world.project.path)
        #expect(world.cache.found.untickedByHand == [row.id])
        #expect(world.developer.untickedByHand == [world.project.path])
        #endif
        world.wantMuch()
        await world.pick()
        #expect(world.nothingTicked)
        #expect(world.cleanUp.lastPick.isEmpty && !world.canUndo)

        // Ticking it again forgets it.
        world.cache.toggleSelection(id: "go")
        #expect(world.cache.untickedByHand == ["ccache"])
    }

    @Test func aPartlyTickedCacheIsLeftAlone() async throws {
        let world = try await PickWorld()
        defer { world.remove() }
        let entry = try #require(world.cache.cleanupCandidates(for: "go").first)
        world.cache.toggleEntrySelection(id: entry.id, sourceID: "go")
        try #require(world.cache.partiallySelectedSource("go"))
        world.wantMuch()
        await world.pick()
        #expect(world.cache.selectedEntryIDs.intersection(world.cache.cleanupCandidates(for: "go").map(\.id)) == [entry.id])
        #expect(world.cleanUp.lastPick == world.pickable.subtracting(["go"]))
    }

    @Test func aNewScanForgetsWhatWasUnticked() async throws {
        let world = try await PickWorld()
        defer { world.remove() }
        world.cache.toggleSelection(id: "go")
        world.cache.toggleSelection(id: "go")
        #if !ROOM_APP_STORE
        let row = try #require(world.row)
        world.cache.found.toggle(row)
        world.cache.found.toggle(row)
        world.developer.toggleBuildFolders(world.project.path)
        world.developer.toggleBuildFolders(world.project.path)
        #endif
        try await world.rescan()
        #expect(world.cache.untickedByHand.isEmpty)
        #expect(world.cache.found.untickedByHand.isEmpty)
        #expect(world.developer.untickedByHand.isEmpty)
        world.wantMuch()
        await world.pick()
        #expect(world.cleanUp.lastPick == world.pickable)
    }

    #if !ROOM_APP_STORE
    @Test func aStoppedSearchKeepsWhatWasUnticked() async throws {
        let world = try await PickWorld()
        defer { world.remove() }
        world.developer.toggleBuildFolders(world.project.path)
        world.developer.toggleBuildFolders(world.project.path)
        try await world.searchProjects(stopped: true)
        #expect(world.developer.untickedByHand == [world.project.path])
    }
    #endif

    enum Change: CaseIterable { case newScan, otherDisk, otherAmount }

    @Test(arguments: Change.allCases) func aChangeWhilePickingAddsNothing(_ change: Change) async throws {
        let world = try await PickWorld()
        defer { world.remove() }
        world.wantMuch()
        world.cleanUp.duringPick = {
            switch change {
            case .newScan:
                world.cache.debugInstall(await world.engine.scan())
                world.untickAll()
            case .otherDisk:
                world.volume = "other"
            case .otherAmount:
                world.cleanUp.setAmount(90 * PickWorld.gb, disk: world.disk)
            }
        }
        await world.pick()
        #expect(world.nothingTicked)
        #expect(world.cleanUp.lastPick.isEmpty && !world.cleanUp.isPicking)
    }

    @Test func aTickWhilePickingIsKept() async throws {
        let world = try await PickWorld()
        defer { world.remove() }
        world.wantMuch()
        world.cleanUp.duringPick = {
            #expect(world.cleanUp.isPicking)
            // A second press while this one waits does nothing.
            await world.pick()
            #expect(world.nothingTicked)
            world.cache.toggleSelection(id: "ccache")
            #if !ROOM_APP_STORE
            if let row = world.row {
                world.cache.found.toggle(row)
                world.cache.found.toggle(row)
            }
            #endif
            // More or less room on the same disk isn't another disk.
            world.free += 1
        }
        await world.pick()
        var added = world.pickable.subtracting(["ccache"])
        added.remove(RoomCleanUpModel.foundID(world.installer.path))
        #expect(world.cleanUp.lastPick == added)
        #expect(world.cache.selection == ["go", "ccache"])
        #expect(!world.installerTicked)
    }

    @Test func ownFilesAreNeverPicked() async throws {
        let world = try await PickWorld()
        defer { world.remove() }
        var film = UntouchedItem(url: world.home.appendingPathComponent("Film.mov"), bytes: 5 * gb,
                                 changedAt: .distantPast, isDirectory: false)
        film.scannedDevice = world.disk?.device
        world.cleanUp.debugInstall([film])
        world.wantMuch()
        await world.pick()
        #expect(world.cleanUp.ticked.isEmpty)
        #expect(world.cleanUp.lastPick == world.pickable)
    }

    @Test func undoTakesBackExactlyThePick() async throws {
        let world = try await PickWorld()
        defer { world.remove() }
        world.cache.toggleSelection(id: "ccache")
        world.wantMuch()
        await world.pick()
        try #require(world.canUndo)
        #if !ROOM_APP_STORE
        // A keep meanwhile unticks one of the picks. It stays as the keep left it.
        world.developer.untickBuilds(overlapping: RoomProtectionPath(world.project.path))
        #expect(world.canUndo)
        #endif
        world.undo()
        #expect(world.cache.selection == ["ccache"])
        #expect(!world.installerTicked && !world.projectTicked)
        #expect(world.cleanUp.lastPick.isEmpty && !world.canUndo)
        // Undo isn't a hand untick, so the same things can be picked again.
        await world.pick()
        #expect(world.cleanUp.lastPick == world.pickable.subtracting(["ccache"]))
    }

    enum Ending: CaseIterable {
        case cacheRow, cacheEntry, ownFile, newScan
        #if !ROOM_APP_STORE
        case cacheMove, foundFolder, project, cacheReview, folderMove
        #endif
    }

    @Test(arguments: Ending.allCases) func aHandTickEndsUndo(_ ending: Ending) async throws {
        let world = try await PickWorld()
        defer { world.remove() }
        let film = UntouchedItem(url: world.home.appendingPathComponent("Film.mov"), bytes: 5 * gb,
                                 changedAt: .distantPast, isDirectory: false)
        world.cleanUp.debugInstall([film])
        world.wantMuch()
        await world.pick()
        try #require(world.canUndo)
        switch ending {
        case .cacheRow:
            world.cache.toggleSelection(id: "go")
        case .cacheEntry:
            let entry = try #require(world.cache.cleanupCandidates(for: "go").first)
            world.cache.toggleEntrySelection(id: entry.id, sourceID: "go")
        case .ownFile:
            world.cleanUp.toggle(film.id)
        case .newScan:
            world.cache.debugInstall(await world.engine.scan())
        #if !ROOM_APP_STORE
        case .cacheMove:
            let ids = Set(world.cache.cleanupCandidates(for: "ccache").map(\.id))
            let receipt = try #require(await world.cache.cleanSelected(reviewedIDs: ids, showsAlert: false))
            try #require(receipt.trashedCount == 1)
        case .foundFolder:
            world.cache.found.toggle(try #require(world.row))
        case .project:
            world.developer.toggleBuildFolders(world.project.path)
        case .cacheReview:
            let review = try #require(world.cache.cacheReviewSnapshot)
            #expect(world.cache.setReviewSelection(in: review, id: "go", selected: false))
            #expect(!world.cache.untickedByHand.isEmpty)
        case .folderMove:
            let folder = world.home.appendingPathComponent("Other", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let review = try #require(world.trash.review([(folder, "Other", gb, .live(folder))]))
            let receipt = try #require(await world.trash.move(review))
            try #require(receipt.movedCount == 1)
            world.cleanUp.removeMoved(receipt)
        #endif
        }
        #expect(!world.canUndo)
        let ticks = world.ticks
        world.undo()
        #expect(world.ticks == ticks)
    }

    #if !ROOM_APP_STORE
    @Test func aMoveFromDeveloperEndsUndo() async throws {
        let world = try await PickWorld()
        defer { world.remove() }
        world.wantMuch()
        await world.pick()
        let folder = world.home.appendingPathComponent("Other", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let review = try #require(world.trash.review([(folder, "Other", gb, .live(folder))]))
        world.developer.removeMoved(try #require(await world.trash.move(review)))
        #expect(!world.canUndo)
    }
    #endif

    @Test func theAmountStopsAtTheDisk() async throws {
        let world = try await PickWorld()
        defer { world.remove() }
        world.cleanUp.setAmount(200 * gb, disk: world.disk)
        #expect(world.cleanUp.amount == RoomSpaceAmount(wanted: 100 * gb))
        for nothing in [0, -gb, nil] as [Int64?] {
            world.wantMuch()
            world.cleanUp.setAmount(nothing, disk: world.disk)
            #expect(world.cleanUp.amount == nil)
        }
        // What the disk already has stays the amount, and is never "reached".
        world.cleanUp.setAmount(world.free, disk: world.disk)
        world.cleanUp.diskChanged(try #require(world.disk))
        #expect(world.cleanUp.amount == RoomSpaceAmount(wanted: gb))
        #expect(world.cleanUp.reached == nil)
    }

    @Test func aNewScanKeepsTheAmount() async throws {
        let world = try await PickWorld()
        defer { world.remove() }
        world.wantMuch()
        try await world.rescan()
        #expect(world.cleanUp.amount == RoomSpaceAmount(wanted: 50 * gb))
    }

    // The App Store edition moves nothing until macOS has granted each folder.
    #if !ROOM_APP_STORE
    @Test func movingToTrashIsntReachingIt() async throws {
        let world = try await PickWorld()
        defer { world.remove() }
        world.cleanUp.setAmount(world.free + 1, disk: world.disk)
        await world.pick()
        let receipt = try #require(await world.cache.cleanSelected(showsAlert: false))
        try #require(receipt.trashedCount > 0)
        world.cleanUp.diskChanged(try #require(world.disk))
        #expect(world.cleanUp.amount == RoomSpaceAmount(wanted: gb + 1))
        #expect(world.cleanUp.reached == nil)
    }
    #endif

    @Test func reachingItForgetsIt() async throws {
        let world = try await PickWorld()
        defer { world.remove() }
        world.cleanUp.setAmount(20 * gb, disk: world.disk)
        world.free = 30 * gb
        world.cleanUp.diskChanged(try #require(world.disk))
        #expect(world.cleanUp.amount == nil)
        #expect(world.cleanUp.reached == 20 * gb)
        world.cleanUp.setAmount(40 * gb, disk: world.disk)
        #expect(world.cleanUp.reached == nil)
        #expect(world.cleanUp.amount == RoomSpaceAmount(wanted: 40 * gb))
    }

    @Test func changingOrClearingTheAmountKeepsTheTicks() async throws {
        let world = try await PickWorld()
        defer { world.remove() }
        world.wantMuch()
        await world.pick()
        let ticks = world.ticks
        world.cleanUp.setAmount(2 * gb, disk: world.disk)
        #expect(world.ticks == ticks)
        world.cleanUp.setAmount(nil, disk: world.disk)
        #expect(world.ticks == ticks)
        #expect(world.canUndo)
    }
}
