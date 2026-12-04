import Foundation
import RoomCore

/// Where the things of one receipt are now. A receipt only remembers that it moved them; Trash may be empty since.
nonisolated enum RoomReceiptStanding: Equatable, Sendable {
    /// Still in Trash: takes space, and can be put back.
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
            guard let seen, seen.canObserve else {
                let left = details.filter(\.canRestore).reduce(Int64(0)) { $0 + $1.bytes }
                return .waiting(left > 0 ? left : bytes)
            }
            if seen.presentBytes > 0 { return .waiting(seen.presentBytes) }
            if seen.goneBytes > 0 { return .emptied }
            if seen.restoredBytes > 0 { return .restored }
            return .waiting(bytes)
        }
        return restoredCount > 0 && stranded == nil ? .restored : .adrift
    }

    var waitingBytes: Int64 { if case .waiting(let bytes) = standing { bytes } else { 0 } }

    func seen(_ entry: RoomMakeRoomEntry?) -> RoomActivity {
        guard let entry, entry.stage != .unobservable else { return self }
        var copy = self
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
