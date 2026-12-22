#if !ROOM_APP_STORE
import AppKit
import Observation

/// Whether macOS lets Room into the folders it guards. There is no API for it: Room tries to open the folders of
/// Mail, Messages and a few other Apple apps, and reads nothing from them. Since macOS 27.3 a person may allow
/// some of those folders and not others, so each one is tried. The App Store edition's sandbox ignores this access.
@Observable @MainActor
final class RoomFullDiskAccess {
    nonisolated enum Status: Equatable, Sendable { case granted, partial, notGranted, unknown }

    /// What the person sees. macOS applies the switch when an app starts, so a trip to System Settings ends in a reopen.
    nonisolated enum Step: Equatable, Sendable { case off, some, reopen, on }

    /// What one look found: the status, and the protected places Room can't see by name.
    nonisolated struct Reading: Equatable, Sendable {
        var status: Status
        var locked: [String] = []
    }

    /// An Apple app whose data only Full Disk Access reaches. The first of its folders that exists decides.
    nonisolated struct Place: Equatable, Sendable {
        let name: String
        let paths: [String]
    }

    static let shared = RoomFullDiskAccess()

    private(set) var status: Status
    /// Protected places that are there and closed to Room, named for the person. Empty once access is on.
    private(set) var locked: [String]
    private(set) var visitedSettings = false
    @ObservationIgnored private let read: () -> Reading
    @ObservationIgnored private let open: (URL) -> Void

    init(read: @escaping () -> Reading = { RoomFullDiskAccess.reading() },
         open: @escaping (URL) -> Void = { NSWorkspace.shared.open($0) }) {
        self.read = read
        self.open = open
        let first = read()
        status = first.status
        locked = first.locked
    }

    var step: Step {
        switch status {
        case .granted: .on
        case _ where visitedSettings: .reopen
        case .partial: .some
        case .notGranted, .unknown: .off
        }
    }

    func refresh() {
        let now = read()
        if status != now.status { status = now.status }
        if locked != now.locked { locked = now.locked }
        if now.status == .granted { visitedSettings = false }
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

    nonisolated static var places: [Place] {
        typealias T = RoomOnboardingText
        return [
            Place(name: T.string("access.place.mail", "Mail"), paths: ["Library/Mail", "Library/Containers/com.apple.mail"]),
            Place(name: T.string("access.place.messages", "Messages"), paths: ["Library/Messages"]),
            Place(name: T.string("access.place.safari", "Safari"), paths: ["Library/Safari", "Library/Containers/com.apple.Safari"]),
            Place(name: T.string("access.place.notes", "Notes"), paths: ["Library/Group Containers/group.com.apple.notes"]),
            Place(name: T.string("access.place.contacts", "Contacts"), paths: ["Library/Application Support/AddressBook"]),
            Place(name: T.string("access.place.home", "Home"), paths: ["Library/HomeKit"]),
        ]
    }

    /// Opens each place's folder and closes it again. A refusal means closed; a place that is not there says nothing.
    /// Every place open is granted, some is partial, none is not granted, and no place at all is unknown.
    nonisolated static func reading(home: URL = FileManager.default.homeDirectoryForCurrentUser,
                                    places: [Place] = places) -> Reading {
        var opened = 0
        var locked: [String] = []
        for place in places {
            for path in place.paths {
                let descriptor = Darwin.open(home.appendingPathComponent(path).path, O_RDONLY | O_DIRECTORY | O_NONBLOCK | O_CLOEXEC)
                if descriptor >= 0 {
                    close(descriptor)
                    opened += 1
                    break
                }
                if errno == EPERM || errno == EACCES {
                    locked.append(place.name)
                    break
                }
            }
        }
        switch (opened, locked.isEmpty) {
        case (0, true): return Reading(status: .unknown)
        case (_, true): return Reading(status: .granted)
        case (0, false): return Reading(status: .notGranted, locked: locked)
        default: return Reading(status: .partial, locked: locked)
        }
    }
}

nonisolated enum RoomFullDiskAccessWords {
    static func detail(_ step: RoomFullDiskAccess.Step) -> String {
        switch step {
        case .off: T.string("access.full.off", "Optional. Turn it on once and macOS stops asking folder by folder.")
        case .reopen: T.string("access.full.reopen", "Turned Room on? It counts once Room reopens.")
        case .some: T.string("access.full.some", "On for some folders. Room leaves out the ones it can’t see.")
        case .on: T.string("access.full.on", "On. Mail, Messages and other protected folders are counted too.")
        }
    }

    static func button(_ step: RoomFullDiskAccess.Step) -> String {
        switch step {
        case .off: T.string("access.full.turnOn", "Turn On…")
        case .reopen: T.string("access.full.reopenButton", "Reopen Room")
        case .some, .on: T.string("access.full.manage", "Manage…")
        }
    }

    /// The protected places Room can't see, by app name. Nothing when there are none.
    static func cantSee(_ names: [String]) -> String? {
        guard !names.isEmpty else { return nil }
        return T.format("access.full.cantSee", "Room can’t see: %@.", ListFormatter.localizedString(byJoining: names))
    }

    static var hint: String { T.string("access.full.hint", "Opens System Settings. Turn on Room in the list.") }
    static var link: String { T.string("access.full.link", "Turn on Full Disk Access") }
    static var settings: String { T.string("access.full.settings", "System Settings…") }
    static var title: String { T.string("access.full.title", "Full Disk Access") }

    private typealias T = RoomOnboardingText
}
#endif
