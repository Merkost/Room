import Foundation
import Observation
import RoomCore

@Observable @MainActor
final class RoomSortModel {
    private(set) var session = RoomSortSession()
    private(set) var isLoading = true
    private let store: RoomSortStore

    init(store: RoomSortStore = .shared) { self.store = store }

    var keepWriteFailed: Bool { store.writeFailed }

    func load(map: RoomStoredTree, home: URL, scopes: [URL], ignored: RoomIgnoreStore?,
              trash: RoomFolderTrashModel, now: Date = Date()) async {
        guard isLoading else { return }
        await ignored?.load()
        await store.load()
        await trash.load()
        guard !Task.isCancelled else { return }

        let rules = ignored?.rules ?? []
        let trashed = trash.trashedPaths
        let keeps = store.records
        let search = Task.detached(priority: .utility) {
            let held = scopes.filter { $0.startAccessingSecurityScopedResource() }
            defer { held.forEach { $0.stopAccessingSecurityScopedResource() } }
            return RoomSortSearch.find(in: map.tree, root: home, rules: rules, trashed: trashed, keeps: keeps, now: now)
        }
        let items = await withTaskCancellationHandler { await search.value } onCancel: { search.cancel() }
        guard !Task.isCancelled else { return }
        session = RoomSortSession(items)
        isLoading = false
    }

    func choose(_ choice: RoomSortSession.Choice, now: Date = Date()) {
        guard let step = session.choose(choice), choice == .keep else { return }
        store.remember(step.item, at: now)
    }

    func undo(now: Date = Date()) {
        guard let step = session.undo(), step.choice == .keep else { return }
        store.forget(step.item, at: now)
    }

    func retryLater() { session.retryLater() }
    func apply(_ receipt: FolderTrashReceipt) { session.apply(receipt) }

    #if DEBUG
    func debugInstall(_ sample: RoomSortSession) {
        session = sample
        isLoading = false
    }
    #endif
}

nonisolated enum RoomSortSearch {
    static func find(in tree: RoomTreeNode, root: URL, rules: [RoomIgnoreRule], trashed: Set<String>,
                     keeps: [RoomSortKeep], now: Date) -> [RoomSortItem] {
        let kept = keeps.lazy.filter { $0.isCurrent(at: now) }.compactMap { record -> String? in
            let url = URL(fileURLWithPath: record.path)
            guard record.path.hasPrefix(root.path + "/"),
                  FolderTrashEngine.stamp(of: url) == record.stamp else { return nil }
            return record.path
        }
        let excluded = trashed.union(rules.map(\.path)).union(kept)
        let downloads = root.appendingPathComponent("Downloads", isDirectory: true)
        let installers = downloads.resolvingSymlinksInPath().path == downloads.path
            ? OldInstallerFinder.find(in: [downloads], now: now) : []
        let installItems: [RoomSortItem] = installers.compactMap { installer in
            guard !excluded.contains(where: { overlaps($0, installer.url.path) }),
                  let stamp = FolderTrashEngine.stamp(of: installer.url) else { return nil }
            return item(installer.url, bytes: installer.bytes, changedAt: installer.changedAt, files: installer.fileCount,
                        kind: .archives, installer: true, stamp: stamp)
        }
        // If an installer is inside an old folder, offer its neighbours individually. Never offer both a thing
        // and what holds it: those choices could otherwise disagree.
        let separated = excluded.union(installItems.map(\.id))
        let untouched = UntouchedFinder.find(in: tree, root: root, excluding: separated, now: now,
                                             smallest: 50_000_000, mostListed: 200, requireRealPaths: true)
        let own: [RoomSortItem] = untouched.compactMap { candidate in
            guard let stamp = FolderTrashEngine.stamp(of: candidate.url), stamp.isDirectory == candidate.isDirectory else { return nil }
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
