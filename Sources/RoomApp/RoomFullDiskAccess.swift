#if !ROOM_APP_STORE
import AppKit

/// Whether macOS lets Room into the folders it guards. There is no API for it: Room tries to open one of the files
/// only Full Disk Access reaches, and reads nothing from it. The App Store edition's sandbox ignores that access.
nonisolated enum RoomFullDiskAccess {
    enum Status: Equatable, Sendable { case granted, notGranted, unknown }

    static func probes(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [URL] {
        ["Library/Application Support/com.apple.TCC/TCC.db", "Library/Safari/Bookmarks.plist", "Library/Safari/CloudTabs.db"]
            .map { home.appendingPathComponent($0) }
    }

    /// A refusal means not granted; a file that is not there says nothing either way.
    static func status(probes: [URL] = probes()) -> Status {
        var refused = false
        for url in probes {
            let descriptor = open(url.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
            if descriptor >= 0 {
                close(descriptor)
                return .granted
            }
            if errno == EPERM || errno == EACCES { refused = true }
        }
        return refused ? .notGranted : .unknown
    }

    /// The list in System Settings where the person turns Room on. macOS then offers to reopen Room.
    @MainActor static func openSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_AllFiles")
        else { return }
        NSWorkspace.shared.open(url)
    }
}
#endif
