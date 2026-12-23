#if !ROOM_APP_STORE
import Foundation
import Observation
import RoomCore

/// Clean Up's big files, one card at a time. The ticks and keeps stay where the list has them. This knows only which
/// card is next and what Undo takes back.
@Observable @MainActor
final class RoomOneByOneModel {
    private(set) var session = RoomSortSession()
    /// New for every card shown, so a click or swipe meant for one never lands on the next.
    private(set) var cardID = UUID()
    /// What sent the last card away. Nil when the list did, or Undo.
    @ObservationIgnored private(set) var lastChoice: RoomSortSession.Choice?
    /// The card whose file is being read.
    @ObservationIgnored private var reading: UUID?
    @ObservationIgnored private var isClosed = false
    /// A sheet is in front or something is moving. A file still being read then stays as it is.
    @ObservationIgnored var isPaused = false
    /// The last card's file had changed, so it left the list instead of being ticked.
    private(set) var lastDropped = false
    private let store: RoomSortStore
    private let read: (RoomSortItem) async -> RoomSortItem?
    private let renew: (RoomSortItem) -> Void
    private let setTick: (RoomSortItem, Bool) -> Void
    private let didKeep: (RoomSortItem) -> Void
    private let drop: (RoomSortItem) -> Void

    /// `read` gives the file as it is now, or nil when it's no longer what the list found. `renew` tells the list about a
    /// file that was only opened since.
    init(store: RoomSortStore, read: @escaping (RoomSortItem) async -> RoomSortItem?, renew: @escaping (RoomSortItem) -> Void,
         setTick: @escaping (RoomSortItem, Bool) -> Void, didKeep: @escaping (RoomSortItem) -> Void,
         drop: @escaping (RoomSortItem) -> Void) {
        self.store = store
        self.read = read
        self.renew = renew
        self.setTick = setTick
        self.didKeep = didKeep
        self.drop = drop
    }

    var isFinished: Bool { session.current == nil }
    var isReading: Bool { reading == cardID }
    var keepWriteFailed: Bool { store.writeFailed }

    /// The store must have been read by now, or a keep would write over the saved ones.
    func start(_ cards: [RoomSortItem]) {
        isClosed = false
        session = RoomSortSession(cards)
        show(after: nil)
    }

    /// A file still being read is left alone.
    func close() { isClosed = true }

    /// Trash looks at the file first, which can take a moment for a folder. Whatever is chosen meanwhile is ignored.
    func choose(_ choice: RoomSortSession.Choice, forCard card: UUID?, now: Date = Date()) async {
        let shown = cardID
        guard !isClosed, !isPaused, !isReading, card == nil || card == shown, var item = session.current else { return }
        if choice == .trash {
            reading = shown
            let current = await read(item)
            guard !isClosed, shown == cardID else { return }
            reading = nil
            guard !isPaused else { return }
            guard let current else {
                session.remove([item.id])
                show(after: nil)
                lastDropped = true
                drop(item)
                return
            }
            if current != item {
                item = current
                session.renew(item)
                renew(item)
            }
        }
        session.choose(choice)
        show(after: choice)
        switch choice {
        case .trash: setTick(item, true)
        case .later: break
        case .keep:
            store.remember(item, at: now)
            didKeep(item)
        }
    }

    func undo(now: Date = Date()) {
        guard !isClosed, !isPaused, !isReading, let step = session.undo() else { return }
        show(after: nil)
        switch step.choice {
        case .trash: setTick(step.item, false)
        case .later: break
        case .keep: store.forget(step.item, at: now)
        }
    }

    /// The list or its ticks changed. A card stays while its file is listed, not ticked and not kept, and a choice can
    /// be taken back while it still stands. `rows` are all of the list's, ticked and kept ones too.
    func listChanged(_ rows: [RoomSortItem], ticked: Set<String>, now: Date = Date()) {
        guard !isClosed else { return }
        let listed = Dictionary(rows.map { ($0.id, $0.stamp) }, uniquingKeysWith: { first, _ in first })
        let keeps = RoomSortKeeps(store.records)
        let gone = session.choices.filter { item, choice in
            listed[item.id] != item.stamp || ticked.contains(item.id) != (choice == .trash)
                || (keeps.keep(for: item, now: now) != nil) != (choice == .keep)
        }
        guard !gone.isEmpty else { return }
        let card = session.current?.id
        session.remove(Set(gone.map(\.item.id)))
        if session.current?.id != card { show(after: nil) }
    }

