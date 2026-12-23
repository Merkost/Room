import Foundation
import RoomCore

/// Where the things of one receipt are now. A receipt only remembers that it moved them; Trash may be empty since.
nonisolated enum RoomReceiptStanding: Equatable, Sendable {
    /// Still in Trash. Whether each original destination is free is checked separately.
    case waiting(Int64)
    case emptied
    case restored
    /// Something is in Trash that Room cannot put back by itself.
    case adrift
}

nonisolated extension RoomActivity {
    var standing: RoomReceiptStanding {
        if itemCount > 0, restoredCount >= itemCount { return .restored }
        if canRestore {
            guard let seen, seen.canObserve else { return .adrift }
            if seen.presentBytes > 0 { return .waiting(seen.presentBytes) }
            if seen.goneBytes > 0 { return .emptied }
            if seen.restoredBytes > 0 { return .restored }
            return .adrift
        }
        return restoredCount > 0 && stranded == nil ? .restored : .adrift
    }

    var waitingBytes: Int64 { if case .waiting(let bytes) = standing { bytes } else { 0 } }

    /// Only one known device may contribute to a forecast or a link to a later measurement.
    var receiptDevice: UInt64? {
        let moved = details.lazy.filter { $0.canRestore || $0.isRestored }
        guard let disk = moved.first?.device, moved.allSatisfy({ $0.device == disk }) else { return nil }
        return disk
    }

    var restoreTitle: String? {
        guard canRestore else { return nil }
        let pending = details.filter(\.canRestore)
        if pending.contains(where: { $0.restoreState == .needsAccess }) {
            if standing == .emptied || standing == .restored { return nil }
            return "Check access…"
        }
        guard waitingBytes > 0 else { return nil }
        let ready = pending.filter { $0.restoreState == .ready }.count
        if ready == 0 { return nil }
        return ready == pending.count ? "Restore" : "Restore \(ready)"
    }

    var recoveryNote: String? {
        guard canRestore, standing != .restored, standing != .emptied else { return nil }
        if details.contains(where: { $0.restoreState == .occupied }) {
            return "An original location is in use. Newer files stay in place."
        }
        if standing == .adrift { return "Room can’t verify this item. Check Trash in Finder." }
        if waitingBytes > 0 && details.contains(where: { $0.restoreState == .unavailable }) {
            return "Some items can’t be verified. Check Trash in Finder."
        }
        return nil
    }

    func seen(_ entry: RoomMakeRoomEntry?) -> RoomActivity {
        guard let entry else { return self }
        var copy = self
        if entry.stage == .unobservable || (entry.closed && entry.stillInTrashBytes > 0) {
            copy.seen = RoomTrashObservation(presentBytes: 0, goneBytes: 0, restoredBytes: 0, canObserve: false)
            return copy
        }
        copy.seen = RoomTrashObservation(presentBytes: [.inTrash, .partlyEmptied].contains(entry.stage) ? entry.stillInTrashBytes : 0,
                                         goneBytes: entry.goneBytes, restoredBytes: entry.restoredBytes, canObserve: true)
        return copy
    }
}

nonisolated extension Sequence<RoomActivity> {
    /// What Room moved that is still in this disk's Trash.
    func waiting(on disk: RoomVolumeCapacity?) -> [RoomActivity] {
        filter { $0.waitingBytes > 0 && disk?.includes(device: $0.receiptDevice) == true }
    }
}

/// An exact recovery request. Even the timeline action is limited to the
/// items that were offered when it was pressed.
nonisolated struct RoomRestorePlan: Equatable, Sendable, Identifiable {
    enum Items: Equatable, Sendable {
        case caches([ActivityItem])
        case folders([FolderTrashItem])
    }

    let id: UUID
    let items: Items

    var count: Int {
        switch items {
        case .caches(let items): items.count
        case .folders(let items): items.count
        }
    }
}

