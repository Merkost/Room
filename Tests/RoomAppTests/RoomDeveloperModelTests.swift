import Foundation
import Synchronization
import Testing
@testable import RoomApp
@testable import RoomCore

@Suite("Developer folder roles and unreferenced dates") @MainActor
struct RoomDeveloperModelTests {
    @Test func unreferencedDatesPersistAndOnlyCompleteScansChangeThem() throws {
        let key = "gradle:7.6.4-bin"
        let first = Date(timeIntervalSince1970: 1_780_000_000)
        let now = first + 140 * 86_400
        let record = RoomDevUnreferenced().updated(orphanKeys: [key], referencedKeys: [], scanComplete: true, now: first)
        // DMR-C93 through DMR-C96.
        #expect(record.updated(orphanKeys: [], referencedKeys: [], scanComplete: false, now: now) == record)
        #expect(record.updated(orphanKeys: [key], referencedKeys: [], scanComplete: true, now: now).since[key] == first)
        #expect(record.updated(orphanKeys: [], referencedKeys: [key], scanComplete: true, now: now).since.isEmpty)
        #expect(RoomDevUnreferenced.caption(since: first, now: now, thresholdDays: 90) == "Not referenced for 4 months")
        #expect(RoomDevUnreferenced.caption(since: first, now: first + 59 * 86_400, thresholdDays: 90) == nil)

        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = RoomDeveloperUnreferencedStore(directory: directory)
        store.save(record)
        #expect(store.load() == record)
        let contents = try String(contentsOf: directory.appendingPathComponent("developer-unreferenced.json"), encoding: .utf8)
        #expect(!contents.contains(directory.path))
    }

