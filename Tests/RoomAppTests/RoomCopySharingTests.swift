#if !ROOM_APP_STORE
import Darwin
import Foundation
import RoomCore
import Testing
@testable import RoomApp

@MainActor
struct RoomCopySharingTests {
    @MainActor private struct Fixture {
        let home = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("RoomShare-\(UUID())", isDirectory: true)
        var root: URL { home.appendingPathComponent("Downloads", isDirectory: true) }
        func setup() async throws -> ([ExactCopyGroup], RoomFolderTrashModel) {
            for folder in ["Archive", "New", "Third"] {
                let location = root.appendingPathComponent(folder, isDirectory: true)
                try FileManager.default.createDirectory(at: location, withIntermediateDirectories: true)
                try Data(repeating: 9, count: 112_000).write(to: location.appendingPathComponent("Sunset.png"))
                try Data(repeating: 3, count: 144_000).write(to: location.appendingPathComponent("Tide.png"))
            }
            return (await ExactCopyScanner.scan(in: root).groups,
                    RoomFolderTrashModel(home: home, directory: home.appendingPathComponent("records")))
        }
        func remove() { try? FileManager.default.removeItem(at: home) }
    }

    @Test func reviewHonorsTheVisibleGroupsAndExplicitKeeperWithoutBorrowingTrashTicks() async throws {
        let f = Fixture()
        defer { f.remove() }
        let (groups, model) = try await f.setup()
        let filter = await RoomCopySearch.find("sunset", in: groups, root: f.root)
        let shown = try #require(filter.groups.first)
        let keeper = try #require(shown.files.last)
        var choice = RoomCopySelection()
        choice.keep(keeper, in: shown)
        let review = try #require(await choice.sharingReview(groups: filter.groups, root: f.root, model: model, protected: []))
        #expect(review.plan.pairs.count == 2)
        #expect(review.plan.pairs.allSatisfy { $0.source.url == keeper.url })
        #expect(review.labels[keeper.url] == "Third/Sunset.png")
        #expect(review.labels.count == 3)
        #expect(choice.selected.isEmpty)
        var selection = RoomShareSelection()
        #expect(selection.ids.isEmpty && selection.bytes == 0)
        let pair = try #require(review.plan.pairs.first)
        selection.toggle(pair)
        #expect(selection.ids == [pair.id])
        #expect(selection.bytes == pair.bytes)
        selection.toggleAll(review.plan)
        #expect(selection.ids.count == 2 && selection.bytes == review.plan.bytes)
        #expect(!selection.ids.contains(keeper.url))
        selection.toggleAll(review.plan)
        #expect(selection.ids.isEmpty && selection.bytes == 0)
        choice.toggle(shown.files[0], in: shown)
        #expect(await choice.sharingReview(groups: filter.groups, root: f.root, model: model, protected: []) == nil)
    }

    @Test func selectingAGroupPreservesOtherChoicesAndNeverSelectsSources() async throws {
        let f = Fixture()
        defer { f.remove() }
        let (groups, model) = try await f.setup()
        let review = try #require(await RoomCopySelection().sharingReview(groups: groups, root: f.root, model: model, protected: []))
        #expect(review.groups.isEmpty)
        let pairs = review.plan.pairs
        try #require(pairs.count == 4)
        let first = Array(pairs.prefix(2))
        let group = RoomShareReview.Group(id: f.root, title: "Sample", pairs: first, bytes: first.reduce(0) { $0 + $1.bytes })
        var choice = RoomShareSelection()
        choice.toggle(pairs[3])
        choice.toggle(first[0])
        #expect(choice.count(in: group) == 1)
        choice.toggle(group.pairs)
        #expect(choice.count(in: group) == 2)
        #expect(choice.bytes == group.bytes + pairs[3].bytes)
        #expect(choice.ids.isDisjoint(with: pairs.map(\.source.url)))
        choice.toggle(group.pairs)
        #expect(choice.ids == [pairs[3].id] && choice.bytes == pairs[3].bytes)
    }

    @Test func filteringLimitsBulkSelectionAndCountsHiddenSelections() async throws {
        let f = Fixture()
        defer { f.remove() }
        let (groups, model) = try await f.setup()
        let review = try #require(await RoomCopySelection().sharingReview(groups: groups, root: f.root, model: model, protected: []))
        let sunsets = await RoomShareMatches.find("SuNseT", in: review)
        let tides = await RoomShareMatches.find("tide", in: review)
        let none = await RoomShareMatches.find("Unknown", in: review)
        #expect(sunsets.pairs.count == 2 && tides.pairs.count == 2 && none.pairs.isEmpty)
        var choice = RoomShareSelection()
        choice.toggle(sunsets.pairs)
        #expect(choice.ids.count == 2 && sunsets.hidden(choice.ids) == 0)
        #expect(tides.hidden(choice.ids) == 2 && none.hidden(choice.ids) == 2)
        choice.toggle(tides.pairs)
        #expect(choice.bytes == review.plan.bytes && sunsets.hidden(choice.ids) == 2)
        choice.toggle(sunsets.pairs)
        #expect(choice.ids == Set(tides.pairs.map(\.id)) && tides.hidden(choice.ids) == 0)
    }

