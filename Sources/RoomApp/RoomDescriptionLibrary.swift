import Foundation
import Observation
import RoomCore

/// What every screen that describes folders shares: the one setting, the one saved file, and what the model has said
/// since Room opened, so a folder reads the same wherever it is met. It holds words only.
@Observable @MainActor
final class RoomDescriptionLibrary {
    nonisolated static let settingKey = "RoomDescribeFolders"
    /// The one the app's screens use.
    static let shared = RoomDescriptionLibrary(writer: .shared)

    /// Whether Clean Up describes by itself after a check, and whether answers are kept between launches.
    private(set) var isOn: Bool
    /// The model's answers this session, by path.
    private(set) var said: [String: FolderDescription] = [:]

    private struct Listener { weak var model: RoomDescribeModel? }

    @ObservationIgnored private var cache = RoomDescriptionCache()
    @ObservationIgnored private var isLoaded = false
    /// Moves on every clearing, so a file read before it is not put back.
    @ObservationIgnored private var epoch = 0
    @ObservationIgnored private var listeners: [Listener] = []
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let writer: RoomStateWriter?
    @ObservationIgnored private let system: String
    @ObservationIgnored let now: @Sendable () -> Date

    init(defaults: UserDefaults = .standard, writer: RoomStateWriter? = nil,
         system: String = ProcessInfo.processInfo.operatingSystemVersionString,
         now: @escaping @Sendable () -> Date = Date.init) {
        self.defaults = defaults
        self.writer = writer
        self.system = system
        self.now = now
        isOn = defaults.bool(forKey: Self.settingKey)
    }

    func attach(_ model: RoomDescribeModel) {
        listeners.removeAll { $0.model == nil }
        listeners.append(Listener(model: model))
    }

    func load() async {
        guard !isLoaded, let writer else { return }
        let started = epoch
        let stored = await writer.store.load(RoomDescriptionCache.self, from: .descriptions).value
        guard !isLoaded, epoch == started else { return }
        isLoaded = true
        if let stored { cache.entries.merge(stored.entries) { held, _ in held } }
    }

    /// A saved answer that still describes this folder. Reading it counts as seeing the folder.
    func saved(for subject: FolderSubject) -> RoomDescriptionCache.Entry? {
        let key = RoomDescriptionCache.key(subject)
        let date = now()
        guard let entry = cache.fresh(key, fingerprint: RoomDescriptionCache.fingerprint(subject, system: system), now: date)
        else { return nil }
        cache.entries[key]?.seenAt = date
        if entry.description?.fromModel == true { said[subject.id] = entry.description }
        save()
        return entry
    }

    /// Keeps one answer. Nil records that the folder couldn't be described.
    func record(_ description: FolderDescription?, for subject: FolderSubject) {
        let date = now()
        cache.entries[RoomDescriptionCache.key(subject)] = .init(
            fingerprint: RoomDescriptionCache.fingerprint(subject, system: system),
            description: description, describedAt: date, seenAt: date)
        if description?.fromModel == true { said[subject.id] = description }
        save()
    }

    /// Turning describing off forgets every answer, on every screen, and removes the file.
    func setOn(_ on: Bool) {
        isOn = on
        defaults.set(on, forKey: Self.settingKey)
        guard !on else { return save() }
        clear()
        if let writer {
            Task { await writer.store.remove(.descriptions) }
        }
    }

    /// "Forget history…" also forgets what was described.
    func forget() { clear() }

    private func clear() {
        epoch += 1
        cache = RoomDescriptionCache()
        isLoaded = false
        said = [:]
        writer?.discardPending(for: .descriptions)
        for listener in listeners { listener.model?.dropAnswers() }
    }

    /// Nothing is written while describing is off: an answer asked for on one screen then lives only until Room quits.
    private func save() {
        guard isOn, !cache.entries.isEmpty else { return }
        cache.prune(now: now())
        writer?.submit(cache, to: .descriptions)
    }
}
