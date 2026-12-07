import Foundation
import Observation
import RoomCore

/// The big files and folders nobody has changed for months, and what the person ticked among them. Nothing here is ever
/// ticked for them: these are their own files.
@Observable @MainActor
final class RoomCleanUpModel {
    private(set) var untouched: [UntouchedItem] = []
    private(set) var ticked: Set<String> = []
    private(set) var isLooking = false
    @ObservationIgnored private var generation = 0

    func toggle(_ id: String) {
        guard untouched.contains(where: { $0.id == id }) else { return }
        if ticked.remove(id) == nil { ticked.insert(id) }
    }

    /// Reads dates on disk, off the main thread. `scopes` are the folders macOS lets Room read.
    func look(in map: RoomStoredTree?, home: URL, excluding: Set<String>, scopes: [URL], now: Date = Date()) async {
        #if DEBUG
        if debugHolds { return }
        #endif
        generation += 1
        let mine = generation
        guard let tree = map?.tree else { return install([]) }
        isLooking = true
        let search = Task.detached(priority: .utility) {
            let held = scopes.filter { $0.startAccessingSecurityScopedResource() }
            defer { held.forEach { $0.stopAccessingSecurityScopedResource() } }
            return UntouchedFinder.find(in: tree, root: home, excluding: excluding, now: now)
        }
        let found = await withTaskCancellationHandler { await search.value } onCancel: { search.cancel() }
        guard mine == generation else { return }
        isLooking = false
        if !Task.isCancelled { install(found) }
    }

    /// Takes what moved to Trash off the list, so it never counts twice.
    func removeMoved(_ receipt: FolderTrashReceipt) {
        let moved = receipt.items.filter { $0.status == .trashed }.map(\.originalPath)
        install(untouched.filter { item in
            let path = item.url.standardizedFileURL.path
            return !moved.contains { path == $0 || path.hasPrefix($0 + "/") }
        })
    }

    private func install(_ items: [UntouchedItem]) {
        untouched = items
        // A tick never outlives the thing it was made on.
        ticked.formIntersection(items.map(\.id))
    }

    #if DEBUG
    /// Screenshot fixture only.
    static var debugInjected: RoomCleanUpModel?
    @ObservationIgnored private var debugHolds = false
    func debugInstall(_ items: [UntouchedItem]) {
        install(items)
        debugHolds = true
    }
    #endif
}

extension RoomCleanUpModel {
    /// Everything that could go, from caches, projects and the person's own files, with its ticks as they stand. Empty
    /// until a check has finished.
    func items(cache: RoomViewModel, developer: RoomDeveloperModel, folderTrash: RoomFolderTrashModel?, home: URL,
               now: Date = Date()) -> [RoomCleanUpItem] {
        guard cache.hasReport, !cache.isScanning, !cache.isPartialScan else { return [] }
        let groups = cache.foundGroups(folderTrash)
        var items = cacheItems(cache)
        items += groups.flatMap(\.rows).filter(\.tickable).map { row in
            let label = row.category == .installers ? nil
                : RoomLossLabel.of(cache.descriptions.description(of: row.item), cache.descriptions.subject(of: row.item))
            let note = label.map { $0.loss.title + "." } ?? "An installer you can probably download again. \(row.item.reason ?? "")"
            return RoomCleanUpItem(id: Self.found + row.id, part: row.category == .installers ? .untouched : .caches,
                                   name: row.item.name, note: note, url: row.item.url, bytes: row.item.bytes,
                                   goingBytes: cache.found.isTicked(row) ? row.item.bytes : 0,
                                   kind: row.category == .installers ? .archives : .apps, changedAt: row.item.modifiedAt,
                                   isFound: true)
        }
        let canMove = folderTrash != nil
        items += (developer.projectScan?.projects ?? []).filter { $0.buildBytes > 0 && RoomDeveloperBuildFolders.isStale($0, now: now) }
            .map { project in
                RoomCleanUpItem(id: Self.build + project.id, part: .builds, name: "\(project.name) builds",
                                note: RoomCleanUpList.buildNote(project, now: now), url: project.url, bytes: project.buildBytes,
                                goingBytes: canMove && developer.buildSelection.contains(project.id) ? project.buildBytes : 0,
                                kind: .developer, changedAt: project.lastChanged, tickable: canMove)
            }
        let trashed = folderTrash?.trashedPaths ?? []
        items += untouched.filter { !trashed.contains($0.url.standardizedFileURL.path)
                || FileManager.default.fileExists(atPath: $0.url.path) }.map { item in
            RoomCleanUpItem(id: Self.own + item.id, part: .untouched, name: item.url.lastPathComponent,
                            note: RoomCleanUpList.untouchedNote(item, home: home, now: now), url: item.url, bytes: item.bytes,
                            goingBytes: canMove && ticked.contains(item.id) ? item.bytes : 0,
                            kind: item.kind.flatMap(StorageKind.init(rawValue:)) ?? .documents, changedAt: item.changedAt,
                            tickable: canMove)
        }
        return RoomCleanUpList.sorted(items)
    }

