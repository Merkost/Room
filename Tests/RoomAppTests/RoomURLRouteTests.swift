import AppKit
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

    @Test func linkBeforeWindowAppearanceIsDeliveredOnceAndNeverBecomesAFolder() throws {
        let delegate = RoomApplicationDelegate()
        let app = NSApplication.shared
        let link = try #require(URL(string: "room://make-room?free=25"))
        delegate.application(app, open: [link])
        delegate.application(app, open: [])
        var received = [RoomURLRoute]()
        var windows = 0
        for _ in 0..<2 {
            delegate.configureOpenEvents(showWindow: { windows += 1 }, openLink: { received.append($0) })
        }
        #expect(received == [.makeRoom(freeBytes: 25_000_000_000)])
        #expect(delegate.folderDelivery.pending == nil)
        let place = try #require(URL(string: "room://developer"))
        delegate.application(app, open: [place])
        delegate.application(app, open: [])
        #expect(received == [.makeRoom(freeBytes: 25_000_000_000), .open(.developer)])
        #expect(windows == 1)
        #expect(delegate.folderDelivery.pending == nil)
    }

    @Test func finderBatchStaysTogetherAndInvalidLinksCannotReplaceIt() throws {
        let delegate = RoomApplicationDelegate()
        let app = NSApplication.shared
        let folders = [URL(filePath: "/one"), URL(filePath: "/two")]
        let link = try #require(URL(string: "room://clean-up"))
        let unknown = try #require(URL(string: "room://not-a-place"))
        var windows = 0
        delegate.configureOpenEvents(showWindow: { windows += 1 }, openLink: { _ in Issue.record("Unexpected navigation") })
        delegate.application(app, open: folders)
        for event in [[], [unknown], [link, link], [link, folders[0]]] {
            delegate.application(app, open: event)
        }
        #expect(windows == 1)
        #expect(delegate.folderDelivery.take() == folders)
        #expect(delegate.folderDelivery.take() == nil)
    }

    @Test func anythingUnexpectedIsIgnored() {
        for text in [
            "https://overview", "room:overview", "room://", "room://unknown", "room://overview/extra", "room://overview?x=1",
            "room://overview:", "room://overview?", "room://overview%2F", "room://%6Fverview",
            "room://make-room?free=%32", "room://make-room?free=2&", "room://make-room?%66ree=3",
            "room://overview#top", "room://user@overview", "room://overview:80",
            "room://make-room?free=0", "room://make-room?free=100001", "room://make-room?free=-5", "room://make-room?free=1e3",
            "room://make-room?free=", "room://make-room?free=2.5", "room://make-room?free=1234567",
            "room://make-room?free=5&free=6", "room://make-room?size=5", "room://make-room?free=%EF%BC%95"
        ] {
            #expect(route(text) == nil, "\(text) should be ignored")
        }
    }
}
