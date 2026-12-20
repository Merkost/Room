import Foundation
import RoomCore

nonisolated enum RoomReviewNames {
    static func parents(for rows: [(name: String, parent: URL?)]) -> [URL?] {
        let counts = Dictionary(rows.map { ($0.name, 1) }, uniquingKeysWith: +)
        return rows.map { counts[$0.name, default: 0] > 1 ? $0.parent : nil }
    }

    static func partial(_ source: String, entry: RoomCleanupCandidate, verifiedNPM: Bool) -> String {
        if verifiedNPM {
            return "\(source) · \(entry.shortParent)"
        }
        return entry.name == source ? source : "\(entry.name) · \(source)"
    }

    static func spoken(_ name: String, parent: URL?, hidden: Bool) -> String {
        guard !hidden else { return "Place, name hidden" }
        return [name, parent?.path].compactMap { $0 }.joined(separator: ", ")
    }
}

nonisolated enum RoomReviewPrivacy {
    struct Permission {
        let path: String?
        let allowLabel: String

        init(_ url: URL, inTrash: Bool, hidden: Bool) {
            path = hidden ? nil : inTrash ? "Item in Trash · \(url.path)" : url.path
            allowLabel = hidden ? "Allow this folder" : "Allow exactly \(url.path)"
        }
    }

    static func error(_ message: String?, hidden: Bool) -> String? {
        guard let message else { return nil }
        return hidden ? "Room couldn’t complete that." : message
    }
}

/// Availability is queried on map selection changes. Index eligible items and their enclosing folders once per report.
nonisolated struct RoomMapCleanupPathIndex {
    private let items: Set<String>
    private let folders: Set<Substring>

    init(_ paths: [String]) {
        items = Set(paths)
        var enclosingFolders: Set<Substring> = []
        for path in items {
            // Siblings share all the ancestors above their parent. Stop as soon
            // as we meet a folder already indexed, keeping character boundaries.
            var end = path.endIndex
            while let index = path[..<end].lastIndex(of: "/") {
                let folder = index == path.startIndex ? path[...index] : path[..<index]
                guard enclosingFolders.insert(folder).inserted else { break }
                end = index
            }
        }
        folders = enclosingFolders
    }

    func contains(path: String, includesContents: Bool) -> Bool {
        items.contains(path) || (includesContents && folders.contains(path[...]))
    }
}

nonisolated struct RoomMapCleanup: Equatable, Sendable {
    let location: URL
    let reportID: UUID
    let rows: [RoomCleanupReview.Row]
    var includesContents = true
    /// Rows that touch something the person chose to keep. They are theirs to tick.
    var unticked: Set<String> = []

    func includes(_ entryIDs: Set<UUID>) -> Bool {
        !entryIDs.isEmpty && entryIDs.isSubset(of: Set(rows.flatMap(\.entryIDs)))
    }

    func matches(_ url: URL, path: String) -> Bool {
        Self.matches(url, path: path, includesContents: includesContents)
    }

    static func matches(_ url: URL, path: String, includesContents: Bool) -> Bool {
        url.path == path || (includesContents && url.path.hasPrefix(path == "/" ? "/" : path + "/"))
    }
}

nonisolated enum RoomMapCleanupAction: Equatable {
    case check, checking, review, empty
}

