import Foundation
import Testing
@testable import RoomApp
@testable import RoomCore

@MainActor struct RoomProjectProtectionTests {
    @Test func systemAliasesBlockInBothDirections() {
        for (one, two) in [("/tmp", "/private/tmp"), ("/var", "/private/var"), ("/etc", "/private/etc")] {
            #expect(RoomProtectionPath(one + "/Web").contains(RoomProtectionPath(two + "/web/file")))
            #expect(RoomProtectionPath(two + "/Web").contains(RoomProtectionPath(one + "/web/file")))
            #expect(!RoomProtectionPath(two + "/Web").overlaps(RoomProtectionPath(one + "/web-two")))
        }
    }

    @Test func dependencyPreferenceCarriesThroughEveryFileInReview() throws {
        let root = URL(fileURLWithPath: "/sample/product", isDirectory: true)
        let folders = ["node_modules", ".next", ".build", "packages/kit/node_modules"].map { path in
            DeveloperBuildFolder(url: root.appendingPathComponent(path), name: path,
                kind: path == ".build" ? .swiftPackage : .node, bytes: 100, partial: false, sharesFiles: false)
        }
        let scan = DeveloperProjectScan(projects: [
            .init(url: root, kinds: [.node, .swiftPackage], buildFolders: folders, lastChanged: .distantPast)
        ], partial: false)
        let developer = RoomDeveloperModel(home: root.deletingLastPathComponent())
        developer.debugInstall(projects: scan)
        #expect(developer.selectedBuildBytes == 400)
        developer.keepDependencies = true
        #expect(developer.selectedBuildFolders.map(\.url) == [folders[1].url])
        #expect(developer.selectedBuildBytes == 100)
        developer.keepDependencies = false
        #expect(developer.selectedBuildBytes == 400)
    }

    @Test func recentBuildActivityOverridesAnOldProjectDate() {
        let project = URL(fileURLWithPath: "/sample/product", isDirectory: true)
        var item = DeveloperBuildFolder(url: project.appendingPathComponent("build"), name: "build", kind: .gradle,
                                       bytes: 25, partial: false, sharesFiles: false)
        item.newestContent = .now
        let row = DeveloperFoundProject(url: project, kinds: [.gradle], buildFolders: [item], lastChanged: .distantPast)
        #expect(!RoomDeveloperBuildFolders.eligible(row, now: .now, protected: []))
    }

    @Test func unknownOrArchivedContentsNeverStartTicked() {
        let project = URL(fileURLWithPath: "/sample/product", isDirectory: true)
        for name in ["Archives", "app.xcarchive", "private", "node_modules"] {
            let item = DeveloperBuildFolder(url: project.appendingPathComponent(name), name: name, kind: .xcode,
                bytes: 25, partial: false, sharesFiles: false)
            let row = DeveloperFoundProject(url: project, kinds: [.xcode], buildFolders: [item], lastChanged: .distantPast)
            #expect(!RoomDeveloperBuildFolders.eligible(row, now: .now, protected: []))
        }
    }

    @Test func incompleteOrSharedBuildsNeverStartTicked() {
        let url = URL(fileURLWithPath: "/sample/project")
        for (partial, shared) in [(false, true), (true, false)] {
            let folder = DeveloperBuildFolder(url: url.appendingPathComponent("build"), name: "build",
                kind: .gradle, bytes: 100, partial: partial, sharesFiles: shared)
            let project = DeveloperFoundProject(url: url, kinds: [.gradle], buildFolders: [folder],
                lastChanged: Date.distantPast)
            let scan = DeveloperProjectScan(projects: [project], partial: partial)
            #expect(RoomDeveloperBuildFolders.suggested(scan, now: Date()).isEmpty)
        }
    }

    #if !ROOM_APP_STORE
    enum Protection { case none, parent, build, child, partial, midScan }

