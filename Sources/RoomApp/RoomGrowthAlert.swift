#if !ROOM_APP_STORE
import Foundation
import Observation
import RoomCore
import UserNotifications

/// What Room last said about the disk filling.
nonisolated struct RoomGrowthNews: Codable, Equatable, Sendable {
    var at: Date
    var free: Int64
    var dropped: Int64?
    var causes: [GrowthCause]
}

/// The sizes a later drop is compared with. Kept on this Mac; "Forget history" removes it.
nonisolated struct RoomGrowthState: Codable, Equatable, Sendable {
    var baselineAt: Date
    var baselineFree: Int64
    var places: [SizedPlace]
    var news: RoomGrowthNews?
    var baselineLimited: Bool?
    var volumeKey: String?

    /// Leave room in the 256 KB state file for the news and envelope.
    mutating func prepareForStorage() {
        let saved = GrowthWatch.baseline(places, limit: 1_500)
        if saved.count != places.count { baselineLimited = true }
        places = saved
    }
}

private extension RoomVolumeCapacity {
    var growthKey: String? {
        guard let volumeID, !volumeID.isEmpty else { return nil }
        return SizedPlace.key(volumeID.lowercased())
    }
}

nonisolated enum RoomGrowthStep: Equatable, Sendable {
    case measure, nothing
    case alert(GrowthReason)
}

nonisolated enum RoomGrowth {
    static let baselineAge: TimeInterval = 24 * 3600
    /// Past this, a drop is ordinary use over time and not news.
    static let oldestCompared: TimeInterval = 72 * 3600
    static let quiet: TimeInterval = 24 * 3600
    static let keptOnOverview: TimeInterval = 48 * 3600
    static let defaultFloor: Int64 = 10_000_000_000

    static func step(_ state: RoomGrowthState?, free: Int64, floor: Int64, now: Date) -> RoomGrowthStep {
        guard let state else { return .measure }
        let spoke = state.news.map { now.timeIntervalSince($0.at) < quiet } ?? false
        if now.timeIntervalSince(state.baselineAt) > oldestCompared { return .measure }
        if !spoke, let reason = GrowthWatch.reason(before: state.baselineFree, now: free, floor: floor) {
            return .alert(reason)
        }
        return now.timeIntervalSince(state.baselineAt) >= baselineAge ? .measure : .nothing
    }

    static func title(_ news: RoomGrowthNews, hidden: Bool, format: (Int64) -> String) -> String {
        if hidden { return "Disk is filling" }
        if let cause = news.causes.first { return "Disk is filling: \(cause.name) grew \(format(cause.grew))" }
        if let dropped = news.dropped { return "Disk is filling: \(format(dropped)) less free than before" }
        return "Only \(format(news.free)) free"
    }

    static func body(_ news: RoomGrowthNews, hidden: Bool, format: (Int64) -> String) -> String {
        let next = "Open Room to see what is using space."
        guard !hidden, news.dropped != nil || !news.causes.isEmpty else { return next }
        return "\(format(news.free)) free. \(next)"
    }

    static func overviewLine(_ news: RoomGrowthNews?, now: Date, hidden: Bool, format: (Int64) -> String) -> String? {
        guard let news, now.timeIntervalSince(news.at) < keptOnOverview, let cause = news.causes.first else { return nil }
        return hidden ? "Something grew recently" : "\(cause.name) grew \(format(cause.grew)) recently"
    }

    /// When, and by how much, for the list of what grew.
    static func summary(_ news: RoomGrowthNews, now: Date, hidden: Bool, format: (Int64) -> String) -> String {
        let when = RelativeDateTimeFormatter().localizedString(for: news.at, relativeTo: now)
        if hidden { return "Free space dropped \(when)." }
        if let dropped = news.dropped { return "Free space fell by \(format(dropped)) \(when), to \(format(news.free))." }
        return "Free space was down to \(format(news.free)) \(when)."
    }

    /// Snapshot the system reading close to the free-space check, before walking folders.
    @concurrent
    static func measure() async -> [SizedPlace] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let swap = SizedPlace.swap(on: home)
        let index = FolderEvidence.installedIndex(home: home)
        var sizes = GrowthWatch.measure(home: home, index: index, deadline: Date().addingTimeInterval(600),
                                        isCancelled: { Task.isCancelled })
        if let swap, !Task.isCancelled { sizes.append(swap) }
        return sizes
    }
}

