#if !ROOM_APP_STORE
import Foundation
import Observation
import UserNotifications

/// Schedules a read-only measurement while Room is open. Opening the notification only navigates.
@Observable @MainActor
final class RoomWeeklyCheckScheduler {
    static let shared = RoomWeeklyCheckScheduler()
    static let enabledKey = "RoomWeeklyCheckEnabled"
    static let freeEnabledKey = "RoomWeeklyFreeSpaceEnabled"
    static let thresholdKey = "RoomWeeklyThresholdGB"
    static let notificationID = "room.weekly-caches"
    static let freeNotificationID = "room.weekly-free"

    enum Topic: CaseIterable, Sendable {
        case caches, space

        var key: String { self == .caches ? enabledKey : freeEnabledKey }
        var baselineKey: String { key + "NeedsBaseline" }
    }

    struct Notice: Equatable, Sendable {
        let id: String
        let title: String
        let body: String
    }

    private var topics: Set<Topic>
    var enabled: Bool { !topics.isEmpty }
    private(set) var permissionDenied = false
    private(set) var permissionPending = false
    private var requesting: Topic?
    var thresholdGB: Int {
        didSet { defaults.set(thresholdGB, forKey: Self.thresholdKey) }
    }

    private let defaults: UserDefaults
    private let writer: RoomStateWriter
    @ObservationIgnored private let requestPermission: () async -> Bool
    @ObservationIgnored private let readCapacity: () -> RoomVolumeCapacity?
    @ObservationIgnored private let post: (Notice) async -> Void
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let calendar: Calendar
    @ObservationIgnored private var source: () async -> RoomWeeklyCheckRecord?
    @ObservationIgnored private var scheduler: NSBackgroundActivityScheduler?
    @ObservationIgnored private var authorizationTask: Task<Void, Never>?
    @ObservationIgnored private var launchCheck: Task<Void, Never>?
    @ObservationIgnored private var revision = UUID()
    @ObservationIgnored private var running = false
    @ObservationIgnored private var historySuspended = false
    @ObservationIgnored private var didConfigure = false

