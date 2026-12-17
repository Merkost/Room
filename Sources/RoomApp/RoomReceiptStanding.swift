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
        let moved = details.filter { $0.canRestore || $0.isRestored }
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
