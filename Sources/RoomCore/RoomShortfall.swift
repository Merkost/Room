import Foundation

/// Why emptying Trash gave back less than left it. Only said when Room watched it happen and the gap is large.
package nonisolated enum RoomShortfall {
    package static let smallest: Int64 = 1_000_000_000

    /// What left Trash and did not show up as free space, or nil when there is nothing honest to say: nothing has
    /// left yet, Room had no reading from the move, it was closed when the items went, or the gap is within noise.
    package static func missing(_ entry: RoomMakeRoomEntry, latest: RoomCapacitySample? = nil) -> Int64? {
        guard [.emptied, .emptiedNoGain, .partlyEmptied].contains(entry.stage),
              entry.freeAtMove != nil, !entry.attributionUncertain else { return nil }
        // Emptying can outlast a check, and the ledger only credits the check where the item first reads as gone.
        // The whole rise since the move is the generous reading, so the gap is never overstated.
        var rise = zip(entry.lastFree, entry.freeAtMove).map { $0 - $1 } ?? 0
        if let latest, let baseline = entry.freeAtMove, latest.device == entry.volumeDevice, latest.at >= entry.lastChecked {
            rise = max(rise, latest.freeBytes - baseline)
        }
        let missing = entry.goneBytes - max(entry.observedGain, rise)
        return missing >= max(smallest, entry.goneBytes / 5) ? missing : nil
    }

    private static func zip(_ first: Int64?, _ second: Int64?) -> (Int64, Int64)? {
        guard let first, let second else { return nil }
        return (first, second)
    }

    package static func headline(missing: Int64, format: (Int64) -> String) -> String {
        "\(format(missing)) has not shown up as free space"
    }

    /// The usual reasons, the checkable one first. `snapshots` is nil where Room can't count them.
    package static func reasons(snapshots: Int?) -> [String] {
        var reasons: [String] = []
        if let snapshots, snapshots > 0 {
            let count = snapshots == 1 ? "1 local Time Machine snapshot" : "\(snapshots) local Time Machine snapshots"
            reasons.append("This Mac holds \(count), which may still keep what was removed. macOS deletes them as they age or when it needs the space.")
        } else if snapshots == nil {
            reasons.append("Local Time Machine snapshots can still keep what was removed. macOS deletes them as they age or when it needs the space.")
        }
        reasons.append("A copy made with Duplicate, or by an app, can share its storage with a file that stayed, so removing one frees little.")
        reasons.append("A file with a second name elsewhere stays until every name is gone. Some package tools work this way.")
        reasons.append("macOS can take a while to hand space back, and other apps may have written in the meantime.")
        return reasons
    }
}
