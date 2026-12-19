import Foundation
import Testing
@testable import RoomApp

@Suite("room:// links") @MainActor
struct RoomURLRouteTests {
    private func route(_ text: String) -> RoomURLRoute? { URL(string: text).flatMap(RoomURLRoute.init(url:)) }

    @Test func everyPlaceOpens() {
        let expected: [(String, RoomDestination)] = [
            ("overview", .overview), ("clean-up", .clean), ("memory", .memory),
            ("disk-map", .disk), ("developer", .developer), ("history", .history)
        ]
        for (name, destination) in expected {
            #expect(route("room://\(name)") == .open(destination))
            #expect(route("ROOM://\(name.uppercased())/") == .open(destination))
            #expect(RoomURLRoute.link(for: destination)?.absoluteString == "room://\(name)")
        }
    }

    @Test func makeRoomOpensWithOrWithoutASize() {
        #expect(route("room://make-room") == .makeRoom(freeBytes: nil))
        #expect(route("room://make-room?free=20") == .makeRoom(freeBytes: 20_000_000_000))
        #expect(route("room://make-room?free=100000") == .makeRoom(freeBytes: 100_000_000_000_000))
    }

    @Test func anythingUnexpectedIsIgnored() {
        for text in [
            "https://overview", "room:overview", "room://", "room://unknown", "room://overview/extra", "room://overview?x=1",
            "room://overview#top", "room://user@overview", "room://overview:80",
            "room://make-room?free=0", "room://make-room?free=100001", "room://make-room?free=-5", "room://make-room?free=1e3",
            "room://make-room?free=", "room://make-room?free=2.5", "room://make-room?free=1234567",
            "room://make-room?free=5&free=6", "room://make-room?size=5", "room://make-room?free=%EF%BC%95"
        ] {
            #expect(route(text) == nil, "\(text) should be ignored")
        }
    }
}
