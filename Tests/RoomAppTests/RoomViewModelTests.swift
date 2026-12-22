import Foundation
import Observation
@testable import RoomCore
import Testing
@testable import RoomApp

@Suite @MainActor
struct RoomViewModelTests {
    @Test func showInTrashFindsOnlyTheMovedCopyEvenWhenTheOriginalLocationIsInUse() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let original = fixture.cache.appendingPathComponent("old-cache")
        let trash = fixture.directory.appendingPathComponent("fixture-trash", isDirectory: true)
        let destination = trash.appendingPathComponent("renamed-in-trash")
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: false)
        let engine = CacheEngine(configuration: fixture.configuration,
            activityDirectory: fixture.directory.appendingPathComponent("activity"), processProvider: { [] },
            fixtureTrashDirectory: trash, trashProvider: { source in
                try FileManager.default.moveItem(at: source, to: destination)
                return destination
            })
        let scan = await engine.scan()
        let receipt = await engine.clean(entryIDs: Set(scan.eligibleEntries.map(\.id)))
        try #require(receipt.trashedCount == 1)
        let model = RoomViewModel(engine: engine, cachesCheckStore: fixture.cachesCheckStore)
        await model.refreshHistory()
        let record = try #require(model.activity.first)
        let ready = try #require(record.details.first { $0.canShowInTrash })
        var shown: [URL] = []
        #expect(await model.revealHistoryItem(ready, in: record, hidden: { false }, show: { shown.append($0) }))
        try Data("newer".utf8).write(to: original)
        await model.refreshHistory()
        let updated = try #require(model.activity.first)
        let blocked = try #require(updated.details.first { $0.restoreState == .occupied })
        #expect(await !model.revealHistoryItem(blocked, in: updated, hidden: { true }, show: { shown.append($0) }))
        var reads = 0
        #expect(await !model.revealHistoryItem(blocked, in: updated, hidden: { reads += 1; return reads > 1 },
                                               show: { shown.append($0) }))
        #expect(await model.revealHistoryItem(blocked, in: updated, hidden: { false }, show: { shown.append($0) }))
        let parked = fixture.directory.appendingPathComponent("parked")
        try FileManager.default.moveItem(at: destination, to: parked)
        try Data("another".utf8).write(to: destination)
        #expect(await !model.revealHistoryItem(blocked, in: updated, hidden: { false }, show: { shown.append($0) }))
        try FileManager.default.removeItem(at: destination)
        try FileManager.default.createSymbolicLink(at: destination, withDestinationURL: parked)
        #expect(await !model.revealHistoryItem(blocked, in: updated, hidden: { false }, show: { shown.append($0) }))
        #expect(shown.map(\.path) == [destination.path, destination.path])
        #expect(try String(contentsOf: original, encoding: .utf8) == "newer")
        #expect(await engine.history().first == receipt)
    }

    @Test func historyRestoresOneCacheEntryAndKeepsTheRemainingChoices() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let second = try fixture.addOldCache(named: "second-cache")
        let first = fixture.cache.appendingPathComponent("old-cache")
        let trash = fixture.directory.appendingPathComponent("fixture-trash", isDirectory: true)
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: false)
        let engine = CacheEngine(configuration: fixture.configuration,
            activityDirectory: fixture.directory.appendingPathComponent("activity"), processProvider: { [] },
            fixtureTrashDirectory: trash, trashProvider: { item in
                let destination = trash.appendingPathComponent(item.lastPathComponent)
                try FileManager.default.moveItem(at: item, to: destination)
                return destination
            })
        let scan = await engine.scan()
        let moved = await engine.clean(entryIDs: Set(scan.eligibleEntries.map(\.id)))
        try #require(moved.trashedCount == 2)
        let model = RoomViewModel(engine: engine, cachesCheckStore: fixture.cachesCheckStore, storePicker: { url, _ in url })
        await model.refreshHistory()
        let record = try #require(model.activity.first)
        let chosen = try #require(record.details.first { $0.path == second.path })
        let one = try #require(record.restorePlan(for: chosen))
        let all = try #require(record.restorePlan)
        #expect(one.count == 1 && all.count == 2)
        #if ROOM_APP_STORE
        await model.prepareStoreRestoreReview(one)
        try #require(model.storeReviewLocations.map(\.path) == [fixture.cache.path])
        for location in model.storeReviewLocations { await model.allowStoreReviewLocation(location) }
        #expect(model.canRunStoreRestore(one))
        #expect(!model.canRunStoreRestore(all))
        #expect(await model.restore(plan: all) == nil)
        #expect(!FileManager.default.fileExists(atPath: second.path))
        #endif
        let result = try #require(await model.restore(plan: one))
        #expect(result.restored == 1 && result.skippedCount == 0)
        #expect(!FileManager.default.fileExists(atPath: first.path))
        #expect(FileManager.default.fileExists(atPath: second.path))
        let partial = try #require(model.activity.first)
        #expect(partial.restoredCount == 1 && partial.canRestore)
        #expect(partial.restorePlan(for: chosen) == nil)
        let returned = try #require(partial.details.first { $0.wasPutBack })
        var revealed: [URL] = []
        #expect(await model.revealHistoryItem(returned, in: partial, hidden: { false }, show: { revealed.append($0) }))
        #expect(revealed.map(\.path) == [second.path])
        #expect(await !model.revealHistoryItem(chosen, in: record, hidden: { false }, show: { revealed.append($0) }))
        #expect(await !model.revealHistoryItem(returned, in: partial, hidden: { true }, show: { revealed.append($0) }))
        var reads = 0
        #expect(await !model.revealHistoryItem(returned, in: partial, hidden: { reads += 1; return reads > 1 },
                                            show: { revealed.append($0) }))
        let parked = fixture.directory.appendingPathComponent("parked")
        try FileManager.default.moveItem(at: second, to: parked)
        try Data("new data".utf8).write(to: second)
        #expect(await !model.revealHistoryItem(returned, in: partial, hidden: { false }, show: { revealed.append($0) }))
        try FileManager.default.removeItem(at: second)
        try FileManager.default.createSymbolicLink(at: second, withDestinationURL: parked)
        #expect(await !model.revealHistoryItem(returned, in: partial, hidden: { false }, show: { revealed.append($0) }))
        #expect(revealed.count == 1)
        try FileManager.default.removeItem(at: second)
        try FileManager.default.moveItem(at: parked, to: second)
        let rest = try #require(partial.restorePlan)
        #expect(rest.count == 1 && rest != one)
        #if ROOM_APP_STORE
        #expect(!model.canRunStoreRestore(rest))
        await model.prepareStoreRestoreReview(rest)
        for location in model.storeReviewLocations { await model.allowStoreReviewLocation(location) }
        #endif
        let again = try #require(await model.restore(plan: rest))
        #expect(again.restored == 1)
        #expect(model.activity.first?.restoredCount == 2)
        #expect(model.activity.first?.restorePlan == nil)
        #expect(FileManager.default.fileExists(atPath: first.path))
    }

    #if !ROOM_APP_STORE
    @Test func historyMatchesTheChosenFolderEvenWhenAnotherDestinationBecomesFree() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let trash = fixture.directory.appendingPathComponent(".Trash", isDirectory: true)
        let paths = ["One", "Two", "Three"].map { fixture.directory.appendingPathComponent("\($0)/Build", isDirectory: true) }
        for directory in paths + [trash] { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
        let folders = RoomFolderTrashModel(home: fixture.directory, directory: fixture.directory.appendingPathComponent("receipts")) { source in
            let destination = trash.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.moveItem(at: source, to: destination)
            return destination
        }
        let savedPaths = paths.map { $0.standardizedFileURL.path }
        let review = try #require(folders.review(paths.map { (url: $0, name: "Build", bytes: 1024, scanned: .live($0)) }))
        let moved = try #require(await folders.move(review))
        try #require(moved.movedCount == 3)
        try FileManager.default.createDirectory(at: paths[0], withIntermediateDirectories: false)
        await folders.look()
        let record = try #require(folders.activity.first)
        #expect(record.details.map(\.id) == folders.activity.first?.details.map(\.id))
        #expect(record.restoreTitle == "Restore 2")
        let blocked = try #require(record.details.first { $0.path == savedPaths[0] })
        #expect(record.restorePlan(for: blocked) == nil)
        let chosen = try #require(record.details.first { $0.path == savedPaths[1] })
        let one = try #require(record.restorePlan(for: chosen))
        let model = RoomViewModel(cachesCheckStore: fixture.cachesCheckStore, folderTrash: folders)
        var shown: [URL] = []
        let older = try #require(moved.items.first { $0.originalPath == savedPaths[0] }?.trashPath)
        #expect(await model.revealHistoryItem(blocked, in: record, hidden: { false }, show: { shown.append($0) }))
        #expect(shown.map(\.path) == [older])
        let result = try #require(await model.restore(plan: one))
        #expect(await !model.revealHistoryItem(chosen, in: record, hidden: { false }, show: { shown.append($0) }))
        #expect(shown.count == 1)
        #expect(result.restored == 1 && result.skippedCount == 0)
        let partial = try #require(folders.activity.first)
        #expect(partial.waitingBytes == 2048 && partial.restoredCount == 1)
        let restoredFolder = try #require(partial.details.first { $0.wasPutBack })
        #expect(await partial.verifiedRestoredURL(for: restoredFolder)?.path == savedPaths[1])
        #expect(await partial.verifiedRestoredURL(for: blocked) == nil)
        let remaining = try #require(partial.restorePlan)
        #expect(remaining.count == 1 && remaining != one)
        try FileManager.default.removeItem(at: paths[0])
        let again = try #require(await model.restore(plan: remaining))
        #expect(again.restored == 1 && again.skippedCount == 0)
        #expect(!FileManager.default.fileExists(atPath: paths[0].path))
        #expect(FileManager.default.fileExists(atPath: paths[1].path))
        #expect(FileManager.default.fileExists(atPath: paths[2].path))
        #expect(folders.activity.first?.waitingBytes == 1024)
        #expect(folders.activity.first?.restoreTitle == "Restore")
    }
    #endif

    @Test func reviewDeselectsAPartialSourceWhileTheGridCanSelectAll() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        _ = try fixture.addOldCache(named: "second-cache")
        let model = RoomViewModel(engine: CacheEngine(configuration: fixture.configuration,
            activityDirectory: fixture.directory.appendingPathComponent("activity")), cachesCheckStore: fixture.cachesCheckStore)
        model.scan()
        try await waitForScan(model)
        let source = try #require(model.sources.first)
        let items = model.cleanupCandidates(for: source.id)
        try #require(items.count == 2)

        model.toggleEntrySelection(id: items[1].id, sourceID: source.id)
        #expect(model.selectedEntryIDs == [items[0].id] && model.partiallySelectedSource(source.id))
        model.setSelection(id: source.id, selected: false)
        #expect(model.selection.isEmpty && model.selectedEntryIDs.isEmpty && model.selectedBytes == 0)
        #expect(!model.canReviewCleanup)

        model.setSelection(id: source.id, selected: true)
        #expect(model.selectedEntryIDs == Set(items.map(\.id)))
        model.toggleEntrySelection(id: items[1].id, sourceID: source.id)
        model.toggleSelection(id: source.id)
        #expect(model.selectedEntryIDs == Set(items.map(\.id)))
    }

    @Test func reviewRestoresOnlyTheNamedFilesAndRejectsAnOutdatedList() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        _ = try fixture.addOldCache(named: "second-cache")
        _ = try fixture.addOldCache(named: "third-cache")
        let engine = CacheEngine(configuration: fixture.configuration,
                                 activityDirectory: fixture.directory.appendingPathComponent("activity"))
        let model = RoomViewModel(engine: engine, cachesCheckStore: fixture.cachesCheckStore)
        let report = await engine.scan()
        model.debugInstall(report)
        let source = try #require(model.sources.first)
        let entries = model.cleanupCandidates(for: source.id)
        try #require(entries.count == 3)

        model.toggleEntrySelection(id: entries[2].id, sourceID: source.id)
        let pair = try #require(model.cacheReviewSnapshot)
        let both = try #require(pair.rows.first { $0.id == source.id })
        #expect(both.name == "\(source.name) · 2 of 3")
        #expect(both.selectedBytes == entries[0].bytes + entries[1].bytes)
        try #require(model.setReviewSelection(in: pair, id: source.id, selected: false))
        #expect(model.selectedEntryIDs.isEmpty)
        try #require(model.setReviewSelection(in: pair, id: source.id, selected: true))
        #expect(model.selectedEntryIDs == [entries[0].id, entries[1].id])

        model.toggleEntrySelection(id: entries[1].id, sourceID: source.id)
        let single = try #require(model.cacheReviewSnapshot)
        let row = try #require(single.rows.first { $0.id == source.id })
        #expect(row.name == "\(entries[0].name) · \(source.name)")
        #expect(row.location == entries[0].url.path)
        #expect(row.selectedBytes == entries[0].bytes)
        #expect(row.entryIDs == [entries[0].id])
        let review = RoomCleanupReview(rows: single.rows, selected: single.selected, store: false)
        #expect(model.cleanupReviewIssue(in: single, review: review, hidden: false) == nil)
        #expect(model.cleanupReviewIssue(in: single, review: review, hidden: true)?.contains("Show names") == true)
        try #require(model.setReviewSelection(in: single, id: source.id, selected: false))
        try #require(model.setReviewSelection(in: single, id: source.id, selected: true))
        #expect(model.selectedEntryIDs == row.entryIDs && model.selectedBytes == row.selectedBytes)

        // A mixed review keeps exactly this file if the rest of the list changes.
        model.toggleSelection(id: source.id)
        #expect(model.cleanupReviewIssue(in: single, review: review, hidden: false) != nil)
        let mixed = try #require(single.reclaimRows(in: model).first)
        #expect(mixed.isCurrent && mixed.url == entries[0].url)
        #expect(mixed.entryIDs == row.entryIDs && mixed.bytes == row.selectedBytes)
        #expect(mixed.name == row.name)
        model.toggleEntrySelection(id: entries[0].id, sourceID: source.id)
        #expect(single.reclaimRows(in: model).first?.isCurrent == false)
        // Even a reinstalled report with the same identifier invalidates the old review.
        model.debugInstall(report)
        #expect(!model.isCurrentCleanupReview(single))
        #expect(single.reclaimRows(in: model).first?.isCurrent == false)
        #expect(!model.setReviewSelection(in: pair, id: source.id, selected: false))
        #expect(model.selectedEntryIDs == Set(entries.map(\.id)))
    }

    @Test func eligibleItemsCanBeSelectedIndividuallyAndCannotSurviveARescan() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let second = try fixture.addOldCache(named: "second-cache")
        let model = RoomViewModel(engine: CacheEngine(configuration: fixture.configuration,
            activityDirectory: fixture.directory.appendingPathComponent("activity")), cachesCheckStore: fixture.cachesCheckStore)
        model.scan()
        try await waitForScan(model)
        let source = try #require(model.sources.first)
        let candidates = model.cleanupCandidates(for: source.id)
        #expect(Set(candidates.map(\.name)) == ["old-cache", "second-cache"])
        #expect(model.source(containing: fixture.cache.appendingPathComponent("recent-cache").path)?.id == source.id)
        #expect(model.source(containing: fixture.cache.path + "-different/file") == nil)
        let excluded = try #require(candidates.first { $0.url.path == second.path })
        model.toggleEntrySelection(id: excluded.id, sourceID: source.id)
        #expect(model.partiallySelectedSource(source.id))
        #expect(model.selection == [source.id])
        #expect(model.selectedBytes == source.eligibleBytes - excluded.bytes)
        #expect(!model.selectedEntryIDs.contains(excluded.id))
        #expect(model.cleanupRows.first?.entryIDs == model.selectedEntryIDs)
        #expect(model.cleanupRows.first?.selectedBytes == model.selectedBytes)

        model.scan()
        #expect(model.cleanupCandidates(for: source.id).isEmpty)
        #expect(model.selectedEntryIDs.isEmpty)
        try await waitForScan(model)
        let picked = model.selectedEntryIDs
        model.toggleEntrySelection(id: excluded.id, sourceID: source.id)
        #expect(!picked.isEmpty && model.selectedEntryIDs == picked)
        #expect(!model.partiallySelectedSource(source.id))
    }

    @Test func diskMapReviewUsesExactEligiblePathsAndExpiresOnRescan() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let target = fixture.cache.appendingPathComponent("old-cache")
        let sibling = try fixture.addOldCache(named: "old-cache-other")
        let model = RoomViewModel(engine: CacheEngine(configuration: fixture.configuration,
            activityDirectory: fixture.directory.appendingPathComponent("activity")), cachesCheckStore: fixture.cachesCheckStore)

        #expect(model.mapCleanupAction(at: target) == .check)
        model.scan()
        #expect(model.mapCleanupAction(at: target) == .checking)
        try await waitForScan(model)
        #expect(model.mapCleanupAction(at: target) == .review)
        #expect(model.mapCleanupAction(at: fixture.protected) == .empty)
        #expect(model.makeMapCleanup(at: fixture.cache.appendingPathComponent("recent-cache")) == nil)
        #expect(model.mapCleanupAction(at: fixture.cache, includesContents: false) == nil)
        #expect(model.makeMapCleanup(at: fixture.cache, includesContents: false) == nil)

        let request = try #require(model.makeMapCleanup(at: target, includesContents: false))
        #expect(request.rows.map(\.location) == [target.path])
        let targetIDs = try #require(request.rows.first).entryIDs
        let other = try #require(model.makeMapCleanup(at: sibling))
        let otherIDs = try #require(other.rows.first).entryIDs
        #expect(model.canCleanMapSelection(request, entryIDs: targetIDs))
        #expect(!model.canCleanMapSelection(request, entryIDs: targetIDs.union(otherIDs)))
        let mismatched = RoomMapCleanup(location: target, reportID: request.reportID, rows: other.rows)
        #expect(!model.canCleanMapSelection(mismatched, entryIDs: otherIDs))
        #expect(model.selectedEntryIDs == targetIDs.union(otherIDs))

        model.scan()
        try await waitForScan(model)
        #expect(!model.canCleanMapSelection(request, entryIDs: targetIDs))
    }

    @Test func diskMapReviewStartsAKeptItemUnticked() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        _ = try fixture.addOldCache(named: "another-cache")
        let kept = fixture.cache.appendingPathComponent("old-cache")
        let writer = RoomStateWriter(store: RoomStateStore(directory: fixture.directory.appendingPathComponent("keeps")))
        let keeps = RoomSortStore(writer: writer)
        await keeps.load()
        keeps.remember(.init(url: kept, bytes: 1, changedAt: .now, fileCount: 1, kind: .documents, installer: false,
                             stamp: .init(device: 1, inode: 2, modifiedAt: .init(seconds: 1), changedAt: .init(seconds: 1),
                                          isDirectory: true)), at: .now)
        let model = RoomViewModel(engine: CacheEngine(configuration: fixture.configuration,
            activityDirectory: fixture.directory.appendingPathComponent("activity")),
            cachesCheckStore: fixture.cachesCheckStore, sortKeeps: keeps)
        model.scan()
        try await waitForScan(model)

        let review = try #require(model.makeMapCleanup(at: fixture.cache))
        #expect(review.rows.count > 1)
        #expect(review.unticked == Set(review.rows.filter { $0.location == kept.path }.map(\.id)))
        #expect(!review.unticked.isEmpty)
        await writer.flush(deadline: .seconds(5))
    }

    #if !ROOM_APP_STORE
    @Test func diskMapCleanupMovesOnlyReviewedItemsAndKeepsOtherCacheSelections() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let unselected = try fixture.addOldCache(named: "unselected-cache")
        let original = fixture.cache.appendingPathComponent("old-cache")
        let trash = fixture.directory.appendingPathComponent("fixture-trash", isDirectory: true)
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: false)
        let engine = CacheEngine(configuration: fixture.configuration,
            activityDirectory: fixture.directory.appendingPathComponent("activity"), processProvider: { [] },
            fixtureTrashDirectory: trash, trashProvider: { item in
                let destination = trash.appendingPathComponent(item.lastPathComponent)
                try FileManager.default.moveItem(at: item, to: destination)
                return destination
            })
        let model = RoomViewModel(engine: engine, cachesCheckStore: fixture.cachesCheckStore)
        model.scan()
        try await waitForScan(model)

        let review = try #require(model.makeMapCleanup(at: fixture.cache))
        let selected = try #require(review.rows.first { $0.location == original.path }).entryIDs
        let retained = try #require(review.rows.first { $0.location == unselected.path }).entryIDs
        await model.cleanMapSelection(review, entryIDs: selected)

        #expect(!FileManager.default.fileExists(atPath: original.path))
        #expect(FileManager.default.fileExists(atPath: unselected.path))
        #expect(FileManager.default.fileExists(atPath: fixture.protected.appendingPathComponent("session").path))
        #expect(model.selectedEntryIDs == retained)
        #expect(model.movedReceipt?.details.map(\.name) == ["old-cache"])
        #expect(model.mapCleanupAction(at: original) == .empty)
        #expect(model.mapCleanupAction(at: unselected) == .review)
        #expect(!model.canCleanMapSelection(review, entryIDs: selected))
    }

    /// The "Moved … to Trash" message and the rating prompt look the receipt up as soon as they hear of the move.
    @Test func theReceiptIsInHistoryByTheTimeTheMoveIsAnnounced() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let trash = fixture.directory.appendingPathComponent("fixture-trash", isDirectory: true)
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: false)
        let engine = CacheEngine(configuration: fixture.configuration,
            activityDirectory: fixture.directory.appendingPathComponent("activity"), processProvider: { [] },
            fixtureTrashDirectory: trash, trashProvider: { item in
                let destination = trash.appendingPathComponent(item.lastPathComponent)
                try FileManager.default.moveItem(at: item, to: destination)
                return destination
            })
        let model = RoomViewModel(engine: engine, cachesCheckStore: fixture.cachesCheckStore)
        model.scan()
        try await waitForScan(model)
        let review = try #require(model.makeMapCleanup(at: fixture.cache))
        let seen = MovedReceipts()
        withObservationTracking { _ = model.movedReceiptID } onChange: {
            Task { @MainActor in seen.bytes.append(model.movedReceipt?.bytes ?? 0) }
        }
        await model.cleanMapSelection(review, entryIDs: Set(review.rows.flatMap(\.entryIDs)))

        #expect(await RoomTestWait.until { !seen.bytes.isEmpty })
        #expect(seen.bytes.allSatisfy { $0 > 0 })
    }

    @Test func onlySelectedItemsMoveAndRestoreDoesNotRescan() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let excluded = try fixture.addOldCache(named: "kept-by-choice")
        let trash = fixture.directory.appendingPathComponent("fixture-trash", isDirectory: true)
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: false)
        let engine = CacheEngine(configuration: fixture.configuration,
            activityDirectory: fixture.directory.appendingPathComponent("activity"), processProvider: { [] },
            fixtureTrashDirectory: trash, trashProvider: { original in
                let destination = trash.appendingPathComponent(original.lastPathComponent)
                try FileManager.default.moveItem(at: original, to: destination)
                return destination
            })
        let model = RoomViewModel(engine: engine, cachesCheckStore: fixture.cachesCheckStore)
        model.scan()
        try await waitForScan(model)
        let source = try #require(model.sources.first)
        let item = try #require(model.cleanupCandidates(for: source.id).first { $0.url.path == excluded.path })
        model.toggleEntrySelection(id: item.id, sourceID: source.id)
        let snapshot = try #require(model.cacheReviewSnapshot)
        let sheet = RoomCleanupReviewSheet(model: model, cacheSnapshot: snapshot)
        try #require(model.setReviewSelection(in: snapshot, id: source.id, selected: false))
        try #require(model.setReviewSelection(in: snapshot, id: source.id, selected: true))
        let reviewed = RoomCleanupReview(rows: snapshot.rows, selected: model.selection, store: false)
        let receipt = try #require(await sheet.moveCaches(reviewed))
        #expect(receipt.trashedCount == 1)
        #expect(!model.isScanning)
        let retained = fixture.cache.appendingPathComponent("recent-cache")
        #expect(FileManager.default.fileExists(atPath: excluded.path))
        #expect(FileManager.default.fileExists(atPath: retained.path))
        let record = try #require(model.activity.first)
        #expect(record.itemCount == 1 && record.details.first?.name == "old-cache")
        await model.restore(record: record)
        #expect(!model.isScanning && model.selectedEntryIDs.isEmpty)
        #expect(model.activity.first?.restoredCount == 1)
        #expect(FileManager.default.fileExists(atPath: fixture.cache.appendingPathComponent("old-cache").path))
    }
    #endif

    @Test func foundSpaceAndEligibleSelectionStayDistinct() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let model = RoomViewModel(engine: CacheEngine(configuration: fixture.configuration,
            activityDirectory: fixture.directory.appendingPathComponent("activity")), cachesCheckStore: fixture.cachesCheckStore)
        model.scan()
        try await waitForScan(model)
        let source = try #require(model.sources.first)
        #expect(model.sources.count == 1)
        #expect(source.bytes > source.eligibleBytes)
        #expect(source.eligibleBytes > 0)
        #expect(model.totalBytes == source.bytes)
        #expect(model.selectedBytes == source.eligibleBytes)
        #expect(model.selection == [source.id])

        model.clearSelection()
        #expect(model.selectedBytes == 0)
        #expect(model.totalBytes == source.bytes)
        model.toggleSelection(id: source.id)
        #expect(model.selectedBytes == source.eligibleBytes)
        model.toggleSelection(id: "not-a-scanned-source")
        #expect(model.selectedBytes == source.eligibleBytes)
    }

    @Test func sourcePathsAndProtectedSizesComeFromTheActualScan() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let model = RoomViewModel(engine: CacheEngine(configuration: fixture.configuration,
            activityDirectory: fixture.directory.appendingPathComponent("activity")), cachesCheckStore: fixture.cachesCheckStore)
        model.scan()
        try await waitForScan(model)
        #expect(model.sources.first?.name == "Codex")
        #expect(model.sources.first?.path == fixture.cache.path)
        #expect(model.sources.first?.previewURL == fixture.cache)
        let protected = try #require(model.protectedSources.first)
        #expect(protected.path == fixture.protected.path)
        #expect(protected.bytes > 0)
        #expect(model.sources.allSatisfy { !$0.path.contains(fixture.protected.lastPathComponent) })
        #expect(model.scanIssues.isEmpty)
        #expect(model.lastScanned != nil)
    }

    @Test func groupedCacheRowsHaveNoPreviewURL() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let other = fixture.directory.appending(path: "second-cache", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: false)
        try Data(repeating: 1, count: 4_096).write(to: other.appending(path: "recent"))
        let root = CacheRoot(id: "codex-second-fixture", title: "Second fixture", subtitle: "", symbol: "terminal",
                             category: "agents", url: other, consequence: "Rebuildable test cache.",
                             guardedProcesses: ["room-preview-fixture"])
        let configuration = CacheConfiguration(roots: fixture.configuration.roots + [root], homeDirectory: fixture.directory)
        let model = RoomViewModel(engine: CacheEngine(configuration: configuration,
            activityDirectory: fixture.directory.appending(path: "activity"), processProvider: { [] }),
            cachesCheckStore: fixture.cachesCheckStore)
        model.scan()
        try await waitForScan(model)

        let source = try #require(model.sources.first)
        #expect(model.sources.count == 1)
        #expect(Set(source.path.components(separatedBy: "\n")) == [fixture.cache.path, other.path])
        #expect(source.previewURL == nil)
        #expect(try #require(model.recentRows.first).previewURL == nil)
    }

    @Test func cancelledRescanKeepsMeasurementsWithoutAllowingCleanup() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let activity = RoomActivityCenter()
        let model = RoomViewModel(engine: CacheEngine(configuration: fixture.configuration,
            activityDirectory: fixture.directory.appendingPathComponent("activity")), cachesCheckStore: fixture.cachesCheckStore,
            activityCenter: activity)
        model.scan()
        try await waitForScan(model)
        let previousID = try #require(model.sources.first?.id)
        #expect(!model.selection.isEmpty)

        model.scan()
        #expect(model.foundSoFar.isEmpty, "the last scan's sizes are not this one's")
        model.cancelScan()
        try await waitForScan(model)
        #expect(!model.sources.isEmpty)
        #expect(model.selection.isEmpty)
        #expect(model.lastScanned == nil)
        #expect(model.isPartialScan)
        #expect(model.clearableBytes == 0)
        #expect(model.canScan)
        #expect(!model.canReviewCleanup)
        model.toggleSelection(id: previousID)
        model.selectRecommended()
        #expect(model.selection.isEmpty)
        if case .stopped = activity.visible {} else { Issue.record("The Activity pill should show the stopped check.") }
    }

    @Test func scanActionDoesNotDependOnCleanupSelection() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let model = RoomViewModel(engine: CacheEngine(configuration: fixture.configuration,
            activityDirectory: fixture.directory.appendingPathComponent("activity")), cachesCheckStore: fixture.cachesCheckStore)
        #expect(model.scanScope == .full)
        #expect(model.canScan)
        #expect(!model.canReviewCleanup)
        model.scan()
        #expect(model.isScanning)
        #expect(model.canScan) // Same control must remain usable as Stop.
        try await waitForScan(model)
        #expect(model.canReviewCleanup)
        model.clearSelection()
        #expect(model.canScan)
        #expect(!model.canReviewCleanup)
        #expect(model.clearableBytes > 0)
        #expect(model.heldBytes > 0)
    }

    #if !ROOM_APP_STORE
    @Test func changingScanScopeKeepsHistoryAndRestoresTheOriginalCatalogue() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let activity = fixture.directory.appendingPathComponent("activity", isDirectory: true)
        let trash = fixture.directory.appendingPathComponent("fixture-trash", isDirectory: true)
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        let engine = CacheEngine(configuration: fixture.configuration, activityDirectory: activity,
            processProvider: { [] }, fixtureTrashDirectory: trash, trashProvider: { original in
                let destination = trash.appendingPathComponent(original.lastPathComponent)
                try FileManager.default.moveItem(at: original, to: destination)
                return destination
            })
        let scan = await engine.scan()
        let receipt = await engine.clean(entryIDs: Set(scan.eligibleEntries.map(\.id)))
        #expect(receipt.trashedCount == 1)
        let model = RoomViewModel(engine: engine, cachesCheckStore: fixture.cachesCheckStore)
        await model.refreshHistory()
        #expect(model.activity.first?.id == receipt.id)
        model.setScanScope(.quick)
        await model.refreshHistory()
        let record = try #require(model.activity.first)
        #expect(record.id == receipt.id)
        await model.restore(record: record)
        // The post-restore rescan belongs to the newly selected production scope.
        // Stop it before it measures anything; this test uses isolated files only.
        model.cancelScan()
        try await waitForScan(model)
        #expect(model.errorMessage == nil)
        #expect(model.activity.first?.restoredCount == 1)
        #expect(try Data(contentsOf: fixture.cache.appendingPathComponent("old-cache")) == Data(repeating: 0x51, count: 32_768))
        #expect(!FileManager.default.fileExists(atPath: trash.appendingPathComponent("old-cache").path))
    }

    #endif

    @Test func packageManagersKeepIndependentReviewSelections() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let yarnCache = fixture.directory.appendingPathComponent("yarn-cache", isDirectory: true)
        try FileManager.default.createDirectory(at: yarnCache, withIntermediateDirectories: true)
        let yarnFile = yarnCache.appendingPathComponent("old-download")
        try Data(repeating: 0x54, count: 16_384).write(to: yarnFile)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-30 * 86_400)], ofItemAtPath: yarnFile.path)
        let configuration = CacheConfiguration(roots: [
            CacheRoot(id: "npm", title: "npm", subtitle: "Downloads", symbol: "shippingbox", category: "developer",
                url: fixture.cache, consequence: "Downloaded packages"),
            CacheRoot(id: "yarn", title: "Yarn", subtitle: "Downloads", symbol: "shippingbox", category: "developer",
                url: yarnCache, consequence: "Downloaded packages")
        ], homeDirectory: fixture.directory)
        let model = RoomViewModel(engine: CacheEngine(configuration: configuration,
            activityDirectory: fixture.directory.appendingPathComponent("activity")), cachesCheckStore: fixture.cachesCheckStore)
        model.scan()
        try await waitForScan(model)
        let npm = try #require(model.sources.first { $0.id == "npm" })
        let yarn = try #require(model.sources.first { $0.id == "yarn" })
        #expect(model.sources.count == 2)
        #expect(npm.name == "npm")
        #expect(yarn.name == "Yarn")
        #expect(model.selectedBytes == npm.eligibleBytes + yarn.eligibleBytes)
        model.toggleSelection(id: npm.id)
        #expect(model.selectedBytes == yarn.eligibleBytes)
        #expect(model.selection == [yarn.id])
    }

    @Test func managedStorageIsClearlyReportedWithoutCleanupSelection() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let reason = "Container images and volumes are managed by their owning tool. Inspect only."
        let configuration = CacheConfiguration(roots: [
            CacheRoot(id: "docker-disk", title: "Docker storage", subtitle: "Managed data", symbol: "externaldrive",
                category: "developer", url: fixture.cache, consequence: reason, cleanupPolicy: .inspectOnly(reason))
        ], homeDirectory: fixture.directory)
        let model = RoomViewModel(engine: CacheEngine(configuration: configuration,
            activityDirectory: fixture.directory.appendingPathComponent("activity")), cachesCheckStore: fixture.cachesCheckStore)
        model.scan()
        try await waitForScan(model)
        let source = try #require(model.sources.first)
        #expect(source.isInspectionOnly)
        #expect(source.name == "Docker storage")
        #expect(source.subtitle.contains("inspect only"))
        #expect(source.bytes > 0)
        #expect(source.eligibleBytes == 0)
        #expect(!source.isAvailable)
        #expect(model.selection.isEmpty)
        #expect(!model.canReviewCleanup)
        #expect(!source.notes.contains("Only unchanged cache items older than seven days"))
    }

    private func waitForScan(_ model: RoomViewModel) async throws {
        let deadline = Date().addingTimeInterval(10)
        while model.isScanning && Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
        #expect(!model.isScanning)
    }
}

