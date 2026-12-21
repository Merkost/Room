import Darwin
import Foundation
import CoreGraphics
@testable import RoomCore
import Testing
@testable import RoomApp

struct RoomSortTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test @MainActor func keepDropsOverlappingTicksAndAllowsLaterManualTicks() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let kept = item("Café", root: home)
        let paths = ["Downloads", "Downloads/CAFE\u{301}", "Downloads/Café/child", "Downloads/Café copy"]
        let own = paths.map { UntouchedItem(url: home.appendingPathComponent($0), bytes: 1, changedAt: now, isDirectory: false) }
        let found = own.map {
            RoomFoundRow(item: .init(url: $0.url, place: .appCaches, name: $0.url.lastPathComponent,
                                     bytes: 1, files: 1, modifiedAt: now, reason: nil), category: .cache, tickable: true)
        }
        let cleanUp = RoomCleanUpModel()
        cleanUp.debugInstall(own)
        own.forEach { cleanUp.toggle($0.id) }
        let cache = RoomViewModel()
        found.forEach { cache.found.toggle($0) }
        let diskMap = RoomDiskMapModel()
        diskMap.begin(url: home)
        for path in paths.suffix(2) { diskMap.ticks.toggle(.init(path: path, name: path, bytes: 1, protection: nil)) }
        let writer = RoomStateWriter(store: RoomStateStore(directory: home))
        let developer = RoomDeveloperModel()
        let sort = RoomSortModel(store: RoomSortStore(writer: writer), didKeep: {
            cleanUp.untick(overlapping: $0, cache: cache, diskMap: diskMap, developer: developer)
        })
        sort.debugInstall(RoomSortSession([kept]))
        sort.choose(.keep, forCard: UUID(), now: now)
        #expect(cleanUp.ticked.count == 4)
        sort.choose(.keep, now: now)
        #expect(cleanUp.ticked == [own[3].id])
        #expect(cache.found.ticked == [found[3].id])
        #expect(diskMap.ticks.ticked == [paths[3]])

        cleanUp.toggle(own[1].id)
        cache.found.toggle(found[1])
        diskMap.ticks.toggle(.init(path: paths[0], name: paths[0], bytes: 1, protection: nil))
        #expect(cleanUp.ticked == [own[1].id, own[3].id])
        #expect(cache.found.ticked == [found[1].id, found[3].id])
        #expect(diskMap.ticks.ticked == [paths[0]])
        await writer.flush(deadline: .seconds(5))
    }

    private func item(_ name: String, bytes: Int64 = 60_000_000, installer: Bool = false,
                      root: URL = URL(fileURLWithPath: "/sample")) -> RoomSortItem {
        let url = root.appendingPathComponent("Downloads").appendingPathComponent(name)
        return RoomSortItem(url: url, bytes: bytes, changedAt: now.addingTimeInterval(-100 * 86_400),
                            fileCount: 1, kind: .media, installer: installer,
                            stamp: .init(device: 1, inode: 2, modifiedAt: .init(seconds: 100), changedAt: .init(seconds: 100), isDirectory: false))
    }

    @Test func biggestFirstAndInstallersAppearOnce() {
        let own = item("Setup.dmg", bytes: 90_000_000)
        let installer = item("Setup.dmg", bytes: 80_000_000, installer: true)
        let a = item("A.mov"), b = item("B.mov")
        #expect(RoomSortSession([b, own, a, installer]).queue == [installer, a, b])
    }

    @Test func replacingTheMapCarriesOnlyDecisionsAboutTheSameVersion() {
        let a = item("A"), b = item("B"), c = item("C"), d = item("D")
        var session = RoomSortSession([a, b, c, d])
        session.choose(.trash)
        session.choose(.keep)
        session.choose(.later)
        session.choose(.trash)
        var edited = c
        edited.stamp = .init(device: 1, inode: 2, modifiedAt: .init(seconds: 101),
                             changedAt: .init(seconds: 101), isDirectory: false)
        let added = item("E", bytes: 70_000_000)
        session.reload([added, a, b, edited])
        #expect(session.pile == [a])
        #expect(session.kept == [b])
        #expect(session.later.isEmpty)
        #expect(session.current == added)
        #expect(session.undo()?.item == b)
    }

    @Test @MainActor func hiddenAndReplacedCardsRejectDecisionsAndInvalidateReview() {
        let a = item("A"), b = item("B")
        let model = RoomSortModel()
        model.debugInstall(RoomSortSession([a, b]))
        let originalCard = model.cardID
        model.choose(.trash, forCard: originalCard)
        let pile = model.session.pile
        #expect(model.canReview(pile, revision: nil))
        let rule = RoomIgnoreRule(id: UUID(), path: a.id.lowercased(), accessFolderID: nil, addedAt: now)
        #expect(!model.canReview(pile, revision: nil, rules: [rule]))
        #expect(!model.canReview(pile, revision: nil, trashed: [a.id.lowercased()]))
        model.choose(.trash, forCard: originalCard)
        #expect(model.session.current == b)
        model.undo()
        model.choose(.trash, forCard: originalCard)
        #expect(model.session.current == a)
        model.choose(.trash)
        model.invalidateMap()
        model.choose(.trash)
        model.undo()
        #expect(model.session.pile == pile)
        #expect(!model.canReview(pile, revision: nil))
    }

    @Test @MainActor func aReceiptThatCouldNotFinishWritingSurvivesHistoryReload() async throws {
        guard RoomFolderTrashModel.isAvailable else { return }
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let receipts = root.appendingPathComponent("receipts")
        let source = root.appendingPathComponent("Movies/A.mov")
        let trash = root.appendingPathComponent("Sample Trash", isDirectory: true)
        let writable: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
        defer { try? FileManager.default.setAttributes(writable, ofItemAtPath: receipts.path) }
        for folder in [source.deletingLastPathComponent(), trash] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        try Data([1]).write(to: source)
        let model = RoomFolderTrashModel(home: root, directory: receipts, trash: { url in
            // Leave the pending receipt on disk and make its atomic replacement fail after the move.
            try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: receipts.path)
            let destination = trash.appendingPathComponent(url.lastPathComponent)
            try FileManager.default.moveItem(at: url, to: destination)
            return destination
        })
        let review = try #require(model.review([(url: source, name: "A.mov", bytes: 1, scanned: .live(source))]))
        let receipt = try #require(await model.move(review))
        #expect(receipt.receiptWriteFailed)
        #expect(receipt.canRestore)
        await model.load()
        #expect(model.receipts.first { $0.id == receipt.id } == receipt)
        #expect(model.activity.first { $0.id == receipt.id }?.canRestore == true)
        try FileManager.default.setAttributes(writable, ofItemAtPath: receipts.path)
        _ = await model.restore(receipt.id)
        #expect(FileManager.default.fileExists(atPath: source.path))
    }

    @Test @MainActor func cancelledReviewStopsBeforeReadingCautions() async throws {
        guard RoomFolderTrashModel.isAvailable else { return }
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("Movies/Archive", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data([1]).write(to: folder.appendingPathComponent("key.pem"))
        let model = RoomFolderTrashModel(home: root, directory: root.appendingPathComponent("receipts"))
        let review = try #require(model.review([(url: folder, name: "Archive", bytes: 1, scanned: .live(folder))]))
        let cautions = await Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await model.cautions(for: review)
        }.value
        #expect(cautions.isEmpty)
    }

    @Test @MainActor func terminationFlushWritesKeepAndUndo() async {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let state = RoomStateStore(directory: root)
        let writer = RoomStateWriter(store: state, debounce: .seconds(60))
        let store = RoomSortStore(writer: writer)
        await store.load()
        let original = item("A")
        store.remember(original, at: now)
        #expect(writer.hasPendingWrites)
        await writer.flush(deadline: .seconds(5))
        #expect((await state.load([RoomSortKeep].self, from: .sortKeeps)).value?.map(\.path) == [original.id])
        store.forget(original, at: now)
        #expect(writer.hasPendingWrites)
        await writer.flush(deadline: .seconds(5))
        #expect((await state.load([RoomSortKeep].self, from: .sortKeeps)).value == [])
    }

    @Test @MainActor func repeatedReviewNamesShowTheirParents() {
        let root = URL(fileURLWithPath: "/sample")
        let urls = ["Movies/June/Shot.mov", "Movies/July/Shot.mov", "Movies/Other.mov"].map { root.appendingPathComponent($0) }
        let review = RoomFolderTrashModel.Review(requests: urls.map {
            FolderTrashRequest(url: $0, bytes: 1, device: 1, inode: 1)
        }, names: urls.map(\.lastPathComponent))
        #expect(review.repeatedNameParents.map { $0?.lastPathComponent } == ["June", "July", nil])
    }

    @Test func aPileDotStandsForARoundAmountThatFits() {
        let scale = RoomSortPileScale(totalBytes: 94_700_000_000, pile: [])
        #expect(scale.bytesPerDot == 1_000_000_000)
        #expect(scale.dotCount == 95)
        #expect(RoomSortPileScale(totalBytes: 119_900_000_000, pile: []).dotCount <= RoomSortPileScale.capacity)
        #expect(RoomSortPileScale(totalBytes: 0, pile: []).dotCount == 0)
    }

    @Test func pileUsesTheSameBytesPerDotAsItFills() {
        let first = item("A", bytes: 900_000_000)
        let second = RoomSortItem(url: item("B").url, bytes: 300_000_000, changedAt: now, fileCount: 1,
                                  kind: .archives, installer: false, stamp: first.stamp)
        var session = RoomSortSession([first, second])
        let empty = RoomSortPileScale(totalBytes: session.totalBytes, pile: session.pile)
        session.choose(.trash)
        let partlyFilled = RoomSortPileScale(totalBytes: session.totalBytes, pile: session.pile)
        session.choose(.trash)
        let full = RoomSortPileScale(totalBytes: session.totalBytes, pile: session.pile)
        #expect(empty.bytesPerDot == partlyFilled.bytesPerDot)
        #expect(partlyFilled.bytesPerDot == full.bytesPerDot)
        #expect(partlyFilled.bands.first?.end == Double(full.dotCount) * 0.75)
        #expect(full.bands.map(\.kind) == [.media, .archives])
        #expect(full.bands.last?.end == Double(full.dotCount))
    }

    @Test func largePreviewRequestsPixelsForTheLongerEdge() {
        #expect(RoomThumbnail.pixelSize(for: CGSize(width: 396, height: 276), scale: 2, limit: 1024) == 792)
        #expect(RoomThumbnail.pixelSize(for: CGSize(width: 276, height: 396), scale: 2, limit: 1024) == 792)
    }

    @Test func boundedSortUsesLiveMetadataForFilesAndPackageContents() async throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let movies = root.appendingPathComponent("Movies")
        let package = root.appendingPathComponent("Downloads/Setup.pkg")
        for folder in [movies, package] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        let movie = movies.appendingPathComponent("Sample.mov")
        let content = package.appendingPathComponent("Payload")
        try Data(repeating: 0x61, count: 65_536).write(to: movie)
        try Data(repeating: 0x62, count: 10_485_760).write(to: content)
        let scan = Date()
        let now = scan.addingTimeInterval(400 * 86_400)
        let changed = now.addingTimeInterval(-10 * 86_400)
        let attrs: [FileAttributeKey: Any] = [.modificationDate: changed]
        try FileManager.default.setAttributes(attrs, ofItemAtPath: content.path)
        func node(_ path: String, children: [RoomTreeNode] = []) -> RoomTreeNode {
            .init(name: (path as NSString).lastPathComponent, relativePath: path, allocatedBytes: 90_000_000,
                  fileCount: 97, kindBytes: ["media": 90_000_000], isPartial: false,
                  isDirectory: !children.isEmpty, children: children, other: nil)
        }
        let tree = node("", children: [node("Movies", children: [node("Movies/Sample.mov")])])
        let found = RoomSortSearch.find(in: tree, root: root, rules: [], trashed: [], keeps: [], now: now, smallest: 1)
        let actual = try #require(found.first)
        #expect(found.count == 1)
        #expect(actual.url == movie)
        #expect(actual.bytes == 65_536)
        #expect(actual.fileCount == 1)
        #expect(actual.stamp == FolderTrashEngine.stamp(of: movie))
        let after = now.addingTimeInterval(60 * 86_400)
        let installers = RoomSortSearch.find(in: tree, root: root, rules: [], trashed: [], keeps: [], now: after, smallest: 1)
        let installer = try #require(installers.first { $0.installer })
        #expect(abs(installer.changedAt.timeIntervalSince(changed)) < 0.001)
        #expect(installer.bytes == 10_485_760)
        #expect(installer.fileCount == 1)
        #expect(installer.stamp == FolderTrashEngine.stamp(of: package))
        let rule = RoomIgnoreRule(id: UUID(), path: content.path.uppercased(), accessFolderID: nil, addedAt: after)
        let protected = RoomSortSearch.find(in: tree, root: root, rules: [rule], trashed: [], keeps: [], now: after, smallest: 1)
        let offersInstaller = protected.contains { $0.installer }
        #expect(!offersInstaller)
        let limited = RoomSortSearch.find(in: tree, root: root, rules: [], trashed: [], keeps: [],
                                          now: after, smallest: 1, installerReads: 1, ownReads: 0)
        #expect(limited.isEmpty)
        let cancelled = await Task.detached {
            withUnsafeCurrentTask { $0?.cancel() }
            return RoomSortSearch.find(in: tree, root: root, rules: [], trashed: [], keeps: [], now: after, smallest: 1)
        }.value
        #expect(cancelled.isEmpty)
    }

    @Test @MainActor func loadingANewMapRebuildsTheQueueAndLeavesTheOldReviewBehind() async throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let movies = root.appendingPathComponent("Movies")
        try FileManager.default.createDirectory(at: movies, withIntermediateDirectories: true)
        let a = movies.appendingPathComponent("A.mov"), b = movies.appendingPathComponent("B.mov")
        let data = Data(repeating: 0x61, count: 51_000_000)
        try data.write(to: a)
        try data.write(to: b)
        let trash = RoomFolderTrashModel(home: root, directory: root.appendingPathComponent("receipts"))
        let writer = RoomStateWriter(store: RoomStateStore(directory: root.appendingPathComponent("state")))
        let model = RoomSortModel(store: RoomSortStore(writer: writer))
        let now = Date().addingTimeInterval(400 * 86_400)
        func node(_ path: String, children: [RoomTreeNode] = []) -> RoomTreeNode {
            .init(name: (path as NSString).lastPathComponent, relativePath: path, allocatedBytes: 90_000_000,
                  fileCount: 1, kindBytes: [:], isPartial: false, isDirectory: !children.isEmpty, children: children, other: nil)
        }
        func map(for url: URL, date: Date) -> RoomStoredTree {
            RoomStoredTree(rootID: "sample", displayPath: "~", scannedAt: date, cancelled: false, issueCount: 0,
                           tree: node("", children: [node("Movies", children: [node("Movies/" + url.lastPathComponent)])]))
        }
        let originalRevision = UUID()
        let originalMap = map(for: a, date: now)
        await model.load(map: originalMap, revision: originalRevision,
                         home: root, scopes: [], ignored: nil, trash: trash, now: now)
        #expect(model.isLoaded(revision: originalRevision))
        #expect(model.session.current?.url == a)
        model.choose(.trash)
        let pile = model.session.pile
        let rescannedRevision = UUID()
        #expect(model.canReview(pile, revision: originalRevision))
        #expect(!model.isLoaded(revision: rescannedRevision))
        await model.load(map: originalMap, revision: rescannedRevision,
                         home: root, scopes: [], ignored: nil, trash: trash, now: now)
        #expect(model.session.pile == pile)
        #expect(!model.canReview(pile, revision: originalRevision))
        #expect(model.canReview(pile, revision: rescannedRevision))
        await model.load(map: map(for: b, date: now), revision: UUID(),
                         home: root, scopes: [], ignored: nil, trash: trash, now: now)
        #expect(model.session.current?.url == b)
        #expect(model.session.pile.isEmpty)
        await model.load(map: nil, revision: nil, home: root, scopes: [], ignored: nil, trash: trash, now: now)
        #expect(!model.isLoaded(revision: nil))
    }

    @Test func sortRejectsAStaleMapSizeAndAnInstallerWithNewContents() throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let movies = root.appendingPathComponent("Movies")
        let installer = root.appendingPathComponent("Downloads/Setup.pkg")
        for folder in [movies, installer] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        try Data([1]).write(to: movies.appendingPathComponent("Old.mov"))
        let payload = installer.appendingPathComponent("Payload")
        try Data(repeating: 0x61, count: 10_485_760).write(to: payload)
        let now = Date().addingTimeInterval(400 * 86_400)
        try FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: payload.path)
        func node(_ path: String, children: [RoomTreeNode] = []) -> RoomTreeNode {
            .init(name: (path as NSString).lastPathComponent, relativePath: path, allocatedBytes: 90_000_000,
                  fileCount: 1, kindBytes: [:], isPartial: false, isDirectory: !children.isEmpty, children: children, other: nil)
        }
        let tree = node("", children: [node("Movies", children: [node("Movies/Old.mov")])])
        #expect(RoomSortSearch.find(in: tree, root: root, rules: [], trashed: [], keeps: [], now: now).isEmpty)
    }

    @Test func undoAndLaterPassPreserveThePile() {
        let a = item("A"), b = item("B"), c = item("C")
        var session = RoomSortSession([c, a, b])
        session.choose(.trash)
        session.choose(.later)
        session.choose(.keep)
        #expect(session.current == nil)
        #expect(session.pile == [a])
        #expect(session.kept == [c])
        #expect(session.later == [b])
        #expect(session.undo()?.item == c)
        #expect(session.current == c)
        #expect(session.undo()?.item == b)
        #expect(session.current == b)
        session.choose(.later)
        session.choose(.keep)
        session.retryLater()
        #expect(session.current == b)
        session.choose(.trash)
        #expect(session.pile == [a, b])
        #expect(session.later.isEmpty)
        #expect(session.undo()?.item == b)
        #expect(session.pile == [a])
    }

    @Test func keepExpiresAndAnyStampChangeOffersItAgain() {
        let original = item("A")
        let record = RoomSortKeep(original, keptAt: now)
        #expect(record.matches(original, now: now.addingTimeInterval(179 * 86_400)))
        #expect(!record.matches(original, now: now.addingTimeInterval(180 * 86_400)))
        var edited = original
        edited.stamp = .init(device: 1, inode: 2, modifiedAt: .init(seconds: 101), changedAt: .init(seconds: 100), isDirectory: false)
        #expect(!record.matches(edited, now: now))
        edited.stamp = .init(device: 1, inode: 3, modifiedAt: .init(seconds: 100), changedAt: .init(seconds: 100), isDirectory: false)
        #expect(!record.matches(edited, now: now))
    }

    @Test @MainActor func persistedKeepAndUndo() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let state = RoomStateStore(directory: root)
        let writer = RoomStateWriter(store: state)
        let store = RoomSortStore(writer: writer)
        let original = item("A")
        await store.load()
        store.remember(original, at: now)
        await writer.flush(deadline: .seconds(5))
        let reopened = RoomSortStore(writer: writer)
        await reopened.load()
        #expect(reopened.records.first?.matches(original, now: now) == true)
        store.forget(original, at: now)
        await writer.flush(deadline: .seconds(5))
        #expect((await state.load([RoomSortKeep].self, from: .sortKeeps)).value == [])
    }

    @Test @MainActor func reviewContainsOnlyThePileAndMovedItemsLeaveIt() throws {
        guard RoomFolderTrashModel.isAvailable else { return }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let model = RoomFolderTrashModel(home: root, directory: root.appendingPathComponent("receipts"))
        let original = item("A.dmg", installer: true, root: root)
        let kept = item("B", root: root), later = item("C", root: root), failed = item("D", root: root)
        var session = RoomSortSession([original, kept, later, failed])
        session.choose(.trash)
        session.choose(.keep)
        session.choose(.later)
        session.choose(.trash)
        let review = try #require(model.review(sortPile: session.pile))
        #expect(review.requests.map(\.url) == [failed.url, original.url])
        #expect(review.requests.map(\.offer) == [.untouched, .installer])
        #expect(review.requests.map(\.expectedStamp) == [failed.stamp, original.stamp])
        let receipt = FolderTrashReceipt(id: UUID(), date: now, items: [
            .init(originalPath: original.id, trashPath: "/sample-trash/A", bytes: original.bytes,
                  device: 1, inode: 2, status: .trashed, message: nil),
            .init(originalPath: failed.id, trashPath: nil, bytes: failed.bytes,
                  device: 1, inode: 2, status: .failed, message: "It changed."),
        ], origin: nil)
        var foundTicks = RoomFoundSelection()
        foundTicks.toggle(original.installerRow)
        foundTicks.toggle(later.installerRow)
        foundTicks.removeMoved(receipt)
        #expect(foundTicks.ticked == [later.id])
        session.apply(receipt)
        #expect(!session.queue.contains(original))
        #expect(session.pile == [failed])
        #expect(session.failures[failed.id] == "It changed.")
        #expect(session.undo()?.item == failed)
        #expect(session.undo()?.item == later)
        #expect(session.undo()?.item == kept)
        #expect(session.undo() == nil)
    }

    @Test func privacyAndEditionUseTheSamePresentationAsTheScreen() {
        let file = item("A.mov")
        let hidden = RoomHideState(isOn: true)
        #expect(file.previewURL(hide: hidden) == nil)
        #expect(file.previewURL(hide: .init(isOn: true, isPeeking: true)) == nil)
        #expect(file.spoken(home: URL(fileURLWithPath: "/sample"), now: now, hide: hidden) == "File, hidden")
        #expect(file.spoken(home: URL(fileURLWithPath: "/sample"), now: now, hide: .off).contains("A.mov"))
        let commands = RoomCommandBar.items(values: .init())
        #expect(commands.contains { $0.target == .action(.sortThrough) } == RoomFolderTrashModel.isAvailable)
    }

    @Test func searchLeavesOutNeverSuggestKeptAndTrashedItems() throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        let movies = root.appendingPathComponent("Movies")
        try FileManager.default.createDirectory(at: movies, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let names = ["fresh-to-sort.mov", "kept.mov", "ignored.mov", "trashed.mov", "too-small.mov"]
        let urls = try names.map { name in
            let url = movies.appendingPathComponent(name)
            try Data([1]).write(to: url)
            return url
        }
        let now = Date().addingTimeInterval(400 * 86_400)
        func node(_ path: String, bytes: Int64, children: [RoomTreeNode] = []) -> RoomTreeNode {
            .init(name: (path as NSString).lastPathComponent, relativePath: path, allocatedBytes: bytes,
                  fileCount: 1, kindBytes: [:], isPartial: false, isDirectory: !children.isEmpty, children: children, other: nil)
        }
        let files = names.enumerated().map { index, name in
            node("Movies/" + name, bytes: index < 4 ? 60_000_000 : 0)
        }
        let tree = node("", bytes: 270_000_000, children: [node("Movies", bytes: 270_000_000, children: files)])
        let stamp = try #require(FolderTrashEngine.stamp(of: urls[1]))
        let kept = RoomSortKeep(.init(url: urls[1], bytes: 60_000_000, changedAt: now, fileCount: 1,
                                      kind: .media, installer: false, stamp: stamp), keptAt: now)
        let rule = RoomIgnoreRule(id: UUID(), path: urls[2].path, accessFolderID: nil, addedAt: now)
        func find() -> [URL] {
            RoomSortSearch.find(in: tree, root: root, rules: [rule], trashed: [urls[3].path], keeps: [kept], now: now, smallest: 1)
                .map(\.url)
        }
        #expect(find() == [urls[0]])
        let active = RoomSortSearch.find(in: tree, root: root, rules: [rule], trashed: [urls[3].path], keeps: [kept],
                                         now: now, activeKeeps: [kept.path], smallest: 1)
        #expect(Set(active.map(\.url)) == [urls[0], urls[1]])
        #expect(UntouchedFinder.find(in: tree, root: root, now: now).isEmpty)
        try Data([3, 4]).write(to: urls[1])
        #expect(Set(find()) == [urls[0], urls[1]])
    }

    @Test func caseOnlyRenameKeepsTheItemAndItsContainingFolderOutOfSort() throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("Movies/Clips", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let original = folder.appendingPathComponent("Clip.mov")
        let renamed = folder.appendingPathComponent("clip.mov")
        try Data([1]).write(to: original)
        let now = Date().addingTimeInterval(400 * 86_400)
        let stamp = try #require(FolderTrashEngine.stamp(of: original))
        let kept = RoomSortKeep(.init(url: original, bytes: 4096, changedAt: now, fileCount: 1,
                                      kind: .media, installer: false, stamp: stamp), keptAt: now)
        try #require(rename(original.path, renamed.path) == 0)
        #expect(FolderTrashEngine.identity(of: renamed)?.inode == stamp.inode)
        func node(_ path: String, children: [RoomTreeNode] = []) -> RoomTreeNode {
            .init(name: (path as NSString).lastPathComponent, relativePath: path, allocatedBytes: 90_000_000,
                  fileCount: 1, kindBytes: [:], isPartial: false, isDirectory: !children.isEmpty, children: children, other: nil)
        }
        let clips = node("Movies/Clips", children: [node("Movies/Clips/clip.mov")])
        let tree = node("", children: [node("Movies", children: [clips])])
        func find(rules: [RoomIgnoreRule] = [], keeps: [RoomSortKeep] = []) -> [RoomSortItem] {
            RoomSortSearch.find(in: tree, root: root, rules: rules, trashed: [], keeps: keeps, now: now, smallest: 1)
        }
        #expect(find().map(\.url) == [folder])
        #expect(find(keeps: [kept]).isEmpty)
        let rule = RoomIgnoreRule(id: UUID(), path: original.path, accessFolderID: nil, addedAt: now)
        #expect(find(rules: [rule]).isEmpty)
        #expect(RoomSortSearch.overlaps(original.path, renamed.path))
        if FolderTrashEngine.identity(of: original)?.inode == stamp.inode {
            try Data([2, 3]).write(to: renamed)
            #expect(find(keeps: [kept]).map(\.url) == [folder])
        }
    }

    @Test func aChangedDescendantFailsAndTheOtherItemCanBeRestored() async throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("Movies/Renders", isDirectory: true)
        let inside = folder.appendingPathComponent("Day one.mov")
        let other = root.appendingPathComponent("Movies/Day two.mov")
        let trash = root.appendingPathComponent("Sample Trash", isDirectory: true)
        for directory in [folder, trash] { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
        try Data([1]).write(to: inside)
        try Data([2]).write(to: other)
        let requests = try [folder, other].map { url in
            let stamp = try #require(FolderTrashEngine.stamp(of: url))
            return FolderTrashRequest(url: url, bytes: 1, device: stamp.device, inode: stamp.inode,
                                      offer: .untouched, expectedStamp: stamp)
        }
        let attributes: [FileAttributeKey: Any] = [.modificationDate: Date(timeIntervalSince1970: 1_500_000_000)]
        try FileManager.default.setAttributes(attributes, ofItemAtPath: inside.path)
        let engine = FolderTrashEngine(home: root, directory: root.appendingPathComponent("receipts"), trash: { source in
            let destination = trash.appendingPathComponent(source.lastPathComponent)
            try FileManager.default.moveItem(at: source, to: destination)
            return destination
        }, now: { Date().addingTimeInterval(400 * 86_400) })
        let receipt = try await engine.move(requests)
        #expect(receipt.items.map(\.status) == [.failed, .trashed])
        #expect(receipt.items.first?.message == "It changed since you sorted it. It stays.")
        #expect(FileManager.default.fileExists(atPath: inside.path))
        #expect(await engine.restore(receiptID: receipt.id)?.restoredCount == 1)
        #expect(FileManager.default.fileExists(atPath: other.path))
    }
}
