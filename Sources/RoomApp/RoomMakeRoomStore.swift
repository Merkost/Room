import AppKit
import Darwin
import Foundation
import Observation
import OSLog
import RoomCore

@Observable @MainActor
final class RoomMakeRoomStore {
    @ObservationIgnored private var byReceipt: [UUID: Int]?
    private var storedEntries: [RoomMakeRoomEntry] = [] {
        didSet { byReceipt = nil }
    }
    #if DEBUG
    private var simulatedEntries: [RoomMakeRoomEntry]? {
        didSet { byReceipt = nil }
    }
    #endif

    var entries: [RoomMakeRoomEntry] {
        #if DEBUG
        simulatedEntries ?? storedEntries
        #else
        storedEntries
        #endif
    }
    /// Keep the ledger intact on a transient read failure, but never advertise stale bytes as present.
    private var unavailable: Set<UUID> = []

    private func forDisplay(_ entry: RoomMakeRoomEntry) -> RoomMakeRoomEntry {
        guard entry.isObserved, unavailable.contains(entry.id) else { return entry }
        var copy = entry
        copy.stage = .unobservable
        return copy
    }

    func displayed(_ receipt: RoomActivity) -> RoomActivity {
        receipt.seen(entry(for: receipt.id))
    }

    private(set) var hasReadReceipts = false
    private(set) var hadWriteFailure = false
    /// The last save error while `hadWriteFailure` is set; nil after the next successful save.
    private(set) var writeFailureMessage: String?
    @ObservationIgnored var didObserveGain: ((RoomMakeRoomEntry) -> Void)?
    @ObservationIgnored private let state: RoomStateStore
    @ObservationIgnored private let home: URL
    @ObservationIgnored private let sample: @Sendable () async -> RoomCapacitySample?
    @ObservationIgnored private var receipts: [UUID: ActivityReceipt] = [:]
    @ObservationIgnored private var prunedIDs: [UUID] = []
    @ObservationIgnored private static let maxPrunedIDs = 2000
    @ObservationIgnored private var loading: Task<Void, Never>?
    @ObservationIgnored private var loaded = false
    @ObservationIgnored private var activeCheck: Task<Void, Never>?
    @ObservationIgnored private var checkTask: Task<Void, Never>?
    @ObservationIgnored private var generation: UInt64 = 0
    @ObservationIgnored private var receiptRevision: UInt64 = 0

    init(state: RoomStateStore = .shared, home: URL = FileManager.default.homeDirectoryForCurrentUser,
         sample: @escaping @Sendable () async -> RoomCapacitySample? = RoomMakeRoomStore.readSample) {
        self.state = state
        self.home = home
        self.sample = sample
    }

    var summary: RoomHistorySummary { RoomHistorySummary.make(entries.map { forDisplay($0) }) }
    var latest: RoomMakeRoomEntry? { entries.max { $0.movedAt < $1.movedAt }.map { forDisplay($0) } }

    func entry(for receiptID: UUID) -> RoomMakeRoomEntry? {
        // Read the observable collection even on a cache hit. A ledger rewrite
        // or simulation must invalidate a view displaying just one receipt.
        let current = entries
        if byReceipt == nil {
            byReceipt = Dictionary(current.indices.map { (current[$0].id, $0) }, uniquingKeysWith: min)
        }
        return byReceipt?[receiptID].map { forDisplay(current[$0]) }
    }

    func returnedBytes(since mapDate: Date?) -> Int64 {
        entries.lazy.filter { $0.lastChangedAt > (mapDate ?? .distantPast) }
            .reduce(0) { $0 + $1.reportedGain }
    }

