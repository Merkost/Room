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
            let named = row.entryIDs.compactMap { candidates[$0] }
            return .init(id: row.id, name: row.name, url: named.first?.url, bytes: row.bytes, candidates: named)
        }
    }
}

/// The exact mixed selection named in the review and the scan that offered it.
struct RoomPlannedFolderReview: Identifiable {
    let folders: RoomFolderTrashModel.Review
    let caches: RoomSpacePlanCacheReview?
    let scan: RoomSpacePlanScan
    let currentScan: () -> RoomSpacePlanScan?

    var id: UUID { folders.id }
    var scanIsCurrent: Bool { currentScan() == scan }
}
