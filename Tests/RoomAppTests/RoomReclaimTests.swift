import Foundation
@testable import RoomCore
import Synchronization
import Testing
@testable import RoomApp

struct RoomReclaimTests {
    private let ordinary = ReclaimEstimate(allocated: 2_000_000_000, comesBackNow: 2_000_000_000, complete: true)
    private let shared = ReclaimEstimate(allocated: 3_000_000_000, comesBackNow: 1_200_000_000, complete: true)

    @Test func withoutSnapshotsTheReviewUsesPrivateBytesAndAlwaysSaysUpTo() {
        let free: Int64 = 5_000_000_000
        let plain = RoomReviewReclaim([ordinary], snapshots: 0, scannedBytes: ordinary.allocated)
        let mixed = RoomReviewReclaim([ordinary, shared], snapshots: 0, scannedBytes: ordinary.allocated + shared.allocated)
        #expect(plain.afterTrash(freeBytes: free) == "Up to 7 GB once you empty Trash")
        #expect(plain.summary == nil)
        #expect(mixed.afterTrash(freeBytes: free) == "Up to 8 GB once you empty Trash")
        #expect(mixed.summary == "Copies that share space can give back more if they all move.")
    }

    @Test(arguments: [1 as Int?, nil])
    func snapshotsPresentOrUnknownUseTheScannedAllocationAndOneSummary(_ snapshots: Int?) {
        let review = RoomReviewReclaim([shared, shared], snapshots: snapshots, scannedBytes: 6_000_000_000)
        #expect(review.bytes == 6_000_000_000)
        #expect(review.afterTrash(freeBytes: 5_000_000_000) == "Up to 11 GB once you empty Trash")
        #expect(review.summary == "Local snapshots may keep some of this until they expire, usually within a day.")
        #expect(RoomReclaimWords.note(shared, snapshots: snapshots, hidden: false) == nil)
        #expect(RoomReviewReclaim([ordinary], snapshots: snapshots, scannedBytes: ordinary.allocated).summary == nil)
    }

