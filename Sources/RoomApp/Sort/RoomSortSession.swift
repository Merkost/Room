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

    var untouched: UntouchedItem {
        UntouchedItem(url: url, bytes: bytes, changedAt: changedAt, isDirectory: isDirectory, fileCount: fileCount)
    }

    var installerRow: RoomFoundRow {
        .init(item: .init(url: url, place: .mapped, name: name, bytes: bytes, files: fileCount, reason: nil),
              category: .installers, tickable: true)
    }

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

    private(set) var queue: [RoomSortItem]
    private(set) var startedWithItems: Bool
    private(set) var totalBytes: Int64
    private var pending: [RoomSortItem]
    private var history: [Step] = []
    private(set) var failures: [String: String] = [:]

    init(_ items: [RoomSortItem] = []) {
        let unique = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, second in
            second.installer && !first.installer ? second : first
        })
        queue = unique.values.sorted { $0.bytes == $1.bytes ? $0.id < $1.id : $0.bytes > $1.bytes }
        pending = queue
        startedWithItems = !queue.isEmpty
        totalBytes = queue.reduce(0) { $0 + $1.bytes }
    }

    var current: RoomSortItem? { pending.first }
    var position: Int { queue.count - pending.count + 1 }
    var left: Int { pending.count }
    var canUndo: Bool { !history.isEmpty }
    var pile: [RoomSortItem] { decided(.trash) }
    var later: [RoomSortItem] { decided(.later) }
    var kept: [RoomSortItem] { decided(.keep) }
    var pileBytes: Int64 { pile.reduce(0) { $0 + $1.bytes } }

    @discardableResult mutating func choose(_ choice: Choice) -> Step? {
        guard !pending.isEmpty else { return nil }
        let step = Step(item: pending.removeFirst(), choice: choice)
        history.append(step)
        return step
    }

    @discardableResult mutating func undo() -> Step? {
        guard let step = history.popLast() else { return nil }
        pending.removeAll { $0.id == step.item.id }
        pending.insert(step.item, at: 0)
        return step
    }

    /// Every item with what was chosen for it. Nil while its card waits.
    var choices: [(item: RoomSortItem, choice: Choice?)] {
        pending.map { ($0, nil) } + history.map { ($0.item, $0.choice) }
    }

    /// The same file with a newer stamp.
    mutating func renew(_ item: RoomSortItem) {
        func renewed(_ old: RoomSortItem) -> RoomSortItem { old.id == item.id ? item : old }
        queue = queue.map(renewed)
        pending = pending.map(renewed)
    }

    /// Takes items out of the cards to come and out of what Undo brings back.
    mutating func remove(_ ids: Set<String>) {
        queue.removeAll { ids.contains($0.id) }
        pending.removeAll { ids.contains($0.id) }
        history.removeAll { ids.contains($0.item.id) }
    }

    mutating func retryLater() {
        guard pending.isEmpty else { return }
        pending = later
    }

    mutating func reload(_ items: [RoomSortItem]) {
        var next = Self(items)
        let byID = Dictionary(uniqueKeysWithValues: next.queue.map { ($0.id, $0) })
        let unchanged = Set(queue.compactMap { item in byID[item.id]?.stamp == item.stamp ? item.id : nil })
        next.history = history.compactMap { step in
            guard unchanged.contains(step.item.id), let item = byID[step.item.id] else { return nil }
            return Step(item: item, choice: step.choice)
        }
        let waiting = Set(pending.map(\.id))
        let decided = Set(next.history.map(\.item.id)).subtracting(waiting)
        next.pending.removeAll { decided.contains($0.id) }
        next.failures = failures.filter { unchanged.contains($0.key) }
        next.startedWithItems = startedWithItems || next.startedWithItems
        self = next
    }

    mutating func apply(_ receipt: FolderTrashReceipt) {
        let moved = Set(receipt.items.filter { $0.status == .trashed }.map(\.originalPath))
        queue.removeAll { moved.contains($0.id) }
        pending.removeAll { moved.contains($0.id) }
        history.removeAll { moved.contains($0.item.id) }
        for item in receipt.items {
            failures[item.originalPath] = item.status == .failed
                ? (item.message ?? "Room couldn’t move this item.") : nil
        }
    }

    private func decided(_ choice: Choice) -> [RoomSortItem] {
        let waiting = Set(pending.map(\.id))
        let decisions = Dictionary(history.map { ($0.item.id, $0.choice) }, uniquingKeysWith: { _, last in last })
        return queue.filter { !waiting.contains($0.id) && decisions[$0.id] == choice }
    }
}
