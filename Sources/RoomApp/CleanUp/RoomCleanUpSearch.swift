import Foundation
import Observation
import RoomCore

/// A search lives only for the current scan. Peeking never enables search.
@MainActor @Observable
final class RoomCleanUpFindState {
    private var report: UUID?
    private var places: Set<String>?
    var text = ""

    var inGroup: Bool { places != nil }

    func open(_ id: UUID, only places: Set<String>? = nil) {
        if report != id || self.places != places { text = "" }
        report = id
        self.places = places
    }

    func searchAll() {
        places = nil
    }

    func showAll() {
        searchAll()
        text = ""
    }

    func close() {
        report = nil
        showAll()
    }

    /// Rebuild from live rows. A grouped tile can outlast a place which was
    /// just excluded, and two places may share a display name.
    func scope(in all: RoomCleanUpSearch) -> RoomCleanUpSearch {
        guard let places else { return all }
        return RoomCleanUpSearch(records: all.records.filter { places.contains($0.id) })
    }

    func initialRows(in scope: RoomCleanUpSearch) -> RoomCleanUpSearch.Results? {
        guard let places else { return nil }
        return .init(rows: places.intersection(scope.records.lazy.map(\.id)))
    }

    func isOpen(for id: UUID?, hide: RoomHideState) -> Bool {
        !hide.isOn && report != nil && report == id
    }
}

