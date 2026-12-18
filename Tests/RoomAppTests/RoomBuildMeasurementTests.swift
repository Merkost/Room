import Foundation
import Testing
@testable import RoomApp
@testable import RoomCore

@MainActor struct RoomBuildMeasurementTests {
    @Test func equalAndOppositeFolderChangesAreDifferentFromAnIdleBuild() async throws {
        let home = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let project = home.appendingPathComponent("Sample", isDirectory: true)
        let first = home.appendingPathComponent("CacheA", isDirectory: true)
        let second = home.appendingPathComponent("CacheB", isDirectory: true)
        for folder in [project, first, second] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        try Data().write(to: project.appendingPathComponent("Package.swift"))
        let file = first.appendingPathComponent("Output")
        try Data(repeating: 46, count: 65_536).write(to: file)
        let scope = DeveloperBuildScope(project: project, shared: [first, second])
        let before = try await DeveloperBuildSnapshot.capture(scope)
        try FileManager.default.moveItem(at: file, to: second.appendingPathComponent("Output"))
        let after = try await DeveloperBuildSnapshot.capture(scope, matching: before)
        let comparison = try #require(before.compared(with: after))
        #expect(comparison.shared.delta == 0 && comparison.shared.changes.count == 2)
        #expect(RoomBuildMeasurement.total(comparison.shared) == "No net change")
        #expect(RoomBuildMeasurement.total(comparison.project) == "No change")
    }

    @Test func comparisonUsesOnlySelectedApprovedLocationsAndLeavesTicksAlone() async throws {
        let suite = roomTestSuite("BuildMeasure-\(UUID())")
        let defaults = try #require(UserDefaults(suiteName: suite))
        let home = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: home)
        }
        let project = home.appendingPathComponent("Sample", isDirectory: true)
        let other = home.appendingPathComponent("Elsewhere", isDirectory: true)
        let gradle = home.appendingPathComponent(".gradle/caches", isDirectory: true)
        for folder in [project, other, gradle] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        try Data().write(to: project.appendingPathComponent("Package.swift"))
        let access = RoomFileAccess(defaults: defaults)
        let model = RoomDeveloperModel(access: access, defaults: defaults, home: home)
        let samples = DeveloperProjectScan(projects: [
            .init(url: project, kinds: [.swiftPackage], buildFolders: [], lastChanged: nil)
        ], partial: false)
        model.debugRemember(project, role: .project)
        model.debugRemember(gradle, role: .gradle)
        model.debugInstall(projects: samples)
        model.keepDependencies = true
        let original = model.buildSelection
        #expect(model.buildProjects.map(\.path) == [project.path])
        #expect(model.buildTools.map(\.url.standardizedFileURL.path) == [gradle.standardizedFileURL.path])
        model.measureBuild(project: other, tools: [])
        #expect(!model.buildMeasurement.busy && model.buildMeasurement.baseline == nil)
        model.measureBuild(project: project, tools: [other])
        #expect(!model.buildMeasurement.busy && model.buildMeasurement.baseline == nil)
        model.measureBuild(project: project, tools: [gradle])
        #expect(await RoomTestWait.until { !model.buildMeasurement.busy })
        let baseline = try #require(model.buildMeasurement.baseline)
        #expect(baseline.scope.shared.map(\.standardizedFileURL.path) == [gradle.standardizedFileURL.path])
        try Data(repeating: 37, count: 65_536).write(to: gradle.appendingPathComponent("activity"))
        model.compareBuild()
        #expect(await RoomTestWait.until { !model.buildMeasurement.busy })
        #expect(model.buildMeasurement.comparison?.project.delta == 0)
        #expect((model.buildMeasurement.comparison?.shared.delta ?? 0) > 0)
        #expect(model.buildSelection == original && model.keepDependencies)
        model.buildMeasurement.reset()
        #expect(model.buildMeasurement.baseline == nil && model.buildMeasurement.comparison == nil)
        model.measureBuild(project: project, tools: [])
        #expect(await RoomTestWait.until { !model.buildMeasurement.busy })
        #expect(model.buildMeasurement.baseline?.scope.shared == [])
        let id = try #require(access.folders.first { $0.url.standardizedFileURL.path == project.standardizedFileURL.path }?.id)
        access.forget(id: id)
        model.accessChanged()
        #expect(model.buildMeasurement.baseline == nil)
        model.compareBuild()
        #expect(model.buildMeasurement.comparison == nil)
        model.measureBuild(project: project, tools: [])
        #expect(!model.buildMeasurement.busy)
    }
}
