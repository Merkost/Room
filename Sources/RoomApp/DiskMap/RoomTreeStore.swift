import Foundation
import OSLog
import RoomCore

nonisolated struct RoomTreeLocation: Codable, Equatable, Sendable {
    let approvalID: String
    let relativePath: String

    func resolve(under folder: URL) -> URL? {
        let components = relativePath.split(separator: "/")
        guard !relativePath.hasPrefix("/"),
              !components.contains(where: { $0 == ".." || $0 == "." }) else { return nil }
        return relativePath.isEmpty ? folder : folder.appendingPathComponent(relativePath, isDirectory: true)
    }
}

/// The launch rule for Disk Map, pure so it can be tested.
nonisolated enum RoomDiskMapLaunch {
    static let keepWindow: TimeInterval = 24 * 60 * 60

    static func keepsLastOpened(isHome: Bool, lastUsed: Date, now: Date) -> Bool {
        isHome || now.timeIntervalSince(lastUsed) < keepWindow
    }
}

actor RoomTreeStore {
    static let shared = RoomTreeStore()

    nonisolated struct Root: Codable, Sendable {
        let location: RoomTreeLocation
        var lastUsed: Date
        var changedAt: Date?
    }

    private nonisolated struct Index: Codable, Sendable {
        var homeRootID: String?
        var lastOpened: String?
        var roots: [String: Root] = [:]
        /// Inactive volumes share the same eight-map budget and approval lifecycle as visible roots.
        var otherVolumes: [String: Root]?
    }

    private nonisolated struct Payload: Codable, Sendable {
        let current: RoomStoredTree
        let previous: RoomStoredTree?
        let recent: RoomStoredTree?
    }

    private let state: RoomStateStore
    private var index = Index()
    private var catalog = RoomTreeCatalog()
    private var approved: [String: URL] = [:]
    private var loading: Task<Index?, Never>?
    private var loaded = false
    private var generation: UInt64 = 0
    private var pending: Task<Void, Never>?
    private var observers: [UUID: AsyncStream<String>.Continuation] = [:]

    init(state: RoomStateStore = .shared) { self.state = state }

    var changes: AsyncStream<String> {
        let id = UUID()
        let (stream, continuation) = AsyncStream<String>.makeStream(bufferingPolicy: .bufferingNewest(16))
        observers[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { await self?.stopObserving(id) }
        }
        return stream
    }

    func setApprovals(_ approvals: [String: URL]) { approved = approvals }

    func current(rootID: String) async -> RoomStoredTree? { await payload(rootID)?.current }
    func previous(rootID: String) async -> RoomStoredTree? { await payload(rootID)?.previous }

    func home() async -> RoomStoredTree? {
        await prepare()
        guard let rootID = index.homeRootID else { return nil }
        return await current(rootID: rootID)
    }

    func root(for id: String) async -> Root? {
        await prepare()
        return index.roots[id]
    }

    typealias SavedMap = (current: RoomStoredTree, previous: RoomStoredTree?, recent: RoomStoredTree?, root: Root)

    func entry(for id: String) async -> SavedMap? {
        guard let value = await payload(id), let root = index.roots[id] else { return nil }
        return (value.current, value.previous, value.recent, root)
    }

    func lastOpened() async -> SavedMap? {
        await prepare()
        guard let id = index.lastOpened else { return nil }
        return await entry(for: id)
    }

    func launchMap(now: Date = .now) async -> SavedMap? {
        await prepare()
        if let id = index.lastOpened, let root = index.roots[id],
           RoomDiskMapLaunch.keepsLastOpened(isHome: id == index.homeRootID, lastUsed: root.lastUsed, now: now) {
            return await entry(for: id)
        }
        if let home = await homeEntry() { return home }
        return await lastOpened()
    }

    func homeEntry() async -> SavedMap? {
        await prepare()
        guard let homeID = index.homeRootID else { return nil }
        return await entry(for: homeID)
    }

    private static func volumeKey(_ root: String, _ volume: String) -> String {
        "volume-" + RoomTreeRootID.direct(standardizedPath: root + "\0" + volume)
    }

    func record(_ map: RoomStoredTree, location: RoomTreeLocation, isHome: Bool) async {
        await prepare()
        let id = map.rootID
        let originalLocation = index.roots[id]?.location
        var existing: Payload?
        var outgoing: (id: String, value: Payload)?
        var incomingID: String?
        while true {
            existing = await payload(id)
            guard index.roots[id]?.location == originalLocation else { return }
            // A removable disk can take the path of a different one. Restore its displaced
            // history only on a new, finished scan of that volume.
            guard let prior = existing, let root = index.roots[id], let oldVolume = prior.current.volumeUUID,
                  !oldVolume.isEmpty, let volume = map.volumeUUID, !volume.isEmpty, volume != oldVolume else { break }
            guard map.isFinished, map.scannedAt > prior.current.scannedAt else { return }
            let key = Self.volumeKey(id, volume)
            existing = nil
            if let alternate = index.otherVolumes?[key] {
                let revision = generation
                await flush()
                let archived = await state.load(Payload.self, from: .tree(rootID: key)).value
                guard index.roots[id]?.location == originalLocation else { return }
                // An intervening write can evict the archive. Recheck the index before using it.
                if revision != generation { continue }
                incomingID = key
                if alternate.location == location, let archived,
                   RoomCompare.isAvailable(current: map, previous: archived.current) {
                    existing = archived
                }
            }
            if prior.current.isFinished { outgoing = (Self.volumeKey(id, oldVolume), prior) }
            catalog.forget(id)
            if let outgoing {
                if index.otherVolumes == nil { index.otherVolumes = [:] }
                index.otherVolumes?[outgoing.id] = root
            }
            break
        }
        if catalog.entries[id] == nil, let existing {
            catalog.restore(current: existing.current, previous: existing.previous, recent: existing.recent,
                            lastUsed: index.roots[id]?.lastUsed ?? existing.current.scannedAt)
        }
        if isHome { catalog.homeRootID = id }
        guard catalog.record(map, now: map.scannedAt), let entry = catalog.entries[id] else { return }
        if isHome { index.homeRootID = id }
        let changedAt = index.roots[id]?.changedAt.flatMap { $0 > map.scannedAt ? $0 : nil }
        index.roots[id] = Root(location: location, lastUsed: map.scannedAt, changedAt: changedAt)
        index.lastOpened = id
        var removed: [String] = []
        if let incomingID {
            index.otherVolumes?[incomingID] = nil
            removed.append(incomingID)
        }
        var all = index.roots.merging(index.otherVolumes ?? [:]) { current, _ in current }
        while all.count > RoomTreeCatalog.maxRoots,
              let victim = all.filter({ $0.key != index.homeRootID && $0.key != id }).min(by: {
                  $0.value.lastUsed == $1.value.lastUsed ? $0.key < $1.key : $0.value.lastUsed < $1.value.lastUsed
              })?.key {
            all[victim] = nil
            index.roots[victim] = nil
            index.otherVolumes?[victim] = nil
            catalog.forget(victim)
            removed.append(victim)
        }
        enqueue(
            id: id, value: Payload(current: entry.current, previous: entry.previous, recent: entry.recent),
            otherVolume: outgoing, removing: removed
        )
        publish(id)
    }

    /// "Scan this folder again": the fresh sizes go into the saved map in place. It stays the same scan of the whole
    /// root, so its date and the earlier map it is compared with stay as they were.
    func splice(replacing original: RoomStoredTree, at path: String, with result: DiskTreeReport) async -> RoomStoredTree? {
        let rootID = original.rootID
        guard let loadedMap = await payload(rootID), index.roots[rootID] != nil else { return nil }
        // The map may have been replaced while it was read from disk.
        let entry = catalog.entries[rootID]
        guard (entry?.current ?? loadedMap.current) == original,
              let current = original.replacingFolder(at: path, with: result) else { return nil }
        let previous = entry == nil ? loadedMap.previous : entry?.previous
        let recent = entry == nil ? loadedMap.recent : entry?.recent
        catalog.restore(current: current, previous: previous, recent: recent, lastUsed: index.roots[rootID]?.lastUsed ?? current.scannedAt)
        enqueue(id: rootID, value: Payload(current: current, previous: previous, recent: recent))
        publish(rootID)
        return current
    }

    func open(_ rootID: String, at date: Date = .now) async {
        await prepare()
        guard index.roots[rootID] != nil else { return }
        index.roots[rootID]?.lastUsed = date
        index.lastOpened = rootID
        catalog.touch(rootID, now: date)
        enqueue()
    }

    func markChanged(under url: URL, at date: Date) async {
        await prepare()
        let path = url.standardizedFileURL.path
        let affected = index.roots.compactMap { id, entry -> String? in
            guard let base = approved[entry.location.approvalID], let root = entry.location.resolve(under: base),
                  RoomHomeMap.nests(root.standardizedFileURL.path, path) else { return nil }
            return id
        }
        guard !affected.isEmpty else { return }
        for id in affected {
            let previous = index.roots[id]?.changedAt ?? date
            index.roots[id]?.changedAt = max(previous, date)
            publish(id)
        }
        enqueue()
    }

    func forget(approvalID: String) async {
        await prepare()
        let removed = index.roots.compactMap { $0.value.location.approvalID == approvalID ? $0.key : nil }
        let other = index.otherVolumes?.compactMap { $0.value.location.approvalID == approvalID ? $0.key : nil } ?? []
        guard !removed.isEmpty || !other.isEmpty else { return }
        for id in other { index.otherVolumes?[id] = nil }
        for id in removed {
            index.roots[id] = nil
            catalog.forget(id)
            if index.homeRootID == id { index.homeRootID = nil; catalog.homeRootID = nil }
            publish(id)
        }
        if let last = index.lastOpened, removed.contains(last) {
            index.lastOpened = index.roots.max(by: { $0.value.lastUsed < $1.value.lastUsed })?.key
        }
        enqueue(removing: removed + other)
    }

    func flush() async { await pending?.value }

    /// Wait for ordered writes before the application's explicit history erasure.
    func clearMemory() async {
        await prepare()
        await flush()
        let ids = Array(index.roots.keys)
        index = Index()
        catalog = RoomTreeCatalog()
        for id in ids { publish(id) }
    }

    private func stopObserving(_ id: UUID) { observers[id] = nil }
    private func publish(_ rootID: String) { for observer in observers.values { observer.yield(rootID) } }

    private func prepare() async {
        guard !loaded else { return }
        if loading == nil {
            loading = Task { [state] in await state.load(Index.self, from: .treeIndex).value }
        }
        let stored = await loading?.value
        guard !loaded else { return }
        index = stored ?? Index()
        catalog.homeRootID = index.homeRootID
        loaded = true
        loading = nil
    }

    private func payload(_ id: String) async -> Payload? {
        await prepare()
        guard let location = index.roots[id]?.location else { return nil }
        var saved: Payload?
        if catalog.entries[id] == nil {
            saved = await state.load(Payload.self, from: .tree(rootID: id)).value
            guard index.roots[id]?.location == location else { return nil }
        }
        // Another scan of this folder can finish during the read. Prefer its in-memory map.
        // Updates to other roots must never discard this folder's scan.
        if let entry = catalog.entries[id] {
            return Payload(current: entry.current, previous: entry.previous, recent: entry.recent)
        }
        return saved
    }

    private func enqueue(id: String? = nil, value: Payload? = nil,
                         otherVolume: (id: String, value: Payload)? = nil, removing: [String] = []) {
        generation += 1
        let index = index
        let generation = generation
        pending = Task { [state, previous = pending] in
            await previous?.value
            do {
                if let otherVolume {
                    try await state.write(otherVolume.value, to: .tree(rootID: otherVolume.id), generation: generation)
                }
                if let id, let value {
                    try await state.write(value, to: .tree(rootID: id), generation: generation)
                }
                try await state.write(index, to: .treeIndex, generation: generation)
                for id in removing { await state.remove(.tree(rootID: id)) }
            } catch {
                RoomStateStore.logger.error("Could not save a map: \(error.localizedDescription, privacy: .private)")
            }
        }
    }
}