    /// What a scan has found so far, so its rooms fill in while it runs. Nothing is chosen until it ends.
    func foundSoFar(_ cache: RoomViewModel) -> [RoomCleanUpItem] {
        guard cache.isScanning else { return [] }
        return RoomCleanUpList.sorted(cache.sources.map { source in
            RoomCleanUpItem(id: source.id, part: .caches, name: source.name, note: "You can choose once the scan ends.", url: nil,
                            bytes: cache.foundSoFar[source.id] ?? 0, kind: source.category == .apps ? .apps : .developer)
        })
    }

    private func cacheItems(_ cache: RoomViewModel) -> [RoomCleanUpItem] {
        func item(_ key: String, _ sourceID: String, _ name: String, _ note: String, _ path: String, _ bytes: Int64,
                  _ matches: (Eligibility) -> Bool) -> RoomCleanUpItem {
            let loss = cache.lossLabel(of: sourceID, matches).loss.title
            let category = cache.sources.first { $0.id == sourceID }?.category
            let first = path.split(separator: "\n").first.map(String.init)
            return RoomCleanUpItem(id: key, part: .caches, name: name, note: note.isEmpty ? loss + "." : "\(loss). \(note).",
                                   url: first.map { URL(fileURLWithPath: $0) }, bytes: bytes,
                                   goingBytes: cache.selectedBytes(for: key), kind: category == .apps ? .apps : .developer,
                                   changedAt: cache.newestChange(in: sourceID, matches))
        }
        func sentence(_ text: String) -> String { text.prefix(1).uppercased() + text.dropFirst() }
        return cache.sources.filter(\.isAvailable).map {
            item($0.id, $0.id, $0.name, cache.putBack.contains($0.id) ? "You put this back before" : "", $0.path, $0.eligibleBytes, \.isEligible)
        } + cache.recentRows.map {
            item($0.id, $0.sourceID, $0.name, sentence($0.note), $0.path, $0.bytes, \.isRecent)
        } + cache.offeredRows.map {
            item($0.id, $0.sourceID, $0.name, sentence($0.note), $0.path, $0.bytes, \.isOffered)
        }
    }

    private static let found = "found:", build = "build:", own = "own:"

    /// Ticks or unticks an item wherever its tick is kept.
    func toggle(_ item: RoomCleanUpItem, cache: RoomViewModel, developer: RoomDeveloperModel,
                folderTrash: RoomFolderTrashModel?) {
        guard item.tickable else { return }
        if item.id.hasPrefix(Self.found) {
            let id = String(item.id.dropFirst(Self.found.count))
            if let row = cache.foundGroups(folderTrash).flatMap(\.rows).first(where: { $0.id == id }) { cache.found.toggle(row) }
        } else if item.id.hasPrefix(Self.build) {
            developer.toggleBuildFolders(String(item.id.dropFirst(Self.build.count)))
        } else if item.id.hasPrefix(Self.own) {
            toggle(String(item.id.dropFirst(Self.own.count)))
        } else {
            cache.toggleSelection(id: item.id)
        }
    }

    /// The files and folders ticked here, as one review. Caches are moved by their own engine.
    func review(cache: RoomViewModel, developer: RoomDeveloperModel, folderTrash: RoomFolderTrashModel?,
                now: Date = Date()) -> RoomFolderTrashModel.Review? {
        guard let folderTrash else { return nil }
        // Only what this screen lists: a fresh project ticked on Developer is reviewed there.
        let listed = Set((developer.projectScan?.projects ?? []).filter { RoomDeveloperBuildFolders.isStale($0, now: now) }.map(\.url))
        let builds = developer.selectedBuildFolders.filter { listed.contains($0.project) }
        let found = cache.found.chosen(in: cache.foundGroups(folderTrash))
        let own = untouched.filter { ticked.contains($0.id) }
        return .joining([folderTrash.review(buildFolders: builds), folderTrash.review(found: found),
                         folderTrash.review(untouched: own)],
                        chosen: builds.map { ($0.url, $0.name) } + found.map { ($0.item.url, $0.item.name) }
                            + own.map { ($0.url, $0.url.lastPathComponent) })
    }
}