/// Opt-in hourly checks also use existing free-space samples while Room is open.
/// This scheduler only measures and notifies.
@Observable @MainActor
final class RoomGrowthScheduler {
    static let shared = RoomGrowthScheduler()
    static let enabledKey = "RoomGrowthAlertsEnabled"
    static let notificationID = "room.disk-filling"
    /// Its own notice, so a disk-filling notice and a build notice never replace each other.
    static let buildNotificationID = "room.build-room"

    private(set) var enabled: Bool
    private(set) var permissionDenied = false
    private(set) var permissionPending = false
    private(set) var news: RoomGrowthNews?

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let writer: RoomStateWriter
    @ObservationIgnored private let requestPermission: () async -> Bool
    @ObservationIgnored private let readCapacity: () -> RoomVolumeCapacity?
    @ObservationIgnored private let measure: @Sendable () async -> [SizedPlace]
    @ObservationIgnored private let post: (String, String) async -> Void
    @ObservationIgnored private let postBuild: (String, String) async -> Void
    /// Free space the last build notice asked for, so opening it fills in the amount in Clean Up.
    @ObservationIgnored private(set) var buildWanted: Int64?
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let buildNeeds: () -> [RoomBuildNeed]
    static let buildAlertsKey = "RoomBuildAlertedAt"
    @ObservationIgnored private var scheduler: NSBackgroundActivityScheduler?
    @ObservationIgnored private var authorizationTask: Task<Void, Never>?
    @ObservationIgnored private var state: RoomGrowthState?
    @ObservationIgnored private var loaded = false
    @ObservationIgnored private var running = false
    @ObservationIgnored private var walk: Task<Void, Never>?
    /// Moves on when alerts stop or history is forgotten, so a run that began earlier keeps and says nothing.
    @ObservationIgnored private var revision = 0