    @Test func keptDependencyProjectsPersistAndAreCapped() throws {
        let suite = "RoomKeptDependencies-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: roomTestSuite(suite)))
        defer { defaults.removePersistentDomain(forName: roomTestSuite(suite)) }
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let model = RoomDeveloperModel(access: RoomFileAccess(defaults: defaults), defaults: defaults, home: home)

        #expect(!model.keepsDependencies(of: "/code/web"))
        #expect(model.setKeepsDependencies(true, of: "/code/web"))
        #expect(model.keepsDependencies(of: "/code/web") && !model.keepsDependencies(of: "/code/site"))
        let again = RoomDeveloperModel(access: RoomFileAccess(defaults: defaults), defaults: defaults, home: home)
        #expect(again.keptDependencyProjects == ["/code/web"])
        model.keepDependencies = true
        #expect(model.keepsDependencies(of: "/code/site"))
        model.keepDependencies = false
        #expect(model.setKeepsDependencies(false, of: "/code/web"))
        #expect(model.keptDependencyProjects.isEmpty)

        for index in 0..<RoomDeveloperModel.keptDependencyLimit { #expect(model.setKeepsDependencies(true, of: "/code/p\(index)")) }
        #expect(!model.setKeepsDependencies(true, of: "/code/one-too-many"))
        #expect(model.setKeepsDependencies(true, of: "/code/p0"))
        #expect(model.keptDependencyProjects.count == RoomDeveloperModel.keptDependencyLimit)
    }

    @Test func lettingDependenciesGoAgainDoesNotTickThem() throws {
        let suite = "RoomKeptUntick-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: roomTestSuite(suite)))
        defer { defaults.removePersistentDomain(forName: roomTestSuite(suite)) }
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let url = URL(fileURLWithPath: "/Users/sample/code/web", isDirectory: true)
        let folders = [("node_modules", Int64(2_000_000_000)), (".next", 1_000_000_000)].map {
            DeveloperBuildFolder(url: url.appendingPathComponent($0.0), name: $0.0, kind: .node, bytes: $0.1, partial: false, sharesFiles: false)
        }
        let project = DeveloperFoundProject(url: url, kinds: [.node], buildFolders: folders, lastChanged: Date().addingTimeInterval(-90 * 86_400))
        let model = RoomDeveloperModel(access: RoomFileAccess(defaults: defaults), defaults: defaults, home: home)
        model.setKeepsDependencies(true, of: url.path)
        model.debugInstall(projects: DeveloperProjectScan(projects: [project], partial: false))
        #expect(model.buildSelection == [url.path] && model.selectedBuildBytes == 1_000_000_000)
        model.setKeepsDependencies(false, of: url.path)
        #expect(model.buildSelection.isEmpty && model.selectedBuildBytes == 0)
    }

    @Test(arguments: [true, false])
    func onlyAVerifiedMissingSiblingCanMakeRoomAtTheLimit(_ partial: Bool) async throws {
        let f = try ProjectKeepFixture()
        defer { f.remove() }
        let missing = f.home.appendingPathComponent("code/Gone").path
        let external = "/Volumes/Disk/code/Unavailable"
        let paths = [missing, external, f.other.path] + (0..<(RoomDeveloperModel.keptDependencyLimit - 3)).map { "/unavailable/p\($0)" }
        f.defaults.set(paths, forKey: RoomDeveloperModel.keptDependencyKey)
        let model = f.makeModel(partial: partial)
        #expect(!model.setKeepsDependencies(true, of: f.project.path))
        #expect(model.keptDependencyProjects.paths == Set(paths))
        let accepted = await model.keepDependenciesForProject(f.project.path)
        #expect(accepted == !partial)
        #expect(model.keptDependencyProjects.contains(missing) == partial)
        #expect(model.keptDependencyProjects.contains(f.project.path) == !partial)
        #expect(model.keptDependencyProjects.contains(f.other.path))
        #expect(model.keptDependencyProjects.contains(external))
        #expect(model.keptDependencyProjects.count == RoomDeveloperModel.keptDependencyLimit)
        #expect(f.makeModel().keptDependencyProjects == model.keptDependencyProjects)
    }

    @Test func linksUnavailableParentsAndSkippedFoldersAreNeverVacantSlots() async throws {
        let f = try ProjectKeepFixture()
        defer { f.remove() }
        let app = f.makeModel()
        let scan = try #require(app.projectScan)
        let folder = f.project.deletingLastPathComponent()
        let symlink = folder.appendingPathComponent("Broken")
        try FileManager.default.createSymbolicLink(at: symlink, withDestinationURL: f.home.appendingPathComponent("absent"))
        let missing = folder.appendingPathComponent("Skipped")
        let kept: RoomProjectKeeps = [symlink.path, f.home.appendingPathComponent("unreadable/child").path,
                                      missing.path, f.other.path, "/Volumes/Backup/test"]
        let vacant = await kept.missingSibling(in: scan, home: f.home, skipping: [missing.path])
        #expect(vacant == nil)

        let linkParent = f.home.appendingPathComponent("alias")
        try FileManager.default.createSymbolicLink(at: linkParent, withDestinationURL: folder)
        let aliasScan = DeveloperProjectScan(projects: [
            DeveloperFoundProject(url: linkParent.appendingPathComponent("Active"), kinds: [.node], buildFolders: [], lastChanged: nil)
        ], partial: false)
        let linked: RoomProjectKeeps = [linkParent.appendingPathComponent("Gone").path]
        let throughLink = await linked.missingSibling(in: aliasScan, home: f.home, skipping: [])
        #expect(throughLink == nil)
    }

    @Test func projectManagerIncludesSearchableOutOfScopeRulesAndHidesAllIdentities() throws {
        let f = try ProjectKeepFixture()
        defer { f.remove() }
        let app = f.makeModel(partial: true)
        let saved = "/Volumes/Offline/Code/Library"
        let namesake = "/Volumes/Work/Code/Library"
        let kept: RoomProjectKeeps = [saved, namesake, f.other.path]
        func list(_ query: String = "", onlyKept: Bool = false, hidden: Bool = false) -> [RoomProjectKeepRow] {
            RoomProjectKeepRow.rows(keeps: kept, scan: app.projectScan, query: query, onlyKept: onlyKept, hidden: hidden)
        }
        #expect(list().count == 4)
        #expect(list("  OFFLINE  ").map(\.id) == [saved])
        #expect(list("library").map(\.id) == [saved, namesake])
        #expect(list("active").first?.kept == false)
        #expect(list(onlyKept: true).allSatisfy { $0.outsideScan && $0.kept })
        #expect(list(hidden: true).isEmpty)
        #expect(list("Library", onlyKept: true, hidden: true).isEmpty)
        let savedOnly = RoomProjectKeepRow.rows(keeps: kept, scan: nil, query: "", onlyKept: false, hidden: false)
        #expect(savedOnly.count == 3 && !savedOnly.contains { $0.outsideScan })
    }

    @Test func protectionsArePartOfThePlanThatCanBeReviewed() {
        let scan = RoomSpacePlanScan(caches: UUID(), projects: Date())
        var changed = scan
        changed.protectedProjects = ["/Code/Web"]
        #expect(scan != changed)
    }

    @Test func savedKeepsAcceptDirectorySpellingButRejectRelativeOrParentPaths() {
        let keeps = RoomProjectKeeps(["//", "/Studio/Room/", "/Studio//Room", "/Studio/../secret", "./tmp", "relative"])
        #expect(keeps.paths == ["/Studio/Room"])
        #expect(keeps.contains("/studio/ROOM"))
        for path in ["", "/", "//", "/./project", "/project/../work", "/project/", "/project//work"] {
            #expect(!RoomProjectKeeps.isProjectPath(path))
        }
    }

    @Test func aDifferentSpellingCannotBypassAKeepOrSilentlyRetickDependencies() throws {
        let f = try ProjectKeepFixture()
        defer { f.remove() }
        let app = f.makeModel()
        let id = f.project.path
        let alias = id.replacingOccurrences(of: "/Active", with: "/ACTIVE")
        #expect(app.buildSelection.contains(id))
        #expect(app.setKeepsDependencies(false, of: id))
        #expect(app.buildSelection.contains(id))
        #expect(app.setKeepsDependencies(true, of: alias))
        #expect(app.keepsDependencies(of: id))
        #expect(app.selectedBuildFolders.map(\.url.lastPathComponent) == [".next"])
        #expect(app.setKeepsDependencies(true, of: id))
        #expect(app.keptDependencyProjects.count == 1)
        #expect(app.setKeepsDependencies(false, of: alias))
        #expect(app.buildSelection.isEmpty && app.keptDependencyProjects.isEmpty)
        let protected: RoomProjectKeeps = ["/private/tmp/project"]
        #expect(protected.contains("/tmp/Project") && !protected.contains("/tmp/Project-2"))
    }
}

@MainActor
private struct ProjectKeepFixture {
    let suite: String
    let defaults: UserDefaults
    let home: URL
    let project: URL
    let other: URL

