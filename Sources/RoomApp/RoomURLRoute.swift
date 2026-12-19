import Foundation

/// What a `room://` link asks for. A link only opens a place or a sheet; it never scans, moves or changes anything,
/// so a script, Shortcut or launcher can send people to the right screen and nothing more.
nonisolated enum RoomURLRoute: Equatable, Sendable {
    case open(RoomDestination)
    /// Make Room, optionally sized so the disk ends with this much free space.
    case makeRoom(freeBytes: Int64?)

    static let scheme = "room"
    static let makeRoomName = "make-room"
    /// The most a link can ask for: 100 TB, in whole gigabytes.
    static let maxFreeGigabytes = 100_000

    private static let places: [String: RoomDestination] = [
        "overview": .overview, "clean-up": .clean, "memory": .memory,
        "disk-map": .disk, "developer": .developer, "history": .history
    ]

    /// Strict on purpose: another app can send any link, so anything unexpected is ignored.
    init?(url: URL) {
        guard url.scheme?.lowercased() == Self.scheme,
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.user == nil, parts.password == nil, parts.port == nil, parts.fragment == nil,
              parts.path.isEmpty || parts.path == "/",
              let name = parts.host?.lowercased() else { return nil }
        let query = parts.queryItems ?? []
        if name == Self.makeRoomName {
            guard query.count <= 1, query.allSatisfy({ $0.name == "free" }) else { return nil }
            guard let value = query.first?.value else {
                guard query.isEmpty else { return nil }
                self = .makeRoom(freeBytes: nil)
                return
            }
            guard !value.isEmpty, value.count <= 6, value.allSatisfy { $0.isASCIINumber },
                  let gigabytes = Int(value), (1...Self.maxFreeGigabytes).contains(gigabytes) else { return nil }
            self = .makeRoom(freeBytes: Int64(gigabytes) * 1_000_000_000)
        } else if let destination = Self.places[name], query.isEmpty {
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

private extension Character {
    nonisolated var isASCIINumber: Bool { ("0"..."9").contains(self) }
}