    init(defaults: UserDefaults = .standard, writer: RoomStateWriter = .shared,
         requestPermission: @escaping () async -> Bool = {
             (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert])) ?? false
         },
         readCapacity: @escaping () -> RoomVolumeCapacity? = { try? RoomVolumeCapacity.read() },
         source: @escaping () async -> RoomWeeklyCheckRecord? = { nil },
         post: @escaping (Notice) async -> Void = RoomWeeklyCheckScheduler.deliver,
         now: @escaping () -> Date = Date.init, calendar: Calendar = .autoupdatingCurrent) {
        self.defaults = defaults
        self.writer = writer
        self.requestPermission = requestPermission
        self.readCapacity = readCapacity
        self.source = source
        self.post = post
        self.now = now
        self.calendar = calendar
        topics = Set(Topic.allCases.filter { defaults.bool(forKey: $0.key) })
        let stored = defaults.object(forKey: Self.thresholdKey) as? Int
            ?? Int(RoomWeeklyCheck.defaultThresholdBytes / 1_000_000_000)
        thresholdGB = Self.clampedThreshold(stored)
    }

    private static func clampedThreshold(_ value: Int) -> Int {
        min(max(value, RoomWeeklyCheck.thresholdRangeGB.lowerBound), RoomWeeklyCheck.thresholdRangeGB.upperBound)
    }

    func isOn(_ topic: Topic) -> Bool { requesting == topic || topics.contains(topic) }

    func configure(source: @escaping () async -> RoomWeeklyCheckRecord?, openCaches: @escaping () -> Void,
                   openOverview: @escaping () -> Void) {
        self.source = source
        RoomNotificationRouter.shared.handlers[Self.notificationID] = openCaches
        RoomNotificationRouter.shared.handlers[Self.freeNotificationID] = openOverview
        guard !didConfigure else { return }
        didConfigure = true
        guard enabled else { return }
        permissionPending = true
        authorizationTask = Task { [weak self] in
            let settings = await UNUserNotificationCenter.current().notificationSettings()
            guard let self, !Task.isCancelled else { return }
            let granted = settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional
            self.applyPermission(granted)
        }
    }

    func setEnabled(_ value: Bool, for topic: Topic = .caches) {
        authorizationTask?.cancel()
        requesting = nil
        permissionDenied = false
        permissionPending = false
        guard value else {
            topics.remove(topic)
            defaults.set(false, forKey: topic.key)
            resetSchedule()
            return
        }
        guard !topics.contains(topic) else { return }
        requesting = topic
        if enabled {
            applyPermission(true)
            return
        }
        permissionPending = true
        authorizationTask = Task { [weak self, requestPermission] in
            let granted = await requestPermission()
            guard !Task.isCancelled else { return }
            self?.applyPermission(granted)
        }
    }

    func waitForAuthorization() async { await authorizationTask?.value }

    private func applyPermission(_ granted: Bool) {
        permissionPending = false
        permissionDenied = !granted
        if granted, let requesting {
            topics.insert(requesting)
            defaults.set(true, forKey: requesting.key)
            // A new opt-in must not compare across a period when it was off.
            defaults.set(true, forKey: requesting.baselineKey)
        } else if !granted {
            topics.removeAll()
            for topic in Topic.allCases { defaults.set(false, forKey: topic.key) }
        }
        requesting = nil
        resetSchedule()
    }

    func stop() {
        authorizationTask?.cancel()
        didConfigure = false
        resetSchedule()
    }

    func suspendHistory(_ suspended: Bool) {
        historySuspended = suspended
        resetSchedule(checkNow: false)
    }

    private func resetSchedule(checkNow: Bool = true) {
        revision = UUID()
        scheduler?.invalidate()
        scheduler = nil
        launchCheck?.cancel()
        launchCheck = nil
        guard enabled, didConfigure, !permissionPending, !historySuspended else { return }
        RoomNotificationRouter.shared.install()
        // A wake only checks the saved dates. It can also retry a missed or incomplete
        // measurement while the app stays open, without replacing a good baseline.
        let scheduler = NSBackgroundActivityScheduler(identifier: "com.merkost.room.weekly-caches")
        scheduler.interval = 12 * 3600
        scheduler.tolerance = 3600
        scheduler.qualityOfService = .utility
        scheduler.repeats = true
        self.scheduler = scheduler
        scheduler.schedule { [weak self, revision] complete in
            Task { @MainActor in
                if let self, revision == self.revision { await self.runIfDue() }
                complete(.finished)
            }
        }
        if checkNow {
            launchCheck = Task { [weak self] in await self?.runIfDue() }
        }
    }

    /// With Hide on the notification says that caches grew, never by how much.
    static func title(growth: Int64, hideSizes: Bool) -> String {
        if hideSizes {
            return String(localized: "weekly.title.hidden", defaultValue: "Caches grew this week.", bundle: RoomCopy.bundle)
        }
        let template = String(localized: "weekly.title", defaultValue: "Caches grew %@ this week.", bundle: RoomCopy.bundle)
        return String.localizedStringWithFormat(template, RoomFormat.gb(growth))
    }

    /// What the week's check says, if anything: caches that grew come first and open Clean Up; free space lost on its own
    /// opens Overview. With Hide on, no figure appears. A quiet week says nothing.
    static func notice(growth: Int64?, freeLost: Int64?, hideSizes: Bool, increase: RoomWeeklyCheck.Increase? = nil) -> Notice? {
        let review = String(localized: "weekly.body", defaultValue: "Review in Room.", bundle: RoomCopy.bundle)
        if let growth {
            var body = review
            if let freeLost, !hideSizes {
                let template = String(localized: "weekly.body.free", defaultValue: "Free space is also down %@. Review in Room.", bundle: RoomCopy.bundle)
                body = String.localizedStringWithFormat(template, RoomFormat.gb(freeLost))
            }
            if let increase, !hideSizes {
                let template = String(localized: "weekly.body.source", defaultValue: "%1$@ grew by %2$@.", bundle: RoomCopy.bundle)
                body = String.localizedStringWithFormat(template, increase.area.title, RoomFormat.gb(increase.bytes)) + " " + body
            }
            return Notice(id: notificationID, title: title(growth: growth, hideSizes: hideSizes), body: body)
        }
        guard let freeLost else { return nil }
        if hideSizes {
            let title = String(localized: "weekly.title.free.hidden", defaultValue: "Free space fell this week.", bundle: RoomCopy.bundle)
            return Notice(id: freeNotificationID, title: title, body: review)
        }
        let template = String(localized: "weekly.title.free", defaultValue: "Free space fell %@ this week.", bundle: RoomCopy.bundle)
        return Notice(id: freeNotificationID, title: String.localizedStringWithFormat(template, RoomFormat.gb(freeLost)), body: review)
    }

    func runIfDue() async {
        guard enabled, !permissionPending, !historySuspended, !running, !Task.isCancelled else { return }
        let token = revision
        running = true
        defer { running = false }
        let saved = await writer.store.load(RoomWeeklyHistory.self, from: .weeklyCheck, migrate: RoomWeeklyHistory.migrate)
        guard !Task.isCancelled, token == revision, !saved.isReadOnly else { return }
        var history = saved.value ?? RoomWeeklyHistory()
        for topic in Topic.allCases where !topics.contains(topic) || defaults.bool(forKey: topic.baselineKey) {
            switch topic {
            case .caches: history.caches = nil
            case .space: history.space = nil
            }
        }
        let start = now()
        let wantsCaches = topics.contains(.caches) && RoomWeeklyCheck.isDue(since: history.caches?.at, now: start, calendar: calendar)
        let wantsSpace = topics.contains(.space) && RoomWeeklyCheck.isDue(since: history.space?.at, now: start, calendar: calendar)
        guard wantsCaches || wantsSpace else { return }
        let current = wantsCaches ? await source() : nil
        guard !Task.isCancelled, token == revision else { return }
        let date = now()
        let threshold = Int64(Self.clampedThreshold(thresholdGB)) * 1_000_000_000
        var growth: Int64?
        var increase: RoomWeeklyCheck.Increase?
        var lost: Int64?
        var measured = Set<Topic>()
        if let current, !current.partial, current.eligibleBytes >= 0 {
            growth = RoomWeeklyCheck.growthToReport(previous: history.caches, current: current, thresholdBytes: threshold)
            if growth != nil { increase = RoomWeeklyCheck.biggestIncrease(previous: history.caches, current: current) }
            history.caches = RoomWeeklyCheck.nextRecord(previous: history.caches, current: current)
            measured.insert(.caches)
        }
        if wantsSpace, let reading = RoomWeeklySpaceReading(at: date, disk: readCapacity()) {
            lost = RoomWeeklyCheck.freeSpaceLost(previous: history.space, current: reading, thresholdBytes: threshold)
            history.space = reading
            measured.insert(.space)
        }
        guard !measured.isEmpty else { return }
        let notify = (growth != nil || lost != nil) && RoomWeeklyCheck.isDue(since: history.lastNotice, now: date, calendar: calendar)
        if notify { history.lastNotice = date }
        guard await writer.writeNow(history, to: .weeklyCheck), !Task.isCancelled, token == revision else { return }
        for topic in measured { defaults.removeObject(forKey: topic.baselineKey) }
        guard notify, let notice = Self.notice(growth: growth, freeLost: lost,
            hideSizes: defaults.bool(forKey: RoomHideControl.preferenceKey), increase: increase) else { return }
        await post(notice)
    }

    static func deliver(_ notice: Notice) async {
        let content = UNMutableNotificationContent()
        content.title = notice.title
        content.body = notice.body
        let request = UNNotificationRequest(identifier: notice.id, content: content, trigger: nil)
        do { try await UNUserNotificationCenter.current().add(request) }
        catch {
            RoomStateStore.logger.error("Could not post weekly check: \(error.localizedDescription, privacy: .private)")
        }
    }
}
#endif
