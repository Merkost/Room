import Foundation
import Observation
import RoomCore

/// Evidence that something Room moved came back: a later complete scan found the same path again, holding a fair
/// share of what moved. Room never guesses this. With no such scan there is no evidence and nothing is said.
nonisolated struct RoomRegrowth: Codable, Equatable, Sendable {
    let path: String
    let movedAt: Date
    let movedBytes: Int64
    let seenAt: Date
    let seenBytes: Int64

    /// Back this soon counts as fast: worth trying other things first next time.
    static let fastDays = 7
    /// Evidence older than this no longer says much about how the thing behaves now.
    static let keepDays = 90

    /// Whole days from the move to the scan that found it again, at least one. The real return may be sooner.
    var days: Int { max(1, Int((seenAt.timeIntervalSince(movedAt) / 86_400).rounded(.up))) }
    var isFast: Bool { days <= Self.fastDays }
    var label: String {
        days == 1 ? String(localized: "regrowth.day", defaultValue: "Back within a day")
                  : String(localized: "regrowth.days", defaultValue: "Back within \(days) days")
    }

    /// What it must hold again to count as back: a quarter of what moved, and at least 10 MB.
    static func threshold(moved: Int64) -> Int64 { max(moved / 4, 10_000_000) }

    /// Cache roots are already lexically normalized. Compare the paths in memory,
    /// even when a moved item no longer exists at its recorded location.
    static func scanKey(_ path: String) -> String {
        RoomProtectionPath.expandingSystemAliases(path)
    }

    static func historyKey(_ path: String) -> String {
        scanKey(URL(fileURLWithPath: path, isDirectory: false).roomLexicallyNormalized.path)
    }

    /// What a complete scan found at a path.
    struct Seen: Equatable, Sendable {
        let bytes: Int64
        let identity: FileIdentity?
    }

    /// Compares one complete scan with what Room moved before it. Only a different file at the old path counts:
    /// Room's Restore and Finder's Put Back return the same file, which is not growth. With either identity
    /// unknown, nothing is said. Receipts from before "Forget history…" are left out.
    static func observe(_ activity: [RoomActivity], found: @autoclosure () -> [String: Seen], scannedAt: Date,
                        since forgotten: Date? = nil) -> [RoomRegrowth] {
        var latest: [String: (date: Date, bytes: Int64, identity: FileIdentity?)] = [:]
        for receipt in activity where receipt.date < scannedAt && receipt.standing != .restored
            && forgotten.map({ receipt.date > $0 }) ?? true {
            for item in receipt.details where !item.isRestored && item.bytes > 0 {
                let path = historyKey(item.path)
                if let known = latest[path], known.date >= receipt.date { continue }
                latest[path] = (receipt.date, item.bytes, item.identity)
            }
        }
        // A scan can have thousands of entries and no cleanup history.
        guard !latest.isEmpty else { return [] }
        let found = found()
        return latest.compactMap { path, moved in
            guard let now = found[path], now.bytes >= threshold(moved: moved.bytes),
                  let before = moved.identity, let after = now.identity,
                  before.device == after.device, before.inode != after.inode else { return nil }
            return RoomRegrowth(path: path, movedAt: moved.date, movedBytes: moved.bytes, seenAt: scannedAt, seenBytes: now.bytes)
        }.sorted { $0.path < $1.path }
    }

    func isCurrent(at now: Date) -> Bool { now.timeIntervalSince(seenAt) <= Double(Self.keepDays) * 86_400 }
}

/// Keeps what scans showed growing back, one entry per path, so the next plan can learn from it.
@Observable @MainActor final class RoomRegrowthStore {
    static let shared = RoomRegrowthStore()
    static let key = "RoomRegrowthEvidence"

    static let forgottenKey = "RoomRegrowthForgottenAt"

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let now: () -> Date
    private(set) var byPath: [String: RoomRegrowth]
    /// Receipts from before this stay out of new evidence.
    private(set) var forgottenAt: Date?

    init(defaults: UserDefaults = .standard, now: @escaping () -> Date = Date.init) {
        self.defaults = defaults
        self.now = now
        forgottenAt = defaults.object(forKey: Self.forgottenKey) as? Date
        let saved = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([RoomRegrowth].self, from: $0) } ?? []
        let date = now()
        byPath = Dictionary(saved.filter { $0.isCurrent(at: date) }.map { (RoomRegrowth.historyKey($0.path), $0) },
                            uniquingKeysWith: { $0.seenAt >= $1.seenAt ? $0 : $1 })
    }

    /// A newer move of the same path replaces older evidence; so does a newer scan of the same move.
    func record(_ found: [RoomRegrowth], now: Date = Date()) {
        var changed = false
        for item in found {
            let key = RoomRegrowth.historyKey(item.path)
            if let known = byPath[key],
               known.movedAt > item.movedAt || (known.movedAt == item.movedAt && known.seenAt <= item.seenAt && known.days <= item.days) {
                continue
            }
            byPath[key] = item
            changed = true
        }
        let expired = byPath.filter { now.timeIntervalSince($0.value.seenAt) > Double(RoomRegrowth.keepDays) * 86_400 }
        for path in expired.keys { byPath[path] = nil }
        if changed || !expired.isEmpty, let data = try? JSONEncoder().encode(Array(byPath.values)) {
            defaults.set(data, forKey: Self.key)
        }
    }

    /// "Forget history…" removes this evidence too.
    func forget() {
        byPath = [:]
        defaults.removeObject(forKey: Self.key)
        let date = now()
        forgottenAt = date
        defaults.set(date, forKey: Self.forgottenKey)
    }

    /// The quickest return among these paths, if any came back fast.
    func fastest(_ paths: [String], movedAt: Date? = nil) -> RoomRegrowth? {
        fastest(in: Set(paths.map(RoomRegrowth.historyKey)), movedAt: movedAt)
    }

    /// Clean Up already has standardized paths. Only ask for them if there is
    /// evidence, then visit the smaller collection and read the clock once.
    func fastest(in paths: @autoclosure () -> Set<String>, movedAt: Date? = nil) -> RoomRegrowth? {
        let evidence = byPath
        guard !evidence.isEmpty else { return nil }
        let paths = paths()
        let matches = paths.count < evidence.count
            ? paths.compactMap { evidence[$0] }
            : evidence.compactMap { paths.contains($0.key) ? $0.value : nil }
        let date = now()
        return matches.lazy.filter { item in
            item.isFast && item.isCurrent(at: date) && movedAt.map { abs(item.movedAt.timeIntervalSince($0)) < 1 } ?? true
        }
        .min { $0.days == $1.days ? $0.path < $1.path : $0.days < $1.days }
    }

    /// What this receipt moved that a later scan found again. Evidence for a later move of the same path
    /// belongs to that later receipt.
    func returned(after receipt: RoomActivity) -> RoomRegrowth? {
        fastest(receipt.details.filter { !$0.isRestored }.map(\.path), movedAt: receipt.date)
    }
}
