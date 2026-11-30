import Foundation
import Testing
@testable import RoomApp
@testable import RoomCore

/// Putting something back is the person saying no. Room keeps listing it and stops ticking it.
@MainActor struct RoomPutBackTests {
    #if !ROOM_APP_STORE
    @Test func aSourcePutBackIsNotTickedAgain() async throws {
        let root = URL(fileURLWithPath: "/private/tmp", isDirectory: true)
            .appendingPathComponent("RoomPutBack-\(UUID())", isDirectory: true)
        let cache = root.appendingPathComponent("npm-old", isDirectory: true)
        let trash = root.appendingPathComponent("Trash", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        for folder in [cache, trash] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        try Data(repeating: 1, count: 4096).write(to: cache.appendingPathComponent("item"))
        let engine = CacheEngine(configuration: .init(roots: [CacheRoot(id: "npm-old", title: "Fixture", subtitle: "",
            symbol: "archivebox", category: "developer", url: cache, consequence: "Re-download", minimumAge: 0)],
            homeDirectory: root), activityDirectory: root.appendingPathComponent("activity"), processProvider: { [] },
            fixtureTrashDirectory: trash, trashProvider: { url in
                let destination = trash.appendingPathComponent(UUID().uuidString)
                try FileManager.default.moveItem(at: url, to: destination)
                return destination
            })
        let suite = root.lastPathComponent
        let defaults = try #require(UserDefaults(suiteName: roomTestSuite(suite)))
        defer { defaults.removePersistentDomain(forName: roomTestSuite(suite)) }
        let model = RoomViewModel(engine: engine, cachesCheckStore: RoomCachesCheckStore(defaults: defaults))
        func check() async throws {
            model.scan()
            for _ in 0..<300 where model.isScanning { try await Task.sleep(for: .milliseconds(10)) }
        }
        try await check()
        let source = try #require(model.sources.first)
        #expect(model.selection == [source.id] && model.putBack.isEmpty)

        let entry = try #require(await engine.scan().eligibleEntries.first)
        let receipt = await engine.clean(entryIDs: [entry.id])
        _ = await engine.restore(receiptID: receipt.id)
        try await check()
        #expect(model.putBack == [source.id])
        #expect(model.selection.isEmpty, "listed, not ticked")
        #expect(model.sources.first?.eligibleBytes ?? 0 > 0)
        #expect(model.suggestedBytes == 0 && model.clearableBytes > 0, "Overview offers only what Room would tick")
        model.selectRecommended()
        #expect(model.selection.isEmpty)
        #expect(RoomViewModel.putBack(await engine.history(), now: Date().addingTimeInterval(91 * 86_400)).isEmpty,
                "after three months Room ticks it again")
    }
    #endif
}
