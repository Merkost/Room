import Foundation
import Observation
import RoomCore

@MainActor @Observable
final class RoomHistoryFindState {
    private(set) var isOpen = false
    private(set) var receiptID: UUID?
    var text = ""
    var filter = RoomHistorySearch.Filter.all

    func open(receiptID: UUID? = nil, filter: RoomHistorySearch.Filter = .all) {
        self.receiptID = receiptID
        self.filter = filter
        text = ""
        isOpen = true
    }

    func allReceipts() {
        receiptID = nil
        filter = .all
    }

    func close() {
        isOpen = false
        text = ""
        allReceipts()
    }
}

nonisolated extension RoomActivityItem {
    var historyStatus: String {
        if isRestored { return "Restored" }
        switch restoreState {
        case .ready: return "In Trash"
        case .needsAccess: return "Check access…"
        case .occupied: return "Location in use"
        case .gone: return "Emptied"
        case .putBack: return "Restored"
        case .unavailable: return "Check Trash"
        case nil: return canRestore ? "Check Trash" : "Not moved"
        }
    }

    /// Keep the original path for copying and for distinguishing equal names.
    var parent: String { (path as NSString).deletingLastPathComponent }

    var sourceName: String? {
        switch source {
        case "diskMap": "Disk Map"
        case "cleanup", "caches": "Clean Up"
        case "developer": "Developer"
        default: source
        }
    }
}

/// Search the rows on each receipt independently. A title may name several unrelated
/// files, so it must never make a sibling look like a match.
nonisolated struct RoomHistorySearch: Equatable, Sendable {
    enum Filter: String, CaseIterable, Identifiable, Sendable {
        case all = "All items"
        case recoverable = "Can restore"
        case waiting = "In Trash"
        case restored = "Restored"
        case emptied = "Emptied"
        case unverified = "Needs review"

        var id: Self { self }

        init(_ filter: RoomHistoryPresentation.Filter) {
            switch filter {
            case .all: self = .all
            case .waiting: self = .waiting
            case .restored: self = .restored
            case .emptied: self = .emptied
            case .unverified: self = .unverified
            }
        }

        func includes(_ item: RoomActivityItem) -> Bool {
            if self == .all { return true }
            if item.wasPutBack { return self == .restored }
            switch self {
            case .recoverable: return item.canRequestRestore
            case .waiting: return item.restoreState == .ready || item.restoreState == .occupied
            case .emptied: return item.restoreState == .gone
            case .unverified: return item.restoreState == .unavailable || item.restoreState == .needsAccess
                || item.restoreState == .occupied || item.restoreState == nil
            case .all, .restored: return false
            }
        }
    }

    // Pinned sections share one lazy stack. Different receipts often have
    // the same first index, name and even original path.
    struct Row: Hashable, Sendable {
        let receiptID: UUID
        let position: Int
    }

    struct Group: Identifiable, Equatable, Sendable {
        let id: UUID
        let receiptIndex: Int
        let rows: [Row]
    }

    struct Results: Equatable, Sendable {
        var groups: [Group] = []
        var count: Int { groups.reduce(0) { $0 + $1.rows.count } }
        var filters: Set<Filter> = [.all]
    }

    let text: String
    let receiptID: UUID?
    let filter: Filter
    let receipts: [RoomActivity]

    /// Names and paths are already in the receipt. No filesystem lookup or indexing on disk.
    actor Index {
        private let locale = Locale.current
        private var receipts: [RoomActivity] = []
        private var fields: [[NSString]] = []

        private func fold(_ value: String) -> String {
            value.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: locale)
        }

        func matches(_ request: RoomHistorySearch) -> Results? {
            guard !Task.isCancelled else { return nil }
            if receipts != request.receipts {
                receipts = request.receipts
                fields = Array(repeating: [], count: receipts.count)
            }
            let words = request.text.split(whereSeparator: \.isWhitespace).map { word in
                fold(word.hasPrefix("~/") ? String(word.dropFirst()) : String(word))
            }
            var result = Results()
            for (i, receipt) in receipts.enumerated() {
                guard request.receiptID == nil || request.receiptID == receipt.id else { continue }
                var matching: [Row] = []
                for (j, item) in receipt.details.enumerated() {
                    guard !Task.isCancelled else { return nil }
                    if !words.isEmpty {
                        if fields[i].count == j {
                            let label = [item.name, item.path, item.sourceName ?? ""].joined(separator: "\n")
                            fields[i].append(fold(label) as NSString)
                        }
                        let label = fields[i][j]
                        guard words.allSatisfy({ label.range(of: $0, options: .literal).location != NSNotFound }) else { continue }
                    }
                    for option in Filter.allCases where option.includes(item) { result.filters.insert(option) }
                    guard request.filter.includes(item) else { continue }
                    matching.append(Row(receiptID: receipt.id, position: j))
                }
                if !matching.isEmpty {
                    result.groups.append(Group(id: receipt.id, receiptIndex: i, rows: matching))
                }
            }
            return result
        }
    }
}