    init() throws {
        suite = roomTestSuite("Room-Kept-Projects-\(UUID())")
        defaults = try #require(UserDefaults(suiteName: suite))
        home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        project = home.appendingPathComponent("code/Active", isDirectory: true)
        other = home.appendingPathComponent("code/OutsideScan", isDirectory: true)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
    }

    func makeModel(partial: Bool = false) -> RoomDeveloperModel {
        let model = RoomDeveloperModel(access: RoomFileAccess(defaults: defaults), defaults: defaults, home: home)
        let folders = ["node_modules", ".next"].map {
            DeveloperBuildFolder(url: project.appendingPathComponent($0), name: $0, kind: .node,
                                 bytes: 1_000_000_000, partial: false, sharesFiles: false)
        }
        model.debugInstall(projects: DeveloperProjectScan(projects: [
            DeveloperFoundProject(url: project, kinds: [.node], buildFolders: folders,
                                  lastChanged: Date().addingTimeInterval(-90 * 86_400))], partial: partial))
        return model
    }

    func remove() {
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: home)
    }
}

#if !ROOM_APP_STORE
@Suite("Developer worktree builds") @MainActor
struct RoomDeveloperWorktreeBuildsTests {
    private typealias Made = MadeUpWorktrees
    private let gb = MadeUpWorktrees.gb

