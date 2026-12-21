import Foundation
import Testing
@testable import RoomApp
@testable import RoomCore

/// From a real cleanup to the next scan: a rebuilt cache is evidence, a restored one is not.
@MainActor struct RoomRegrowthFlowTests {
    #if !ROOM_APP_STORE
    private func fixture() throws -> (root: URL, cache: URL, engine: CacheEngine) {
        let root = URL(fileURLWithPath: "/private/tmp", isDirectory: true)
            .appendingPathComponent("RoomRegrowthFlow-\(UUID())", isDirectory: true)
        let cache = root.appendingPathComponent("yarn-cache", isDirectory: true)
        let trash = root.appendingPathComponent("Trash", isDirectory: true)
        for folder in [cache, trash] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        try Data(repeating: 1, count: 12_000_000).write(to: cache.appendingPathComponent("item"))
        let engine = CacheEngine(configuration: .init(roots: [CacheRoot(id: "yarn-cache", title: "Fixture", subtitle: "",
            symbol: "archivebox", category: "developer", url: cache, consequence: "Re-download", minimumAge: 0)],
            homeDirectory: root), activityDirectory: root.appendingPathComponent("activity"), processProvider: { [] },
            fixtureTrashDirectory: trash, trashProvider: { url in
                let destination = trash.appendingPathComponent(UUID().uuidString)
                try FileManager.default.moveItem(at: url, to: destination)
                return destination
            })
        return (root, cache, engine)
    }

    private func scan(_ model: RoomViewModel) async throws {
        model.scan()
        for _ in 0..<500 where model.isScanning { try await Task.sleep(for: .milliseconds(10)) }
    }

    @Test func aRebuiltCacheShowsInCleanUpAndARestoredOneDoesNot() async throws {
        for restore in [false, true] {
            let (root, cache, engine) = try fixture()
            defer { try? FileManager.default.removeItem(at: root) }
            let suite = roomTestSuite(root.lastPathComponent)
            let defaults = try #require(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let store = RoomRegrowthStore(defaults: defaults)
            let model = RoomViewModel(engine: engine, cachesCheckStore: RoomCachesCheckStore(defaults: defaults), regrowth: store)
            try await scan(model)
            let entry = try #require(await engine.scan().eligibleEntries.first)
            let receipt = await engine.clean(entryIDs: [entry.id])
            if restore {
                _ = await engine.restore(receiptID: receipt.id)
            } else {
                // The tool writes a new copy at the same place.
                try Data(repeating: 2, count: 12_000_000).write(to: cache.appendingPathComponent("item"))
            }
            try await scan(model)   // loads the receipt
            try await scan(model)   // compares with it
            let source = try #require(model.sources.first)
            if restore {
                #expect(model.returnedFast(source.id) == nil, "put back, not grown back")
            } else {
                let back = try #require(model.returnedFast(source.id))
                #expect(back.label == "Back within a day")
                let note = RoomCleanUpModel().items(cache: model, developer: RoomDeveloperModel(defaults: defaults),
                                                    folderTrash: nil, home: root).first { $0.id == source.id }?.note
                #expect(note?.contains("Back within a day last time") == true)
            }
        }
    }
    #endif
}
