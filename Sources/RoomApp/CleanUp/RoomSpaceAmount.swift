/// The free space someone wants to end up with.
nonisolated struct RoomSpaceAmount: Equatable, Sendable {
    let wanted: Int64

    struct Reading: Equatable, Sendable {
        /// Wanted minus free now.
        let needed: Int64
        /// What is ticked on this disk. A part with nothing ticked isn't listed.
        let parts: [RoomCleanUpItem.Part: Int64]
        /// Moved by Room and still in this disk's Trash.
        let waiting: Int64

        var missing: Int64 {
            max(0, needed - RoomDeveloperBuildFolders.sum(Array(parts.values) + [waiting]))
        }

        /// The disk already has it. Ticks and Trash don't count until the space is really free.
        var isEnough: Bool { needed == 0 }
    }

    /// `waiting` is what waits in this disk's Trash.
    func reading(disk: RoomVolumeCapacity, items: [RoomCleanUpItem], waiting: Int64) -> Reading {
        let here = items.filter { $0.isTicked && disk.includes(device: $0.scannedDevice) }
        return Reading(needed: max(0, max(0, wanted) - disk.freeBytes),
                       parts: Dictionary(grouping: here, by: \.part).mapValues(RoomCleanUpList.goingBytes),
                       waiting: max(0, waiting))
    }
}
