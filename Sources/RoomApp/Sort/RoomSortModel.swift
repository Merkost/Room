import Darwin
import Foundation
import Observation
import RoomCore

@Observable @MainActor
final class RoomSortModel {
    private(set) var session = RoomSortSession()
    private(set) var isLoading = true
    private(set) var cardID = UUID()
    private(set) var loadedMapRevision: UUID?
    @ObservationIgnored private var loadID = UUID()
    private let store: RoomSortStore
    private let didKeep: (String) -> Void

    init(store: RoomSortStore = .shared, didKeep: @escaping (String) -> Void = { _ in }) {
        self.store = store
        self.didKeep = didKeep
    }

    var keepWriteFailed: Bool { store.writeFailed }

    func invalidateMap() {
        loadID = UUID()
        cardID = UUID()
        loadedMapRevision = nil
        isLoading = true
    }

    func load(map: RoomStoredTree?, revision: UUID?, home: URL, scopes: [URL], ignored: RoomIgnoreStore?,
              trash: RoomFolderTrashModel, now: Date = Date()) async {
        guard !Task.isCancelled else { return }
        invalidateMap()
        guard let map, let revision else { return }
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
        let currentRules = ignored?.rules ?? []
        session.reload(items.filter { item in
            !RoomIgnoreFilter.keeps(path: item.id, rules: currentRules)
                && !currentTrash.contains { RoomSortSearch.overlaps($0, item.id) }
        })
        loadedMapRevision = revision
        isLoading = false
    }

    func choose(_ choice: RoomSortSession.Choice, forCard expected: UUID? = nil, now: Date = Date()) {
        guard !isLoading, expected == nil || expected == cardID, let step = session.choose(choice) else { return }
        cardID = UUID()
        if choice == .keep {
            store.remember(step.item, at: now)
            didKeep(step.item.id)
        }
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

    func isLoaded(revision: UUID?) -> Bool {
        revision != nil && revision == loadedMapRevision && !isLoading
    }

    func canReview(_ pile: [RoomSortItem], revision: UUID?, rules: [RoomIgnoreRule] = [], trashed: Set<String> = []) -> Bool {
        guard !isLoading, revision == loadedMapRevision, !pile.isEmpty, pile == session.pile else { return false }
        let excluded = trashed.union(session.kept.map(\.id))
        return pile.allSatisfy { item in
            !RoomIgnoreFilter.keeps(path: item.id, rules: rules)
                && !excluded.contains { RoomSortSearch.overlaps($0, item.id) }
        }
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
        (try? withoutDatalessMaterialization {
            findLocal(in: tree, root: root, rules: rules, trashed: trashed, keeps: keeps,
                      now: now, activeKeeps: activeKeeps, smallest: smallest, installerReads: installerReads, ownReads: ownReads)
        }) ?? []
    }

    private static func findLocal(in tree: RoomTreeNode, root: URL, rules: [RoomIgnoreRule], trashed: Set<String>,
                                  keeps: [RoomSortKeep], now: Date, activeKeeps: Set<String>, smallest: Int64,
                                  installerReads: Int, ownReads: Int) -> [RoomSortItem] {
        let root = root.standardizedFileURL
        let rootKey = RoomProtectionPath(root.path)
        var ownBudget = ownReads
        var installerBudget = installerReads
        var kept: Set<RoomProtectionPath> = []
        var matching: Set<String> = []
        for record in keeps {
            guard !Task.isCancelled else { return [] }
            let key = RoomProtectionPath(record.path)
            guard record.isCurrent(at: now), rootKey != key, rootKey.contains(key) else { continue }
            let url = URL(fileURLWithPath: record.path, isDirectory: record.stamp.isDirectory)
            if let live = FolderTrashEngine.observe(url, offering: nil, under: root, remaining: &ownBudget) {
                if live.stamp == record.stamp {
                    kept.insert(key)
                    matching.insert(record.path)
                } else if record.sameFileAndModification(as: live.stamp),
                          (live.latestChildChange ?? record.stamp.changedAt) <= record.stamp.changedAt,
                          spellingChanged(at: url) {
                    kept.insert(key)
                }
            } else {
                // A folder we couldn't verify must not come back as part of a larger folder.
                kept.insert(key)
            }
        }
        let blocked = Set(trashed.union(rules.map(\.path)).map(RoomProtectionPath.init))
        let reinstating = activeKeeps.intersection(matching).filter { path in
            let key = RoomProtectionPath(path)
            return !blocked.contains { $0.overlaps(key) }
        }
        let excluded = blocked.union(kept)
        let downloads = root.appendingPathComponent("Downloads", isDirectory: true)
        var installItems: [RoomSortItem] = []
        let installerCutoff = now.addingTimeInterval(-OldInstallerFinder.minimumAge)
        if installerBudget > 0, localSortMetadata(downloads, under: root) != nil {
            for url in OldInstallerFinder.candidates(in: [downloads]) {
                guard installerBudget > 0, !Task.isCancelled else { break }
                let path = url.standardizedFileURL.path
                let key = RoomProtectionPath(path)
                guard !excluded.contains(where: { $0.overlaps(key) && ($0 != key || !reinstating.contains(path)) }),
                      let live = FolderTrashEngine.observe(url, offering: .installer, olderThan: installerCutoff,
                                                          under: root, remaining: &installerBudget),
                      live.bytes >= OldInstallerFinder.smallest else { continue }
                installItems.append(item(url, bytes: live.bytes, changedAt: live.newest, files: live.files,
                                         kind: .archives, installer: true, stamp: live.stamp))
            }
        }
        // If an installer is inside an old folder, offer its neighbours individually. Never offer both a thing
        // and what holds it: those choices could otherwise disagree.
        let separated = excluded.union(installItems.map { RoomProtectionPath($0.id) })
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
        RoomProtectionPath(a).overlaps(RoomProtectionPath(b))
    }

    private static func spellingChanged(at url: URL) -> Bool {
        // APFS changes ctime on rename. The old spelling can still resolve to the same inode.
        guard let actual = realpath(url.path, nil) else { return true }
        defer { free(actual) }
        let name = (String(cString: actual) as NSString).lastPathComponent
        return !name.utf8.elementsEqual(url.lastPathComponent.utf8)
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
