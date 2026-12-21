#if !ROOM_APP_STORE
import AppKit
import Observation

/// Whether macOS lets Room into the folders it guards. There is no API for it: Room tries to open one of the files
/// only Full Disk Access reaches, and reads nothing from it. The App Store edition's sandbox ignores that access.
@Observable @MainActor
final class RoomFullDiskAccess {
    nonisolated enum Status: Equatable, Sendable { case granted, notGranted, unknown }

    /// What the person sees. macOS applies the switch when an app starts, so a trip to System Settings ends in a reopen.
    nonisolated enum Step: Equatable, Sendable { case off, reopen, on }

    static let shared = RoomFullDiskAccess()

    private(set) var status: Status
    private(set) var visitedSettings = false
    @ObservationIgnored private let read: () -> Status
    @ObservationIgnored private let open: (URL) -> Void

    init(read: @escaping () -> Status = { RoomFullDiskAccess.status() },
         open: @escaping (URL) -> Void = { NSWorkspace.shared.open($0) }) {
        self.read = read
        self.open = open
        status = read()
    }

    var step: Step { status == .granted ? .on : visitedSettings ? .reopen : .off }

    func refresh() {
        let now = read()
        if status != now { status = now }
        if now == .granted { visitedSettings = false }
    }

    /// The list in System Settings where the person turns Room on or off.
    func openSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_AllFiles")
        else { return }
        visitedSettings = true
        open(url)
    }

    /// Opens Room again once this one has quit. If quitting is held up, nothing opens later by surprise.
    func reopen() {
        let waiter = Process()
        waiter.executableURL = URL(fileURLWithPath: "/bin/sh")
        waiter.arguments = ["-c", "for i in $(seq 50); do kill -0 \"$0\" 2>/dev/null || exec /usr/bin/open \"$1\"; sleep 0.2; done",
                            String(ProcessInfo.processInfo.processIdentifier), Bundle.main.bundlePath]
        guard (try? waiter.run()) != nil else { return }
        RoomApplicationDelegate.requestQuit()
    }

    // MARK: Reading the status

    nonisolated static func probes(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [URL] {
        ["Library/Application Support/com.apple.TCC/TCC.db", "Library/Safari/Bookmarks.plist", "Library/Safari/CloudTabs.db"]
            .map { home.appendingPathComponent($0) }
    }

    /// A refusal means not granted; a file that is not there says nothing either way.
    nonisolated static func status(probes: [URL] = probes()) -> Status {
        var refused = false
        for url in probes {
            let descriptor = Darwin.open(url.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
            if descriptor >= 0 {
                close(descriptor)
                return .granted
            }
            if errno == EPERM || errno == EACCES { refused = true }
        }
        return refused ? .notGranted : .unknown
    }
}

nonisolated enum RoomFullDiskAccessWords {
    static func detail(_ step: RoomFullDiskAccess.Step) -> String {
        switch step {
        case .off: T.string("access.full.off", "Optional. Turn it on once and macOS stops asking folder by folder.")
        case .reopen: T.string("access.full.reopen", "Turned Room on? It counts once Room reopens.")
        case .on: T.string("access.full.on", "On. Mail, Messages and other protected folders are counted too.")
        }
    }

    static func button(_ step: RoomFullDiskAccess.Step) -> String {
        switch step {
        case .off: T.string("access.full.turnOn", "Turn On…")
        case .reopen: T.string("access.full.reopenButton", "Reopen Room")
        case .on: T.string("access.full.manage", "Manage…")
        }
    }

    static var hint: String { T.string("access.full.hint", "Opens System Settings. Turn on Room in the list.") }
    static var link: String { T.string("access.full.link", "Turn on Full Disk Access") }
    static var settings: String { T.string("access.full.settings", "System Settings…") }
    static var title: String { T.string("access.full.title", "Full Disk Access") }

    private typealias T = RoomOnboardingText
}
#endif