    func recordMove(receipt: ActivityReceipt) async {
        guard receipt.trashedCount > 0 else { return }
        let measured = receipt.finalWriteFailed ? nil : await sample()
        await load()
        let devices = Set(receipt.items.filter { $0.status == .trashed }.map(\.originalIdentity.device))
        guard let entry = RoomMakeRoomEntry.stageOne(receiptID: receipt.id, movedAt: receipt.date,
            movedBytes: receipt.trashedBytes, itemCount: receipt.trashedCount,
            itemsDevice: devices.count == 1 ? devices.first : nil, sample: measured) else { return }
        receipts[receipt.id] = receipt
        receiptRevision &+= 1
        storedEntries.removeAll { $0.id == receipt.id }
        storedEntries.append(entry)
        if receipt.finalWriteFailed || receipt.items.contains(where: { $0.status == .trashed && $0.trashURL == nil }) {
            unavailable.insert(receipt.id)
        } else {
            unavailable.remove(receipt.id)
        }
        await save()
        scheduleCheck()
    }

    func updateReceipts(_ history: [ActivityReceipt]) async {
        await load()
        // A refresh is a complete snapshot. If a receipt vanished or became
        // unreadable, stop probing the old paths and suppress its open balance.
        // Keep the saved measurement so a later read can verify it again.
        let incoming = Dictionary(history.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
        if receipts != incoming {
            for id in receipts.keys where incoming[id] == nil { unavailable.insert(id) }
            receipts = incoming
            receiptRevision &+= 1
        }
        let pruned = Set(prunedIDs)
        var positions = Dictionary(storedEntries.indices.map { (storedEntries[$0].id, $0) }, uniquingKeysWith: min)
        var changed = false
        for receipt in history {
            guard !pruned.contains(receipt.id), receipt.canRestore else { continue }
            if let index = positions[receipt.id] {
                // Earlier versions could adopt just the remaining items. The next
                // observation would subtract the restored part a second time.
                let entry = storedEntries[index]
                guard entry.isObserved, entry.freeAtMove == nil, receipt.items.count > entry.itemCount,
                      receipt.movedCount > entry.itemCount, receipt.movedBytes >= entry.movedBytes else { continue }
                storedEntries[index].movedBytes = receipt.movedBytes
                storedEntries[index].itemCount = receipt.movedCount
            } else {
                guard let entry = RoomMakeRoomEntry.adopted(receiptID: receipt.id, movedAt: receipt.date,
                    movedBytes: receipt.movedBytes, itemCount: receipt.movedCount) else { continue }
                positions[receipt.id] = storedEntries.count
                storedEntries.append(entry)
            }
            unavailable.insert(receipt.id)
            changed = true
        }
        hasReadReceipts = true
        if changed { await save() }
        scheduleCheck()
    }

    func checkNow() async {
        await load()
        if let activeCheck { await activeCheck.value; return }
        guard RoomMakeRoomLedger.needsChecks(storedEntries) else { return }
        let task = Task {
            defer {
                activeCheck = nil
                scheduleCheck()
            }
            // Join overlapping checks. If a restore changed the receipts during
            // the read, sample that revision before either caller returns.
            while RoomMakeRoomLedger.needsChecks(storedEntries) {
                let revision = receiptRevision
                await measure(revision: revision)
                if revision == receiptRevision { break }
            }
        }
        activeCheck = task
        await task.value
    }

    private func measure(revision: UInt64) async {
        let pending = storedEntries.filter { $0.isObserved && $0.stage != .unobservable }
        let observed = pending.compactMap { receipts[$0.id] }
        guard !observed.isEmpty else { return }
        let measurement = await sample()
        let observations = await Self.probe(observed, home: home)
        guard revision == receiptRevision else { return }
        let unknown = Set(pending.compactMap { entry -> UUID? in
            guard let value = observations[entry.id], value.canObserve else { return entry.id }
            // An unreadable capacity leaves the ledger untouched. Only show a still-current amount.
            if measurement == nil, value.presentBytes != entry.stillInTrashBytes { return entry.id }
            return nil
        })
        if unavailable != unknown { unavailable = unknown }
        guard let measurement else { return }
        let next = RoomMakeRoomLedger.advance(storedEntries, observations: observations, sample: measurement, now: measurement.at)
        guard next != storedEntries else { return }
        let previousGains = Dictionary(uniqueKeysWithValues: storedEntries.map { ($0.id, $0.reportedGain) })
        storedEntries = next
        await save()
        for entry in next where entry.reportedGain > (previousGains[entry.id] ?? 0) {
            didObserveGain?(entry)
        }
    }

    #if DEBUG
    func simulateTrash(at now: Date = Date()) async {
        await load()
        guard let simulation = RoomDebugTrashSimulator.simulate(storedEntries, now: now) else { return }
        let virtual = RoomMakeRoomLedger.advance(
            storedEntries, observations: simulation.observations, sample: simulation.sample, now: now
        )
        simulatedEntries = virtual
        let realGains = Dictionary(uniqueKeysWithValues: storedEntries.map { ($0.id, $0.reportedGain) })
        if let gain = virtual.first(where: { $0.reportedGain > (realGains[$0.id] ?? 0) }) {
            didObserveGain?(gain)
        }
    }

    func resetSimulatedTrash() { simulatedEntries = nil }
    #endif

    private func load() async {
        guard !loaded else { return }
        if let loading { await loading.value; return }
        let task = Task {
            let ledger = await state.load([RoomMakeRoomEntry].self, from: .ledger)
            let pruned = await state.load([UUID].self, from: .ledgerPruned)
            // Install the matching pair together, before any waiting move can save.
            if case .loaded(let entries, _) = ledger {
                storedEntries = entries
                unavailable = Set(entries.filter(\.isObserved).map(\.id))
            }
            if case .loaded(let ids, _) = pruned { prunedIDs = ids }
            loaded = true
        }
        loading = task
        await task.value
        loading = nil
    }

    #if !ROOM_APP_STORE
    func fileIdentities(for id: UUID) -> [FileIdentity] {
        guard let receipt = receipts[id] else { return [] }
        return receipt.items.compactMap { item in
            guard item.status == .trashed else { return nil }
            let file = item.trashIdentity ?? item.originalIdentity
            return file.mode & S_IFMT == S_IFREG ? file : nil
        }
    }
    #endif

    private func save() async {
        generation &+= 1
        if hasReadReceipts {
            let known = receipts
            let kept = RoomMakeRoomLedger.pruned(storedEntries, now: Date()) { known[$0]?.canRestore ?? false }
            if kept.count != storedEntries.count {
                let keptIDs = Set(kept.map(\.id))
                prunedIDs = Array((prunedIDs + storedEntries.map(\.id).filter { !keptIDs.contains($0) }).suffix(Self.maxPrunedIDs))
                storedEntries = kept
                do { try await state.write(prunedIDs, to: .ledgerPruned, generation: generation) }
                catch {
                    Logger(subsystem: "com.merkost.room", category: "ledger")
                        .error("Could not save ledger-pruned.json: \(error.localizedDescription, privacy: .public)")
                }
            }
        }
        do {
            try await state.write(storedEntries, to: .ledger, generation: generation)
            hadWriteFailure = false
            writeFailureMessage = nil
        } catch {
            hadWriteFailure = true
            writeFailureMessage = error.localizedDescription
            Logger(subsystem: "com.merkost.room", category: "ledger")
                .error("Could not save ledger.json: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func scheduleCheck() {
        guard !receipts.isEmpty, RoomMakeRoomLedger.needsChecks(storedEntries) else {
            checkTask?.cancel()
            checkTask = nil
            return
        }
        guard checkTask == nil else { return }
        checkTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(RoomMakeRoomLedger.checkInterval)) }
            catch { return }
            self?.checkTask = nil
            await self?.checkNow()
        }
    }

    @concurrent private static func probe(_ receipts: [ActivityReceipt], home: URL) async -> [UUID: RoomTrashObservation] {
        var observations: [UUID: RoomTrashObservation] = [:]
        for receipt in receipts {
            observations[receipt.id] = RoomTrashProbe.observation(receipt, home: home)
        }
        return observations
    }

    @concurrent nonisolated static func readSample() async -> RoomCapacitySample? {
        guard let capacity = try? RoomVolumeCapacity.read() else { return nil }
        var attributes = stat()
        guard lstat(FileManager.default.homeDirectoryForCurrentUser.path, &attributes) == 0 else { return nil }
        return .init(freeBytes: capacity.freeBytes, device: UInt64(UInt32(bitPattern: attributes.st_dev)), at: Date())
    }
}