    @Test func nothingStartsTicked() async throws {
        let f = try WorktreeModelFixture()
        defer { f.remove() }
        f.answer([Made.tree("a", in: f.home, builds: [(".next", gb, nil)], changed: .distantPast)], unchecked: 1)
        try await f.scan()
        #expect(f.model.worktreeBuildsState == .done && f.model.worktreeScan?.unchecked == 1)
        #expect(f.model.worktreeRows.ready.count == 1)
        #expect(f.model.worktreeSelection.isEmpty && f.model.selectedBuildBytes == 0)
        #expect(f.model.selectedWorktreeBuilds.isEmpty)
    }

    @Test func ticksSurviveARescanWhereTheyStillApply() async throws {
        let f = try WorktreeModelFixture()
        defer { f.remove() }
        func tree(_ name: String, project: String = "shop", _ hold: WorktreeBuildHold? = nil) -> WorktreeBuilds {
            Made.tree(name, project: project, in: f.home, builds: [(".next", gb, hold)])
        }
        f.answer([tree("stays"), tree("reused"), tree("busy"), tree("gone")])
        try await f.scan()
        for row in f.model.worktreeRows.ready { f.model.toggleWorktree(row.id) }
        #expect(f.model.worktreeSelection.count == 4 && f.model.selectedBuildBytes == 4 * gb)

        f.answer([tree("stays"), tree("reused", project: "notes"), tree("busy", .inUse)])
        try await f.scan()
        #expect(f.model.worktreeSelection == [tree("stays").id] && f.model.selectedBuildBytes == gb)
        f.model.toggleWorktree(tree("busy").id)
        #expect(f.model.worktreeSelection == [tree("stays").id], "a locked row never ticks")
        // A tick dropped once does not come back with the folder.
        f.answer([tree("stays"), tree("busy"), tree("gone")])
        try await f.scan()
        #expect(f.model.worktreeSelection == [tree("stays").id])
    }

    @Test func aStoppedCheckNeverReplacesACompleteOne() async throws {
        let f = try WorktreeModelFixture()
        defer { f.remove() }
        let complete = Made.tree("a", in: f.home, builds: [(".next", gb, nil)])
        f.answer([complete])
        f.holds = true
        f.model.scan()
        try await f.wait { f.model.worktreeBuildsState == .reading }
        #expect(f.model.isScanning && f.model.progress == "Checking worktree builds…")
        #expect(f.model.scanTiles.last?.title == "Worktrees" && f.model.scanTiles.last?.isReading == true)
        f.model.toggleWorktree(complete.id)
        f.model.stop()
        try await f.wait { !f.model.isScanning }
        // With none before it, what was finished is kept.
        #expect(f.model.worktreeBuildsState == .stopped && f.model.worktreeScan?.worktrees.count == 1)
        #expect(f.model.scanTiles.last?.state == .stopped)
        #expect(f.model.worktreeSelection.isEmpty)

        f.answer([])
        f.model.scan()
        try await f.wait { f.model.worktreeBuildsState == .reading }
        f.model.stop()
        try await f.wait { !f.model.isScanning }
        #expect(f.model.worktreeBuildsState == .stopped && f.model.worktreeScan?.worktrees.count == 1)
    }

    @Test func worktreeSizesCountOncePerWorktree() async throws {
        let f = try WorktreeModelFixture()
        defer { f.remove() }
        let tree = Made.tree("a", in: f.home, builds: [(".next", gb, nil)], other: gb, partial: true)
        f.sheet.worktreeItems = [Made.item(tree.tree, bytes: 9 * gb), Made.item(f.home.appendingPathComponent("b"), bytes: gb)]
        f.sheet.measuredBytes = 10 * gb
        #expect(f.model.worktreeRows.ready.isEmpty)
        f.answer([tree])
        try await f.scan()
        #expect(f.model.scanTiles.last?.value == RoomFormat.lowerBound(3 * gb))
    }

