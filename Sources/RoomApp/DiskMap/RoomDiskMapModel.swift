import Foundation
import Observation
import RoomCore

nonisolated struct RoomMapCleanupTarget: Equatable {
    let url: URL
    let revision: UUID
    let levelPath: String
    let selectedPath: String?

    var path: String { selectedPath ?? levelPath }
    var includesContents: Bool { !path.isEmpty }
}

/// Navigation reads the bounded result of the last walk. Only explicit map actions call the engine.
@Observable @MainActor
final class RoomDiskMapModel {
    private(set) var revision = UUID()
    private(set) var current: RoomStoredTree? {
        didSet {
            ticks.shows(map: current?.rootID)
            ticks.keep { current?.tree.descendant(at: $0) != nil }
        }
    }
    private(set) var rootURL: URL?
    private(set) var changedAt: Date?
    private(set) var pendingFolder: URL?

    var hasLostAccess: Bool { current != nil && rootURL == nil }
    private(set) var levelPath = ""
    private(set) var selectedPath: String?
    private(set) var progress: DiskScanProgress?
    private(set) var blueprint: RoomBlueprint?
    private(set) var catalog = RoomTreeCatalog()
    var ticks = RoomMapSelection()

    var level: RoomTreeNode? { current?.tree.descendant(at: levelPath) }
    var trail: [RoomTreeNode] { current?.tree.trail(to: levelPath) ?? [] }
    var canStepOut: Bool { !levelPath.isEmpty }
    var canCompare: Bool { !comparisons.isEmpty }
    var cleanupTarget: RoomMapCleanupTarget? {
        let path = selectedPath ?? levelPath
        guard let current, !current.cancelled, current.tree.descendant(at: path) != nil,
              let url = url(for: path) else { return nil }
        return RoomMapCleanupTarget(url: url, revision: revision, levelPath: levelPath, selectedPath: selectedPath)
    }
    var comparisons: [(earlier: RoomTreeNode, date: Date)] {
        guard let current, let entry = catalog.entries[current.rootID] else { return [] }
        return [entry.previous, entry.recent].compactMap { candidate in
            guard let candidate, RoomCompare.isAvailable(current: current, previous: candidate),
                  let folder = candidate.tree.descendant(at: levelPath), folder.isDirectory
            else { return nil }
            return (folder, candidate.scannedAt)
        }
    }

    func syncReferences(_ entry: RoomTreeStore.SavedMap) {
        guard entry.current.rootID == current?.rootID, entry.current.scannedAt == current?.scannedAt else { return }
        catalog.restore(current: entry.current, previous: entry.previous, recent: entry.recent, lastUsed: entry.root.lastUsed)
    }

    func begin(url: URL) {
        revision = UUID()
        ticks.clear()
        if rootURL?.standardizedFileURL != url.standardizedFileURL {
            current = nil
            levelPath = ""
            selectedPath = nil
        }
        rootURL = url
        pendingFolder = nil
        progress = nil
        let earlier = Dictionary(uniqueKeysWithValues: (current?.tree.children ?? []).map { node in
            (node.name, (node.allocatedBytes, StorageKind.dominant(node.kindBytes)?.rawValue))
        })
        blueprint = RoomBlueprint(earlier: earlier, earlierDate: current?.scannedAt)
    }

    /// A folder is rescanned inside the shown map: the map stays on screen, with no blueprint drawn over it.
    func beginSplice() {
        revision = UUID()
        ticks.clear()
        progress = nil
        blueprint = nil
    }

    #if DEBUG
    /// Screenshot fixture only.
    func debugStop() { blueprint?.stop(at: Date()) }
    #endif

    func accept(_ update: DiskScanProgress) {
        progress = update
        let now = Date()
        if let total = update.topLevelTotal { blueprint?.setTopLevelTotal(total) }
        blueprint?.progress(files: update.visitedFiles, bytes: update.allocatedBytes)
        for room in update.completedTopLevel {
            blueprint?.completed(name: room.name, bytes: room.bytes,
                kind: StorageKind.dominant(room.kindBytes)?.rawValue, isPartial: room.isPartial, at: now)
        }
        blueprint?.tick(now)
    }