    @Test func theReviewRoundsBothFiguresDownAndUsesWordsForAnUnchangedFigure() {
        let free: Int64 = 5_800_000_000
        let none = ReclaimEstimate(allocated: 3_000_000_000, comesBackNow: 0, complete: true)
        let little = ReclaimEstimate(allocated: 3_000_000_000, comesBackNow: 100_000_000, complete: true)
        #expect(RoomReviewReclaim.freeFigure(free) == "5 GB")
        #expect(RoomReviewReclaim([none], snapshots: 0, scannedBytes: 3_000_000_000).afterTrash(freeBytes: free)
                == "No extra space right away")
        #expect(RoomReviewReclaim([little], snapshots: 0, scannedBytes: 3_000_000_000).afterTrash(freeBytes: free)
                == "Little extra space right away")
        #expect(RoomReviewReclaim([ordinary], snapshots: 0, scannedBytes: ordinary.allocated)
            .afterTrash(freeBytes: free, capacityBytes: free) == "No extra space right away")
    }

    @Test func theReviewOmitsTheFutureFigureWhenPartOfTheSelectionIsUnmeasured() {
        let partial = ReclaimEstimate(allocated: 500_000_000, comesBackNow: 500_000_000, complete: false)
        #expect(RoomReviewReclaim([ordinary, nil], snapshots: 0, scannedBytes: ordinary.allocated).bytes == nil)
        #expect(RoomReviewReclaim([ordinary, partial], snapshots: 0, scannedBytes: ordinary.allocated).bytes == nil)
    }

    @Test func anItemNoteOnlyShowsKnownMaterialLossAndRespectsHide() {
        let partial = ReclaimEstimate(allocated: shared.allocated, comesBackNow: shared.comesBackNow, complete: false)
        #expect(RoomReclaimWords.note(shared, snapshots: 0, hidden: false) == "About 1.2 GB may come back right away")
        #expect(RoomReclaimWords.note(ordinary, snapshots: 0, hidden: false) == nil)
        #expect(RoomReclaimWords.note(shared, snapshots: 0, hidden: true) == nil)
        #expect(RoomReclaimWords.note(partial, snapshots: 0, hidden: false) == nil)
    }

    @Test func aReviewDoesNotCountNestedSelectionsTwice() {
        #expect(RoomReviewReclaim.distinctRoots(["/a/folder/file", "/a/folder", "/a/folder-other"])
                == ["/a/folder", "/a/folder-other"])
    }

    @Test func aSnapshotReadIsSharedEvenWhenTheCountIsUnknown() async {
        let calls = Mutex(0)
        let reader = RoomLocalSnapshots {
            calls.withLock { $0 += 1 }
            return nil
        }
        async let first = reader.value()
        async let second = reader.value()
        let counts = await [first, second]
        #expect(counts.allSatisfy { $0 == nil })
        #expect(calls.withLock { $0 } == 1)
    }

    @Test func aReviewScopeUsesTheNearestApprovedAncestor() {
        let root = URL(fileURLWithPath: "/sample/cache")
        let nested = root.appendingPathComponent("nested")
        let scopes = RoomReclaimScopes([root, nested])
        #expect(scopes.scope(for: nested.appendingPathComponent("item")) == nested)
        #expect(scopes.scope(for: root.appendingPathComponent("item")) == root)
        #expect(scopes.scope(for: URL(fileURLWithPath: "/sample/cache-other/item")) == nil)
    }

    #if !ROOM_APP_STORE
    @Test @MainActor func editingACacheDescendantWithTheSameRootStampWithholdsTheProjection() async throws {
        try await withFixture { root, file in
            let folder = root.appendingPathComponent("cache", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            let nested = folder.appendingPathComponent("entry")
            try FileManager.default.moveItem(at: file, to: nested)
            let catalog = CacheRoot(id: "go-build", title: "Build cache", subtitle: "", symbol: "folder",
                                    category: "developer", url: folder, consequence: "", minimumAge: 0, scope: .folderItself)
            let engine = CacheEngine(configuration: .init(roots: [catalog], homeDirectory: root),
                                     activityDirectory: root.appendingPathComponent("Receipts"), processProvider: { [] },
                                     trashProvider: { _ in throw CocoaError(.featureUnsupported) })
            let report = await engine.scan()
            let entry = try #require(report.groups.first?.eligibleEntries.first)
            let model = RoomViewModel(engine: engine)
            model.debugInstall(report)
            let candidate = try #require(model.cleanupCandidates(matching: [entry.id])[entry.id])
            let scanned = try #require(candidate.identity)
            let rows = model.cleanupRows.filter { $0.entryIDs.contains(entry.id) }
            let snapshot = model.cleanupCandidatesByID
            let cache = RoomReclaimCache(diskDevice: { scanned.device }, measure: { _, _ in ordinary })
            #expect(await cache.review(cacheRows: rows, candidatesByID: snapshot, scopes: [], snapshots: 0).bytes == ordinary.allocated)

            let handle = try FileHandle(forWritingTo: nested)
            try handle.truncate(atOffset: 1)
            try handle.close()
            #expect(Reclaim.rootStatus(folder).map(FileIdentity.init) == scanned)
            #expect(await cache.review(cacheRows: rows, candidatesByID: snapshot, scopes: [], snapshots: 0).bytes == nil)
            #expect(await cache.review(cacheRows: rows, candidatesByID: snapshot, scopes: [], snapshots: nil).bytes == nil)
        }
    }

    @Test @MainActor func aReviewWorkerMeasuresOnlyTheNamedCandidatesAndRefusesAMissingID() async throws {
        try await withFixture { root, file in
            let scanned = FileIdentity(try #require(Reclaim.rootStatus(file)))
            let chosen = RoomCleanupCandidate(id: UUID(), name: "Chosen", url: file, bytes: ordinary.allocated,
                                               identity: scanned, fingerprint: nil, scannedDevice: scanned.device)
            let extra = RoomCleanupCandidate(id: UUID(), name: "Other", url: root.appendingPathComponent("missing"),
                                            bytes: ordinary.allocated, identity: scanned, fingerprint: nil, scannedDevice: scanned.device)
            let snapshot = [chosen.id: chosen, extra.id: extra]
            let worker = RoomReclaimCache(diskDevice: { scanned.device }, measure: { url, _ in
                #expect(!Thread.isMainThread)
                #expect(url == file)
                return ordinary
            })
            var row = RoomCleanupReview.Row(id: "cache", name: "Cache", bytes: ordinary.allocated, consequence: "",
                                            entryIDs: [chosen.id], parentFolders: [])
            #expect(await worker.review(cacheRows: [row], candidatesByID: snapshot, scopes: [], snapshots: 0).bytes == ordinary.allocated)
            row.entryIDs.insert(UUID())
            #expect(await worker.review(cacheRows: [row], candidatesByID: snapshot, scopes: [], snapshots: 0).bytes == nil)
        }
    }

    @Test @MainActor func aCacheReplacedSinceTheScanCannotContributeToTheProjection() async throws {
        try await withFixture { root, file in
            let status = try #require(Reclaim.rootStatus(file))
            let scanned = FileIdentity(status)
            let target = RoomReclaimTarget(url: file, scanned: scanned, bytes: ordinary.allocated)
            let rows = [RoomReviewReclaim.Row(id: .cache("test"), targets: [target])]
            let cache = RoomReclaimCache(diskDevice: { scanned.device }, measure: { _, _ in ordinary })
            #expect(await cache.review(rows, snapshots: 0).bytes == ordinary.allocated)
            try FileManager.default.moveItem(at: file, to: root.appendingPathComponent("original"))
            try Data(repeating: 11, count: 2_097_152).write(to: file)
            #expect(await cache.review(rows, snapshots: 0).bytes == nil)
            #expect(await cache.review(rows, snapshots: nil).bytes == nil)
        }
    }

    @Test @MainActor func aCacheChangedInPlaceSinceTheScanCannotContributeToTheProjection() async throws {
        try await withFixture { _, file in
            let status = try #require(Reclaim.rootStatus(file))
            let scanned = FileIdentity(status)
            let target = RoomReclaimTarget(url: file, scanned: scanned, bytes: ordinary.allocated)
            let rows = [RoomReviewReclaim.Row(id: .cache("test"), targets: [target])]
            let cache = RoomReclaimCache(diskDevice: { scanned.device }, measure: { _, _ in ordinary })
            let handle = try FileHandle(forWritingTo: file)
            try handle.truncate(atOffset: 1)
            try handle.close()
            #expect(await cache.review(rows, snapshots: 0).bytes == nil)
        }
    }

    @Test @MainActor func mixedReviewOnlyMeasuresCheckedRowsAndPreservesWarningIndexes() async throws {
        try await withFixture { root, file in
            let stamp = try #require(FolderTrashEngine.stamp(of: file))
            let missing = FolderTrashRequest(url: root.appendingPathComponent("missing"), bytes: 25,
                                             device: stamp.device, inode: 42)
            let checked = FolderTrashRequest(url: file, bytes: shared.allocated, device: stamp.device,
                                             inode: stamp.inode, expectedStamp: stamp)
            let unavailable = RoomReviewedCaches.Row(id: "omitted", name: "Cache", url: nil, bytes: 620, candidates: [])
            let worker = RoomReclaimCache(diskDevice: { stamp.device }, measure: { _, _ in shared })
            let result = await worker.review(folders: [missing, checked], caches: [unavailable], scopes: [],
                                             snapshots: 0, omitting: [.folder(0), .cache("omitted")])
            #expect(result.measuredGain == shared.comesBackNow)
            #expect(result.rowNotes[.folder(0)] == nil)
            #expect(result.rowNotes[.folder(1)] != nil)
            #expect(result.rowNotes[.cache("omitted")] == nil)
            let withMissing = await worker.review(folders: [missing, checked], caches: [], scopes: [], snapshots: 0)
            #expect(withMissing.measuredGain == nil)
        }
    }

    @Test @MainActor func aSortReviewWithholdsGainAfterAnInPlaceEdit() async throws {
        try await withFixture { _, file in
            let stamp = try #require(FolderTrashEngine.stamp(of: file))
            let request = FolderTrashRequest(url: file, bytes: ordinary.allocated,
                                             device: stamp.device, inode: stamp.inode, expectedStamp: stamp)
            let worker = RoomReclaimCache(diskDevice: { stamp.device }, measure: { _, _ in ordinary })
            #expect(await worker.review(folders: [request], caches: [], scopes: [], snapshots: 0).onDisk)

            let handle = try FileHandle(forWritingTo: file)
            try handle.truncate(atOffset: 1)
            try handle.close()
            #expect(FolderTrashEngine.identity(of: file)?.inode == stamp.inode)
            #expect(!(await worker.review(folders: [request], caches: [], scopes: [], snapshots: 0)).onDisk)
            #expect(!(await worker.review(folders: [request], caches: [], scopes: [], snapshots: nil)).onDisk)
        }
    }

    @Test @MainActor func aCacheOnAnotherDeviceCannotContributeToTheProjection() async throws {
        try await withFixture { _, file in
            let status = try #require(Reclaim.rootStatus(file))
            let scanned = FileIdentity(status)
            let target = RoomReclaimTarget(url: file, scanned: scanned, bytes: ordinary.allocated)
            let cache = RoomReclaimCache(diskDevice: { scanned.device + 1 }, measure: { _, _ in
                Issue.record("An item on another disk should not be measured for this review")
                return ordinary
            })
            let result = await cache.review([.init(id: .cache("test"), targets: [target])], snapshots: 0)
            #expect(!result.onDisk)
            #expect(result.bytes == nil)
        }
    }

    @Test @MainActor func hoveringBrieflyDoesNotReadAndUnsupportedLookupsAreRemembered() async throws {
        try await withFixture { _, file in
            let target = RoomReclaimTarget(url: file)
            let calls = Mutex(0)
            let cache = RoomReclaimCache(measure: { _, _ in
                calls.withLock { $0 += 1 }
                return nil
            })
            let hover = Task { await cache.estimate(target, debounce: .seconds(60)) }
            try await Task.sleep(for: .milliseconds(25))
            hover.cancel()
            #expect(await hover.value == nil)
            #expect(calls.withLock { $0 } == 0)

            #expect(await cache.estimate(target) == nil)
            #expect(await cache.estimate(target) == nil)
            #expect(calls.withLock { $0 } == 1)

            let expires = RoomReclaimCache(failureLifetime: .zero, measure: { _, _ in
                calls.withLock { $0 += 1 }
                return nil
            })
            #expect(await expires.estimate(target) == nil)
            #expect(await expires.estimate(target) == nil)
            #expect(calls.withLock { $0 } == 3)
        }
    }

    @MainActor private func withFixture(_ run: (URL, URL) async throws -> Void) async throws {
        let directory = URL(fileURLWithPath: "/private/tmp/Room-Reclaim-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("item")
        try Data(repeating: 42, count: 1_048_576).write(to: file)
        try await run(directory, file)
    }
    #endif
}