    @Test func rulesAndKeptDependenciesUntickWorktrees() async throws {
        let f = try WorktreeModelFixture()
        defer { f.remove() }
        let tree = Made.tree("a", in: f.home, builds: [("node_modules", 2 * gb, nil), (".next", gb, nil)])
        let project = tree.repository.path
        f.answer([tree])
        try await f.scan()
        #expect(f.model.setKeepsDependencies(true, of: project))
        f.model.toggleWorktree(tree.id)
        #expect(f.model.selectedBuildBytes == gb)
        // Letting dependencies go must not add them to an earlier pick.
        #expect(f.model.setKeepsDependencies(false, of: project))
        #expect(f.model.worktreeSelection.isEmpty)

        f.model.toggleWorktree(tree.id)
        f.model.keepDependencies = true
        #expect(f.model.selectedBuildBytes == gb)
        f.model.keepDependencies = false
        f.model.untickBuilds(overlapping: RoomProtectionPath(project + "/.next"))
        f.model.reconcileBuildSelection()
        #expect(f.model.worktreeSelection.isEmpty)
    }

    @Test func movedBuildsLeaveTheRow() async throws {
        let f = try WorktreeModelFixture()
        defer { f.remove() }
        let tree = Made.tree("a", in: f.home, builds: [("node_modules", 2 * gb, nil), (".next", gb, nil)], other: gb)
        f.answer([tree])
        try await f.scan()
        f.model.toggleWorktree(tree.id)
        func item(_ build: WorktreeBuild, _ status: ActivityStatus) -> FolderTrashItem {
            FolderTrashItem(originalPath: build.url.standardizedFileURL.path, trashPath: nil, bytes: build.bytes,
                            device: build.device, inode: build.inode, status: status)
        }
        f.model.removeMoved(FolderTrashReceipt(id: UUID(), date: Date(),
            items: [item(tree.builds[0], .trashed), item(tree.builds[1], .failed)]))
        #expect(f.model.worktreeRows.ready.first?.movable.map(\.name) == [".next"])
        #expect(f.model.worktreeRows.ready.first?.bytes == 2 * gb && f.model.selectedBuildBytes == gb)
        f.model.removeMoved(FolderTrashReceipt(id: UUID(), date: Date(), items: [item(tree.builds[1], .trashed)]))
        #expect(f.model.worktreeRows.none.map(\.name) == ["a"] && f.model.worktreeSelection.isEmpty)
    }

    @Test func oneReviewListsProjectsAndWorktrees() async throws {
        let f = try WorktreeModelFixture()
        defer { f.remove() }
        let project = f.home.appendingPathComponent("code/shop", isDirectory: true)
        let folder = project.appendingPathComponent("build", isDirectory: true)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("intermediates"), withIntermediateDirectories: true)
        try Data().write(to: project.appendingPathComponent("build.gradle.kts"))
        let tree = f.home.appendingPathComponent(".codex/worktrees/dark-mode", isDirectory: true)
        let builds = try ["node_modules", ".next"].map { name in
            let url = tree.appendingPathComponent(name, isDirectory: true)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            let identity = try #require(FolderTrashEngine.identity(of: url))
            // The second folder is not the one the scan saw.
            return WorktreeBuild(url: url, name: name, proof: .rule(.node), bytes: gb, device: identity.device,
                                 inode: name == ".next" ? identity.inode + 1 : identity.inode, hold: nil)
        }
        let origin = WorktreeOrigin(tree: tree, repository: project)
        let trash = RoomFolderTrashModel(home: f.home, directory: f.home.appendingPathComponent("records"))
        let review = try #require(trash.review(buildFolders: [(folder, project, "shop · build", 7)],
            worktreeBuilds: builds.map { ($0, origin, "dark-mode · " + $0.name) }))
        #expect(review.names == ["shop · build", "dark-mode · node_modules"])
        #expect(review.dropped == ["dark-mode · .next"] && review.origin == "developer")
        let request = try #require(review.requests.last)
        #expect(request.worktree == origin && request.project == nil && request.offer == nil)
        #expect(request.device == builds[0].device && request.inode == builds[0].inode && request.bytes == gb)
        #expect(await trash.cautions(for: review) == [[], []])
    }

    @Test(arguments: ["worktree", "repository"])
    func aRuleAddedDuringTheReviewStopsTheMove(_ place: String) async throws {
        let f = try WorktreeModelFixture()
        defer { f.remove() }
        let project = f.home.appendingPathComponent("code/shop", isDirectory: true)
        let tree = f.home.appendingPathComponent(".codex/worktrees/a", isDirectory: true)
        let build = tree.appendingPathComponent("node_modules", isDirectory: true)
        let twin = project.appendingPathComponent("node_modules", isDirectory: true)
        for url in [build, twin] { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
        let identity = try #require(FolderTrashEngine.identity(of: build))
        let trash = RoomFolderTrashModel(home: f.home, directory: f.home.appendingPathComponent("records"),
                                         trash: { _ in throw CocoaError(.featureUnsupported) })
        let ignore = RoomIgnoreStore(state: RoomStateStore(directory: f.home.appendingPathComponent("State")))
        trash.ignoreStore = ignore
        let found = WorktreeBuild(url: build, name: "node_modules", proof: .rule(.node), bytes: gb,
                                  device: identity.device, inode: identity.inode, hold: nil)
        let review = try #require(trash.review(buildFolders: [],
            worktreeBuilds: [(found, WorktreeOrigin(tree: tree, repository: project), "a · node_modules")]))
        _ = try await ignore.add([(url: place == "worktree" ? build : twin, accessFolderID: nil)])
        #expect(await trash.move(review) == nil)
        #expect(trash.message == "Your exclusions changed. Review the selection again.")
        #expect(FileManager.default.fileExists(atPath: build.path))
    }
}

