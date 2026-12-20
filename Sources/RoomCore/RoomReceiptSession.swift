import Foundation
import Synchronization

/// Scan, recovery and Store approval can each use a different engine. Keep
/// incomplete writes accessible across those engines for this launch only.
/// A successful save returns authority to the file on disk.
final class RoomReceiptSession<Receipt: Identifiable & Sendable>: Sendable where Receipt.ID == UUID {
    private let writers = Mutex<Set<UUID>>([])
    private let pending = Mutex<[String: [UUID: Receipt]]>([:])

    func begin(_ id: UUID) -> Bool {
        writers.withLock { $0.insert(id).inserted }
    }

    func end(_ id: UUID) {
        writers.withLock { _ = $0.remove(id) }
    }

    func isWriting(_ id: UUID) -> Bool {
        writers.withLock { $0.contains(id) }
    }

    func unsaved(in directory: URL) -> [UUID: Receipt] {
        let path = directory.roomLexicallyNormalized.path
        return pending.withLock { $0[path] ?? [:] }
    }

    func finish(_ receipt: Receipt, in directory: URL, saved: Bool) {
        let path = directory.roomLexicallyNormalized.path
        pending.withLock { records in
            if saved {
                records[path]?.removeValue(forKey: receipt.id)
                if records[path]?.isEmpty == true { records[path] = nil }
            } else {
                records[path, default: [:]][receipt.id] = receipt
            }
        }
    }
}
