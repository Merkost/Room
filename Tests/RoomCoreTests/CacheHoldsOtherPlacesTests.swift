import Foundation
import Testing
@testable import RoomCore

/// A listed folder's size leaves out the places Room lists on their own, so the folder must say it holds one.
struct CacheHoldsOtherPlacesTests {
    @Test func aFolderThatHoldsAnotherListedPlaceSaysSo() async throws {
        let base = URL(fileURLWithPath: "/private/tmp", isDirectory: true)
            .appendingPathComponent("RoomHolds-\(UUID().uuidString)", isDirectory: true)
        let hidden = base.appendingPathComponent("hidden", isDirectory: true)
        let models = hidden.appendingPathComponent("studio/models", isDirectory: true)
        for url in [models, hidden.appendingPathComponent("plain", isDirectory: true)] {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }
        try Data("weights".utf8).write(to: models.appendingPathComponent("weights.bin"))
        try Data("notes".utf8).write(to: hidden.appendingPathComponent("studio/notes"))
        try Data("blob".utf8).write(to: hidden.appendingPathComponent("plain/blob"))
        defer { try? FileManager.default.removeItem(at: base) }

        func root(_ id: String, _ url: URL, excluding: [URL] = []) -> CacheRoot {
            CacheRoot(id: id, title: id, subtitle: url.path, symbol: "folder", category: "developer", url: url,
                      consequence: "", cleanupPolicy: .inspectOnly("Inspect only."), excludedURLs: excluding)
        }
        let engine = CacheEngine(configuration: CacheConfiguration(
            roots: [root("models", models), root("discovered-hidden-caches", hidden, excluding: [models])],
            protectedLocations: [], homeDirectory: base), activityDirectory: base.appendingPathComponent("activity"))
        let report = await engine.scan()
        let entries = try #require(report.groups.first { $0.id == "discovered-hidden-caches" }).entries
        #expect(entries.first { $0.name == "studio" }?.holdsOtherPlaces == true)
        #expect(entries.first { $0.name == "plain" }?.holdsOtherPlaces != true)
    }
}
