import Foundation

/// What the person chose to keep, as a search asks about it. In doubt it offers less.
package struct KeptPlaces: Sendable {
    private let stamps: [RoomProtectionPath: [FolderTrashStamp]]

    /// Each kept path with its stamp from when it was kept.
    package init(_ kept: [String: FolderTrashStamp]) {
        stamps = Dictionary(grouping: kept) { RoomProtectionPath($0.key) }.mapValues { $0.map(\.value) }
    }

    /// Whether something in this folder is kept, so it can't be offered whole. The path alone decides, also when the kept
    /// file has changed or is gone. Now and then that offers a folder in parts for nothing, but no kept file goes with it.
    package func hasOne(in folder: RoomProtectionPath) -> Bool {
        stamps.keys.contains { $0 != folder && folder.contains($0) }
    }

    /// Whether this folder was kept, with everything in it, and is still the same one. Only the folder itself is read.
    package func covers(_ folder: URL) -> Bool {
        guard let kept = stamps[RoomProtectionPath(folder.path)],
              let live = try? withoutDatalessMaterialization({ FileIdentity.scanRoot(folder) }) else { return false }
        return kept.contains { $0.isSameFile(as: FolderTrashStamp(live)) }
    }
}