@MainActor private final class MovedReceipts {
    var bytes: [Int64] = []
}

private struct Fixture {
    let directory: URL
    let cache: URL
    let protected: URL
    let configuration: CacheConfiguration

    init() throws {
        let root = URL(fileURLWithPath: "/private/tmp/RoomViewModelTests-\(UUID().uuidString)", isDirectory: true)
        directory = root
        cache = root.appendingPathComponent("cache", isDirectory: true)
        protected = root.appendingPathComponent("protected-history", isDirectory: true)
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: protected, withIntermediateDirectories: true)
        let old = cache.appendingPathComponent("old-cache")
        try Data(repeating: 0x51, count: 32_768).write(to: old)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-30 * 86_400)], ofItemAtPath: old.path)
        try Data(repeating: 0x52, count: 65_536).write(to: cache.appendingPathComponent("recent-cache"))
        try Data(repeating: 0x53, count: 16_384).write(to: protected.appendingPathComponent("session"))
        configuration = CacheConfiguration(roots: [
            CacheRoot(id: "codex-fixture", title: "Fixture source", subtitle: "Fixture data", symbol: "terminal",
                category: "agents", url: cache, consequence: "Rebuildable test cache.")
        ], protectedLocations: [
            ProtectedLocation(id: "history", title: "Protected history", url: protected, reason: "User data")
        ], homeDirectory: root)
    }

    @MainActor var cachesCheckStore: RoomCachesCheckStore {
        RoomCachesCheckStore(defaults: UserDefaults(suiteName: roomTestSuite(directory.lastPathComponent))!)
    }

    func addOldCache(named name: String) throws -> URL {
        let item = cache.appendingPathComponent(name)
        try Data(repeating: 0x56, count: 32_768).write(to: item)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-30 * 86_400)], ofItemAtPath: item.path)
        return item
    }

    func remove() {
        UserDefaults(suiteName: roomTestSuite(directory.lastPathComponent))?.removePersistentDomain(forName: roomTestSuite(directory.lastPathComponent))
        try? FileManager.default.removeItem(at: directory)
    }
}
