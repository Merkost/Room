import Foundation
import Observation
import RoomCore

nonisolated struct RoomSortKeep: Codable, Equatable, Sendable {
    private static let lifetime: TimeInterval = 180 * 86_400
    let path: String
    let stamp: FolderTrashStamp
    let keptAt: Date

    init(_ item: RoomSortItem, keptAt: Date) {
        path = item.id
        stamp = item.stamp
        self.keptAt = keptAt
    }

    var until: Date { keptAt.addingTimeInterval(Self.lifetime) }

    func isCurrent(at now: Date) -> Bool { now < until }

    /// Each kept path with the stamp it was kept with, for a search.
    static func current(_ keeps: [Self], at now: Date) -> [String: FolderTrashStamp] {
        Dictionary(keeps.filter { $0.isCurrent(at: now) }.map { ($0.path, $0.stamp) }, uniquingKeysWith: { _, last in last })
    }

    static func currentPaths(_ keeps: [Self], at now: Date) -> [RoomProtectionPath] {
        keeps.filter { $0.isCurrent(at: now) }.map { RoomProtectionPath($0.path) }
    }

    func matches(_ item: RoomSortItem, now: Date) -> Bool {
        isCurrent(at: now) && RoomProtectionPath(path) == RoomProtectionPath(item.id)
            && (stamp == item.stamp || (!path.utf8.elementsEqual(item.id.utf8) && sameFileAndModification(as: item.stamp)))
    }

    func sameFileAndModification(as live: FolderTrashStamp) -> Bool { stamp.isSameFile(as: live) }
}

/// The keeps by place, to ask about a whole list.
nonisolated struct RoomSortKeeps {
    private let byPath: [RoomProtectionPath: [RoomSortKeep]]

    init(_ keeps: [RoomSortKeep]) { byPath = Dictionary(grouping: keeps) { RoomProtectionPath($0.path) } }

    func keep(for item: RoomSortItem, now: Date) -> RoomSortKeep? {
        byPath[RoomProtectionPath(item.id)]?.first { $0.matches(item, now: now) }
    }
}

@Observable @MainActor
final class RoomSortStore {
    static let shared = RoomSortStore()

    private(set) var records: [RoomSortKeep] = []
    private(set) var writeFailed = false
    @ObservationIgnored private let writer: RoomStateWriter
    @ObservationIgnored private var pendingLoad: Task<RoomStateLoad<[RoomSortKeep]>, Never>?
    @ObservationIgnored private var loaded = false
    @ObservationIgnored private var generation: UInt64 = 0

    init(writer: RoomStateWriter = .shared) { self.writer = writer }

    func load() async {
        guard !loaded else { return }
        if pendingLoad == nil {
            pendingLoad = Task { [state = writer.store] in await state.load([RoomSortKeep].self, from: .sortKeeps) }
        }
        let result = await pendingLoad?.value
        guard !loaded else { return }
        records = result?.value ?? []
        loaded = true
        pendingLoad = nil
    }

    func keep(for item: RoomSortItem, now: Date) -> RoomSortKeep? { records.first { $0.matches(item, now: now) } }

    func remember(_ item: RoomSortItem, at now: Date) {
        records.removeAll { $0.path == item.id || !$0.isCurrent(at: now) }
        records.append(RoomSortKeep(item, keptAt: now))
        save()
    }

    /// Does nothing unless the item is kept: saving before the keeps were read would write over them.
    func forget(_ item: RoomSortItem, at now: Date) {
        guard keep(for: item, now: now) != nil else { return }
        records.removeAll { $0.matches(item, now: now) || !$0.isCurrent(at: now) }
        save()
    }

    private func save() {
        generation &+= 1
        let write = generation
        writer.submit(records, to: .sortKeeps) { [weak self] success in
            guard let self, generation == write else { return }
            writeFailed = !success
        }
    }
}
