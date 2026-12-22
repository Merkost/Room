#if !ROOM_APP_STORE
import Foundation
import RoomCore

/// The Worktrees list: what can go from each worktree, what stays and why, and how it is worded. Pure, so it is tested.
nonisolated enum RoomWorktreeBuildRows {
    struct Row: Identifiable, Equatable, Sendable {
        /// The worktree's path.
        let id: String
        let name: String
        var meta: String
        /// The whole worktree, its builds included.
        let bytes: Int64
        let movable: [WorktreeBuild], held: [(build: WorktreeBuild, reason: String)]
        let branch: String?, project: String
        /// `bytes` is a lower bound.
        var partial = false
        /// Only the older sheet knows it: the check never looked inside.
        var unchecked = false
        /// The quiet line names the project, so Hide masks its letters too.
        var metaMask: RoomMaskKind { .name }

        static func == (a: Row, b: Row) -> Bool {
            a.id == b.id && a.name == b.name && a.meta == b.meta && a.bytes == b.bytes && a.movable == b.movable
                && a.held.map(\.build) == b.held.map(\.build) && a.held.map(\.reason) == b.held.map(\.reason)
                && a.branch == b.branch && a.project == b.project && a.partial == b.partial && a.unchecked == b.unchecked
        }
    }

    private static let keptByRules = "Kept by your rules"
    private static let kept = "Kept"

    /// `ready` rows have builds, those with something to tick first. `none` were looked at and have no builds.
    /// `unchecked` are the ones only the older sheet knows. Biggest first in each.
    static func rows(_ scan: WorktreeBuildScan?, others: [AgentWorkItem], keepDependencies: Bool,
                     keptProjects: RoomProjectKeeps, protected: [RoomProtectionPath], now: Date)
        -> (ready: [Row], none: [Row], unchecked: [Row]) {
        let keptPaths = keptProjects.paths.map { RoomProtectionPath($0) }
        var ready: [Row] = [], none: [Row] = [], unchecked: [Row] = []
        var seen: Set<RoomProtectionPath> = []
        for worktree in scan?.worktrees ?? [] {
            seen.insert(RoomProtectionPath(worktree.tree.path))
            let repository = RoomProtectionPath(worktree.repository.path)
            let keeping = keepDependencies || keptPaths.contains { $0.overlaps(repository) }
            let origin = WorktreeOrigin(tree: worktree.tree, repository: worktree.repository)
            var movable: [WorktreeBuild] = [], held: [(build: WorktreeBuild, reason: String)] = []
            for build in worktree.builds.sorted(by: { $0.bytes > $1.bytes }) {
                if let reason = reason(build, ruled: isKept(build.url, origin, by: protected), keeping: keeping, now: now) {
                    held.append((build, reason))
                } else {
                    movable.append(build)
                }
            }
            let quiet: [String?]
            if !movable.isEmpty {
                quiet = [builds(RoomFormat.gb(RoomDeveloperPresentation.sum(movable.map(\.bytes)))),
                         worktree.lastChanged.map { age($0, now: now) }, worktree.project]
            } else {
                // The biggest build speaks for the row.
                quiet = [held.first.map { $0.reason == keptByRules ? kept : $0.reason }, worktree.project]
            }
            let row = Row(id: worktree.id, name: worktree.name, meta: line(quiet),
                          bytes: RoomDeveloperPresentation.sum(worktree.builds.map(\.bytes) + [worktree.otherBytes]),
                          movable: movable, held: held, branch: worktree.branch, project: worktree.project,
                          partial: worktree.partial || worktree.builds.contains { $0.hold == .unread })
            if worktree.builds.isEmpty { none.append(row) } else { ready.append(row) }
        }
        for item in others where seen.insert(RoomProtectionPath(item.url.path)).inserted {
            let project = item.repositoryURL?.lastPathComponent ?? ""
            unchecked.append(Row(id: item.url.path, name: item.url.lastPathComponent, meta: project,
                                 bytes: item.allocatedBytes, movable: [], held: [], branch: item.branch, project: project,
                                 partial: item.isPartial, unchecked: true))
        }
        func bigger(_ a: Row, _ b: Row) -> Bool { a.bytes == b.bytes ? a.id < b.id : a.bytes > b.bytes }
        ready.sort { $0.movable.isEmpty == $1.movable.isEmpty ? bigger($0, $1) : !$0.movable.isEmpty }
        none.sort(by: bigger)
        unchecked.sort(by: bigger)
        return (ready, none, unchecked)
    }

    /// Whether a rule, a keep or a skipped folder covers a worktree's build. What someone set for a folder of the
    /// repository covers the same folder in its worktrees.
    static func isKept(_ build: URL, _ origin: WorktreeOrigin, by protected: [RoomProtectionPath]) -> Bool {
        var paths = [RoomProtectionPath(build.path)]
        let tree = origin.tree.pathComponents, parts = build.pathComponents
        if parts.count > tree.count, parts.starts(with: tree) {
            let twin = parts.dropFirst(tree.count).reduce(origin.repository) { $0.appendingPathComponent($1) }
            paths.append(RoomProtectionPath(twin.path))
        }
        return protected.contains { kept in paths.contains { kept.overlaps($0) } }
    }

    /// Why a build stays, or nil when it can be ticked.
    private static func reason(_ build: WorktreeBuild, ruled: Bool, keeping: Bool, now: Date) -> String? {
        // What the person set comes first: it still holds once the folder is quiet.
        if ruled { return keptByRules }
        if keeping, !build.content.canRebuildOffline { return kept }
        switch build.hold {
        case .inUse: return "In use now"
        case .written(let date): return "Written \(age(date, now: now))"
        case .unread: return "Room couldn’t check it"
        case .checkout: return "Holds a Git checkout"
        case .archive: return "Holds an Xcode archive"
        case nil:
            if build.content == .archives { return "Holds an Xcode archive" }
            return build.content == .unknown || build.bytes <= 0 ? "Review in Finder" : nil
        }
    }

    /// Worktrees change by the minute, so under a day says hours, and under an hour minutes.
    private static func age(_ date: Date, now: Date) -> String {
        let seconds = max(0, now.timeIntervalSince(date))
        if seconds >= 86_400 { return RoomDeveloperBuildFolders.age(date, now: now) ?? "" }
        let (count, unit) = seconds >= 3_600 ? (Int(seconds / 3_600), "hour") : (max(1, Int(seconds / 60)), "minute")
        return "\(count) \(unit)\(count == 1 ? "" : "s") ago"
    }

    private static func line(_ parts: [String?]) -> String {
        parts.compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// The rows the filter leaves. It reads the name, the quiet line, the project and the branch.
    static func matching(_ rows: (ready: [Row], none: [Row], unchecked: [Row]), _ filter: String)
        -> (ready: [Row], none: [Row], unchecked: [Row]) {
        guard !filter.isEmpty else { return rows }
        func matches(_ row: Row) -> Bool {
            [row.name, row.meta, row.project, row.branch ?? ""].contains { $0.localizedStandardContains(filter) }
        }
        return (rows.ready.filter(matches), rows.none.filter(matches), rows.unchecked.filter(matches))
    }

    /// A ticked row whose size has to add up to the review's figure says it with that figure's decimal.
    static func shown(_ row: Row, precise: Bool) -> Row {
        guard precise, !row.movable.isEmpty else { return row }
        let bytes = RoomDeveloperPresentation.sum(row.movable.map(\.bytes))
        let whole = builds(RoomFormat.gb(bytes))
        guard row.meta.hasPrefix(whole) else { return row }
        var row = row
        row.meta = builds(RoomFormat.precise(bytes)) + row.meta.dropFirst(whole.count)
        return row
    }

    private static func builds(_ figure: String) -> String { "\(figure) builds" }

    /// Whether keeping dependencies would change anything listed.
    static func offersKeepDependencies(_ ready: [Row]) -> Bool {
        ready.contains { row in (row.movable + row.held.map(\.build)).contains { !$0.content.canRebuildOffline } }
    }

    /// Why nothing in a row can be ticked: its biggest build speaks for it.
    static func lockReason(_ row: Row) -> String? { row.movable.isEmpty ? row.held.first?.reason : nil }

    /// What the worktrees hold, each counted once.
    static func total(_ rows: (ready: [Row], none: [Row], unchecked: [Row])) -> (bytes: Int64, partial: Bool) {
        let all = rows.ready + rows.none + rows.unchecked
        return (RoomDeveloperPresentation.sum(all.map(\.bytes)), all.contains(where: \.partial))
    }

    /// Every proved build, held or not.
    static func buildBytes(_ scan: WorktreeBuildScan?) -> Int64 {
        RoomDeveloperPresentation.sum((scan?.worktrees ?? []).flatMap { $0.builds.map(\.bytes) })
    }

    /// VoiceOver's label for a row: what it shows and what pointing at it lists.
    static func label(_ row: Row, on: Bool, hidden: Bool) -> String {
        let choice = row.movable.isEmpty ? [] : [on ? "chosen" : "not chosen"]
        let skipped = row.unchecked ? ["not checked"] : []
        if hidden { return (["Worktree, name hidden"] + choice + skipped).joined(separator: ", ") }
        let size = row.partial ? RoomFormat.lowerBound(row.bytes) : RoomFormat.gb(row.bytes)
        return ([row.name, row.meta, size] + choice + skipped + details(row)).filter { !$0.isEmpty }
            .joined(separator: ", ")
    }

    /// The folders that go with their sizes, the ones that stay with the reason, and the branch. That a worktree
    /// wasn't checked names nothing, so Hide leaves it.
    static func help(_ row: Row, hidden: Bool) -> String {
        let skipped = row.unchecked ? ["Not checked"] : []
        return (skipped + (hidden ? [] : details(row))).joined(separator: "\n")
    }

    private static func details(_ row: Row) -> [String] {
        row.movable.map { "\($0.name)  \(RoomFormat.gb($0.bytes))" }
            + row.held.map { "\($0.build.name) stays: \($0.reason)" }
            + (row.branch.map { ["Branch \($0)"] } ?? [])
    }
}
#endif
