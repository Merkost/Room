import Foundation
import RoomCore

/// The cache rows named in a plan's review, tied to the scan that offered them.
nonisolated struct RoomSpacePlanCacheReview: Equatable, Sendable {
    let scan: RoomSpacePlanScan
    let sourceIDs: Set<String>
    let rows: [RoomCleanupReview.Row]

    var entryIDs: Set<UUID> { Set(rows.flatMap(\.entryIDs)) }

    @MainActor func reclaimRows(in model: RoomViewModel) -> [RoomReviewedCaches.Row] {
        let candidates = model.cleanupCandidates(matching: entryIDs)
        return rows.map { row in
            .init(id: row.id, name: row.name, url: row.location.map { URL(fileURLWithPath: $0) }, bytes: row.bytes,
                  candidates: row.entryIDs.compactMap { candidates[$0] })
        }
    }
}

/// The named folder entries and their eligibility rules, kept through the review and each individual move.
nonisolated struct RoomPlannedFolderChecks: Sendable {
    enum Rule: Sendable {
        case installer
        case found(ownerNames: Set<String>)
        case build(project: URL, scannedAt: Date, buildPaths: Set<String>)
    }

    let rules: [String: Rule]
    var running: @Sendable () -> [RoomRunningApp] = RoomRunningApp.current

    func problem(_ request: FolderTrashRequest, movedParents: [String: FolderTrashStamp.Time]) -> String? {
        switch rules[request.url.standardizedFileURL.path] {
        case .installer:
            return OldInstallerFinder.hasDownloadSource(request.url) && OldInstallerFinder.isStillOld(request.url, now: Date())
                ? nil : "The installer changed since the scan. It stays."
        case .found(let names):
            return RoomFoundList.openApp(owning: names, running: running()) == nil ? nil : "Its app is open now. It stays."
        case .build(let project, let scannedAt, let buildPaths):
            let cutoff = Date().addingTimeInterval(-TimeInterval(RoomDeveloperBuildFolders.staleDays) * 86_400)
            return DeveloperProjectScanner.plannedBuildIsCurrent(request.url, project: project, scannedAt: scannedAt,
                olderThan: cutoff, buildPaths: buildPaths, movedParents: movedParents) ? nil : "The project or build folder changed. It stays."
        case nil:
            return "It was outside the plan. It stays."
        }
    }
}

struct RoomPlannedFolderReview: Identifiable {
    let folders: RoomFolderTrashModel.Review
    let caches: RoomSpacePlanCacheReview?
    let scan: RoomSpacePlanScan
    let folderCandidates: [RoomMakeRoomPlan.Candidate]
    let checks: RoomPlannedFolderChecks
    let cache: RoomViewModel
    let currentScan: () -> RoomSpacePlanScan?
    let currentCandidates: () -> [RoomMakeRoomPlan.Candidate]

    var id: UUID { folders.id }
    var scanIsCurrent: Bool { currentScan() == scan }

    var isCurrent: Bool {
        guard scanIsCurrent, cache.canEditSelection else { return false }
        if let caches, !cache.isCurrentSpacePlanReview(caches, entryIDs: caches.entryIDs) { return false }
        let current = Dictionary(currentCandidates().map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return folderCandidates.allSatisfy { current[$0.id] == $0 }
    }

    func canStart(using model: RoomFolderTrashModel, accepting cautions: [Set<FolderCaution>]) async -> Bool {
        guard isCurrent, await model.canStart(folders.accepting(cautions), checks: checks) else { return false }
        return !Task.isCancelled && isCurrent
    }
}