    func record(_ mapped: DiskTreeReport, rootID: String, displayPath: String, isHome: Bool) {
        let map = RoomStoredTree(rootID: rootID, displayPath: displayPath, scannedAt: mapped.report.scannedAt,
            cancelled: mapped.report.cancelled, volumeUUID: mapped.volumeID,
            issueCount: mapped.report.unreadableItemCount, tree: RoomTreeBudget.trim(mapped.tree),
            lostRoot: mapped.report.lostRoot)
        if map.cancelled { blueprint?.stop(at: map.scannedAt) }
        else { blueprint?.finish(at: map.scannedAt) }
        install(map, url: mapped.report.url, isHome: isHome)
    }

    func install(_ map: RoomStoredTree, url: URL, isHome: Bool = false) {
        revision = UUID()
        if rootURL?.standardizedFileURL != url.standardizedFileURL {
            levelPath = ""
            ticks.clear()
        }
        rootURL = url
        pendingFolder = nil
        current = map
        if map.tree.descendant(at: levelPath)?.isDirectory != true { levelPath = "" }
        selectedPath = nil
        if isHome { catalog.homeRootID = map.rootID }
        catalog.record(map, now: map.scannedAt)
    }

    func restore(_ map: RoomStoredTree, previous: RoomStoredTree?, recent: RoomStoredTree? = nil, root: RoomTreeStore.Root, url: URL?) {
        revision = UUID()
        if rootURL?.standardizedFileURL != url?.standardizedFileURL { ticks.clear() }
        rootURL = url
        pendingFolder = nil
        current = map
        changedAt = root.changedAt
        levelPath = ""
        selectedPath = nil
        catalog.restore(current: map, previous: previous, recent: recent, lastUsed: root.lastUsed)
    }

    func updateChangeDate(_ updated: Date?) { changedAt = updated }

    func showUnmapped(_ url: URL) {
        removeCurrent()
        pendingFolder = url
    }

    /// Root-level selection uses an approved URL supplied by the caller and never reads a new folder.
    @discardableResult
    func openRetained(_ url: URL) -> Bool {
        guard let rootURL, RoomFileAccess.contains(parent: rootURL, child: url) else { return false }
        let parts = url.standardizedFileURL.pathComponents.dropFirst(rootURL.standardizedFileURL.pathComponents.count)
        return go(to: parts.joined(separator: "/"))
    }

    func select(_ path: String?) { selectedPath = path }

    @discardableResult
    func go(to relativePath: String) -> Bool {
        guard let node = current?.tree.descendant(at: relativePath), node.isDirectory,
              relativePath.isEmpty || node.canStepInside else { return false }
        levelPath = relativePath
        selectedPath = nil
        return true
    }

    /// Opens a folder, or the folder a thing is in with that thing chosen. `inside` false chooses a folder too.
    func show(_ relativePath: String, inside: Bool = true) {
        if inside, go(to: relativePath) { return }
        guard current?.tree.descendant(at: relativePath) != nil,
              go(to: relativePath.split(separator: "/").dropLast().joined(separator: "/")) else { return }
        selectedPath = relativePath
    }

    func stepOut() {
        guard canStepOut else { return }
        go(to: levelPath.split(separator: "/").dropLast().joined(separator: "/"))
    }

    func removeCurrent() {
        revision = UUID()
        if let current { catalog.forget(current.rootID) }
        current = nil
        rootURL = nil
        levelPath = ""
        selectedPath = nil
        progress = nil
        blueprint = nil
        changedAt = nil
        pendingFolder = nil
    }

    func url(for relativePath: String) -> URL? {
        guard let rootURL else { return nil }
        return relativePath.isEmpty ? rootURL : rootURL.appendingPathComponent(relativePath)
    }

    @discardableResult
    func replaceSubtree(at path: String, with result: DiskTreeReport) -> Bool {
        guard url(for: path)?.standardizedFileURL.path == result.report.url.standardizedFileURL.path,
              let next = current?.replacingFolder(at: path, with: result) else { return false }
        revision = UUID()
        current = next
        if next.tree.descendant(at: levelPath)?.isDirectory != true { levelPath = "" }
        if let selectedPath, next.tree.descendant(at: selectedPath) == nil { self.selectedPath = nil }
        return true
    }
}
