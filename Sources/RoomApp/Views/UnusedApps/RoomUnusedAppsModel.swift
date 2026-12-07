#if !ROOM_APP_STORE
import AppKit
import Observation
import RoomCore

@Observable
final class RoomUnusedAppsModel {
    nonisolated static let title = "Apps you haven't opened"
    enum Phase: Equatable { case looking, empty, results }

    #if DEBUG
    static var debugInjected: RoomUnusedAppsModel?
    static var debugShowsSheet = false
    #endif

    private(set) var apps: [UnusedApp] = []
    private(set) var phase: Phase = .looking
    @ObservationIgnored private var completed: Date?
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private let find: @Sendable () async -> [UnusedApp]
    @ObservationIgnored private let reveal: (URL) -> Void

    init(find: @escaping @Sendable () async -> [UnusedApp] = { await InstalledAppFinder().find() },
         reveal: @escaping (URL) -> Void = { NSWorkspace.shared.activateFileViewerSelecting([$0]) }) {
        self.find = find
        self.reveal = reveal
    }

    var totalAllocatedBytes: Int64? {
        guard phase == .results else { return nil }
        return apps.reduce(0) { $0 + $1.allocatedBytes }
    }

    func summary(hide: RoomHideState) -> String? {
        guard let bytes = totalAllocatedBytes else { return nil }
        if hide.masksNow { return Self.title }
        let count = apps.count == 1 ? "1 app" : "\(apps.count) apps"
        return "\(count) not opened in six months · \(RoomFormat.gb(bytes))"
    }

    func refresh(for request: Date = .distantPast) async {
        guard request != completed, !Task.isCancelled else { return }
        let lookup = UUID()
        generation = lookup
        completed = nil
        phase = .looking
        apps = []
        let found = await find()
        guard !Task.isCancelled, generation == lookup else { return }
        apps = found.sorted { $0.allocatedBytes == $1.allocatedBytes ? $0.id < $1.id : $0.allocatedBytes > $1.allocatedBytes }
        phase = apps.isEmpty ? .empty : .results
        completed = request
    }

    func showInFinder(_ app: UnusedApp, hide: RoomHideState) {
        guard RoomUnusedAppRow(app: app).canReveal(hide: hide), apps.contains(where: { $0.id == app.id }) else { return }
        reveal(app.url)
    }
}

struct RoomUnusedAppRow {
    let app: UnusedApp

    var opened: String {
        guard let date = app.lastOpened else { return "No record of it being opened" }
        return "Last opened \(date.formatted(.dateTime.month(.wide).year()))"
    }

    var size: String { RoomFormat.gb(app.allocatedBytes) }

    func iconData(hide: RoomHideState) -> Data? { hide.masksNow ? nil : app.iconData }
    func canReveal(hide: RoomHideState) -> Bool { !hide.isOn }
    func revealLabel(hide: RoomHideState) -> String {
        canReveal(hide: hide) ? "Show \(app.name) in Finder" : "Show in Finder"
    }

    func accessibilityLabel(hide: RoomHideState) -> String {
        RoomHideSpeech.value("\(app.name), \(opened), \(size)", hide: hide)
    }
}
#endif