    private func show(after choice: RoomSortSession.Choice?) {
        lastChoice = choice
        lastDropped = false
        cardID = UUID()
    }
}

extension RoomOneByOneModel {
    /// Over Clean Up's list. `rows` reads it as it is now, and `toggle` is the list's own.
    convenience init(cleanUp: RoomCleanUpModel, cache: RoomViewModel, developer: RoomDeveloperModel, diskMap: RoomDiskMapModel,
                     store: RoomSortStore, rows: @escaping () -> [RoomCleanUpItem], toggle: @escaping (RoomCleanUpItem) -> Void,
                     read: @escaping (RoomSortItem) async -> RoomSortItem?, dropped: @escaping () -> Void) {
        self.init(store: store, read: read, renew: { cleanUp.renew($0, cache: cache) }, setTick: { item, ticked in
            guard let row = rows().first(where: { $0.card?.id == item.id }), row.isTicked != ticked else { return }
            toggle(row)
        }, didKeep: { item in
            cleanUp.untick(overlapping: item.id, cache: cache, diskMap: diskMap, developer: developer)
        }, drop: { item in
            cleanUp.drop(item, cache: cache)
            dropped()
        })
    }

    func listChanged(_ rows: [RoomCleanUpItem]) {
        let own = rows.filter { $0.part == .untouched && $0.tickable }
        listChanged(own.compactMap(\.card), ticked: Set(own.filter(\.isTicked).compactMap { $0.card?.id }))
    }
}

extension RoomSortItem {
    /// The file as it is now, by the check it would meet on its way to Trash. Nil when it's no longer what the list found.
    func current(under home: URL, now: Date = Date()) async -> RoomSortItem? {
        let scope = RoomFileAccess.shared.scope(for: url)
        return await Task.detached(priority: .userInitiated) { [self] in
            let held = scope?.startAccessingSecurityScopedResource() == true
            defer { if held { scope?.stopAccessingSecurityScopedResource() } }
            var remaining = 50_001
            let age = installer ? OldInstallerFinder.minimumAge : UntouchedFinder.minimumAge
            guard let live = FolderTrashEngine.observe(url, offering: installer ? .installer : .untouched,
                                                       olderThan: now.addingTimeInterval(-age), under: home, remaining: &remaining)
            else { return nil }
            return isSame(as: live) ? with(live.stamp) : nil
        }.value
    }

    /// Opening a file writes the day it was last used, and that moves its stamp. So this compares the item itself, the date
    /// it was modified, its size, its number of files and the newest date in it. A file renamed inside a folder passes. A
    /// new search would offer that folder just the same.
    private nonisolated func isSame(as live: FolderTrashEngine.Observation) -> Bool {
        live.stamp == stamp || (stamp.isSameFile(as: live.stamp) && live.bytes == bytes && live.files == fileCount
                                    && live.newest == changedAt)
    }

    private nonisolated func with(_ stamp: FolderTrashStamp) -> RoomSortItem {
        var item = self
        item.stamp = stamp
        return item
    }
}

/// What a card says about its file. The view masks all of it but the caution, which names nothing.
nonisolated struct RoomOneByOneWords: Equatable, Sendable {
    static let dropped = "The last one changed, so it’s off the list."

    let name: String
    let size: String
    let place: String
    let age: String
    let caution: String

    init(_ item: RoomSortItem, home: URL, now: Date) {
        name = item.name
        size = RoomFormat.gb(item.bytes)
        place = item.place(in: home)
        age = item.age(now: now)
        caution = item.installer ? "An installer you can probably download again." : "This may be your only copy."
    }

    /// How each is masked with Hide on.
    var masked: [(text: String, kind: RoomMaskKind)] { [(name, .name)] + detail }
    /// The line under the name.
    var detail: [(text: String, kind: RoomMaskKind)] { [(size, .figure), (place, .name), (age, .figure)] }
}
#endif
