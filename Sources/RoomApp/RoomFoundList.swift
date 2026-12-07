import AppKit
import Foundation
import RoomCore

/// An app that is open, enough to know whose folder must not move under it.
nonisolated struct RoomRunningApp: Equatable, Sendable {
    let bundleID: String
    let name: String

    static func current() -> [Self] {
        NSWorkspace.shared.runningApplications.compactMap { app in
            app.bundleIdentifier.map { Self(bundleID: $0, name: app.localizedName ?? $0) }
        }
    }
}

/// One folder Room has no cleanup rule for, as Clean Up lists it.
nonisolated struct RoomFoundRow: Identifiable, Equatable, Sendable {
    var id: String { item.id }
    let item: RoomLeftItem
    let category: FolderCategory
    let tickable: Bool
    /// The open app the folder belongs to, which has to be quit first.
    var openApp: String?
}

nonisolated struct RoomFoundGroup: Identifiable, Equatable, Sendable {
    var id: String { category?.rawValue ?? "left" }
    /// Nil is what Room leaves: app data, the person's files, and whatever it can't place or won't offer.
    let category: FolderCategory?
    let rows: [RoomFoundRow]
    var bytes: Int64 { rows.reduce(0) { $0 + $1.item.bytes } }
}

nonisolated enum RoomFoundList {
    struct Input: Sendable {
        let items: [RoomLeftItem]
        let words: [String: FolderDescription]
        let subjects: [String: FolderSubject]
        let installers: [RoomLeftItem]
        let protected: [String]
        let trashed: Set<String>
        let running: [RoomRunningApp]
        let folderTrash: RoomFolderTrashModel?

        func groups() -> [RoomFoundGroup] {
            // What was moved from here is gone until it is put back.
            func present(_ item: RoomLeftItem) -> Bool {
                !Task.isCancelled && (!trashed.contains(item.url.standardizedFileURL.path)
                    || FileManager.default.fileExists(atPath: item.url.path))
            }
            return RoomFoundList.make(items: items.filter(present), words: { words[$0.id] },
                                      subject: { subjects[$0.id] }, installers: installers.filter(present),
                                      protected: protected, running: running,
                                      canMove: folderTrash != nil && RoomFolderTrashModel.isAvailable,
                                      movable: { !Task.isCancelled && folderTrash?.protection(for: $0) == nil })
        }

        @concurrent func readGroups() async -> [RoomFoundGroup] { groups() }
    }

    /// Sorts the leftovers into the junk groups, in a fixed order, and what Room leaves last. `canMove` is false in the
    /// App Store edition, which names the groups and offers no tick. `movable` says whether the Trash would take it.
    static func make(items: [RoomLeftItem], words: (RoomLeftItem) -> FolderDescription?,
                     subject: (RoomLeftItem) -> FolderSubject?, installers: [RoomLeftItem] = [], protected: [String],
                     running: [RoomRunningApp],
                     canMove: Bool, movable: (URL) -> Bool = { _ in true }) -> [RoomFoundGroup] {
        var junk: [FolderCategory: [RoomFoundRow]] = [:]
        let reachable = installers.filter { !canMove || movable($0.url) }
        if !reachable.isEmpty {
            junk[.installers] = reachable.map {
                RoomFoundRow(item: $0, category: .installers, tickable: canMove)
            }
        }
        var left: [RoomFoundRow] = []
        for item in items.sorted(by: { $0.bytes == $1.bytes ? $0.id < $1.id : $0.bytes > $1.bytes }) {
            let said = words(item)
            let category = FolderCategory.of(said)
            let offered = !item.isPartial && !item.holdsOtherPlaces && !touches(item.url.path, protected)
                && (!canMove || movable(item.url))
                && subject(item).map { FolderCategory.mayOffer(said, $0) } == true
            guard offered else {
                left.append(RoomFoundRow(item: item, category: category, tickable: false))
                continue
            }
            let open = openApp(owning: ownerNames(for: item, said: said), running: running)
            junk[category, default: []].append(RoomFoundRow(item: item, category: category,
                                                            tickable: canMove && open == nil, openApp: open))
        }
        var groups = FolderCategory.allCases.compactMap { category in
            junk[category].map { RoomFoundGroup(category: category, rows: $0) }
        }
        if !left.isEmpty { groups.append(RoomFoundGroup(category: nil, rows: left)) }
        return groups
    }

    /// Whether a folder is, holds or sits inside something the check marked as protected.
    private static func touches(_ path: String, _ protected: [String]) -> Bool {
        protected.contains { $0 == path || $0.hasPrefix(path + "/") || path.hasPrefix($0 + "/") }
    }

    static func ownerNames(for item: RoomLeftItem, said: FolderDescription?) -> Set<String> {
        Set([item.url.lastPathComponent, item.name, said?.owner].compactMap { $0?.lowercased() })
    }

    static func openApp(owning names: Set<String>, running: [RoomRunningApp]) -> String? {
        return running.first { app in
            let identifier = app.bundleID.lowercased()
            // A maker's folder ("JetBrains", "Google") belongs to every app of theirs.
            let maker = identifier.split(separator: ".").dropFirst().first.map(String.init)
            return names.contains(identifier) || names.contains(app.name.lowercased())
                || maker.map(names.contains) == true
        }?.name
    }

    /// Whether every one of these may still be ticked, asked again just before they move.
    static func stillTickable(_ urls: [URL], in groups: [RoomFoundGroup]) -> Bool {
        let tickable = Set(groups.flatMap(\.rows).filter(\.tickable).map(\.item.url))
        return urls.allSatisfy(tickable.contains)
    }
}

/// What the person ticked among the found folders. It only ever starts empty.
nonisolated struct RoomFoundSelection: Equatable, Sendable {
    /// Each ticked folder with the group it was listed under when the person ticked it.
    private var ticks: [String: FolderCategory] = [:]

    var ticked: Set<String> { Set(ticks.keys) }

    mutating func toggle(_ row: RoomFoundRow) {
        guard row.tickable else { return }
        if ticks.removeValue(forKey: row.id) == nil { ticks[row.id] = row.category }
    }

    mutating func clear() { ticks = [:] }

    /// Forgets ticks on anything that can no longer be ticked, so none comes back by itself.
    mutating func keep(_ tickable: Set<String>) { ticks = ticks.filter { tickable.contains($0.key) } }

    mutating func removeMoved(_ receipt: FolderTrashReceipt) {
        let paths = receipt.items.filter { $0.status == .trashed }.map(\.originalPath)
        ticks = ticks.filter { tick in
            !paths.contains { tick.key == $0 || tick.key.hasPrefix($0 + "/") }
        }
    }

    func isTicked(_ row: RoomFoundRow) -> Bool { row.tickable && ticks[row.id] == row.category }

    /// The ticked rows that may still be ticked, still listed as what they were ticked as.
    func chosen(in groups: [RoomFoundGroup]) -> [RoomFoundRow] {
        groups.flatMap(\.rows).filter(isTicked)
    }
}