nonisolated extension RoomActivityItem {
    var wasPutBack: Bool { isRestored || restoreState == .putBack }

    var canShowInTrash: Bool {
        canRestore && !wasPutBack && (restoreState == .ready || restoreState == .occupied)
    }

    var canRequestRestore: Bool {
        canRestore && !wasPutBack && (restoreState == .ready || restoreState == .needsAccess)
    }
}

nonisolated extension RoomActivity {
    /// Finder can also put an item back. In both cases check the original
    /// identity and parent without following links or downloading placeholders.
    @concurrent func verifiedRestoredURL(for item: RoomActivityItem) async -> URL? {
        guard item.wasPutBack, item.path.hasPrefix("/"), !item.path.utf8.contains(0), details.contains(item) else { return nil }
        let device, inode: UInt64
        let parent: UInt64?
        let status: ActivityStatus
        switch originals {
        case .caches(let items):
            let matches = items.filter { $0.id == item.cacheID && $0.originalURL.path == item.path && $0.originalURL.isFileURL }
            guard matches.count == 1, let saved = matches.first else { return nil }
            device = saved.originalIdentity.device
            inode = saved.originalIdentity.inode
            parent = saved.originalParentIdentity?.inode
            status = saved.status
        case .folders(let items):
            let matches = items.filter { $0.originalPath == item.path }
            guard matches.count == 1, let saved = matches.first else { return nil }
            device = saved.device
            inode = saved.inode
            parent = saved.parentInode
            status = saved.status
        case nil: return nil
        }
        guard status == .restored || (status == .trashed && item.restoreState == .putBack) else { return nil }
        let url = URL(fileURLWithPath: item.path, isDirectory: false)
        return try? withoutDatalessMaterialization {
            if let parent {
                guard let folder = FileIdentity.scanRoot(url.deletingLastPathComponent()),
                      folder.device == device, folder.inode == parent else { return nil }
            }
            guard let current = FileIdentity.scanRoot(url), current.device == device, current.inode == inode,
                  !Task.isCancelled else { return nil }
            return url
        }
    }

    var restorePlan: RoomRestorePlan? {
        plan(for: details.filter(\.canRequestRestore))
    }

    func restorePlan(for item: RoomActivityItem) -> RoomRestorePlan? {
        guard item.canRequestRestore, let current = details.first(where: { $0.id == item.id }),
              current.canRequestRestore, current.path == item.path, current.identity == item.identity else { return nil }
        return plan(for: [current])
    }

    private func plan(for selected: [RoomActivityItem]) -> RoomRestorePlan? {
        guard canRestore, !selected.isEmpty else { return nil }
        let paths = Set(selected.map(\.path))
        guard paths.count == selected.count else { return nil }
        let targets: RoomRestorePlan.Items
        switch originals {
        case .caches(let originals):
            let ids = Set(selected.compactMap(\.cacheID))
            let chosen = originals.filter { ids.contains($0.id) && paths.contains($0.originalURL.path) && $0.status == .trashed }
            guard ids.count == selected.count, chosen.count == selected.count else { return nil }
            targets = .caches(chosen)
        case .folders(let originals):
            let chosen = originals.filter { paths.contains($0.originalPath) && $0.status == .trashed && $0.trashPath != nil }
            guard chosen.count == selected.count else { return nil }
            targets = .folders(chosen)
        case nil: return nil
        }
        return RoomRestorePlan(id: id, items: targets)
    }
}

nonisolated enum RoomReceiptName {
    /// What went, biggest first: "Xcode", "Xcode and npm", "Xcode, npm and 3 more".
    static func make(_ things: [(name: String, bytes: Int64)]) -> String? {
        let sizes = Dictionary(things.map { ($0.name, $0.bytes) }, uniquingKeysWith: +)
        let names = sizes.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.map(\.key)
        switch names.count {
        case 0: return nil
        case 1: return names[0]
        case 2: return "\(names[0]) and \(names[1])"
        default: return "\(names[0]), \(names[1]) and \(names.count - 2) more"
        }
    }
}
