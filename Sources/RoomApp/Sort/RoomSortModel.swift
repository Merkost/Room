import Foundation
import Observation
import RoomCore

@Observable @MainActor
final class RoomSortModel {
    private(set) var session = RoomSortSession()
    private(set) var isLoading = true
    private(set) var cardID = UUID()
    private(set) var loadedMapDate: Date?
    @ObservationIgnored private var loadID = UUID()
    private let store: RoomSortStore

    init(store: RoomSortStore = .shared) { self.store = store }

    var keepWriteFailed: Bool { store.writeFailed }

    func invalidateMap() {
        loadID = UUID()
        cardID = UUID()
        loadedMapDate = nil
        isLoading = true
    }

    func load(map: RoomStoredTree?, home: URL, scopes: [URL], ignored: RoomIgnoreStore?,
              trash: RoomFolderTrashModel, now: Date = Date()) async {
        guard !Task.isCancelled else { return }
        invalidateMap()
        guard let map else { return }
        let request = loadID
        await ignored?.load()
        await store.load()
        await trash.load()
        guard !Task.isCancelled, request == loadID else { return }

        let rules = ignored?.rules ?? []
        let trashed = trash.trashedPaths
        let keeps = store.records
        let activeKeeps = Set(session.kept.map(\.id))
        let search = Task.detached(priority: .utility) {
            let held = scopes.filter { $0.startAccessingSecurityScopedResource() }
            defer { held.forEach { $0.stopAccessingSecurityScopedResource() } }
            return RoomSortSearch.find(in: map.tree, root: home, rules: rules, trashed: trashed, keeps: keeps,
                                       now: now, activeKeeps: activeKeeps)
        }
        let items = await withTaskCancellationHandler { await search.value } onCancel: { search.cancel() }
        guard !Task.isCancelled, request == loadID else { return }
        let currentTrash = trash.trashedPaths
        session.reload(items.filter { item in !currentTrash.contains { RoomSortSearch.overlaps($0, item.id) } })
        loadedMapDate = map.scannedAt
        isLoading = false
    }

    func choose(_ choice: RoomSortSession.Choice, forCard expected: UUID? = nil, now: Date = Date()) {
        guard !isLoading, expected == nil || expected == cardID, let step = session.choose(choice) else { return }
        cardID = UUID()
        if choice == .keep { store.remember(step.item, at: now) }
    }

    func undo(now: Date = Date()) {
        guard !isLoading, let step = session.undo() else { return }
        cardID = UUID()
        if step.choice == .keep { store.forget(step.item, at: now) }
    }

    func retryLater() {
        guard !isLoading, session.current == nil, !session.later.isEmpty else { return }
        session.retryLater()
        cardID = UUID()
    }

    func apply(_ receipt: FolderTrashReceipt) {
        let current = session.current
        session.apply(receipt)
        if current != session.current { cardID = UUID() }
    }

    func canReview(_ pile: [RoomSortItem]) -> Bool {
        !isLoading && !pile.isEmpty && pile == session.pile
    }

    #if DEBUG
    func debugInstall(_ sample: RoomSortSession) {
        session = sample
        cardID = UUID()
        isLoading = false
    }
    #endif
}

nonisolated enum RoomSortSearch {
    static func find(in tree: RoomTreeNode, root: URL, rules: [RoomIgnoreRule], trashed: Set<String>,
                     keeps: [RoomSortKeep], now: Date, activeKeeps: Set<String> = [], smallest: Int64 = 50_000_000,
                     installerReads: Int = 25_000, ownReads: Int = 100_000) -> [RoomSortItem] {
        let root = root.standardizedFileURL
        var ownBudget = ownReads
        var installerBudget = installerReads
        var kept: Set<String> = []
        var matching: Set<String> = []
        for record in keeps {
            guard !Task.isCancelled else { return [] }
            guard record.isCurrent(at: now), record.path.hasPrefix(root.path + "/") else { continue }
            let url = URL(fileURLWithPath: record.path)
            if let live = FolderTrashEngine.observe(url, offering: nil, remaining: &ownBudget) {
                if live.stamp == record.stamp {
                    kept.insert(record.path)
                    matching.insert(record.path)
                }
            } else {
                // A folder we couldn't verify must not come back as part of a larger folder.
                kept.insert(record.path)
            }
        }
        let blocked = trashed.union(rules.map(\.path))
        let reinstating = activeKeeps.intersection(matching).filter { path in !blocked.contains { overlaps($0, path) } }
        let excluded = blocked.union(kept)
        let downloads = root.appendingPathComponent("Downloads", isDirectory: true)
        var installItems: [RoomSortItem] = []
        let installerCutoff = now.addingTimeInterval(-OldInstallerFinder.minimumAge)
        if downloads.resolvingSymlinksInPath().path == downloads.path, installerBudget > 0 {
            for url in OldInstallerFinder.candidates(in: [downloads]) {
                guard installerBudget > 0, !Task.isCancelled else { break }
                guard !excluded.contains(where: { overlaps($0, url.path) && ($0 != url.path || !reinstating.contains($0)) }),
                      let live = FolderTrashEngine.observe(url, offering: .installer, olderThan: installerCutoff,
                                                          remaining: &installerBudget),
                      live.bytes >= OldInstallerFinder.smallest else { continue }
                installItems.append(item(url, bytes: live.bytes, changedAt: live.newest, files: live.files,
                                         kind: .archives, installer: true, stamp: live.stamp))
            }
        }
        // If an installer is inside an old folder, offer its neighbours individually. Never offer both a thing
        // and what holds it: those choices could otherwise disagree.
        let separated = excluded.union(installItems.map(\.id))
        let untouched = UntouchedFinder.findForSort(in: tree, root: root, excluding: separated,
                                                   reinstating: reinstating.subtracting(installItems.map(\.id)),
                                                   now: now, smallest: smallest, remaining: &ownBudget)
        guard !Task.isCancelled else { return [] }
        let own = untouched.map { candidate, stamp in
            return item(candidate.url, bytes: candidate.bytes, changedAt: candidate.changedAt, files: candidate.fileCount,
                        kind: candidate.kind.flatMap(StorageKind.init(rawValue:)) ?? .documents, installer: false, stamp: stamp)
        }
        return own + installItems
    }

    static func overlaps(_ a: String, _ b: String) -> Bool {
        a == b || a.hasPrefix(b + "/") || b.hasPrefix(a + "/")
    }

    private static func item(_ url: URL, bytes: Int64, changedAt: Date, files: Int, kind: StorageKind,
                             installer: Bool, stamp: FolderTrashStamp) -> RoomSortItem {
        let url = URL(fileURLWithPath: url.standardizedFileURL.path, isDirectory: stamp.isDirectory)
        return RoomSortItem(url: url, bytes: bytes, changedAt: changedAt, fileCount: files,
                            kind: kind, installer: installer, stamp: stamp)
    }
}

extension RoomFolderTrashModel {
    /// Sort decisions are independent of ticks. Every request uses the identity seen while building the queue.
    func review(sortPile: [RoomSortItem]) -> Review? {
        guard Self.isAvailable else { return nil }
        let stamps = Dictionary(uniqueKeysWithValues: sortPile.map { ($0.id, $0.stamp) })
        let own = review(untouched: sortPile.filter { !$0.installer }.map(\.untouched), stamps: stamps)
        let installers = review(found: sortPile.filter(\.installer).map(\.installerRow), stamps: stamps)
        return .joining([own, installers], chosen: sortPile.map { ($0.url, $0.name) })
    }
}
