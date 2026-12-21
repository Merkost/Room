import CryptoKit
import Foundation
import Observation
import RoomCore
import Synchronization

/// One folder Clean Up measured and leaves alone.
nonisolated struct RoomLeftItem: Identifiable, Equatable, Sendable {
    var id: String { url.path }
    let url: URL
    let place: FolderPlace
    let name: String
    let bytes: Int64
    let files: Int
    /// Nil where the screen has no date for the folder.
    var modifiedAt: Date?
    /// Why it stays, in the engine's words.
    let reason: String?
    /// Whether the size is a lower bound.
    var isPartial = false
    /// The tools of the project around the folder, or the language of one the finder doesn't know.
    var tools: [String] = []
    /// Whether a place Room lists on its own sits inside it.
    var holdsOtherPlaces = false
    var scannedDevice: UInt64?
    var scannedIdentity: FileIdentity?
    var stamp: FolderTrashStamp?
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
              entry.describedAt <= now, now.timeIntervalSince(entry.describedAt) < Self.lifetime(of: entry) else { return nil }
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
        let types = subject.types.filter { $0.value > 0 }.keys.sorted()
        let names = subject.listing.isEmpty ? subject.children : subject.listing
        return hash([subject.identity, names.joined(separator: "/"), types.joined(separator: ","),
                     subject.marks.map(\.rawValue).sorted().joined(separator: ","),
                     subject.ownerCandidates.joined(separator: "\u{0}"), subject.bundleOwner ?? "", subject.ownerBundleID ?? "",
                     subject.installedAppName ?? "", subject.allowsOwnerLookup ? "lookup" : "withheld",
                     subject.projectTools.joined(separator: ","), subject.isPartial ? "partial" : "complete",
                     subject.hasConflictingOwners ? "conflict" : "unambiguous",
                     "prompt1", "checks8", system])
    }
}

nonisolated private final class RoomStopFlag: Sendable {
    private let state = Mutex(false)
    var isSet: Bool { state.withLock { $0 } }
    func set() { state.withLock { $0 = true } }
}

/// How the model reaches Clean Up; tests put their own in.
nonisolated struct RoomDescriber: Sendable {
    typealias Availability = @Sendable () async -> FolderModelAvailability
    typealias Describe = @Sendable ([FolderSubject], @escaping @Sendable (FolderSubject, FolderDescribeOutcome) async -> Void) async -> FolderDescribeEnd
    typealias Evidence = @Sendable ([FolderEvidence.Request]) async -> [URL: FolderSubject]
    var availability: Availability
    var describe: Describe
    var prepareEvidence: @Sendable () async -> Evidence

    static func system(home: URL?) -> RoomDescriber {
        let engine = StorageAIEngine()
        return RoomDescriber(
            availability: { FolderModelAvailability.system },
            describe: { subjects, progress in await engine.describe(subjects, progress: progress) },
            prepareEvidence: {
                guard let home else { return { _ in [:] } }
                // One inventory per check, shared across batches and refreshed on the next pass.
                let index = await withCheckedContinuation { continuation in
                    DispatchQueue.global(qos: .utility).async {
                        continuation.resume(returning: FolderEvidence.installedIndex(home: home))
                    }
                }
                return { requests in
                    let stopped = RoomStopFlag()
                    return await withTaskCancellationHandler {
                        await withCheckedContinuation { continuation in
                            DispatchQueue.global(qos: .utility).async {
                                continuation.resume(returning: FolderEvidence.subjects(for: requests, home: home,
                                    index: index, isCancelled: { stopped.isSet }))
                            }
                        }
                    } onCancel: { stopped.set() }
                }
            })
    }
}

extension RoomDescriber {
    init(availability: @escaping Availability, describe: @escaping Describe, evidence: @escaping Evidence) {
        self.init(availability: availability, describe: describe, prepareEvidence: { evidence })
    }
}

