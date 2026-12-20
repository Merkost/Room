#if ROOM_APP_STORE
import CryptoKit
import Foundation
import Synchronization
import Testing
@testable import RoomApp
@testable import RoomCore

@Suite("Store native review boundaries") @MainActor
struct RoomStoreAccessTests {
    @Test func newlyApprovedMapFolderOffersAFreshCheck() async throws {
        let fixture = try StoreAccessFixture()
        defer { fixture.remove() }
        let defaults = try #require(UserDefaults(suiteName: roomTestSuite(fixture.root.lastPathComponent)))
        defer { defaults.removePersistentDomain(forName: roomTestSuite(fixture.root.lastPathComponent)) }
        let access = RoomFileAccess(defaults: defaults)
        _ = try access.remember(fixture.cache)
        let engine = CacheEngine(configuration: .init(roots: [], homeDirectory: fixture.root),
                                 activityDirectory: fixture.root.appendingPathComponent("activity"))
        let model = RoomViewModel(engine: engine, cachesCheckStore: RoomCachesCheckStore(defaults: defaults), access: access)
        model.scan()
        await model.scanTask?.value
        #expect(model.hasReport)
        #expect(model.mapCleanupAction(at: fixture.cache) == .empty)
        let added = try access.remember(fixture.trash)
        model.storeAccessChanged()
        #expect(model.hasReport && model.mapCleanupAction(at: added) == .check)
        #expect(model.mapCleanupAction(at: added, includesContents: false) == .check)
    }

    @Test func menuReviewRequestsOnlyTheParentsOfSelectedVerifiedDownloads() async throws {
        let fixture = try StoreAccessFixture()
        defer { fixture.remove() }
        let npm = fixture.root.appendingPathComponent(".npm", isDirectory: true)
        let base = npm.appendingPathComponent("_cacache/content-v2/sha512", isDirectory: true)
        let defaults = try #require(UserDefaults(suiteName: roomTestSuite(fixture.root.lastPathComponent)))
        defer { defaults.removePersistentDomain(forName: roomTestSuite(fixture.root.lastPathComponent)) }
        let old = Date().addingTimeInterval(-45 * 86_400)
        for value in [UInt8(41), 42, 43] {
            let bytes = Data(repeating: value, count: 16_384)
            let digest = SHA512.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
            let folder = base.appendingPathComponent(String(digest.prefix(2)), isDirectory: true)
                .appendingPathComponent(String(digest.dropFirst(2).prefix(2)), isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let file = folder.appendingPathComponent(String(digest.dropFirst(4)))
            try bytes.write(to: file)
            try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: file.path)
        }
        let engine = CacheEngine(configuration: .store(approvedFolders: [npm], userHome: fixture.root),
                                 activityDirectory: fixture.root.appendingPathComponent("activity"), processProvider: { [] })
        let model = RoomViewModel(engine: engine, cachesCheckStore: RoomCachesCheckStore(defaults: defaults),
                                  access: RoomFileAccess(defaults: defaults))
        model.scan()
        await model.scanTask?.value
        model.selectRecommended()
        let source = try #require(model.sources.first)
        let items = model.cleanupCandidates(for: source.id)
        try #require(items.count == 3)
        model.toggleEntrySelection(id: items[0].id, sourceID: source.id)
        let target = try #require(model.menuReviewTarget)
        let snapshot = try #require(model.menuReview(matching: target))
        let parents = Set(items.dropFirst().map { $0.url.deletingLastPathComponent().path })
        #expect(parents.count == 2)
        #expect(target.bytes == items[1].bytes + items[2].bytes)
        #expect(snapshot.rows.first?.entryIDs == Set(items.dropFirst().map(\.id)))
        #expect(snapshot.rows.first?.parentFolders == parents)
        await model.prepareStoreCleanupReview()
        #expect(model.errorMessage == nil)
        #expect(Set(model.storeReviewLocations.map(\.path)) == parents)
        #expect(model.storeGrantedPaths.isEmpty && !model.canRunStoreCleanup)
        #expect(model.menuReview(matching: target) != nil)
        model.discardStoreReview()
        #expect(items.allSatisfy { FileManager.default.fileExists(atPath: $0.url.path) })
    }

