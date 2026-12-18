#if !ROOM_APP_STORE
import Foundation
import Observation
import RoomCore

/// Each review remains bound to one managed folder. Savings overlap the disk inventory
/// and must never be added to Developer's total, build selection, or a Trash plan.
nonisolated struct RoomDeveloperAssets: Sendable {
    struct Opportunity: Identifiable, Sendable {
        let location: RoomFolderShortcut
        let review: RoomShareReview
        let bytes: Int64
        var id: UUID { review.id }

        init(location: RoomFolderShortcut, review: RoomShareReview) {
            self.location = location
            self.review = review
            self.bytes = review.plan.bytes
        }

        @concurrent func rechecked(using engine: CopySharing, excluding selected: Set<URL>,
                                   protecting paths: [RoomProtectionPath]) async -> Self? {
            guard let plan = await engine.remaining(in: review.plan, excluding: selected, protecting: paths),
                  !Task.isCancelled else { return nil }
            return Self(location: location, review: .make(plan: plan, root: location.url))
        }
    }

    var opportunities: [Opportunity] = []
    var incomplete = false
    var bytes: Int64 { RoomDeveloperPresentation.sum(opportunities.map(\.bytes)) }
    var copies: Int { opportunities.reduce(0) { $0 + $1.review.plan.pairs.count } }

    /// Worktree discovery and Git inspection are read-only. A plan also checks activity,
    /// metadata and APFS allocation before the UI can offer a single byte.
    @concurrent static func find(in model: RoomFolderTrashModel, projects: [URL], protecting paths: [RoomProtectionPath],
                                 progress: @escaping @Sendable (Int) -> Void) async -> Self {
        let engine = model.copySharing
        let roots = await model.worktreeShortcuts(projects: projects, protecting: paths)
        var result = Self()
        var inspected = 0
        for location in roots {
            guard !Task.isCancelled else { return Self() }
            let previous = inspected
            let report = await engine.worktreeScan(in: location.url, protecting: paths, purpose: .findSavings) { count in
                progress(previous + count)
            }
            result.incomplete = result.incomplete || report.incomplete
            inspected += report.inspectedAssets
            guard !Task.isCancelled, !report.groups.isEmpty else { continue }
            let plan = await engine.plan(in: location.url, groups: report.groups, protecting: paths)
            guard !Task.isCancelled, !plan.pairs.isEmpty else { continue }
            let review = RoomShareReview.make(plan: plan, root: location.url)
            result.opportunities.append(Opportunity(location: location, review: review))
        }
        result.sortBySavings()
        return result
    }

    mutating func sortBySavings() {
        opportunities.sort {
            $0.bytes == $1.bytes ? $0.location.url.path < $1.location.url.path : $0.bytes > $1.bytes
        }
    }
}

@Observable @MainActor
final class RoomDeveloperSharing {
    typealias Finder = @Sendable (RoomFolderTrashModel, [URL], [RoomProtectionPath], @escaping @Sendable (Int) -> Void) async -> RoomDeveloperAssets

    let folders: RoomFolderTrashModel
    @ObservationIgnored private let find: Finder
    private(set) var state: RoomDeveloperScanPart.State?
    private var scanID = UUID()
    private var result: RoomDeveloperAssets?
    private var rules: [RoomProtectionPath] = []
    private var revision: UUID?
    private var refresh: Task<Void, Never>?
    var isRefreshing: Bool { refresh != nil }

    init(folders: RoomFolderTrashModel, find: @escaping Finder = RoomDeveloperAssets.find) {
        self.folders = folders
        self.find = find
    }

    func reset(scheduled: Bool = false) {
        refresh?.cancel()
        refresh = nil
        scanID = UUID()
        state = scheduled ? .waiting : nil
        result = nil
        rules = []
        revision = nil
    }

    func stop() {
        guard state == .waiting || state == .reading else { return }
        reset()
        state = .stopped
    }

    func current(protecting paths: [RoomProtectionPath]) -> RoomDeveloperAssets? {
        guard state == .done, rules == paths, revision == folders.sharingRevision else { return nil }
        return result
    }

    /// A fresh review can only offer untouched files. A new scan or a change elsewhere
    /// takes precedence over the in-flight metadata check.
    func finish(_ item: RoomDeveloperAssets.Opportunity, outcome: CopyShareResult, selected: Set<URL>,
                protecting paths: [RoomProtectionPath]) {
        guard outcome.shared > 0 || outcome.recovery != nil || outcome.skipped > 0,
              let index = result?.opportunities.firstIndex(where: { $0.id == item.id }) else { return }
        result?.opportunities.remove(at: index)
        revision = folders.sharingRevision
        guard rules == paths, !outcome.cancelled, outcome.recovery == nil,
              selected.count < item.review.plan.pairs.count else { return }
        let id = scanID
        let engine = folders.copySharing
        refresh?.cancel()
        refresh = Task { [weak self] in
            let remaining = await item.rechecked(using: engine, excluding: selected, protecting: paths)
            guard let self, !Task.isCancelled, self.scanID == id else { return }
            self.refresh = nil
            guard let remaining, self.revision == self.folders.sharingRevision else { return }
            self.result?.opportunities.append(remaining)
            self.result?.sortBySavings()
        }
    }

    func scan(projects: [URL], protecting paths: [RoomProtectionPath],
              progress: @escaping @Sendable (Int) -> Void) async {
        guard state == .waiting, !Task.isCancelled else { return }
        let id = scanID
        state = .reading
        rules = paths
        revision = folders.sharingRevision
        let found = await find(folders, projects, paths, progress)
        guard id == scanID else { return }
        guard !Task.isCancelled else { stop(); return }
        result = found
        state = .done
    }
}
#endif
