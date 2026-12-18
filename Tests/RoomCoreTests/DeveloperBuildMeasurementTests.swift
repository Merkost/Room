import Foundation
import Testing
@testable import RoomCore

struct DeveloperBuildMeasurementTests {
    private struct Fixture {
        let home = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("BuildRead-\(UUID())", isDirectory: true)
        var project: URL { home.appendingPathComponent("Sample", isDirectory: true) }
        var gradle: URL { home.appendingPathComponent(".gradle/caches", isDirectory: true) }
        var xcode: URL { home.appendingPathComponent("DerivedData", isDirectory: true) }
        var scope: DeveloperBuildScope { .init(project: project, shared: [gradle], derivedData: [xcode]) }
        var output: URL { project.appendingPathComponent(".build", isDirectory: true) }

        init() throws {
            for folder in [project, gradle, xcode] {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            }
            try Data().write(to: project.appendingPathComponent("Package.swift"))
        }

        func write(_ url: URL, _ bytes: Int) throws {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(repeating: 97, count: bytes).write(to: url)
        }
        func remove() { try? FileManager.default.removeItem(at: home) }
    }

    @Test func newAndRemovedBuildsAreComparedApartFromSharedCachesAndSources() async throws {
        let f = try Fixture()
        defer { f.remove() }
        let before = try await DeveloperBuildSnapshot.capture(f.scope)
        let clean = try await DeveloperBuildSnapshot.capture(f.scope)
        let unchanged = try #require(before.compared(with: clean))
        #expect(unchanged.project.delta == 0 && unchanged.shared.delta == 0)
        #expect(unchanged.project.changes.isEmpty && unchanged.shared.changes.isEmpty)
        try f.write(f.output.appendingPathComponent("debug/test"), 262_144)
        try f.write(f.project.appendingPathComponent("Sources/Readme.md"), 1_200_000)
        try f.write(f.gradle.appendingPathComponent("version/foo"), 524_288)
        let after = try await DeveloperBuildSnapshot.capture(f.scope)
        let comparison = try #require(before.compared(with: after))
        #expect(comparison.project.changes.map(\.url.path) == [f.output.path])
        #expect(comparison.shared.changes.map(\.url.path) == [f.gradle.path])
        #expect(try #require(comparison.project.delta) > 0)
        #expect(try #require(comparison.shared.delta) > (comparison.project.delta ?? 0))
        try FileManager.default.removeItem(at: f.output)
        let removed = try await DeveloperBuildSnapshot.capture(f.scope)
        let reduced = try #require(after.compared(with: removed))
        #expect(reduced.project.delta == comparison.project.delta.map { -$0 })
        #expect(reduced.shared.delta == 0)
        #expect(FileManager.default.fileExists(atPath: f.project.appendingPathComponent("Sources/Readme.md").path))
    }

    @Test func workspaceEvidenceKeepsUnrelatedDerivedDataOutOfTheProject() async throws {
        let f = try Fixture()
        defer { f.remove() }
        let workspace = f.project.appendingPathComponent("Sample.xcodeproj", isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: false)
        let before = try await DeveloperBuildSnapshot.capture(f.scope)
        for name in ["Sample", "Sample2"] {
            let path = f.home.appendingPathComponent("\(name)/\(name).xcodeproj").path
            let info = try PropertyListSerialization.data(fromPropertyList: ["WorkspacePath": path], format: .xml, options: 0)
            let folder = f.xcode.appendingPathComponent(name + "-hash", isDirectory: true)
            try f.write(folder.appendingPathComponent("Build/debug/test"), 131_072)
            try info.write(to: folder.appendingPathComponent("info.plist"))
        }
        let after = try await DeveloperBuildSnapshot.capture(f.scope)
        let comparison = try #require(before.compared(with: after))
        #expect(comparison.project.changes.map(\.url.lastPathComponent) == ["Sample-hash"])
        #expect(comparison.shared.changes.isEmpty)
    }

    @Test func changedCoverageOrProjectCannotProduceAComparison() async throws {
        let f = try Fixture()
        defer { f.remove() }
        let before = try await DeveloperBuildSnapshot.capture(f.scope)
        let less = try await DeveloperBuildSnapshot.capture(.init(project: f.project))
        #expect(before.compared(with: less) == nil)
        try f.write(f.output.appendingPathComponent("debug/test"), 65_536)
        var limits = DeveloperProjectScanner.Limits()
        limits.maximumEntriesPerFolder = 0
        let partial = try await DeveloperBuildSnapshot.capture(f.scope, limits: limits)
        #expect(before.compared(with: partial)?.project.delta == nil)
        #expect(before.compared(with: partial)?.shared.delta == 0)
        try FileManager.default.moveItem(at: f.project, to: f.home.appendingPathComponent("Original"))
        try f.write(f.project.appendingPathComponent("Package.swift"), 1)
        await #expect(throws: DeveloperBuildSnapshot.Failure.changed) {
            try await DeveloperBuildSnapshot.capture(f.scope, matching: before)
        }
        let replaced = try await DeveloperBuildSnapshot.capture(f.scope)
        #expect(before.compared(with: replaced) == nil)
    }

    @Test func nonFileOrRemoteURLsCannotBecomeLocalRoots() async throws {
        let f = try Fixture()
        defer { f.remove() }
        let remote = try #require(URL(string: "https://example.invalid" + f.project.path))
        let server = try #require(URL(string: "file://example.invalid" + f.gradle.path))
        for scope in [DeveloperBuildScope(project: remote),
                      DeveloperBuildScope(project: f.project, shared: [server]),
                      DeveloperBuildScope(project: f.project, derivedData: [server])] {
            await #expect(throws: DeveloperBuildSnapshot.Failure.unavailable) {
                try await DeveloperBuildSnapshot.capture(scope)
            }
        }
    }

    @Test func overlappingAndLinkedRootsAreRejected() async throws {
        let f = try Fixture()
        defer { f.remove() }
        try f.write(f.output.appendingPathComponent("debug/test"), 65_536)
        await #expect(throws: DeveloperBuildSnapshot.Failure.self) {
            try await DeveloperBuildSnapshot.capture(.init(project: f.project, shared: [f.output]))
        }
        let link = f.home.appendingPathComponent("Alias")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: f.project)
        await #expect(throws: DeveloperBuildSnapshot.Failure.self) {
            try await DeveloperBuildSnapshot.capture(.init(project: link))
        }
        let before = try await DeveloperBuildSnapshot.capture(f.scope)
        try FileManager.default.removeItem(at: f.output)
        try FileManager.default.createSymbolicLink(at: f.output, withDestinationURL: f.gradle)
        let linked = try await DeveloperBuildSnapshot.capture(f.scope)
        #expect(before.compared(with: linked)?.project.delta == nil)
    }
}
