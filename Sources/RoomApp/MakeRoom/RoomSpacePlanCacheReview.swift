import Foundation

/// The cache rows named in a plan's review, tied to the scan that offered them.
nonisolated struct RoomSpacePlanCacheReview: Equatable, Sendable {
    let reportID: UUID
    let sourceIDs: Set<String>
    let rows: [RoomCleanupReview.Row]

    var entryIDs: Set<UUID> { Set(rows.flatMap(\.entryIDs)) }
}
