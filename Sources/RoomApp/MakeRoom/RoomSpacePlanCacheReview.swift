import Foundation
import RoomCore

/// The cache rows named in a plan's review, tied to the scan that offered them.
nonisolated struct RoomSpacePlanCacheReview: Equatable, Sendable {
    let scan: RoomSpacePlanScan
    let sourceIDs: Set<String>
    let rows: [RoomCleanupReview.Row]
    var goal: RoomSpacePlanGoal?

    var entryIDs: Set<UUID> { Set(rows.flatMap(\.entryIDs)) }

    @MainActor func reclaimRows(in model: RoomViewModel) -> [RoomReviewedCaches.Row] {
        let candidates = model.cleanupCandidates(matching: entryIDs)
        return rows.map { row in
            let named = row.entryIDs.compactMap { candidates[$0] }
            return .init(id: row.id, name: row.name, url: named.first?.url, bytes: row.bytes, candidates: named,
                         expectedIDs: row.entryIDs)
        }
    }
}

/// Narrow an existing review without discovering or adding any new targets. Keep the original
/// indices because the asynchronous caution check runs once over the entire list.
nonisolated struct RoomReviewItems: Sendable {
    let folders: RoomFolderTrashModel.Review
    let caches: [RoomReviewedCaches.Row]
    private let originalCount: Int
    private let indices: [Int]

    init(_ review: RoomFolderTrashModel.Review, caches rows: [RoomReviewedCaches.Row],
         omitting excluded: Set<RoomReviewReclaim.RowID>) {
        originalCount = review.requests.count
        let chosen = review.requests.indices.filter { !excluded.contains(.folder($0)) }
        indices = chosen
        folders = chosen.count == originalCount ? review : .init(requests: chosen.map { review.requests[$0] },
            names: chosen.map { review.names[$0] }, dropped: review.dropped, origin: review.origin)
        caches = rows.filter { !excluded.contains(.cache($0.id)) }
    }

    var isEmpty: Bool { folders.requests.isEmpty && caches.isEmpty }
    var bytes: Int64 { RoomDeveloperBuildFolders.sum(folders.requests.map(\.bytes) + caches.map(\.bytes)) }
    var cacheIDs: Set<UUID> { Set(caches.flatMap(\.entryIDs)) }

    func cautions(from all: [Set<FolderCaution>]?) -> [Set<FolderCaution>]? {
        guard let all, all.count == originalCount else { return nil }
        return indices.map { all[$0] }
    }
}

/// The exact mixed selection named in the review and the scan that offered it.
struct RoomPlannedFolderReview: Identifiable {
    let folders: RoomFolderTrashModel.Review
    let caches: RoomSpacePlanCacheReview?
    let scan: RoomSpacePlanScan
    let currentScan: () -> RoomSpacePlanScan?
    var goal: RoomSpacePlanGoal?
    var adjust: (() -> Void)?
    var moved: ((Set<UUID>) -> Void)?
    var found: [RoomFoundRow] = []

    var id: UUID { folders.id }
    var scanIsCurrent: Bool { currentScan() == scan }

    /// Clean Up has one tick per project. Leaving even one build folder out turns that
    /// project's tick off so a later review cannot silently add the folder back.
    func update(_ key: RoomReviewReclaim.RowID, omitting excluded: Set<RoomReviewReclaim.RowID>,
                cache: RoomViewModel, developer: RoomDeveloperModel) {
        guard scanIsCurrent, cache.canEditSelection else { return }
        let included = !excluded.contains(key)
        switch key {
        case .cache(let id):
            guard let caches, let row = caches.rows.first(where: { $0.id == id }) else { return }
            cache.setSpacePlanReviewSelection(caches, row: row, selected: included)
        case .folder(let index):
            guard folders.requests.indices.contains(index) else { return }
            let request = folders.requests[index]
            if let project = request.project {
                let complete = folders.requests.indices.allSatisfy {
                    folders.requests[$0].project != project || !excluded.contains(.folder($0))
                }
                if developer.buildSelection.contains(project.path) != complete { developer.toggleBuildFolders(project.path) }
            } else if let row = found.first(where: { $0.item.url.path == request.url.path }),
                      cache.found.isTicked(row) != included {
                cache.found.toggle(row)
            }
        }
    }
}
