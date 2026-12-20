import Foundation
import RoomCore

/// A search reads the names retained by the map. It cannot start a scan,
/// grant access or resolve a typed path against the filesystem.
nonisolated enum RoomMapSearch {
    enum Content: String, CaseIterable, Sendable {
        case all = "All items"
        case files = "Files"
        case folders = "Folders"

        func includes(_ directory: Bool) -> Bool {
            self == .all || (self == .folders) == directory
        }
    }

    enum Minimum: Int64, CaseIterable, Sendable {
        case any = 0
        case hundredMB = 100_000_000
        case oneGB = 1_000_000_000
        case tenGB = 10_000_000_000

        var title: String { self == .any ? "Any size" : "\(RoomFormat.gb(rawValue))+" }
    }

    struct Query: Equatable, Sendable {
        var text = ""
        var content = Content.all
        var minimum = Minimum.any
        var tile: String?

        /// Anything beyond the words that narrows the list, including a room.
        var narrowed: Bool { content != .all || minimum != .any || tile != nil }
    }

    /// Translate only receipts under this root. Ignore similarly named folders
    /// and account for the /private spelling of macOS temporary folders.
    static func exclusions(under root: URL?, moved: Set<String>) -> Set<String> {
        guard let root, !moved.isEmpty else { return [] }
        let base = RoomProtectionPath.expandingSystemAliases(root.roomLexicallyNormalized.path)
        let prefix = base == "/" ? base : base + "/"
        var paths = Set<String>()
        for path in moved where path.hasPrefix("/") {
            let url = URL(fileURLWithPath: path, isDirectory: false)
            let full = RoomProtectionPath.expandingSystemAliases(url.roomLexicallyNormalized.path)
            if full == base || base.hasPrefix(full + "/") { return [""] }
            if full.hasPrefix(prefix) { paths.insert(String(full.dropFirst(prefix.count))) }
        }
        return paths
    }

    struct Source: Equatable, Sendable {
        let revision: UUID
        let scope: String
        let rootPath: String?
        let homePath: String
        let excluded: Set<String>
        let tiles: [String]
    }

    struct Request: Equatable, Sendable {
        let source: Source
        let query: Query
    }

    struct Item: Identifiable, Equatable, Sendable {
        let id: String
        let name: String
        let parent: String
        let tile: String
        let bytes: Int64
        let isDirectory: Bool
        let opens: Bool
        let partial: Bool
        let kind: StorageKind?
    }

    struct Results: Sendable {
        var items: [Item] = []
        var shares: [String: Int64] = [:]
        var grouped = false
        var partial = false
    }

    private struct Terms {
        let words: [String]
        let phrase: String
        let absolute: Bool
        let root: String?

        init(_ text: String, rootPath: String?, homePath: String) {
            var value = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if value.count > 1, value.first == value.last, value.first == "\"" || value.first == "'" {
                value.removeFirst()
                value.removeLast()
            }
            if value.hasPrefix("file:"), let url = URL(string: value), url.isFileURL,
               url.host?.isEmpty != false || url.host == "localhost" {
                value = url.path
            }
            if value.hasPrefix("~/") { value = homePath + value.dropFirst() }
            value = value.replacingOccurrences(of: "\\ ", with: " ")
            while value.count > 1 && value.hasSuffix("/") { value.removeLast() }
            absolute = value.hasPrefix("/")
            phrase = fold(value)
            root = rootPath.map { fold($0 == "/" ? "" : $0) }
            words = phrase.split(whereSeparator: \.isWhitespace).map(String.init)
        }

        /// Exact names and paths come first. A folder term can qualify a file
        /// term, but two siblings can never satisfy one another's search.
        func rank(name: String, path: String) -> Int? {
            if absolute {
                guard let root else { return nil }
                let full = root + "/" + path
                return full == phrase ? 0 : (full.hasPrefix(phrase) ? 3 : nil)
            }
            if words.isEmpty || name == phrase || path == phrase { return 0 }
            var inName = 0
            for word in words {
                if name.contains(word) { inName += 1 }
                else if !path.contains(word) { return nil }
            }
            if inName == words.count { return 1 }
            return inName > 0 ? 2 : 3
        }
    }

    private static func fold(_ value: String) -> String {
        value.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }

    private struct Entry: Sendable {
        let item: Item
        let name: String
        let path: String
        let depth: Int
    }

    /// Entries are in tree order. An ancestor that matches already accounts for
    /// the bytes of its descendants, even if those descendants also get rows.
    private struct Index: Sendable {
        let source: Source
        var entries: [Entry] = []
        var grouped = false
        var partial = false

        init(source: Source, level: RoomTreeNode) {
            self.source = source
            guard !source.excluded.contains(where: {
                $0.isEmpty || $0 == source.scope || source.scope.hasPrefix($0 + "/")
            }) else { return }
            let tiles = Set(source.tiles)
            for child in level.children {
                let tile = tiles.contains(child.relativePath) ? child.relativePath : source.scope + RoomDiskRoomsLayout.other
                append(child, parent: level, tile: tile, depth: 0)
            }
            recordCoverage(level)
        }

        private mutating func recordCoverage(_ node: RoomTreeNode) {
            if let other = node.other, other.itemCount > 0 || other.allocatedBytes > 0 { grouped = true }
            if node.isPartial || node.other?.isPartial == true { partial = true }
        }

        private mutating func append(_ node: RoomTreeNode, parent: RoomTreeNode, tile: String, depth: Int) {
            guard !Task.isCancelled, node.allocatedBytes > 0, !source.excluded.contains(node.relativePath),
                  valid(node, parent: parent) else { return }
            let opens = node.isDirectory && node.canStepInside && !RoomDiskBiggest.isWhole(node)
            let item = Item(id: node.relativePath, name: node.name,
                            parent: parent.relativePath.isEmpty ? parent.name : parent.relativePath,
                            tile: tile, bytes: node.allocatedBytes, isDirectory: node.isDirectory,
                            opens: opens, partial: node.isPartial, kind: StorageKind.dominant(node.kindBytes))
            entries.append(Entry(item: item, name: fold(node.name), path: fold(node.relativePath), depth: depth))
            recordCoverage(node)
            if opens {
                for child in node.children { append(child, parent: node, tile: tile, depth: depth + 1) }
            }
        }

        func matches(_ query: Query) -> Results? {
            let terms = Terms(query.text, rootPath: source.rootPath, homePath: source.homePath)
            var result = Results(grouped: grouped, partial: partial)
            var includedDepth: Int?
            var matches: [(item: Item, rank: Int)] = []
            for entry in entries {
                guard !Task.isCancelled else { return nil }
                let item = entry.item
                if let depth = includedDepth, entry.depth <= depth { includedDepth = nil }
                guard query.tile == nil || query.tile == item.tile,
                      query.content.includes(item.isDirectory), item.bytes >= query.minimum.rawValue,
                      let rank = terms.rank(name: entry.name, path: entry.path) else { continue }
                matches.append((item, rank))
                if includedDepth == nil {
                    let sum = result.shares[item.tile, default: 0].addingReportingOverflow(item.bytes)
                    result.shares[item.tile] = sum.overflow ? Int64.max : sum.partialValue
                    includedDepth = entry.depth
                }
            }
            matches.sort { a, b in
                if a.rank != b.rank { return a.rank < b.rank }
                if a.item.bytes != b.item.bytes { return a.item.bytes > b.item.bytes }
                return a.item.id < b.item.id
            }
            result.items = matches.map(\.item)
            return Task.isCancelled ? nil : result
        }
    }

    /// One index lives for the duration of Find. A refresh, permission change
    /// or different set of visible rooms invalidates every cached name.
    actor Worker {
        private var index: Index?
        private let pause: @Sendable () async -> Void

        /// `pause` lets a test hold a finished search before its reply is delivered.
        init(pause: @escaping @Sendable () async -> Void = {}) {
            self.pause = pause
        }

        func results(for request: Request, level: RoomTreeNode) async -> Results? {
            guard !Task.isCancelled, request.source.scope == level.relativePath else { return nil }
            if index?.source != request.source {
                let next = Index(source: request.source, level: level)
                guard !Task.isCancelled else { return nil }
                index = next
            }
            let found = index?.matches(request.query)
            await pause()
            return found
        }
    }

    private static func valid(_ node: RoomTreeNode, parent: RoomTreeNode) -> Bool {
        guard !node.name.isEmpty, node.name != ".", node.name != "..", !node.name.contains("/"),
              !node.name.utf8.contains(0) else { return false }
        return node.relativePath == (parent.relativePath.isEmpty ? node.name : parent.relativePath + "/" + node.name)
    }

    /// The command bar only needs a handful of hits from the home map.
    static func quickMatches(_ text: String, in home: RoomTreeNode, root: String, limit: Int) -> [RoomTreeNode] {
        guard limit > 0 else { return [] }
        let terms = Terms(text, rootPath: root, homePath: root)
        var found: [(node: RoomTreeNode, rank: Int)] = []
        func look(_ parent: RoomTreeNode) {
            for node in parent.children where node.allocatedBytes > 0 && valid(node, parent: parent) {
                // Go To lists big things by name. What merely sits inside a folder of that name is Find's job.
                if let rank = terms.rank(name: fold(node.name), path: fold(node.relativePath)),
                   rank < 3 || terms.absolute {
                    found.append((node, rank))
                }
                if node.isDirectory && !RoomDiskBiggest.isWhole(node) { look(node) }
            }
        }
        look(home)
        found.sort { a, b in
            if a.rank != b.rank { return a.rank < b.rank }
            if a.node.allocatedBytes != b.node.allocatedBytes { return a.node.allocatedBytes > b.node.allocatedBytes }
            return a.node.relativePath < b.node.relativePath
        }
        return found.prefix(limit).map(\.node)
    }
}
