import CryptoKit
import Foundation
import Observation
import RoomCore
import Synchronization

/// One folder Caches measured and leaves alone.
nonisolated struct RoomLeftItem: Identifiable, Equatable, Sendable {
    var id: String { url.path }
    let url: URL
    let place: FolderPlace
    let name: String
    let bytes: Int64
    let files: Int
    let modifiedAt: Date
    /// Why it stays, in the engine's words.
    let reason: String?
    /// Whether the size is a lower bound.
    var isPartial = false
}

/// Saved answers, so a second check asks the model nothing. Keys and fingerprints are hashes: no path is written.
nonisolated struct RoomDescriptionCache: Codable, Equatable, Sendable {
    struct Entry: Codable, Equatable, Sendable {
        var fingerprint: String
        /// Nil when the folder could not be described.
        var description: FolderDescription?
        var describedAt: Date
        var seenAt: Date
    }

    var entries: [String: Entry] = [:]

    static let maximumEntries = 800
    static let day: TimeInterval = 86_400

    static func lifetime(of entry: Entry) -> TimeInterval {
        guard let description = entry.description else { return 7 * day }
        return (description.fromModel ? 90 : 30) * day
    }

    func fresh(_ key: String, fingerprint: String, now: Date) -> Entry? {
        guard let entry = entries[key], entry.fingerprint == fingerprint,
              now.timeIntervalSince(entry.describedAt) < Self.lifetime(of: entry) else { return nil }
        return entry
    }

    mutating func prune(now: Date) {
        entries = entries.filter { now.timeIntervalSince($0.value.seenAt) < 30 * Self.day }
        guard entries.count > Self.maximumEntries else { return }
        let kept = entries.sorted { $0.value.seenAt > $1.value.seenAt }.prefix(Self.maximumEntries)
        entries = Dictionary(uniqueKeysWithValues: kept.map { ($0.key, $0.value) })
    }

    static func hash(_ parts: [String]) -> String {
        SHA256.hash(data: Data(parts.joined(separator: "\u{1}").utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// The handle tells apart same-named folders outside home, whose shortened paths match.
    static func key(_ subject: FolderSubject) -> String { hash([subject.place.rawValue, subject.path, subject.id]) }

    /// What a folder is, not how big it is today: sizes and dates change daily and the answer doesn't.
    static func fingerprint(_ subject: FolderSubject, system: String) -> String {
        let types = subject.types.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }.prefix(3).map(\.key)
        return hash([subject.identity, subject.listing.joined(separator: "/"), types.sorted().joined(separator: ","),
                     subject.marks.map(\.rawValue).sorted().joined(separator: ","),
                     subject.ownerCandidates.joined(separator: ","), "prompt1", system])
    }
}

nonisolated private final class RoomStopFlag: Sendable {
    private let state = Mutex(false)
    var isSet: Bool { state.withLock { $0 } }
    func set() { state.withLock { $0 = true } }
}

/// How the model reaches Caches; tests put their own in.
nonisolated struct RoomDescriber: Sendable {
    var availability: @Sendable () async -> FolderModelAvailability
    var describe: @Sendable ([FolderSubject], @escaping @Sendable (FolderSubject, FolderDescribeOutcome) async -> Void) async -> FolderDescribeEnd
    var evidence: @Sendable ([FolderEvidence.Request]) async -> [URL: FolderSubject]

    static func system(home: URL?) -> RoomDescriber {
        let engine = StorageAIEngine()
        return RoomDescriber(
            availability: { FolderModelAvailability.system },
            describe: { subjects, progress in await engine.describe(subjects, progress: progress) },
            evidence: { requests in
                guard let home else { return [:] }
                // The walk blocks, so it stays off the cooperative pool and hears of cancellation through a flag.
                let stopped = RoomStopFlag()
                return await withTaskCancellationHandler {
                    await withCheckedContinuation { continuation in
                        DispatchQueue.global(qos: .utility).async {
                            continuation.resume(returning: FolderEvidence.subjects(for: requests, home: home,
                                owners: FolderEvidence.installedOwners(home: home), isCancelled: { stopped.isSet }))
                        }
                    }
                } onCancel: { stopped.set() }
            })
    }
}

/// What the "Room leaves these" group says about each folder. It only ever produces words: nothing here can tick,
/// move or change the eligibility of anything.
@Observable @MainActor
final class RoomDescribeModel {
    static let settingKey = "RoomDescribeFolders"

    enum RowState: Equatable { case plain, waiting, describing, failed }

    private(set) var items: [RoomLeftItem] = []
    private(set) var isDescribing = false
    private(set) var done = 0
    private(set) var total = 0
    /// Why the last run ended early, or nil.
    private(set) var note: String?
    private(set) var availability: FolderModelAvailability = .unsupported
    private(set) var isOn: Bool

    private var subjects: [String: FolderSubject] = [:]
    private var answers: [String: FolderDescription] = [:]
    private var describedAt: [String: Date] = [:]
    private var failed: Set<String> = []
    private var queue: [String] = []

    @ObservationIgnored private var cache = RoomDescriptionCache()
    @ObservationIgnored private var cacheLoaded = false
    @ObservationIgnored private let describer: RoomDescriber
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let writer: RoomStateWriter?
    @ObservationIgnored private let now: @Sendable () -> Date
    @ObservationIgnored private let system: String
    @ObservationIgnored private let calm: @Sendable () -> Bool
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private(set) var preparing: Task<Void, Never>?
    @ObservationIgnored private(set) var running: Task<Void, Never>?

    init(describer: RoomDescriber? = nil, defaults: UserDefaults = .standard, writer: RoomStateWriter? = nil,
         system: String = ProcessInfo.processInfo.operatingSystemVersionString,
         now: @escaping @Sendable () -> Date = Date.init,
         calm: @escaping @Sendable () -> Bool = {
             !ProcessInfo.processInfo.isLowPowerModeEnabled
                 && [.nominal, .fair].contains(ProcessInfo.processInfo.thermalState)
         }) {
        #if ROOM_APP_STORE
        let home = RoomStoreEnvironment.userHome
        #else
        let home: URL? = FileManager.default.homeDirectoryForCurrentUser
        #endif
        self.describer = describer ?? .system(home: home)
        self.defaults = defaults
        self.writer = writer
        self.system = system
        self.now = now
        self.calm = calm
        isOn = defaults.bool(forKey: Self.settingKey)
    }

    var bytes: Int64 { items.reduce(0) { $0 + $1.bytes } }

    nonisolated static func settingHint(_ availability: FolderModelAvailability) -> String {
        switch availability {
        case .ready: "Uses Apple Intelligence on this Mac. Names, sizes and dates only. Nothing leaves your Mac."
        case .turnedOff: "Turn on Apple Intelligence in System Settings first."
        case .notReady: "Apple Intelligence is still getting ready."
        case .unsupported: "Needs a Mac with Apple Intelligence, set to a language it speaks."
        }
    }

    /// The folders the next run would ask about.
    var undescribed: Int {
        items.prefix(FolderEvidence.maximumSubjects).filter { subjects[$0.id] != nil && answers[$0.id] == nil }.count
    }

    var hasModelWords: Bool { items.contains { answers[$0.id]?.fromModel == true } }

    func description(of item: RoomLeftItem) -> FolderDescription? {
        answers[item.id] ?? subjects[item.id].map(FolderDescriber.byRules)
    }

    func describedDate(of item: RoomLeftItem) -> Date? {
        answers[item.id]?.fromModel == true ? describedAt[item.id] : nil
    }

    func state(of item: RoomLeftItem) -> RowState {
        if let position = queue.firstIndex(of: item.id) {
            return position < StorageAIEngine.describeBatchSize ? .describing : .waiting
        }
        return failed.contains(item.id) ? .failed : .plain
    }

    /// The check finished with these folders, largest first. Looks inside them, shows what is already known and, when
    /// the setting is on, asks about the rest. `scopes` are the folders the App Store edition has to open to look.
    func update(_ found: [RoomLeftItem], scopes: [URL] = []) {
        let sorted = found.sorted { $0.bytes == $1.bytes ? $0.id < $1.id : $0.bytes > $1.bytes }
        if sorted.map(\.id) == items.map(\.id) { items = sorted; return }
        stop()
        generation += 1
        items = sorted
        let current = generation
        let requests = sorted.prefix(FolderEvidence.maximumSubjects).map {
            FolderEvidence.Request(url: $0.url, place: $0.place, bytes: $0.bytes, files: $0.files, modifiedAt: $0.modifiedAt)
        }
        preparing?.cancel()
        guard !requests.isEmpty else { preparing = nil; return }
        preparing = Task { [weak self, describer, writer] in
            let held = scopes.filter { $0.startAccessingSecurityScopedResource() }
            let found = await describer.evidence(requests)
            held.forEach { $0.stopAccessingSecurityScopedResource() }
            let availability = await describer.availability()
            var stored: RoomDescriptionCache?
            if let writer { stored = await writer.store.load(RoomDescriptionCache.self, from: .descriptions).value }
            guard let self, !Task.isCancelled, self.generation == current else { return }
            self.availability = availability
            if !self.cacheLoaded { self.cache = stored ?? self.cache; self.cacheLoaded = true }
            self.subjects = Dictionary(found.map { url, subject in
                var subject = subject
                subject.id = url.path
                return (url.path, subject)
            }, uniquingKeysWith: { first, _ in first })
            self.restoreAnswers()
            if self.isOn && self.calm() { self.start() }
        }
    }

    func reset() {
        stop()
        generation += 1
        preparing?.cancel()
        preparing = nil
        items = []
        subjects = [:]
        answers = [:]
        describedAt = [:]
        failed = []
        note = nil
    }

    /// The person asked. That turns describing on.
    func describe() {
        setOn(true)
        failed = []
        for item in items where answers[item.id]?.fromModel != true { answers[item.id] = nil }
        start()
    }

    func stop() {
        running?.cancel()
        running = nil
        queue = []
        isDescribing = false
    }

    func setOn(_ on: Bool) {
        isOn = on
        defaults.set(on, forKey: Self.settingKey)
        guard !on else { return }
        stop()
        answers = [:]
        describedAt = [:]
        failed = []
        note = nil
        cache = RoomDescriptionCache()
        if let writer {
            writer.discardPending(for: .descriptions)
            Task { await writer.store.remove(.descriptions) }
        }
    }

    /// "Forget history…" also forgets what was described.
    func forget() {
        stop()
        cache = RoomDescriptionCache()
        answers = [:]
        describedAt = [:]
        failed = []
    }

    func refreshAvailability() async { availability = await describer.availability() }

    private func restoreAnswers() {
        answers = [:]
        describedAt = [:]
        guard isOn else { return }
        let date = now()
        var touched = false
        for (path, subject) in subjects {
            let key = RoomDescriptionCache.key(subject)
            guard let entry = cache.fresh(key, fingerprint: RoomDescriptionCache.fingerprint(subject, system: system), now: date)
            else { continue }
            cache.entries[key]?.seenAt = date
            touched = true
            if let description = entry.description {
                answers[path] = description
                describedAt[path] = entry.describedAt
            } else {
                failed.insert(path)
            }
        }
        if touched { save() }
    }

    private func start() {
        guard !isDescribing, availability == .ready else { return }
        let asked = items.prefix(FolderEvidence.maximumSubjects).compactMap { item -> (String, FolderSubject)? in
            guard let subject = subjects[item.id], answers[item.id] == nil, !failed.contains(item.id) else { return nil }
            return (item.id, subject)
        }
        guard !asked.isEmpty else { return }
        note = nil
        isDescribing = true
        queue = asked.map(\.0)
        done = 0
        total = asked.count
        let current = generation
        let report: @Sendable (FolderSubject, FolderDescribeOutcome) async -> Void = { [weak self] subject, outcome in
            await self?.receive(outcome, for: subject, generation: current)
        }
        running = Task { [weak self, describer] in
            let end = await describer.describe(asked.map(\.1), report)
            guard let self, !Task.isCancelled, self.generation == current else { return }
            self.finish(end)
        }
    }

    private func receive(_ outcome: FolderDescribeOutcome, for subject: FolderSubject, generation: Int) {
        let path = subject.id
        guard generation == self.generation, isDescribing, subjects[path] != nil else { return }
        let date = now()
        var description: FolderDescription?
        if case .described(let value) = outcome { description = value }
        if let description {
            answers[path] = description
            describedAt[path] = date
        } else {
            failed.insert(path)
        }
        cache.entries[RoomDescriptionCache.key(subject)] = .init(
            fingerprint: RoomDescriptionCache.fingerprint(subject, system: system),
            description: description, describedAt: date, seenAt: date)
        queue.removeAll { $0 == path }
        done += 1
        save()
    }

    private func finish(_ end: FolderDescribeEnd) {
        running = nil
        queue = []
        isDescribing = false
        note = switch end {
        case .finished, .cancelled: nil
        case .busy: "The model is busy. Try again later."
        case .timedOut: "That took too long, so Room stopped. Describe again for the rest."
        case .unavailable: nil
        }
        if end == .unavailable { Task { await refreshAvailability() } }
    }

    private func save() {
        cache.prune(now: now())
        writer?.submit(cache, to: .descriptions)
    }
}