@MainActor private final class SheetWorktrees: RoomDeveloperWorktreeScanning {
    let isScanning = false
    let isBusy = false
    var measuredBytes: Int64?
    var worktreeItems: [AgentWorkItem] = []
    var items: [AgentWorkItem] { worktreeItems }
    func scan() {}
    func stop() {}
    func waitForScan() async {}
}

/// A class, so the check's closure and the fixture share the one lock.
private final class Answers: Sendable {
    let state = Mutex((scan: MadeUpWorktrees.scan([]), holds: false))
}

/// A model that reads nothing but the made-up scan it is given, from a home of its own.
@MainActor private final class WorktreeModelFixture {
    let suite = roomTestSuite("Room-Worktree-Builds-\(UUID())")
    let defaults: UserDefaults
    let home: URL
    let model: RoomDeveloperModel
    let sheet = SheetWorktrees()
    /// Keeps the check running until it is stopped.
    var holds: Bool {
        get { answers.state.withLock { $0.holds } }
        set { answers.state.withLock { $0.holds = newValue } }
    }
    private let answers = Answers()

    init() throws {
        defaults = try #require(UserDefaults(suiteName: suite))
        home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            .resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        var discovery = RoomDeveloperDiscovery(projects: { _, _ in .init(projects: [], partial: false) })
        discovery.worktreeBuilds = { [answers] _, _, _, _ in
            while answers.state.withLock({ $0.holds }), !Task.isCancelled { try? await Task.sleep(for: .milliseconds(5)) }
            return answers.state.withLock { $0.scan }
        }
        model = RoomDeveloperModel(access: RoomFileAccess(defaults: defaults), defaults: defaults,
            unreferencedStore: .init(directory: home), home: home, discovery: discovery,
            scanner: { _, _ in
                DeveloperResourcesReport(id: UUID(), scannedAt: Date(), androidDevices: [], gradleResources: [],
                    projectWrappers: [], issues: [], cancelled: false, isPartial: false)
            })
        model.worktrees = sheet
    }

    func answer(_ worktrees: [WorktreeBuilds], unchecked: Int = 0) {
        answers.state.withLock { $0.scan = MadeUpWorktrees.scan(worktrees, unchecked: unchecked) }
    }

    func scan() async throws {
        model.scan()
        try await wait { !self.model.isScanning }
    }

    func wait(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while !condition() && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        try #require(condition())
    }

    func remove() {
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: home)
    }
}
#endif