    init(defaults: UserDefaults = .standard, writer: RoomStateWriter = .shared,
         requestPermission: @escaping () async -> Bool = {
             (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert])) ?? false
         },
         readCapacity: @escaping () -> RoomVolumeCapacity? = { try? RoomVolumeCapacity.read() },
         measure: @escaping @Sendable () async -> [SizedPlace] = RoomGrowth.measure,
         post: @escaping (String, String) async -> Void = RoomGrowthScheduler.deliver,
         postBuild: @escaping (String, String) async -> Void = RoomGrowthScheduler.deliverBuild,
         now: @escaping () -> Date = Date.init,
         buildNeeds: @escaping () -> [RoomBuildNeed] = { RoomBuildNeedStore.shared.needs() }) {
        self.defaults = defaults
        self.writer = writer
        self.requestPermission = requestPermission
        self.readCapacity = readCapacity
        self.measure = measure
        self.post = post
        self.postBuild = postBuild
        self.now = now
        self.buildNeeds = buildNeeds
        enabled = defaults.bool(forKey: Self.enabledKey)
    }

    func configure(open: @escaping () -> Void, openBuild: @escaping (Int64?) -> Void) {
        RoomNotificationRouter.shared.handlers[Self.notificationID] = open
        RoomNotificationRouter.shared.handlers[Self.buildNotificationID] = { [weak self] in
            openBuild(self?.buildWanted ?? self?.wantedForBuildNow())
        }
        guard enabled, scheduler == nil else { return }
        RoomNotificationRouter.shared.install()
        schedule()
        Task { await run() }
    }

    func setEnabled(_ value: Bool) {
        authorizationTask?.cancel()
        guard value else {
            enabled = false
            permissionPending = false
            permissionDenied = false
            defaults.set(false, forKey: Self.enabledKey)
            stop()
            return
        }
        permissionPending = true
        permissionDenied = false
        authorizationTask = Task { [weak self] in
            guard let self else { return }
            let granted = await requestPermission()
            guard !Task.isCancelled else { return }
            permissionPending = false
            permissionDenied = !granted
            enabled = granted
            defaults.set(granted, forKey: Self.enabledKey)
            guard granted else { return stop() }
            RoomNotificationRouter.shared.install()
            schedule()
            await run()
        }
    }

    func waitForAuthorization() async { await authorizationTask?.value }

    func stop() {
        cancelRun()
        scheduler?.invalidate()
        scheduler = nil
    }

    /// "Forget history" removes the saved sizes; this drops the copy in memory.
    func forget() {
        cancelRun()
        state = nil
        news = nil
        loaded = true
        defaults.removeObject(forKey: Self.buildAlertsKey)
        writer.discardPending(for: .growth)
    }

    private var floor: Int64 {
        RoomMenuBarSettings.goalEnabled(in: defaults) ? RoomMenuBarSettings.goalBytes(in: defaults) : RoomGrowth.defaultFloor
    }

    /// Overview and the menu bar already read capacity. Ordinary ticks never
    /// start a walk, load history or request notification access.
    func observedFreeSpace(_ sample: RoomVolumeCapacity) {
        checkBuildRoom(sample)
        guard enabled, let state, loaded else { return }
        if state.volumeKey == sample.growthKey {
            guard case .alert = RoomGrowth.step(state, free: sample.freeBytes, floor: floor, now: now()),
                  !running || sample.freeBytes < GrowthWatch.criticalFree else { return }
        } else if running || sample.growthKey == nil { return }
        let expected = revision
        Task { [weak self] in
            guard let self, self.revision == expected else { return }
            if self.running {
                if let latest = self.readCapacity() { await self.warnIfCritical(latest) }
            } else {
                await self.run()
            }
        }
    }

    /// A notice opened after a relaunch: work out again what the build needs, from what is free now.
    func wantedForBuildNow() -> Int64? {
        guard let sample = readCapacity(),
              let need = RoomBuildReadiness.warning(buildNeeds(), free: sample.freeBytes, device: sample.device) else { return nil }
        return RoomBuildReadiness.wanted(need)
    }

    /// Build readiness rides on the same opt-in: a measured build that free space no longer covers.
    func checkBuildRoom(_ sample: RoomVolumeCapacity) {
        guard enabled, let need = RoomBuildReadiness.warning(buildNeeds(), free: sample.freeBytes, device: sample.device) else { return }
        var alerted = defaults.dictionary(forKey: Self.buildAlertsKey) as? [String: Date] ?? [:]
        let date = now()
        guard RoomBuildReadiness.shouldAlert(lastAlerted: alerted[need.project], now: date) else { return }
        alerted[need.project] = date
        defaults.set(alerted, forKey: Self.buildAlertsKey)
        let notice = RoomBuildReadiness.alert(need, free: sample.freeBytes,
                                              hidden: defaults.bool(forKey: RoomHideControl.preferenceKey))
        buildWanted = RoomBuildReadiness.wanted(need)
        let post = postBuild
        Task { await post(notice.title, notice.body) }
    }

    /// A critical drop can arrive halfway through a long measurement.
    /// Preserve the baseline so Overview can explain it once the walk finishes.
    private func warnIfCritical(_ sample: RoomVolumeCapacity) async {
        guard enabled, sample.freeBytes < GrowthWatch.criticalFree, var prior = state,
              prior.volumeKey == sample.growthKey,
              case .alert = RoomGrowth.step(prior, free: sample.freeBytes, floor: floor, now: now()) else { return }
        let urgent = RoomGrowthNews(at: now(), free: sample.freeBytes, dropped: nil, causes: [])
        prior.news = urgent
        save(prior)
        await notify(urgent)
    }

    func run() async {
        guard enabled, !running else { return }
        running = true
        defer { running = false }
        let started = revision
        if !loaded {
            let stored = await writer.store.load(RoomGrowthState.self, from: .growth)
            guard !stored.isReadOnly, started == revision else { return }
            state = stored.value
            news = state?.news
            loaded = true
        }
        guard let sample = readCapacity(), !Task.isCancelled else { return }
        let volume = sample.growthKey
        if let previous = state, previous.volumeKey != volume {
            // A missing identifier cannot invalidate a known disk.
            guard volume != nil else { return }
            state = nil
            news = nil
        }
        let reference = state
        let step = RoomGrowth.step(reference, free: sample.freeBytes, floor: floor, now: now())
        guard step != .nothing else { return }

        await warnIfCritical(sample)
        guard enabled, !Task.isCancelled, started == revision else { return }
        let sizes = await walkPlaces()
        guard enabled, !Task.isCancelled, started == revision,
              let latest = readCapacity(), latest.growthKey == volume else { return }
        let date = now()
        let warned = reference?.news != state?.news
        var next = RoomGrowthState(baselineAt: date, baselineFree: latest.freeBytes, places: sizes,
                                   news: state?.news, volumeKey: volume)
        // Temporary builds and swap can disappear while the folders are being sized.
        guard case .alert(let reason) = RoomGrowth.step(reference, free: latest.freeBytes, floor: floor, now: date) else {
            if step == .measure || warned { save(next) }
            return
        }
        var dropped: Int64?
        if case .dropped(let bytes) = reason { dropped = bytes }
        let causes = GrowthWatch.causes(from: reference?.places ?? [], to: sizes,
                                        baselineLimited: reference?.baselineLimited == true)
        let found = RoomGrowthNews(at: date, free: latest.freeBytes, dropped: dropped, causes: causes)
        next.news = found
        save(next)
        if !warned { await notify(found) }
    }

    /// Save before posting so "Forget history" during a post cannot be undone.
    private func save(_ next: RoomGrowthState) {
        var next = next
        next.prepareForStorage()
        state = next
        news = next.news
        writer.submit(next, to: .growth)
    }

    private func notify(_ notice: RoomGrowthNews) async {
        let hidden = defaults.bool(forKey: RoomHideControl.preferenceKey)
        await post(RoomGrowth.title(notice, hidden: hidden, format: RoomFormat.gb),
                   RoomGrowth.body(notice, hidden: hidden, format: RoomFormat.gb))
    }

    private func cancelRun() {
        revision += 1
        walk?.cancel()
        walk = nil
    }

    /// The walk has its own utility task so that it can be cancelled. It is waited for through a continuation:
    /// awaiting the task itself would raise it to the caller's priority.
    private func walkPlaces() async -> [SizedPlace] {
        let measure = self.measure
        return await withCheckedContinuation { continuation in
            walk = Task.detached(priority: .utility) {
                let sizes = await measure()
                continuation.resume(returning: sizes)
            }
        }
    }

    private func schedule() {
        guard scheduler == nil else { return }
        let scheduler = NSBackgroundActivityScheduler(identifier: "com.merkost.room.disk-filling")
        scheduler.interval = 3600
        scheduler.tolerance = 900
        scheduler.qualityOfService = .utility
        scheduler.repeats = true
        self.scheduler = scheduler
        scheduler.schedule { [weak self] complete in
            Task { @MainActor in
                await self?.run()
                complete(.finished)
            }
        }
    }

    static func deliver(title: String, body: String) async {
        await deliver(title: title, body: body, identifier: notificationID)
    }

    static func deliverBuild(title: String, body: String) async {
        await deliver(title: title, body: body, identifier: buildNotificationID)
    }

    private static func deliver(title: String, body: String, identifier: String) async {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        let request = UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
        do { try await UNUserNotificationCenter.current().add(request) }
        catch {
            RoomStateStore.logger.error("Could not post disk alert: \(error.localizedDescription, privacy: .private)")
        }
    }
}

/// The one notification delegate: each of Room's notices opens where it points, and moves nothing.
@MainActor final class RoomNotificationRouter: NSObject, UNUserNotificationCenterDelegate {
    static let shared = RoomNotificationRouter()
    var handlers: [String: () -> Void] = [:]

    func install() { UNUserNotificationCenter.current().delegate = self }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            didReceive response: UNNotificationResponse) async {
        let identifier = response.notification.request.identifier
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier else { return }
        await MainActor.run { handlers[identifier]?() }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list]
    }
}
#endif
