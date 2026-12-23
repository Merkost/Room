import Foundation
import RoomCore

nonisolated enum RoomDestination: String, Hashable, Sendable {
    case overview, clean, memory, disk, developer
    /// History is a place in the window. Settings is the macOS Settings window, not a place.
    case history
}

enum RoomCacheScanScope: String, CaseIterable, Identifiable, Sendable {
    case full, quick
    var id: String { rawValue }
    var title: String { self == .full ? "Full scan" : "Quick scan" }
}

struct RoomHeldReason: Identifiable, Sendable {
    var id: String { reason }
    let reason: String
    let bytes: Int64
    let count: Int
}

struct RoomSourceEntry: Identifiable, Sendable {
    var id: String { path }
    let name: String
    let path: String
    let bytes: Int64
    let reason: String?
}

enum RoomCategory: String, CaseIterable, Identifiable, Sendable {
    case agents, developer, apps
    var id: String { rawValue }
    var title: String {
        switch self {
        case .agents: "Agents"
        case .developer: "Developer"
        case .apps: "Apps"
        }
    }
}

struct RoomSource: Identifiable, Sendable {
    let id: String
    let name: String
    let subtitle: String
    let path: String
    let previewURL: URL?
    let notes: String
    let symbol: String
    let category: RoomCategory
    let bytes: Int64
    let eligibleBytes: Int64
    let entryCount: Int
    let selectableCount: Int
    let blockedReason: String?
    let isPartial: Bool
    let heldReasons: [RoomHeldReason]
    let largestEntries: [RoomSourceEntry]
    let isInspectionOnly: Bool
    /// Explicit impacts for eligible cleanup units, separate from mixed notes.
    var cleanupConsequences: [String] = []
    /// What moving this source's recently used items costs.
    var recentConsequences: [String] = []
    /// What moving an installed app's cache costs; offered, never ticked.
    var offeredConsequences: [String] = []
    var isAvailable: Bool { eligibleBytes > 0 && selectableCount > 0 }
}

/// A place on Clean Up that is not ticked for you: used recently (tickable) or open right now (not yet).
struct RoomCacheRow: Identifiable, Sendable, Equatable {
    /// A selection key for recent rows, so a place's old and recent parts are ticked separately.
    let id: String
    let sourceID: String
    let name: String
    let previewURL: URL?
    let note: String
    let bytes: Int64

    static func recentKey(_ sourceID: String) -> String { "recent:" + sourceID }
    static func isRecentKey(_ key: String) -> Bool { key.hasPrefix("recent:") }
    static func offeredKey(_ sourceID: String) -> String { "offered:" + sourceID }
    static func isOfferedKey(_ key: String) -> Bool { key.hasPrefix("offered:") }
    /// Rows Room never ticks, whatever was ticked last time or by "choose recommended".
    static func isHandPicked(_ key: String) -> Bool { isRecentKey(key) || isOfferedKey(key) }

    nonisolated static func unchangedNote(newest: Date, now: Date) -> String { "unchanged for \(age(newest: newest, now: now))" }

    nonisolated static func age(newest: Date, now: Date) -> String {
        let days = max(0, Int(now.timeIntervalSince(newest) / 86_400))
        if days >= 730 { return "\(days / 365) years" }
        if days >= 60 { return "\(days / 30) months" }
        return "\(days) days"
    }

    static func recentNote(newest: Date, now: Date) -> String {
        switch max(0, Int(now.timeIntervalSince(newest) / 86_400)) {
        case 0: "used today"
        case 1: "used yesterday"
        case let days: "used \(days) days ago"
        }
    }

    /// The engine's first sentence: "Xcode is running", "Gradle 9.6.1 is running".
    static func inUseNote(_ reason: String) -> String {
        let sentence = reason.range(of: ". ").map { reason[..<$0.lowerBound] } ?? reason[...]
        return String(sentence.hasSuffix(".") ? sentence.dropLast() : sentence)
    }
}

struct RoomProtectedSource: Identifiable, Sendable {
    let id: String
    let name: String
    let path: String
    let reason: String
    let bytes: Int64
}

nonisolated struct RoomActivity: Identifiable, Equatable, Sendable {
    let id: UUID
    let date: Date
    let bytes: Int64
    let itemCount: Int
    let restoredCount: Int
    let errorCount: Int
    let canRestore: Bool
    /// Said under the receipt when something moved that Room can't put back.
    var stranded: String?
    /// What Room last saw of it in Trash. Nil where it has not looked.
    var seen: RoomTrashObservation?
    let title: String
    /// The title holds the person's own file names.
    var namesFiles = false
    let details: [RoomActivityItem]
    /// Reuse the receipt's immutable array. A review never reconstructs an item from a label or a path.
    var originals: RoomRestorePlan.Items?
}

nonisolated struct RoomActivityItem: Identifiable, Equatable, Sendable {
    var cacheID: UUID?
    var id: String { cacheID?.uuidString ?? path }
    let name: String
    let path: String
    let message: String
    let isRestored: Bool
    let canRestore: Bool
    var bytes: Int64 = 0
    var source: String?
    var device: UInt64?
    var restoreState: RoomRestoreState?
    /// Device and inode when it moved. The same file back at its path was put back, not regrown.
    var identity: FileIdentity?
}