/// What one screen says about the folders it has no rule for. It only ever produces words: nothing here ticks, moves or
/// changes the eligibility of anything. Clean Up alone lets a person tick from them, through `RoomFoundList`. Clean Up describes by itself once the setting is on; every other screen asks first.
@Observable @MainActor
final class RoomDescribeModel {
    static let settingKey = RoomDescriptionLibrary.settingKey
    /// Clean Up sorts every folder it leaves; the other screens ask about the largest few.
    static let everyFolder = 240

    enum RowState: Equatable { case plain, waiting, describing, failed }

    private(set) var items: [RoomLeftItem] = []
    private(set) var isDescribing = false
    /// Looking inside the folders the person just asked about, before the first one is described.
    private(set) var isPreparing = false
    private(set) var done = 0
    private(set) var total = 0
    /// Why the last run ended early, or nil.
    private(set) var note: String?
    private(set) var availability: FolderModelAvailability = .unsupported

    let library: RoomDescriptionLibrary

    private var subjects: [String: FolderSubject] = [:]
    private var answers: [String: FolderDescription] = [:]
    private var describedAt: [String: Date] = [:]
    private var failed: Set<String> = []
    private var queue: [String] = []

    /// Offscreen automatic checks yield between batches.
    @ObservationIgnored var isOnScreen = false
    @ObservationIgnored private let automatic: Bool
    /// The most folders this screen looks inside and asks about, largest first.
    @ObservationIgnored private let most: Int
    @ObservationIgnored private let describer: RoomDescriber
    @ObservationIgnored private let calm: @Sendable () -> Bool
    @ObservationIgnored private let lowPower: @Sendable () -> Bool
    @ObservationIgnored private var runIsAutomatic = false
    /// Folders are still being looked into, some of them already shown.
    private var isLooking = false
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private(set) var preparing: Task<Void, Never>?
    @ObservationIgnored private(set) var running: Task<Void, Never>?