    @Test func replacingAnEqualSizeItemNeedsFreshApprovalWhileNarrowingKeepsIt() async throws {
        let fixture = try StoreAccessFixture()
        defer { fixture.remove() }
        for name in ["first", "second"] {
            try Data(repeating: 0x71, count: 4096).write(to: fixture.cache.appendingPathComponent(name))
        }
        let configuration = CacheConfiguration(roots: [
            CacheRoot(id: "fixture", title: "Fixture", subtitle: "Owned fixture", symbol: "shippingbox",
                category: "developer", url: fixture.cache, consequence: "Rebuildable", minimumAge: 0),
        ], homeDirectory: fixture.root)
        let engine = CacheEngine(configuration: configuration, activityDirectory: fixture.root.appendingPathComponent("activity"))
        let defaults = try #require(UserDefaults(suiteName: roomTestSuite(fixture.root.lastPathComponent)))
        defer { defaults.removePersistentDomain(forName: roomTestSuite(fixture.root.lastPathComponent)) }
        let picker = StorePickerState()
        let model = RoomViewModel(engine: engine, cachesCheckStore: RoomCachesCheckStore(defaults: defaults),
            access: RoomFileAccess(defaults: defaults), storePicker: { _, _ in picker.selected })
        model.scan()
        await model.scanTask?.value
        let source = try #require(model.sources.first)
        let items = model.cleanupCandidates(for: source.id)
        try #require(items.count == 2 && items[0].bytes == items[1].bytes)
        let folder = try #require(items.first?.url.deletingLastPathComponent())
        await model.prepareStoreCleanupReview()
        picker.selected = fixture.root
        await model.allowStoreReviewLocation(folder)
        #expect(model.errorMessage != nil && model.storeGrantedPaths.isEmpty)
        picker.selected = fixture.cache
        await model.allowStoreReviewLocation(folder)
        #expect(model.errorMessage == nil && model.canRunStoreCleanup)

        model.toggleEntrySelection(id: items[1].id, sourceID: source.id)
        #expect(model.storeGrantedPaths == [folder.path] && model.canRunStoreCleanup)
        let priorBytes = model.selectedBytes
        model.toggleEntrySelection(id: items[1].id, sourceID: source.id)
        model.toggleEntrySelection(id: items[0].id, sourceID: source.id)
        #expect(model.selectedBytes == priorBytes)
        #expect(model.selectedEntryIDs == [items[1].id])
        #expect(model.storeGrantedPaths.isEmpty && !model.canRunStoreCleanup)
        await model.allowStoreReviewLocation(folder)
        #expect(model.canRunStoreCleanup)
    }

    @Test func narrowKeepsRemainingGrantsAndEndsDroppedScopes() async throws {
        let fixture = try StoreAccessFixture()
        defer { fixture.remove() }
        let state = StorePickerState()
        let review = RoomStoreFolderReview(picker: { _, _ in state.selected },
            beginScope: { _ in state.starts += 1; return true }, endScope: { _ in state.ends += 1 })
        try review.prepare([fixture.cache, fixture.trash])
        state.selected = fixture.cache
        try await review.allow(fixture.cache)
        state.selected = fixture.trash
        try await review.allow(fixture.trash)
        review.narrow(to: [fixture.cache.path])
        #expect(review.grantedPaths == [fixture.cache.path] && state.ends == 1)
        try review.validate(exactly: [fixture.cache])
        #expect(throws: (any Error).self) { try review.validate(exactly: [fixture.cache, fixture.trash]) }

        try review.add([fixture.cache, fixture.trash])
        #expect(review.grantedPaths == [fixture.cache.path] && !review.allGranted)
        #expect(throws: (any Error).self) { try review.validate(exactly: [fixture.cache, fixture.trash]) }
        try await review.allow(fixture.trash)
        try review.validate(exactly: [fixture.cache, fixture.trash])
        review.discard()
        #expect(state.starts == state.ends)
    }

