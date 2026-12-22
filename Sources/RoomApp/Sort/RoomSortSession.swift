import Foundation
import RoomCore

nonisolated struct RoomSortItem: Equatable, Sendable, Identifiable {
    let url: URL
    let bytes: Int64
    let changedAt: Date
    let fileCount: Int
    let kind: StorageKind
    let installer: Bool
    var stamp: FolderTrashStamp

    var id: String { url.standardizedFileURL.path }
    var name: String { url.lastPathComponent }
    var isDirectory: Bool { stamp.isDirectory }

    func place(in home: URL) -> String {
        let parents = url.deletingLastPathComponent().standardizedFileURL.pathComponents
        return parents.dropFirst(home.standardizedFileURL.pathComponents.count).first ?? "Home"
    }

    func age(now: Date) -> String { RoomCacheRow.unchangedNote(newest: changedAt, now: now) }

    func previewURL(hide: RoomHideState) -> URL? {
        hide.isOn || isDirectory ? nil : url
    }

    func spoken(home: URL, now: Date, hide: RoomHideState) -> String {
        guard !hide.masksNow else { return isDirectory ? "Folder, hidden" : "File, hidden" }
        return [name, RoomFormat.gb(bytes), place(in: home), age(now: now)].joined(separator: ", ")
    }
}

nonisolated extension RoomSortItem {
    /// One of the person's own files as Clean Up lists it. Without a stamp nothing could be matched to it later.
    init?(_ item: UntouchedItem) {
        guard let stamp = item.stamp else { return nil }
        self.init(url: item.url, bytes: item.bytes, changedAt: item.changedAt, fileCount: item.fileCount,
                  kind: item.kind.flatMap(StorageKind.init(rawValue:)) ?? .documents, installer: false, stamp: stamp)
    }

    /// An old installer, from what was read when it was found.
    init?(_ installer: RoomLeftItem) {
        guard let stamp = installer.stamp else { return nil }
        self.init(url: installer.url, bytes: installer.bytes, changedAt: installer.modifiedAt ?? .distantPast,
                  fileCount: installer.files, kind: .archives, installer: true, stamp: stamp)
    }
}

nonisolated struct RoomSortSession: Equatable, Sendable {
    enum Choice: Equatable, Sendable { case trash, later, keep }
    struct Step: Equatable, Sendable {
        let item: RoomSortItem
        let choice: Choice
    }

    private var pending: [RoomSortItem]
    private var history: [Step] = []

    /// Biggest first. A file listed as an old installer too has one card, the installer's.
    init(_ items: [RoomSortItem] = []) {
        let unique = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, second in
            second.installer && !first.installer ? second : first
        })
        pending = unique.values.sorted { $0.bytes == $1.bytes ? $0.id < $1.id : $0.bytes > $1.bytes }
    }

    var current: RoomSortItem? { pending.first }
    var left: Int { pending.count }
    var canUndo: Bool { !history.isEmpty }

    /// Every item with what was chosen for it. Nil while its card waits.
    var choices: [(item: RoomSortItem, choice: Choice?)] {
        pending.map { ($0, nil) } + history.map { ($0.item, $0.choice) }
    }

    mutating func choose(_ choice: Choice) {
        guard !pending.isEmpty else { return }
        history.append(Step(item: pending.removeFirst(), choice: choice))
    }

    mutating func undo() -> Step? {
        guard let step = history.popLast() else { return nil }
        pending.insert(step.item, at: 0)
        return step
    }

    /// The same file with a newer stamp.
    mutating func renew(_ item: RoomSortItem) {
        pending = pending.map { $0.id == item.id ? item : $0 }
    }

    /// Takes items out of the cards to come and out of what Undo brings back.
    mutating func remove(_ ids: Set<String>) {
        pending.removeAll { ids.contains($0.id) }
        history.removeAll { ids.contains($0.item.id) }
    }
}
