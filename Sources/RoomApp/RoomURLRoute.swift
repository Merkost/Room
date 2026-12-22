import Foundation

/// What a `room://` link asks for. A link only opens a place or fills in an amount; it never scans, ticks or moves
/// anything, so a script, Shortcut or launcher can send people to the right screen and nothing more.
nonisolated enum RoomURLRoute: Equatable, Sendable {
    case open(RoomDestination)
    /// Clean Up, optionally with the free space the disk should end up with.
    case makeRoom(freeBytes: Int64?)

    static let scheme = "room"
    static let makeRoomName = "make-room"
    /// The most a link can ask for: 100 TB, in whole gigabytes.
    static let maxFreeGigabytes = RoomGoalRulerBridge.maximumAmountGB

    private static let places: [String: RoomDestination] = [
        "overview": .overview, "clean-up": .clean, "memory": .memory,
        "disk-map": .disk, "developer": .developer, "history": .history
    ]

    /// Strict on purpose: another app can send any link, so anything unexpected is ignored.
    init?(url: URL) {
        // Match the original spelling so an empty port, escaped path or repeated parameter can't
        // disappear during URL decoding. Place names are ASCII, the parameter is decimal GB.
        let raw = url.absoluteString
        guard raw.utf8.count <= 64,
              let parts = raw.wholeMatch(of: #/(?i:room)://([A-Za-z-]+)/?(?:\?free=([0-9]{1,6}))?/#) else { return nil }
        let name = parts.1.lowercased()
        if name == Self.makeRoomName {
            guard let value = parts.2 else {
                self = .makeRoom(freeBytes: nil)
                return
            }
            guard let gb = Int(value), (1...Self.maxFreeGigabytes).contains(gb) else { return nil }
            self = .makeRoom(freeBytes: Int64(gb) * RoomGoalRulerBridge.bytesPerGB)
        } else if let destination = Self.places[name], parts.2 == nil {
            self = .open(destination)
        } else {
            return nil
        }
    }

    /// The link that opens a place, for documentation and tests.
    static func link(for destination: RoomDestination) -> URL? {
        guard let name = places.first(where: { $0.value == destination })?.key else { return nil }
        return URL(string: "\(scheme)://\(name)")
    }
}