    @Test func cancelOnThirdApprovalLeavesFilesAndOnlyStillNeededGrants() async throws {
        let fixture = try StoreAccessFixture()
        defer { fixture.remove() }
        let state = StorePickerState()
        let review = RoomStoreFolderReview(picker: { _, _ in state.selected },
            beginScope: { _ in state.starts += 1; return true }, endScope: { _ in state.ends += 1 })
        let parents = [fixture.cache, fixture.trash, fixture.root.appendingPathComponent("last", isDirectory: true)]
        try FileManager.default.createDirectory(at: parents[2], withIntermediateDirectories: false)
        let data = Data([2, 3, 7])
        for parent in parents { try data.write(to: parent.appendingPathComponent("payload")) }
        try review.prepare(parents)
        for parent in parents.prefix(2) {
            state.selected = parent
            try await review.allow(parent)
        }
        state.selected = nil
        try await review.allow(parents[2])
        #expect(!review.allGranted)
        let progress = RoomStoreGrantPlan.queue(locations: review.locations, granted: review.grantedPaths, hidden: false)
        #expect(progress.progress == "2 of 3 allowed" && progress.next == parents[2])
        review.narrow(to: [parents[1].path, parents[2].path])
        #expect(review.grantedPaths == [parents[1].path])
        state.selected = parents[2]
        try await review.allow(parents[2])
        #expect(review.allGranted)
        try review.validate(exactly: [parents[1], parents[2]])
        for parent in parents { #expect(try Data(contentsOf: parent.appendingPathComponent("payload")) == data) }
        review.discard()
        #expect(state.starts == state.ends)
    }

    @Test func exactPhysicalApprovalRejectsParentsLinksAndReplacements() async throws {
        let fixture = try StoreAccessFixture()
        defer { fixture.remove() }
        let state = StorePickerState()
        let review = RoomStoreFolderReview(picker: { _, _ in state.selected },
            beginScope: { _ in state.starts += 1; return true }, endScope: { _ in state.ends += 1 })
        try review.prepare([fixture.cache])
        #expect(!review.allGranted)
        state.selected = fixture.root
        await #expect(throws: (any Error).self) { try await review.allow(fixture.cache) }
        #expect(!review.allGranted && state.starts == state.ends)
        let link = fixture.root.appendingPathComponent("linked-cache")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: fixture.cache)
        state.selected = link
        await #expect(throws: (any Error).self) { try await review.allow(fixture.cache) }
        #expect(!review.allGranted && state.starts == state.ends)
        state.selected = fixture.cache
        try await review.allow(fixture.cache)
        try review.validate(exactly: [fixture.cache])
        #expect(review.allGranted)
        try FileManager.default.moveItem(at: fixture.cache, to: fixture.root.appendingPathComponent("old-cache"))
        try FileManager.default.createDirectory(at: fixture.cache, withIntermediateDirectories: false)
        #expect(throws: (any Error).self) { try review.validate(exactly: [fixture.cache]) }
        review.discard()
        #expect(!review.allGranted && review.locations.isEmpty && state.starts == state.ends)
    }

    @Test func dismissedReviewCannotReceiveAnInFlightPickerGrant() async throws {
        let fixture = try StoreAccessFixture()
        defer { fixture.remove() }
        let state = StorePickerState()
        let review = RoomStoreFolderReview(picker: { _, _ in
            await withCheckedContinuation { state.continuation = $0 }
        }, beginScope: { _ in state.starts += 1; return true }, endScope: { _ in state.ends += 1 })
        try review.prepare([fixture.cache])
        let request = Task { try await review.allow(fixture.cache) }
        for _ in 0..<20 where state.continuation == nil { await Task.yield() }
        let continuation = try #require(state.continuation)
        review.discard()
        continuation.resume(returning: fixture.cache)
        try await request.value
        #expect(review.grantedPaths.isEmpty && state.starts == 0)
    }

