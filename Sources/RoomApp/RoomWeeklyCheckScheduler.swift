#if !ROOM_APP_STORE
import Foundation
import Observation
import UserNotifications

/// Schedules a read-only measurement while Room is open. Opening the notification only navigates.
@Observable @MainActor
final class RoomWeeklyCheckScheduler {
    static let shared = RoomWeeklyCheckScheduler()
    static let enabledKey = "RoomWeeklyCheckEnabled"
    static let thresholdKey = "RoomWeeklyThresholdGB"
    static let notificationID = "room.weekly-caches"
    static let freeNotificationID = "room.weekly-free"

    private(set) var enabled: Bool
    private(set) var permissionDenied = false
    private(set) var permissionPending = false
    var thresholdGB: Int {
        didSet {
            defaults.set(thresholdGB, forKey: Self.thresholdKey)
        }
    }

    private let defaults: UserDefaults
    private let writer: RoomStateWriter
    @ObservationIgnored private let requestPermission: () async -> Bool
    @ObservationIgnored private var source: () async -> RoomWeeklyCheckRecord? = { nil }
    @ObservationIgnored private var scheduler: NSBackgroundActivityScheduler?
    @ObservationIgnored private var authorizationTask: Task<Void, Never>?
    @ObservationIgnored private var running = false
    @ObservationIgnored private var didConfigure = false

    init(defaults: UserDefaults = .standard, writer: RoomStateWriter = .shared,
         requestPermission: @escaping () async -> Bool = {
             (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert])) ?? false
         }) {
        self.defaults = defaults
        self.writer = writer
        self.requestPermission = requestPermission
        enabled = defaults.bool(forKey: Self.enabledKey)
        let stored = defaults.object(forKey: Self.thresholdKey) as? Int
            ?? Int(RoomWeeklyCheck.defaultThresholdBytes / 1_000_000_000)
        thresholdGB = min(max(stored, RoomWeeklyCheck.thresholdRangeGB.lowerBound), RoomWeeklyCheck.thresholdRangeGB.upperBound)
    }

    func configure(source: @escaping () async -> RoomWeeklyCheckRecord?, openCaches: @escaping () -> Void,
                   openOverview: @escaping () -> Void) {
        self.source = source
        RoomNotificationRouter.shared.handlers[Self.notificationID] = openCaches
        RoomNotificationRouter.shared.handlers[Self.freeNotificationID] = openOverview
        guard !didConfigure else { return }
        didConfigure = true
        guard enabled else { return }
        Task { [weak self] in
            let settings = await UNUserNotificationCenter.current().notificationSettings()
            guard let self, self.enabled else { return }
            let granted = settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional
            self.applyPermission(granted)
        }
    }

    func setEnabled(_ value: Bool) {
        authorizationTask?.cancel()
        if !value {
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
            self.permissionPending = false
            self.applyPermission(granted)
        }
    }

    func waitForAuthorization() async { await authorizationTask?.value }

    func stop() {
        scheduler?.invalidate()
        scheduler = nil
    }

    private func applyPermission(_ granted: Bool) {
        enabled = granted
        permissionDenied = !granted
        defaults.set(granted, forKey: Self.enabledKey)
        if granted {
            RoomNotificationRouter.shared.install()
            schedule()
        } else {
            stop()
        }
    }

    private func schedule() {
        guard scheduler == nil else { return }
        let scheduler = NSBackgroundActivityScheduler(identifier: "com.merkost.room.weekly-caches")
        scheduler.interval = 7 * 86_400
        scheduler.tolerance = 86_400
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
    static func notice(growth: Int64?, freeLost: Int64?, hideSizes: Bool) -> (id: String, title: String, body: String)? {
        let review = String(localized: "weekly.body", defaultValue: "Review in Room.", bundle: RoomCopy.bundle)
        if let growth {
            var body = review
            if let freeLost, !hideSizes {
                let template = String(localized: "weekly.body.free", defaultValue: "Free space is also down %@. Review in Room.", bundle: RoomCopy.bundle)
                body = String.localizedStringWithFormat(template, RoomFormat.gb(freeLost))
            }
            return (notificationID, title(growth: growth, hideSizes: hideSizes), body)
        }
        guard let freeLost else { return nil }
        if hideSizes {
            return (freeNotificationID, String(localized: "weekly.title.free.hidden", defaultValue: "Free space fell this week.", bundle: RoomCopy.bundle), review)
        }
        let template = String(localized: "weekly.title.free", defaultValue: "Free space fell %@ this week.", bundle: RoomCopy.bundle)
        return (freeNotificationID, String.localizedStringWithFormat(template, RoomFormat.gb(freeLost)), review)
    }

    private func run() async {
        guard enabled, !running else { return }
        running = true
        defer { running = false }
        guard let current = await source(), enabled, !current.partial else { return }
        let previous = await writer.store.load(RoomWeeklyCheckRecord.self, from: .weeklyCheck)
        guard enabled, !previous.isReadOnly else { return }
        writer.submit(current, to: .weeklyCheck)
        let threshold = Int64(thresholdGB) * 1_000_000_000
        let growth = RoomWeeklyCheck.growthToReport(previous: previous.value, current: current, thresholdBytes: threshold)
        let freeLost = RoomWeeklyCheck.freeSpaceLost(previous: previous.value, current: current, thresholdBytes: threshold)
        guard let notice = Self.notice(growth: growth, freeLost: freeLost,
                                       hideSizes: defaults.bool(forKey: RoomHideControl.preferenceKey)) else { return }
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
