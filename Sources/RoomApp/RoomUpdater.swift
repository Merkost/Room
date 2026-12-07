#if !ROOM_APP_STORE
import Foundation
import Observation
import Sparkle

/// Whether this build names somewhere to look and a key to check what it finds.
nonisolated enum RoomUpdateFeed {
    static func isConfigured(_ info: [String: Any]?) -> Bool {
        guard let feed = info?["SUFeedURL"] as? String, URL(string: feed)?.scheme == "https",
              let key = info?["SUPublicEDKey"] as? String else { return false }
        return !key.isEmpty
    }
}

/// Holds an update's relaunch until Room has finished moving or restoring files.
final class RoomUpdateGate {
    private let isBusy: () -> Bool
    private let pause: () async -> Void
    private(set) var waiting: Task<Void, Never>?

    init(isBusy: @escaping () -> Bool, pause: @escaping () async -> Void = { try? await Task.sleep(for: .seconds(1)) }) {
        self.isBusy = isBusy
        self.pause = pause
    }

    /// True when the relaunch is held; `install` then runs once Room is free.
    func hold(_ install: @escaping () -> Void) -> Bool {
        guard isBusy() else { return false }
        waiting?.cancel()
        waiting = Task {
            while isBusy() {
                await pause()
                if Task.isCancelled { return }
            }
            if !Task.isCancelled { install() }
        }
        return true
    }
}

/// Keeps the direct download current. The App Store updates its own edition.
@Observable
final class RoomUpdater: NSObject, SPUUpdaterDelegate {
    static let shared = RoomUpdater()

    private(set) var isAvailable = false
    private(set) var canCheck = false
    private(set) var checksAutomatically = false
    private(set) var installsAutomatically = false

    @ObservationIgnored private var controller: SPUStandardUpdaterController?
    @ObservationIgnored private var observations: [NSKeyValueObservation] = []
    @ObservationIgnored private var gate: RoomUpdateGate?

    /// Tests and `swift run` have no feed, so nothing starts there.
    func start(isBusy: @escaping () -> Bool, info: [String: Any]? = Bundle.main.infoDictionary) {
        guard controller == nil, RoomUpdateFeed.isConfigured(info) else { return }
        gate = RoomUpdateGate(isBusy: isBusy)
        let controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: self, userDriverDelegate: nil)
        self.controller = controller
        isAvailable = true
        let updater = controller.updater
        observations = [
            updater.observe(\.canCheckForUpdates, options: [.initial, .new]) { [weak self] _, change in
                let value = change.newValue ?? false
                Self.onMain { self?.canCheck = value }
            },
            updater.observe(\.automaticallyChecksForUpdates, options: [.initial, .new]) { [weak self] _, change in
                let value = change.newValue ?? false
                Self.onMain { self?.checksAutomatically = value }
            },
            updater.observe(\.automaticallyDownloadsUpdates, options: [.initial, .new]) { [weak self] _, change in
                let value = change.newValue ?? false
                Self.onMain { self?.installsAutomatically = value }
            },
        ]
    }

    /// Sparkle changes these on the main thread; a change from anywhere else waits its turn.
    private nonisolated static func onMain(_ apply: @escaping @MainActor @Sendable () -> Void) {
        if Thread.isMainThread { MainActor.assumeIsolated(apply) } else { Task { @MainActor in apply() } }
    }

    func check() { controller?.checkForUpdates(nil) }

    func setChecksAutomatically(_ on: Bool) { controller?.updater.automaticallyChecksForUpdates = on }

    func setInstallsAutomatically(_ on: Bool) { controller?.updater.automaticallyDownloadsUpdates = on }

    func updater(_ updater: SPUUpdater, shouldPostponeRelaunchForUpdate item: SUAppcastItem,
                 untilInvokingBlock installHandler: @escaping () -> Void) -> Bool {
        gate?.hold(installHandler) ?? false
    }
}
#endif