    @Test(arguments: [Protection.none, .parent, .build, .child, .partial, .midScan])
    func everyEntryPointRespectsTheSameExclusions(_ protection: Protection) async throws {
        let name = "RoomProjectProtection-\(UUID())"
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(name, isDirectory: true).resolvingSymlinksInPath()
        let project = home.appendingPathComponent("Studio/Project", isDirectory: true)
        let build = project.appendingPathComponent("node_modules", isDirectory: true)
        let child = build.appendingPathComponent("engine", isDirectory: true)
        let suite = roomTestSuite(name)
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: home)
        }
        let old = Date().addingTimeInterval(-60 * 86_400)
        try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
        let package = project.appendingPathComponent("package.json")
        try Data("{}".utf8).write(to: package)
        for i in 0..<9 {
            let url = child.appendingPathComponent("sample-\(i)")
            try Data(repeating: UInt8(i), count: 270_000).write(to: url)
            try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: url.path)
        }
        for url in [child, build, package, project] {
            try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: url.path)
        }
        let state = RoomStateStore(directory: home.appendingPathComponent("state"))
        if let exclude = [Protection.parent: project, .build: build, .child: child][protection] {
            _ = try await RoomIgnoreStore(state: state).add([(exclude, nil)])
        }
        let ignore = RoomIgnoreStore(state: state)
        let access = RoomFileAccess(defaults: defaults)
        let trash = RoomFolderTrashModel(home: home, directory: home.appendingPathComponent("folder-receipts"),
            trash: { _ in throw CocoaError(.featureUnsupported) })
        let clean = RoomCleanUpModel()
        let engine = CacheEngine(configuration: .init(roots: [], homeDirectory: home),
            activityDirectory: home.appendingPathComponent("cache-receipts"), processProvider: { [] },
            trashProvider: { _ in throw CocoaError(.featureUnsupported) })
        let app = RoomViewModel(engine: engine, cachesCheckStore: .init(defaults: defaults), ignoreStore: ignore,
            access: access, findInstallers: { [] })
        var discovery = RoomDeveloperDiscovery.standard
        if protection == .partial {
            discovery.buildFolders = { home, skip, progress in
                var limits = DeveloperProjectScanner.Limits()
                limits.maximumEntriesPerFolder = 4
                return await DeveloperProjectScanner.scan(home: home, excluding: skip, limits: limits, progress: progress)
            }
        }
        let developer = RoomDeveloperModel(access: access, defaults: defaults,
            unreferencedStore: .init(directory: home.appendingPathComponent("unreferenced")), home: home,
            discovery: discovery, scanner: { _, _ in
                DeveloperResourcesReport(id: UUID(), scannedAt: Date(), androidDevices: [], gradleResources: [],
                    projectWrappers: [], issues: [], cancelled: false, isPartial: false)
            })
        developer.ignoreStore = ignore
        app.scan()
        developer.scan()
        try #require(await RoomTestWait.until(timeout: .seconds(10)) { !app.isScanning && !developer.isScanning })
        let detected = try #require(developer.projectScan?.projects.first { $0.id == project.path })
        #expect(detected.partial == (protection == .partial))
        if protection == .midScan {
            #expect(developer.buildSelection.contains(project.path))
            _ = try await ignore.add([(child, nil)])
        }
        let rows = clean.items(cache: app, developer: developer, folderTrash: trash, home: home)
        let eligible = clean.spacePlanCandidates(cache: app, developer: developer, folderTrash: trash, keeps: [], found: [])
        let review = clean.folderSelection(cache: app, developer: developer, found: []).review(using: trash)
        let included = review?.requests.contains { $0.url.standardizedFileURL == build.standardizedFileURL } ?? false
        let expected = protection == .none
        #expect(developer.buildSelection.contains(project.path) == expected)
        #expect(rows.contains { $0.goingBytes > 0 } == expected)
        #expect(included == expected)
        #expect(eligible.count == (expected ? 1 : 0))
    }

    /// One project's dependencies stay while its builds can still go, in every place that picks them.
    @Test func aProjectKeepingItsDependenciesOffersOnlyItsBuildsEverywhere() async throws {
        let name = "RoomKeptDependencies-\(UUID())"
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(name, isDirectory: true).resolvingSymlinksInPath()
        let project = home.appendingPathComponent("Studio/Project", isDirectory: true)
        let dependencies = project.appendingPathComponent("node_modules", isDirectory: true)
        let output = project.appendingPathComponent(".next", isDirectory: true)
        let suite = roomTestSuite(name)
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: home)
        }
        let old = Date().addingTimeInterval(-60 * 86_400)
        for folder in [dependencies, output] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        let package = project.appendingPathComponent("package.json")
        try Data("{}".utf8).write(to: package)
        try Data("build".utf8).write(to: output.appendingPathComponent("BUILD_ID"))
        for i in 0..<9 {
            for folder in [dependencies, output] {
                let url = folder.appendingPathComponent("sample-\(i)")
                try Data(repeating: UInt8(i), count: 270_000).write(to: url)
                try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: url.path)
            }
        }
        for url in [output.appendingPathComponent("BUILD_ID"), dependencies, output, package, project] {
            try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: url.path)
        }
        let state = RoomStateStore(directory: home.appendingPathComponent("state"))
        let ignore = RoomIgnoreStore(state: state)
        let access = RoomFileAccess(defaults: defaults)
        let trash = RoomFolderTrashModel(home: home, directory: home.appendingPathComponent("folder-receipts"),
            trash: { _ in throw CocoaError(.featureUnsupported) })
        let clean = RoomCleanUpModel()
        let engine = CacheEngine(configuration: .init(roots: [], homeDirectory: home),
            activityDirectory: home.appendingPathComponent("cache-receipts"), processProvider: { [] },
            trashProvider: { _ in throw CocoaError(.featureUnsupported) })
        let app = RoomViewModel(engine: engine, cachesCheckStore: .init(defaults: defaults), ignoreStore: ignore,
            access: access, findInstallers: { [] })
        let developer = RoomDeveloperModel(access: access, defaults: defaults,
            unreferencedStore: .init(directory: home.appendingPathComponent("unreferenced")), home: home,
            discovery: .standard, scanner: { _, _ in
                DeveloperResourcesReport(id: UUID(), scannedAt: Date(), androidDevices: [], gradleResources: [],
                    projectWrappers: [], issues: [], cancelled: false, isPartial: false)
            })
        developer.ignoreStore = ignore
        app.scan()
        developer.scan()
        try #require(await RoomTestWait.until(timeout: .seconds(10)) { !app.isScanning && !developer.isScanning })
        let found = try #require(developer.projectScan?.projects.first { $0.id == project.path })
        let whole = found.buildBytes
        let buildsOnly = RoomDeveloperBuildFolders.sum(found.buildFolders.filter { $0.name == ".next" }.map(\.bytes))
        try #require(buildsOnly > 0 && buildsOnly < whole)

        // Before: everything in the project goes.
        #expect(clean.spacePlanCandidates(cache: app, developer: developer, folderTrash: trash, keeps: [], found: [])
            .first?.buildFolders?.count == 2)

        developer.setKeepsDependencies(true, of: project.path)
        let rows = clean.items(cache: app, developer: developer, folderTrash: trash, home: home)
        let candidates = clean.spacePlanCandidates(cache: app, developer: developer, folderTrash: trash, keeps: [], found: [])
        let review = try #require(clean.folderSelection(cache: app, developer: developer, found: []).review(using: trash))
        let urls = review.requests.map { $0.url.standardizedFileURL }
        #expect(developer.buildSelection.contains(project.path))
        #expect(candidates.count == 1 && candidates.first?.buildFolders?.map(\.name) == [".next"])
        #expect(candidates.first?.bytes == buildsOnly)
        #expect(rows.first { $0.kind == .developer }?.bytes == buildsOnly)
        #expect(urls.contains(output.standardizedFileURL) && !urls.contains(dependencies.standardizedFileURL))

        // Letting them go again brings the whole project back.
        developer.setKeepsDependencies(false, of: project.path)
        #expect(clean.spacePlanCandidates(cache: app, developer: developer, folderTrash: trash, keeps: [], found: [])
            .first?.buildFolders?.count == 2)
    }
    #endif
}
