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

    func isCurrent(at now: Date) -> Bool { now.timeIntervalSince(keptAt) < Self.lifetime }

    func matches(_ item: RoomSortItem, now: Date) -> Bool {
        isCurrent(at: now) && path == item.id && stamp == item.stamp
    }
}

@Observable @MainActor
final class RoomSortStore {
    static let shared = RoomSortStore()

    private(set) var records: [RoomSortKeep] = []
    private(set) var writeFailed = false
    @ObservationIgnored private let state: RoomStateStore
    @ObservationIgnored private var pendingLoad: Task<RoomStateLoad<[RoomSortKeep]>, Never>?
    @ObservationIgnored private var loaded = false
    @ObservationIgnored private var generation: UInt64 = 0

    init(state: RoomStateStore = .shared) { self.state = state }

    func load() async {
        guard !loaded else { return }
        if pendingLoad == nil {
            pendingLoad = Task { [state] in await state.load([RoomSortKeep].self, from: .sortKeeps) }
        }
        let result = await pendingLoad?.value
        guard !loaded else { return }
        records = result?.value ?? []
        loaded = true
        pendingLoad = nil
    }

    @discardableResult func remember(_ item: RoomSortItem, at now: Date) -> Task<Void, Never> {
        records.removeAll { $0.path == item.id || !$0.isCurrent(at: now) }
        records.append(RoomSortKeep(item, keptAt: now))
        return save()
    }

    @discardableResult func forget(_ item: RoomSortItem, at now: Date) -> Task<Void, Never> {
        records.removeAll { $0.matches(item, now: now) || !$0.isCurrent(at: now) }
        return save()
    }

    private func save() -> Task<Void, Never> {
        generation &+= 1
        let write = generation
        return Task { [state, records] in
            do {
                try await state.write(records, to: .sortKeeps, generation: write)
                if generation == write { writeFailed = false }
            } catch {
                if generation == write { writeFailed = true }
            }
        }
    }
}
