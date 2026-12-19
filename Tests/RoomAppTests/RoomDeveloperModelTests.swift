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

    @Test func projectsThatNoLongerExistMakeRoomWhenTheKeepListIsFull() throws {
        let suite = "RoomKeptPrune-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: roomTestSuite(suite)))
        defer { defaults.removePersistentDomain(forName: roomTestSuite(suite)) }
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let model = RoomDeveloperModel(access: RoomFileAccess(defaults: defaults), defaults: defaults, home: home)
        let real = URL(fileURLWithPath: "/Users/sample/code/real", isDirectory: true)
        model.debugInstall(projects: DeveloperProjectScan(projects: [
            DeveloperFoundProject(url: real, kinds: [.node], buildFolders: [], lastChanged: nil)], partial: false))
        for index in 0..<RoomDeveloperModel.keptDependencyLimit { #expect(model.setKeepsDependencies(true, of: "/gone/p\(index)")) }
        #expect(model.setKeepsDependencies(true, of: real.path))
        #expect(model.keptDependencyProjects == [real.path])
    }
}
