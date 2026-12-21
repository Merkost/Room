import Foundation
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
