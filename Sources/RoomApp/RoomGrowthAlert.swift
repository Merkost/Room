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
        return hidden ? next : "\(format(news.free)) free. \(next)"
    }

    static func overviewLine(_ news: RoomGrowthNews?, now: Date, hidden: Bool, format: (Int64) -> String) -> String? {
        guard let news, now.timeIntervalSince(news.at) < keptOnOverview, let cause = news.causes.first else { return nil }
        return hidden ? "Something grew recently" : "\(cause.name) grew \(format(cause.grew)) recently"
    }

    /// Sizes the watched places. A place that could not be finished in time is kept as "at least".
    @concurrent
    static func measure() async -> [SizedPlace] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let owners = FolderEvidence.installedOwners(home: home)
        // Utility-priority work: a place cut off here could never be named, so the limit is generous.
        let end = Date().addingTimeInterval(600)
        var sizes: [SizedPlace] = []
        for place in GrowthWatch.places(home: home, owners: owners) {
            if Task.isCancelled { break }
            let size = FolderSizer.allocated(place.url, deadline: min(end, Date().addingTimeInterval(20)),
                                             isCancelled: { Task.isCancelled })
            // Small folders are not worth keeping: nothing under a hundred megabytes can be named as a cause later.
            if size.bytes >= 100_000_000 || !size.finished {
                sizes.append(SizedPlace(id: place.url.path, name: place.name, bytes: size.bytes, complete: size.finished))
            }
        }
        return sizes
    }
}

/// Checks free space every hour while Room is open and the person asked for it. It measures and notifies; it never
/// moves anything.
@Observable @MainActor
final class RoomGrowthScheduler {
    static let shared = RoomGrowthScheduler()
    static let enabledKey = "RoomGrowthAlertsEnabled"
    static let notificationID = "room.disk-filling"

    private(set) var enabled: Bool
    private(set) var permissionDenied = false
    private(set) var permissionPending = false
    private(set) var news: RoomGrowthNews?

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let writer: RoomStateWriter
    @ObservationIgnored private let requestPermission: () async -> Bool
    @ObservationIgnored private let readFree: () -> Int64?
    @ObservationIgnored private let measure: @Sendable () async -> [SizedPlace]
    @ObservationIgnored private let post: (String, String) async -> Void
    @ObservationIgnored private let now: () -> Date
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
         readFree: @escaping () -> Int64? = { (try? RoomVolumeCapacity.read())?.freeBytes },
         measure: @escaping @Sendable () async -> [SizedPlace] = RoomGrowth.measure,
         post: @escaping (String, String) async -> Void = RoomGrowthScheduler.deliver,
         now: @escaping () -> Date = Date.init) {
        self.defaults = defaults
        self.writer = writer
        self.requestPermission = requestPermission
        self.readFree = readFree
        self.measure = measure
        self.post = post
        self.now = now
        enabled = defaults.bool(forKey: Self.enabledKey)
    }

    func configure(open: @escaping () -> Void) {
        RoomNotificationRouter.shared.handlers[Self.notificationID] = open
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
        writer.discardPending(for: .growth)
    }

    func run() async {
        guard enabled, !running, let free = readFree() else { return }
        running = true
        defer { running = false }
        let started = revision
        if !loaded {
            let stored = await writer.store.load(RoomGrowthState.self, from: .growth)
            if stored.isReadOnly { return }
            // "Forget history" may have run while this was being read.
            if !loaded {
                state = stored.value
                news = state?.news
                loaded = true
            }
        }
        let goalEnabled = defaults.object(forKey: RoomMenuBarSettings.goalEnabledKey) as? Bool ?? true
        let goal = defaults.object(forKey: RoomMenuBarSettings.goalBytesKey) as? Int
        let floor = goalEnabled ? RoomMenuBarSettings.clampGoalBytes(goal.map(Int64.init) ?? RoomMenuBarSettings.defaultGoalBytes)
            : RoomGrowth.defaultFloor
        let step = RoomGrowth.step(state, free: free, floor: floor, now: now())
        guard step != .nothing, started == revision else { return }
        let sizes = await walkPlaces()
        guard enabled, !Task.isCancelled, started == revision else { return }
        var next = RoomGrowthState(baselineAt: now(), baselineFree: free, places: sizes, news: state?.news)
        var notice: RoomGrowthNews?
        if case .alert(let reason) = step {
            var dropped: Int64?
            if case .dropped(let bytes) = reason { dropped = bytes }
            let found = RoomGrowthNews(at: now(), free: free, dropped: dropped,
                                       causes: GrowthWatch.causes(from: state?.places ?? [], to: sizes))
            next.news = found
            news = found
            notice = found
        }
        // Saved before posting, so "Forget history" during the post is not undone afterwards.
        state = next
        writer.submit(next, to: .growth)
        guard let notice else { return }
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
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        let request = UNNotificationRequest(identifier: notificationID, content: content, trigger: nil)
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
