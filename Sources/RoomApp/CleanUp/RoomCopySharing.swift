#if !ROOM_APP_STORE
import Darwin
import Foundation
import RoomCore

extension RoomFolderTrashModel {
    /// Check only known locations, never walk home looking for Git folders.
    @concurrent func worktreeShortcuts(projects: [URL] = [], protecting paths: [RoomProtectionPath] = []) async -> [RoomFolderShortcut] {
        let engine = copySharing
        var shortcuts: [RoomFolderShortcut] = []
        var seen = Set<String>()
        func include(_ base: URL, _ path: String, _ name: String) {
            let url = base.appendingPathComponent(path, isDirectory: true).standardizedFileURL
            guard seen.insert(url.path).inserted, !paths.contains(where: { $0.contains(RoomProtectionPath(url.path)) }),
                  engine.isWorktreeRoot(url), let info = localSortMetadata(url, under: home),
                  info.st_mode & S_IFMT == S_IFDIR, info.st_uid == geteuid() else { return }
            shortcuts.append(RoomFolderShortcut(title: name, url: url))
        }
        for folder in [".t3", ".codex", ".claude"] {
            include(home, folder + "/worktrees", folder.dropFirst().capitalized + " worktrees")
        }
        include(home, ".worktrees", "Home worktrees")
        for project in projects where project.standardizedFileURL.path != home.path {
            guard !Task.isCancelled else { return [] }
            include(project, ".worktrees", project.lastPathComponent)
            include(project, ".claude/worktrees", project.lastPathComponent + " · Claude")
        }
        let titles = Dictionary(grouping: shortcuts, by: \.title)
        let ambiguous = shortcuts.filter { (titles[$0.title]?.count ?? 0) > 1 }
        guard !ambiguous.isEmpty else { return shortcuts }
        let labels = RoomCopyOptions.reviewLabels(for: Set(ambiguous.map(\.url)), root: home)
        return shortcuts.map { RoomFolderShortcut(title: labels[$0.url] ?? $0.title, url: $0.url) }
    }
}

nonisolated struct RoomShareReview: Identifiable, Sendable {
    struct Group: Identifiable, Sendable {
        let id: URL
        let title: String
        let pairs: [CopySharePlan.Pair]
        let bytes: Int64
    }

    let id = UUID()
    let plan: CopySharePlan
    let labels: [URL: String]
    let groups: [Group]

    static func make(plan: CopySharePlan, root: URL) -> Self {
        var files = Set<URL>()
        for pair in plan.pairs {
            files.insert(pair.id)
            files.insert(pair.source.url)
        }
        return Self(plan: plan, labels: RoomCopyOptions.reviewLabels(for: files, root: root),
                    groups: groups(for: plan.pairs, root: root))
    }

    /// Git registration supplies the project even if a checkout was renamed. Small reviews
    /// stay flat. For a single large project the useful choice is a destination worktree.
    private static func groups(for pairs: [CopySharePlan.Pair], root: URL) -> [Group] {
        guard let project = pairs.first?.project else { return [] }
        let multiple = pairs.contains { $0.project != project }
        guard multiple || pairs.count > 8 else { return [] }
        var buckets: [URL: [CopySharePlan.Pair]] = [:]
        for pair in pairs {
            guard let key = multiple ? pair.project : pair.worktree else { return [] }
            buckets[key, default: []].append(pair)
        }
        guard buckets.count > 1 else { return [] }
        let names = RoomCopyOptions.distinguish(Set(buckets.keys), root: root)
        return buckets.map { url, items in
            Group(id: url, title: names[url] ?? url.lastPathComponent, pairs: items,
                  bytes: RoomDeveloperPresentation.sum(items.map(\.bytes)))
        }.sorted {
            $0.bytes == $1.bytes ? $0.id.path < $1.id.path : $0.bytes > $1.bytes
        }
    }
}

extension RoomCopySelection {
    @concurrent func sharingReview(groups: [ExactCopyGroup], root: URL, model: RoomFolderTrashModel,
                                   protected: [RoomProtectionPath]) async -> RoomShareReview? {
        guard selected.isEmpty, !groups.isEmpty else { return nil }
        var sources: [URL: URL] = [:]
        for group in groups {
            if let keeper = keeper(in: group) { sources[group.id] = keeper }
        }
        let plan = await model.copySharing.plan(in: root, groups: groups, protecting: protected, keepers: sources)
        guard !Task.isCancelled, !plan.pairs.isEmpty || plan.alreadyShared > 0 else { return nil }
        return .make(plan: plan, root: root)
    }
}

/// A search is restricted to the paths already offered by the review.
nonisolated struct RoomShareMatches: Sendable {
    let query: String
    private(set) var pairs: [CopySharePlan.Pair] = []
    private var visible: Set<URL> = []

    func hidden(_ ids: Set<URL>) -> Int {
        ids.count { !visible.contains($0) }
    }

    @concurrent static func find(_ query: String, in review: RoomShareReview) async -> Self {
        var hits = Self(query: query)
        for pair in review.plan.pairs {
            guard !Task.isCancelled else { break }
            if review.labels[pair.id]?.localizedStandardContains(query) == true
                || review.labels[pair.source.url]?.localizedStandardContains(query) == true
                || pair.worktree?.lastPathComponent.localizedStandardContains(query) == true
                || pair.project?.lastPathComponent.localizedStandardContains(query) == true {
                hits.pairs.append(pair)
                hits.visible.insert(pair.id)
            }
        }
        return hits
    }
}

/// Sharing never borrows a tick from a Trash review, even for the same path.
nonisolated struct RoomShareSelection {
    private(set) var ids: Set<URL> = []
    private(set) var bytes: Int64 = 0

    mutating func toggle(_ pair: CopySharePlan.Pair) {
        if ids.insert(pair.id).inserted {
            bytes += pair.bytes
        } else {
            ids.remove(pair.id)
            bytes -= pair.bytes
        }
    }

    mutating func toggleAll(_ plan: CopySharePlan) {
        if ids.count == plan.pairs.count {
            self = Self()
        } else {
            ids = Set(plan.pairs.map(\.id))
            bytes = plan.bytes
        }
    }

    func count(in group: RoomShareReview.Group) -> Int {
        ids.isEmpty ? 0 : group.pairs.count { ids.contains($0.id) }
    }

    mutating func toggle(_ pairs: [CopySharePlan.Pair]) {
        let select = !pairs.allSatisfy { ids.contains($0.id) }
        for pair in pairs where ids.contains(pair.id) != select { toggle(pair) }
    }
}
#endif