/// Only the names and locations already in the scan. No file access while typing.
nonisolated struct RoomCleanUpSearch: Equatable, Sendable {
    struct Record: Equatable, Sendable {
        let id: String
        /// First is the displayed name. Other fields are visible labels for this place.
        let fields: [String]
        var path: String?
        var entries: [RoomCleanupCandidate] = []
        var detail: String?
    }

    struct Hit: Equatable, Sendable, Identifiable {
        var id: UUID { entry.id }
        let key: String
        let entry: RoomCleanupCandidate
        let sourceName: String
        let multipleRoots: Bool

        var subtitle: String {
            if multipleRoots {
                let parent = entry.shortParent
                if !parent.isEmpty { return "\(sourceName) · \(parent)" }
            }
            let leaf = entry.url.lastPathComponent
            let place = leaf == entry.name ? entry.url.deletingLastPathComponent().lastPathComponent : leaf
            return place == sourceName || place.isEmpty ? sourceName : "\(sourceName) · \(place)"
        }
    }

    struct Results: Equatable, Sendable {
        var rows: Set<String> = []
        var entries: [Hit] = []
        var count: Int { rows.count + entries.count }

        /// A place can be partly chosen, or represented by individual matches only.
        /// Subtract those matches from that place alone, even with very large totals.
        func chosenOutside(_ items: [RoomCleanUpItem], selected: (UUID, String) -> Bool) -> Int64 {
            var remaining = Dictionary(items.lazy.filter { $0.isTicked && !rows.contains($0.id) }
                .map { ($0.id, $0.goingBytes) }, uniquingKeysWith: max)
            for hit in entries {
                guard let bytes = remaining[hit.key], bytes > 0, selected(hit.id, hit.key) else { continue }
                remaining[hit.key] = max(0, bytes - max(0, hit.entry.bytes))
            }
            return RoomCleanUpList.sum(remaining.values)
        }

        func groups(in all: [RoomFoundGroup]) -> [RoomFoundGroup] {
            all.compactMap { group in
                let kept = group.rows.filter { rows.contains(RoomCleanUpModel.foundID($0.id)) }
                return kept.isEmpty ? nil : RoomFoundGroup(category: group.category, rows: kept)
            }
        }
    }

    let records: [Record]

    func find(_ text: String, using index: Index = Index()) async -> Results? {
        await index.find(text, in: self)
    }

    /// The open field owns this index. A query can visit tens of thousands of
    /// cache entries. Fold each name once, and only prepare paths on demand.
    actor Index {
        private struct Key: Hashable {
            let position: Int
            let includePath: Bool
        }

        private var scope: RoomCleanUpSearch?
        private var names: [Key: [NSString]] = [:]
        private let locale = Locale.current

        private func fold(_ value: String) -> String {
            value.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: locale)
        }

        private func use(_ current: RoomCleanUpSearch) {
            if scope != current {
                names.removeAll()
                scope = current
            }
        }

        /// Begin as the field opens. A keystroke takes priority and can pick up
        /// exactly where preparation stopped, even within one large source.
        func prepare(_ current: RoomCleanUpSearch) {
            guard !Task.isCancelled else { return }
            use(current)
            for (position, record) in current.records.enumerated() where !record.entries.isEmpty {
                let key = Key(position: position, includePath: false)
                guard !Task.isCancelled, prepared(record.entries, key: key) != nil else { return }
            }
        }

        private func prepared(_ entries: [RoomCleanupCandidate], key: Key) -> [NSString]? {
            if let values = names[key], values.count == entries.count { return values }
            var values = names.removeValue(forKey: key) ?? []
            values.reserveCapacity(entries.count)
            for entry in entries.dropFirst(values.count) {
                guard !Task.isCancelled else {
                    names[key] = values
                    return nil
                }
                let location = key.includePath ? entry.url.path : entry.url.lastPathComponent
                values.append(fold(location == entry.name ? location : entry.name + "\n" + location) as NSString)
            }
            names[key] = values
            return values
        }

        fileprivate func find(_ text: String, in current: RoomCleanUpSearch) -> Results? {
            guard !Task.isCancelled else { return nil }
            use(current)
            // Shared parents like "Studio Projects" should only match explicit paths.
            let includePath = text.contains("/")
            let words = text.split(whereSeparator: \.isWhitespace).map { word in
                fold(word.hasPrefix("~/") ? String(word.dropFirst()) : String(word))
            }
            guard !words.isEmpty else { return nil }
            var result = Results()
            for (position, record) in current.records.enumerated() {
                guard !Task.isCancelled else { return nil }
                let files = !record.entries.isEmpty
                let fields = record.fields + (includePath && !files ? [record.path ?? ""] : [])
                let labels = fold(fields.joined(separator: "\n")) as NSString
                let missing = words.filter { word in
                    (files && word.contains("/")) || labels.range(of: word, options: .literal).location == NSNotFound
                }
                if missing.isEmpty {
                    result.rows.insert(record.id)
                    continue
                }

                // Several folders can share one checkbox. An explicit path must
                // match the files themselves, never one of the combined roots.
                let detail = fold(record.detail ?? "") as NSString
                let required = missing.filter { word in
                    (files && word.contains("/")) || detail.range(of: word, options: .literal).location == NSNotFound
                }
                let before = result.entries.count
                if files {
                    let key = Key(position: position, includePath: includePath)
                    guard let values = prepared(record.entries, key: key) else { return nil }
                    let terms = required.isEmpty ? missing : required
                    let multipleRoots = record.path?.contains("\n") == true
                    for (entry, value) in zip(record.entries, values) {
                        guard !Task.isCancelled else { return nil }
                        if terms.allSatisfy({ value.range(of: $0, options: .literal).location != NSNotFound }) {
                            result.entries.append(Hit(key: record.id, entry: entry,
                                                      sourceName: record.fields.first ?? "", multipleRoots: multipleRoots))
                        }
                    }
                }
                // A match in the subtitle alone is less specific than a filename.
                if required.isEmpty, before == result.entries.count { result.rows.insert(record.id) }
            }
            return Task.isCancelled ? nil : result
        }
    }

    @MainActor static func scope(model: RoomViewModel, items: [RoomCleanUpItem],
                                 groups: [RoomFoundGroup]) -> Self {
        var records: [Record] = []
        func cache(_ key: String, _ name: String, _ section: String, _ source: RoomSource?) {
            records.append(.init(id: key, fields: [name, section], path: source?.path,
                                 entries: model.cleanupCandidates(for: key), detail: source?.subtitle))
        }
        let sources = Dictionary(model.sources.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for source in model.sources where source.isAvailable {
            cache(source.id, source.name, "Caches Safe to remove", source)
        }
        for row in model.recentRows { cache(row.id, row.name, "Caches Used recently", sources[row.sourceID]) }
        for row in model.offeredRows { cache(row.id, row.name, "Installed apps’ caches", sources[row.sourceID]) }
        for row in model.inUseRows {
            records.append(.init(id: row.id, fields: [row.name, row.note, "Caches Open right now In use"],
                                 path: sources[row.sourceID]?.path))
        }
        for item in items where item.part != .caches && !item.isFound {
            records.append(.init(id: item.id, fields: [item.name, item.part.title, item.note], path: item.url?.path))
        }
        for group in groups {
            for row in group.rows {
                let owner = row.hold == .changed ? nil : model.descriptions.description(of: row.item)?.owner
                let fields = [row.item.name, row.item.url.lastPathComponent, row.category.title, owner ?? "", row.openApp ?? "",
                              group.category == nil ? "Room leaves these" : ""]
                records.append(.init(id: RoomCleanUpModel.foundID(row.id), fields: fields, path: row.id))
            }
        }
        return Self(records: records)
    }
}