    /// With no `library`, the model keeps its own, built from `defaults`, `writer`, `system` and `now`.
    init(describer: RoomDescriber? = nil, defaults: UserDefaults = .standard, writer: RoomStateWriter? = nil,
         system: String = ProcessInfo.processInfo.operatingSystemVersionString,
         now: @escaping @Sendable () -> Date = Date.init,
         calm: @escaping @Sendable () -> Bool = {
             !ProcessInfo.processInfo.isLowPowerModeEnabled
                 && [.nominal, .fair].contains(ProcessInfo.processInfo.thermalState)
         },
         lowPower: @escaping @Sendable () -> Bool = { ProcessInfo.processInfo.isLowPowerModeEnabled },
         library: RoomDescriptionLibrary? = nil, automatic: Bool = true, most: Int = FolderEvidence.maximumSubjects) {
        self.most = most
        #if ROOM_APP_STORE
        let home = RoomStoreEnvironment.userHome
        #else
        let home: URL? = FileManager.default.homeDirectoryForCurrentUser
        #endif
        self.describer = describer ?? .system(home: home)
        self.library = library ?? RoomDescriptionLibrary(defaults: defaults, writer: writer, system: system, now: now)
        self.calm = calm
        self.lowPower = lowPower
        self.automatic = automatic
        self.library.attach(self)
        if automatic {
            NotificationCenter.default.addObserver(forName: .NSProcessInfoPowerStateDidChange, object: nil,
                                                   queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.powerStateChanged() }
            }
        }
    }

    var isOn: Bool { library.isOn }

    var bytes: Int64 { items.reduce(0) { $0 + $1.bytes } }

    /// Looking inside or describing: the time a Stop is offered.
    var isBusy: Bool { isPreparing || isDescribing }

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
        isLooking ? 0 : items.prefix(most).filter { subjects[$0.id] != nil && answers[$0.id] == nil }.count
    }

    var hasModelWords: Bool { items.contains { answers[$0.id]?.fromModel == true } }

    func description(of item: RoomLeftItem) -> FolderDescription? {
        answers[item.id] ?? subjects[item.id].map(FolderDescriber.byRules)
    }

    /// What is known about the folder at `path`: this screen's answer, one given on another screen, or the rules' own.
    func words(at path: String) -> FolderDescription? {
        if let answer = answers[path] { return answer }
        let subject = subjects[path]
        return library.sharedAnswer(at: path, matching: subject) ?? subject.map(FolderDescriber.byRules)
    }

    /// Everything this screen can say about its folders, by path.
    var wordsByPath: [String: FolderDescription] {
        Dictionary(items.compactMap { item in words(at: item.id).map { (item.id, $0) } },
                   uniquingKeysWith: { first, _ in first })
    }

    /// What Room saw inside the folder, once it has looked.
    func subject(of item: RoomLeftItem) -> FolderSubject? { subjects[item.id] }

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
        let sorted = Self.largestFirst(found)
        guard sorted != items else { return }
        prepare(sorted, scopes: scopes, requested: false)
    }

    /// The person asked about these folders on a screen that never describes by itself. The setting stays as it is.
    func describe(_ found: [RoomLeftItem], scopes: [URL] = []) {
        let sorted = Self.largestFirst(found)
        prepare(sorted, scopes: scopes, requested: true)
    }

    /// Waits until nothing is being looked at or described.
    func settle() async {
        await preparing?.value
        await running?.value
    }

    func reset() {
        stop()
        generation += 1
        preparing?.cancel()
        preparing = nil
        isLooking = false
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
        askAgain()
        start(automatic: false)
    }

    func stop() {
        if isPreparing {
            generation += 1
            preparing?.cancel()
            isPreparing = false
            isLooking = false
            items = []
        }
        running?.cancel()
        running = nil
        queue = []
        isDescribing = false
    }

    func setOn(_ on: Bool) { library.setOn(on) }

    /// "Forget history…" also forgets what was described.
    func forget() { library.forget() }

    /// The library dropped every answer; so does this screen.
    func dropAnswers() {
        stop()
        answers = [:]
        describedAt = [:]
        failed = []
        note = nil
    }

    func refreshAvailability() async { availability = await describer.availability() }

    /// Low Power Mode ends a run Room started by itself. One the person asked for goes on.
    func powerStateChanged() {
        guard isDescribing, runIsAutomatic, lowPower() else { return }
        stop()
        note = "Stopped while Low Power Mode is on."
    }

    private static func largestFirst(_ found: [RoomLeftItem]) -> [RoomLeftItem] {
        found.sorted { $0.bytes == $1.bytes ? $0.id < $1.id : $0.bytes > $1.bytes }
    }

    private func prepare(_ sorted: [RoomLeftItem], scopes: [URL], requested: Bool) {
        guard !sorted.isEmpty else { reset(); return }
        stop()
        generation += 1
        items = sorted
        let current = generation
        let requests = sorted.prefix(most).map {
            FolderEvidence.Request(url: $0.url, place: $0.place, bytes: $0.bytes, files: $0.files,
                                   modifiedAt: $0.modifiedAt, tools: $0.tools)
        }
        preparing?.cancel()
        guard !requests.isEmpty else { preparing = nil; return }
        isPreparing = requested
        note = requested ? nil : note
        isLooking = true
        preparing = Task { [weak self, describer, library] in
            let held = scopes.filter { $0.startAccessingSecurityScopedResource() }
            defer { held.forEach { $0.stopAccessingSecurityScopedResource() } }
            let evidence = await describer.prepareEvidence()
            // A walk has a time budget of its own, so many folders are looked into a few at a time, and each lot is
            // shown as it arrives.
            for start in stride(from: 0, to: requests.count, by: FolderEvidence.maximumSubjects) {
                let chunk = Array(requests[start..<min(start + FolderEvidence.maximumSubjects, requests.count)])
                guard !Task.isCancelled else { return }
                let found = await evidence(chunk)
                let availability = await describer.availability()
                await library.load()
                guard let self, !Task.isCancelled, self.generation == current else { return }
                self.availability = availability
                self.take(found, first: start == 0)
            }
            guard let self, !Task.isCancelled, self.generation == current else { return }
            self.isPreparing = false
            self.isLooking = false
            if requested {
                self.askAgain()
                self.start(automatic: false)
            } else if self.automatic && self.isOn && self.calm() {
                self.start(automatic: true)
            }
        }
    }

    /// Adds what was seen inside some folders, with any answers already saved for them.
    private func take(_ found: [URL: FolderSubject], first: Bool) {
        if first {
            subjects = [:]
            answers = [:]
            describedAt = [:]
            failed = []
        }
        let arrived = Dictionary(found.map { url, subject in
            var subject = subject
            subject.id = url.path
            return (url.path, subject)
        }, uniquingKeysWith: { first, _ in first })
        subjects.merge(arrived) { _, new in new }
        restoreAnswers(for: arrived)
    }

    /// An explicit request asks again about whatever the model hasn't answered, including what failed before.
    private func askAgain() {
        failed = []
        for item in items where answers[item.id]?.fromModel != true { answers[item.id] = nil }
    }

    private func restoreAnswers(for arrived: [String: FolderSubject]) {
        // With the setting off, Clean Up says nothing a model said.
        guard !automatic || isOn else { return }
        for (path, subject) in arrived {
            guard let entry = library.saved(for: subject) else { continue }
            if let description = entry.description {
                answers[path] = description
                describedAt[path] = entry.describedAt
            } else {
                failed.insert(path)
            }
        }
    }

    private func start(automatic startedByRoom: Bool) {
        guard !isDescribing, availability == .ready else { return }
        let asked = items.prefix(most).compactMap { item -> (String, FolderSubject)? in
            guard let subject = subjects[item.id], answers[item.id] == nil, !failed.contains(item.id) else { return nil }
            return (item.id, subject)
        }
        guard !asked.isEmpty else { return }
        note = nil
        isDescribing = true
        runIsAutomatic = startedByRoom
        queue = asked.map(\.0)
        done = 0
        total = asked.count
        let current = generation
        let report: @Sendable (FolderSubject, FolderDescribeOutcome) async -> Void = { [weak self] subject, outcome in
            await self?.receive(outcome, for: subject, generation: current)
        }
        let calm = calm
        // Background priority can leave a pending check starved indefinitely on
        // a busy Mac, even after the person returns to the screen. Match the
        // evidence reader and keep the power and temperature checks per batch.
        running = Task(priority: .utility) { [weak self, describer] in
            // One run of the model covers a screenful and has its own time limit, so a long list takes several.
            var end = FolderDescribeEnd.finished
            for start in stride(from: 0, to: asked.count, by: FolderEvidence.maximumSubjects) {
                if start > 0, startedByRoom, self?.isOnScreen == false { await Task.yield() }
                if Task.isCancelled || (startedByRoom && !calm()) { break }
                let chunk = asked[start..<min(start + FolderEvidence.maximumSubjects, asked.count)]
                end = await describer.describe(chunk.map(\.1), report)
                guard end == .finished else { break }
            }
            guard let self, !Task.isCancelled, self.generation == current else { return }
            self.finish(end)
        }
    }

    private func receive(_ outcome: FolderDescribeOutcome, for subject: FolderSubject, generation: Int) {
        let path = subject.id
        guard generation == self.generation, isDescribing, subjects[path] != nil else { return }
        var description: FolderDescription?
        if case .described(let value) = outcome { description = value }
        if let description {
            answers[path] = description
            describedAt[path] = library.now()
        } else {
            failed.insert(path)
        }
        library.record(description, for: subject)
        queue.removeAll { $0 == path }
        done += 1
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
}