nonisolated struct RoomCleanupReview: Equatable, Sendable {
    /// The selection behind the menu-bar button. Copy-on-write sets avoid building every
    /// review row on each menu refresh. Nothing here survives a launch.
    struct MenuTarget: Hashable, Sendable {
        let reportID: UUID
        let candidates: UUID
        let selected: Set<String>
        let excluded: Set<UUID>
        let bytes: Int64
    }

    /// Each row holds precisely what its checkbox can authorize for the life of the sheet.
    struct CacheSnapshot: Equatable, Sendable {
        let reportID: UUID
        let candidates: UUID
        let rows: [Row]
        let selected: Set<String>
    }

    struct Row: Equatable, Sendable, Identifiable {
        var id: String                 // RoomSource.id (family)
        var name: String
        var bytes: Int64               // eligibleBytes
        var consequence: String        // user's words, e.g. "Rebuilt by ./gradlew on next sync"
        var entryIDs: Set<UUID>
        var parentFolders: Set<String> // Store: exact parents from authorizationLocations
        var pickedBytes: Int64? = nil
        var location: String? = nil
        var sourceID: String? = nil

        var selectedBytes: Int64 { pickedBytes ?? bytes }
        var reviewParent: URL? {
            if let location { return URL(fileURLWithPath: location, isDirectory: false).deletingLastPathComponent() }
            return parentFolders.count == 1 ? parentFolders.first.map { URL(fileURLWithPath: $0, isDirectory: true) } : nil
        }
    }
    enum Phase: Equatable, Sendable { case reviewing, preparingAccess, moving, finished }
    enum Commit: Equatable, Sendable {
        case move(Int64)
        case selectAtLeastOne
        case allow(Int)                // "Allow %d folders to continue"
        case checkingAccess
        case moving
    }

    var rows: [Row]
    var selected: Set<String>
    var store: Bool
    var allowed: Set<String> = []
    var phase: Phase = .reviewing

    var selectedRows: [Row] { rows.filter { selected.contains($0.id) } }
    var onlyVerifiedNPM: Bool {
        store && !selectedRows.isEmpty && selectedRows.allSatisfy { ($0.sourceID ?? $0.id) == "npm-downloads" }
    }
    var selectedBytes: Int64 { selectedRows.reduce(0) { $0 + $1.selectedBytes } }
    var offeredBytes: Int64 { rows.reduce(0) { $0 + $1.bytes } }
    var selectedEntryIDs: Set<UUID> { selectedRows.reduce(into: Set<UUID>()) { $0.formUnion($1.entryIDs) } }
    var requiredFolders: Set<String> { store ? selectedRows.reduce(into: Set<String>()) { $0.formUnion($1.parentFolders) } : [] }
    var missingFolders: Set<String> { requiredFolders.subtracting(allowed) }

    var commit: Commit {
        switch phase {
        case .moving, .finished: return .moving
        case .preparingAccess: return .checkingAccess
        case .reviewing:
            if selectedBytes <= 0 { return .selectAtLeastOne }
            if store, !missingFolders.isEmpty { return .allow(missingFolders.count) }
            return .move(selectedBytes)
        }
    }
    var canCommit: Bool { if case .move = commit { return true }; return false }
    var canCancel: Bool { phase != .moving }

    /// Toggling in the sheet is live (CA-10) and keeps grants that are still needed (narrowing never re-asks).
    mutating func toggle(_ id: String) {
        guard phase == .reviewing, rows.contains(where: { $0.id == id }) else { return }
        if selected.contains(id) { selected.remove(id) } else { selected.insert(id) }
        allowed.formIntersection(requiredFolders)
    }

    /// "Before you move" (CA-11): selected consequences deduplicated in row order, then kept safe.
    /// What Trash means is said once, by `RoomReviewWords.body`.
    func beforeYouMove(keptBytes: Int64?, keptExample: String?, format: (Int64) -> String) -> [String] {
        var seen = Set<String>(); var lines: [String] = []
        for r in selectedRows where !r.consequence.isEmpty && seen.insert(r.consequence).inserted { lines.append(r.consequence) }
        if let keptBytes, keptBytes > 0 {
            lines.append("Kept safe: \(format(keptBytes))" + (keptExample.map { ", including \($0)." } ?? "."))
        }
        return lines
    }

    /// CA-13: a row ticks only when the engine has reported every one of its entries as saved in the receipt.
    func tickedRows(reported: Set<UUID>) -> Set<String> {
        Set(selectedRows.filter { !$0.entryIDs.isEmpty && $0.entryIDs.isSubset(of: reported) }.map(\.id))
    }
}

/// Store: which existing grants survive a selection change and which folders still need Allow….
nonisolated enum RoomStoreGrantPlan {
    static func queue(locations: [URL], granted: Set<String>, hidden: Bool) -> (next: URL?, progress: String) {
        let required = Set(locations.map(\.path))
        let count = granted.intersection(required).count
        let next = hidden ? nil : locations.first { !granted.contains($0.path) }
        return (next, "\(count) of \(required.count) allowed")
    }

    static func reconcile(required: Set<String>, granted: Set<String>) -> (keep: Set<String>, release: Set<String>, ask: Set<String>) {
        (granted.intersection(required), granted.subtracting(required), required.subtracting(granted))
    }
}

/// The review sheet's words (nav-v3): "Move 22 GB to Trash?" and one plain line about what happens next.
nonisolated enum RoomReviewWords {
    enum Kind: Sendable { case caches, cachesInFolder, ownFolders, foundFolders, buildFolders, cleanUp }

    static func title(_ bytes: Int64, hidden: Bool) -> String {
        hidden ? "Move ••• to Trash?" : "Move \(RoomFormat.gb(bytes)) to Trash?"
    }

    /// True only when everything selected rebuilds itself or downloads again.
    static func comesBack(_ losses: [RoomLoss]) -> Bool {
        !losses.isEmpty && losses.allSatisfy { $0 <= .downloadsAgain }
    }

    /// What VoiceOver says of a review row after its name: the tick, the size, then how the move went.
    static func rowValue(size: String, selected: Bool, partial: Bool, saved: Bool, kept: Bool, hidden: Bool) -> String {
        var parts = [partial ? "Some items selected" : selected ? "Selected" : "Not selected",
                     hidden ? "size hidden" : size]
        if saved { parts.append("Saved in receipt") } else if kept { parts.append("Kept") }
        return parts.joined(separator: ", ")
    }

    /// `named`: the list itself says which of them may be an only copy.
    /// `comesBack` matters to cache reviews only: logs and diagnostics are gone for good once Trash is emptied.
    static func body(_ kind: Kind, comesBack: Bool = false, named: Bool = false, verifiedNPM: Bool = false) -> String {
        if verifiedNPM { return "May download again. Offline installs may fail. Space can return after you empty Trash." }
        let restore = "History can put matching items back in empty locations until you empty Trash."
        return switch kind {
        case .caches: (comesBack ? "Rebuildable caches. " : "") + restore
        case .cachesInFolder:
            (comesBack ? "Rebuildable caches in your folder. " : "From the folder you picked. ") + restore
        case .foundFolders: "Room’s suggestions can be wrong. " + restore
        case .ownFolders: "These are your own files and folders, not caches. " + restore
        case .cleanUp:
            (named ? "" : comesBack ? "Caches and build folders. " : "Some of these may be your only copy. ") + restore
        case .buildFolders: "You may need to rebuild or download dependencies. " + restore
        }
    }
}