    @Test func remainingCopiesKeepTheirSourceAndMustStillPassProtections() async throws {
        let f = Fixture()
        defer { f.remove() }
        let (groups, model) = try await f.setup()
        let sunset = try #require(groups.first { $0.files.first?.url.lastPathComponent == "Sunset.png" })
        let engine = model.copySharing
        let plan = await engine.plan(in: f.root, groups: [sunset])
        try #require(plan.pairs.count == 2)
        let first = plan.pairs[0], second = plan.pairs[1]
        let source = first.source.url
        let result = await model.share(plan, selected: [first.id], protected: [])
        #expect(result?.shared == 1)
        let rest = try #require(await engine.remaining(in: plan, excluding: [first.id], protecting: []))
        #expect(rest.pairs.map(\.id) == [second.id])
        #expect(rest.pairs.first?.source.url == source && rest.bytes == second.bytes)
        for held in [source, second.id] {
            #expect(await engine.remaining(in: plan, excluding: [first.id], protecting: [RoomProtectionPath(held.path)]) == nil)
        }
        try Data("new".utf8).write(to: second.id, options: .atomic)
        #expect(await engine.remaining(in: plan, excluding: [first.id], protecting: []) == nil)
        #expect((try Data(contentsOf: second.id)) == Data("new".utf8))
    }

    @Test func sharingBlocksOtherOperationsAndQuitWithoutAWindow() async throws {
        let f = Fixture()
        defer { f.remove() }
        let (groups, folders) = try await f.setup()
        let caches = RoomViewModel(engine: CacheEngine(configuration: .standard,
            activityDirectory: f.home.appendingPathComponent("activity")), folderTrash: folders)
        let delegate = RoomApplicationDelegate()
        delegate.model = caches
        #expect(!delegate.hasRunningFileOperation)

        let review = try #require(await RoomCopySelection().sharingReview(groups: groups, root: f.root,
                                                                        model: folders, protected: []))
        let pair = try #require(review.plan.pairs.first)
        let (progress, continuation) = AsyncStream<Void>.makeStream()
        let finish = DispatchSemaphore(value: 0)
        let task = Task {
            defer { continuation.finish() }
            return await folders.share(review.plan, selected: [pair.id], protected: []) { _ in
                continuation.yield(())
                _ = finish.wait(timeout: .now() + 10)
            }
        }

        var events = progress.makeAsyncIterator()
        let started = await events.next() != nil
        #expect(started)
        #expect(caches.isWorking && !caches.canScan && !caches.canReviewCleanup)
        #expect(delegate.hasRunningFileOperation)
        #expect(!folders.canMove)
        let second = await folders.share(review.plan, selected: [pair.id], protected: [])
        #expect(second == nil)
        finish.signal()
        let result = await task.value
        #expect(result?.shared == 1)
        #expect(!delegate.hasRunningFileOperation && !caches.isWorking && folders.canMove)
    }

    @Test func sharingUsesCleanupLockAndHonorsNewProtectionsWithoutTrashOrHistory() async throws {
        let f = Fixture()
        defer { f.remove() }
        let (groups, model) = try await f.setup()
        let choice = RoomCopySelection()
        let review = try #require(await choice.sharingReview(groups: groups, root: f.root, model: model, protected: []))
        let pair = try #require(review.plan.pairs.first)
        model.otherCleanupBusy = { true }
        #expect(await model.share(review.plan, selected: [pair.id], protected: []) == nil)
        model.otherCleanupBusy = { false }
        let held = try #require(await model.share(review.plan, selected: [pair.id], protected: [.init(pair.source.url.path)]))
        #expect(held.shared == 0 && held.skipped == 1)
        let result = try #require(await model.share(review.plan, selected: [pair.id], protected: []))
        #expect(result.shared == 1 && result.bytes == pair.bytes)
        #expect(model.receipts.isEmpty && model.lastMovedID == nil && model.canMove)
        #expect(FileManager.default.fileExists(atPath: pair.id.path))
        #expect(FileManager.default.fileExists(atPath: pair.source.url.path))
        // No receipt or history. The note of a share under way is gone once it finishes; only its lock stays.
        let records = f.home.appendingPathComponent("records").path
        let left = (try? FileManager.default.contentsOfDirectory(atPath: records)) ?? []
        #expect(left.allSatisfy { $0.hasSuffix(".lock") })
    }

    @Test func pickerShortcutsOnlyOfferLocalWorktreeFoldersAndNeverFollowLinks() async throws {
        let f = Fixture()
        defer { f.remove() }
        let (_, model) = try await f.setup()
        #expect(await model.worktreeShortcuts().isEmpty)
        let worktrees = f.home.appendingPathComponent(".t3/worktrees", isDirectory: true)
        try FileManager.default.createDirectory(at: worktrees, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: f.home.appendingPathComponent(".codex"),
                                                 withDestinationURL: worktrees.deletingLastPathComponent())
        let shortcuts = await model.worktreeShortcuts()
        #expect(shortcuts.map(\.url) == [worktrees])
        #expect(shortcuts.map(\.title) == ["T3 worktrees"])
        #expect(model.copySharing.isWorktreeRoot(worktrees))
        #expect(!model.copySharing.isWorktreeRoot(f.root))
    }
}
#endif
