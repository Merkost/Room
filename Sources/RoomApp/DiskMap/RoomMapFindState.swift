import Foundation
import Observation
import RoomCore

/// Keep a search independent of the displayed level. Only choosing a result
/// navigates the real map. The original view can then be recovered in one step.
@MainActor @Observable
final class RoomMapFindState {
    private struct Position: Equatable {
        let revision: UUID
        let level: String
        let picked: String?

        init(_ model: RoomDiskMapModel) {
            revision = model.revision
            level = model.levelPath
            picked = model.selectedPath
        }
    }

    private var retired = false
    private let worker: RoomMapSearch.Worker
    private let origin: Position
    private let rootPath: String?
    private let homePath: String
    private let excluded: Set<String>
    private var destination: Position?
    private var reply: (RoomMapSearch.Request, RoomMapSearch.Results)?
    private(set) var scope: String
    private(set) var cursor: String?
    var query = RoomMapSearch.Query() {
        didSet {
            if query != oldValue { cursor = nil }
        }
    }

    init(model: RoomDiskMapModel, home: URL, excluded: Set<String>, worker: RoomMapSearch.Worker = .init()) {
        self.worker = worker
        origin = Position(model)
        scope = model.levelPath
        rootPath = model.rootURL?.path
        homePath = home.path
        self.excluded = excluded
    }

    var visiting: Bool { destination != nil }
    /// What the list draws. While new words are being searched it still describes
    /// the previous ones, so nothing flickers. Nothing may act on it.
    var shown: RoomMapSearch.Results? { reply?.1 }
    /// The answer to what is typed now. Choosing, moving and opening use only this.
    var results: RoomMapSearch.Results? {
        guard let (request, found) = reply, request == self.request(tiles: request.source.tiles) else { return nil }
        return found
    }
    var highlight: String? { cursor ?? shown?.items.first?.id }
    var chosen: RoomMapSearch.Item? {
        guard let cursor else { return results?.items.first }
        return results?.items.first { $0.id == cursor }
    }

    func isCurrent(_ model: RoomDiskMapModel, excluded: Set<String>) -> Bool {
        !retired && model.current != nil && (destination ?? origin) == Position(model) && self.excluded == excluded
    }

    func request(tiles: [String]) -> RoomMapSearch.Request {
        let source = RoomMapSearch.Source(revision: origin.revision, scope: scope, rootPath: rootPath,
            homePath: homePath, excluded: excluded, tiles: tiles)
        return RoomMapSearch.Request(source: source, query: query)
    }

    func update(_ request: RoomMapSearch.Request, level: RoomTreeNode) async {
        guard !retired, !visiting, request == self.request(tiles: request.source.tiles), reply?.0 != request else { return }
        guard let result = await worker.results(for: request, level: level),
              !Task.isCancelled, !retired, !visiting, request == self.request(tiles: request.source.tiles) else { return }
        if let cursor, !result.items.contains(where: { $0.id == cursor }) { self.cursor = nil }
        reply = (request, result)
    }

    /// False when there is nothing to move through, so the key can do its usual job.
    @discardableResult
    func move(_ delta: Int) -> Bool {
        guard let items = results?.items, !items.isEmpty else { return false }
        let current = cursor.flatMap { path in items.firstIndex { $0.id == path } } ?? 0
        cursor = items[min(items.count - 1, max(0, current + delta))].id
        return true
    }

    func pickTile(_ path: String) {
        query.tile = query.tile == path ? nil : path
    }

    func clearFilters() {
        query = .init(text: query.text)
    }

    func search(in path: String) {
        guard !retired, !visiting, path != scope else { return }
        scope = path
        query.tile = nil
        cursor = nil
        reply = nil
    }

    /// Even two maps scanned at the same instant can describe different data.
    /// Never translate a row from an old map into a URL on a new one.
    func accepts(_ item: RoomMapSearch.Item, in model: RoomDiskMapModel, excluded: Set<String>) -> Bool {
        !visiting && isCurrent(model, excluded: excluded)
            && results?.items.contains(item) == true
            && model.current?.tree.descendant(at: item.id)?.relativePath == item.id
    }

    func visit(_ item: RoomMapSearch.Item, in model: RoomDiskMapModel, excluded: Set<String>) -> Bool {
        guard accepts(item, in: model, excluded: excluded) else { return false }
        if item.opens {
            guard model.go(to: item.id) else { return false }
        } else {
            let folder = item.id.split(separator: "/").dropLast().joined(separator: "/")
            guard model.go(to: folder) else { return false }
            model.select(item.id)
        }
        cursor = item.id
        destination = Position(model)
        return true
    }

    func resume(in model: RoomDiskMapModel, excluded: Set<String>) -> Bool {
        guard visiting, isCurrent(model, excluded: excluded), model.go(to: origin.level) else { return false }
        model.select(origin.picked)
        destination = nil
        return true
    }

    func clear() {
        retired = true
        reply = nil
        query = .init()
        cursor = nil
        scope = ""
        destination = nil
    }
}