    @Test func eligibleScanCannotMoveWithoutExactReviewedWriteGrants() async throws {
        let fixture = try StoreAccessFixture()
        defer { fixture.remove() }
        let data = Data(repeating: 0x71, count: 4096)
        let item = fixture.cache.appendingPathComponent("old-download")
        try data.write(to: item)
        let calls = Mutex(0)
        let configuration = CacheConfiguration(roots: [CacheRoot(id: "fixture-cache", title: "Fixture cache", subtitle: "Owned fixture",
            symbol: "shippingbox", category: "developer", url: fixture.cache, consequence: "Can rebuild", minimumAge: 0)], homeDirectory: fixture.root)
        let engine = CacheEngine(configuration: configuration, activityDirectory: fixture.root.appendingPathComponent("activity"),
            processProvider: { [] }, fixtureTrashDirectory: fixture.trash, trashProvider: { source in
                calls.withLock { $0 += 1 }
                let destination = fixture.trash.appendingPathComponent(source.lastPathComponent)
                try FileManager.default.moveItem(at: source, to: destination)
                return destination
            })
        let defaults = try #require(UserDefaults(suiteName: roomTestSuite(fixture.root.lastPathComponent)))
        defer { defaults.removePersistentDomain(forName: roomTestSuite(fixture.root.lastPathComponent)) }
        let model = RoomViewModel(engine: engine, cachesCheckStore: RoomCachesCheckStore(defaults: defaults))
        model.scan()
        for _ in 0..<200 where model.isScanning { try await Task.sleep(for: .milliseconds(10)) }
        #expect(!model.isScanning)
        #expect(model.scanIssues.isEmpty, "Fixture scan issues: \(model.scanIssues.joined(separator: "; "))")
        let source = try #require(model.sources.first)
        #expect(source.blockedReason == nil, "Unexpected fixture hold: \(source.blockedReason ?? "none")")
        #expect(source.eligibleBytes == Int64(data.count))
        #expect(source.cleanupConsequences == ["Can rebuild"])
        #expect(model.selection == [source.id])
        #expect(model.selectedBytes == Int64(data.count) && model.canReviewCleanup)
        await model.cleanSelected()
        #expect(calls.withLock { $0 } == 0)
        #expect(try Data(contentsOf: item) == data)
        #expect(!model.canRunStoreCleanup)
        await model.prepareStoreCleanupReview()
        #expect(!model.storeReviewLocations.isEmpty && !model.storeAllLocationsGranted)
        await model.cleanSelected()
        #expect(calls.withLock { $0 } == 0)
        #expect(try Data(contentsOf: item) == data)
        let request = try #require(model.makeMapCleanup(at: item))
        let ids = Set(request.rows.flatMap(\.entryIDs))
        await model.prepareStoreMapCleanupReview(request, entryIDs: ids)
        #expect(model.storeReviewLocations.map(\.path) == [fixture.cache.path])
        #expect(!model.hasStoreCleanupApproval(for: ids))
        await model.cleanMapSelection(request, entryIDs: ids)
        #expect(calls.withLock { $0 } == 0)
        #expect(try Data(contentsOf: item) == data)
        model.discardStoreReview()
        // A review that opens with nothing ticked lists no folders until something is ticked.
        await model.prepareStoreMapCleanupReview(request, entryIDs: [])
        #expect(!model.hasStoreCleanupReview)
        await model.prepareStoreMapCleanupReview(request, entryIDs: ids)
        #expect(model.hasStoreCleanupReview)
        model.discardStoreReview()
    }
}

@MainActor private final class StorePickerState {
    var selected: URL?
    var starts = 0
    var ends = 0
    var continuation: CheckedContinuation<URL?, Never>?
}

private struct StoreAccessFixture {
    let root: URL
    let cache: URL
    let trash: URL
    init() throws {
        // Keep the physical spelling: Foundation can rewrite resolved /private/var
        // paths to /var aliases, which the scanner correctly refuses to traverse.
        root = URL(fileURLWithPath: "/private/tmp/Room-StoreAccess-" + UUID().uuidString, isDirectory: true)
        cache = root.appendingPathComponent("cache", isDirectory: true)
        trash = root.appendingPathComponent("fixture-trash", isDirectory: true)
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: false)
    }
    func remove() { try? FileManager.default.removeItem(at: root) }
}
#endif
