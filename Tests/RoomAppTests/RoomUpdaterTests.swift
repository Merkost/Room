import Foundation
import Testing
@testable import RoomApp

@Suite("Updates") @MainActor
struct RoomUpdaterTests {
    typealias Menu = RoomMenuModel

    private func plist(_ name: String) throws -> [String: Any] {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let data = try Data(contentsOf: root.appendingPathComponent("Resources/\(name)"))
        return try #require(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
    }

    @Test func theStoreEditionNamesNoUpdateFeed() throws {
        let keys = try plist("Info-Store.plist").keys.filter { $0.hasPrefix("SU") }
        #expect(keys.isEmpty)
    }

    @Test func theStoreMenuNeverOffersAnUpdateCheck() {
        let store = Menu.make(.init(edition: .store, updatesAvailable: true, canCheckForUpdates: true))
        #expect(!store.contains { $0.id == .checkForUpdates })
    }

    @Test func theMenuOffersACheckRightAfterAbout() throws {
        let direct = Menu.make(.init(edition: .direct, window: .main, updatesAvailable: true, canCheckForUpdates: true))
        let room = direct.filter { $0.section == .room }.map(\.id)
        #expect(Array(room.prefix(2)) == [.about, .checkForUpdates])
        let item = try #require(direct.first { $0.id == .checkForUpdates })
        #expect(item.enabled && item.visible && !item.native)
        #expect(item.title == "Check for Updates…")
    }

    @Test func theMenuHoldsBackWhileACheckCannotStart() {
        let busy = Menu.make(.init(edition: .direct, window: .main, updatesAvailable: true, canCheckForUpdates: false))
        #expect(busy.first { $0.id == .checkForUpdates }?.enabled == false)
        let modal = Menu.make(.init(edition: .direct, window: .modal, updatesAvailable: true, canCheckForUpdates: true))
        #expect(modal.first { $0.id == .checkForUpdates }?.enabled == false)
        let unpackaged = Menu.make(.init(edition: .direct, window: .main))
        #expect(!unpackaged.contains { $0.id == .checkForUpdates })
    }

    #if !ROOM_APP_STORE
    @Test func theDirectEditionNamesASignedFeed() throws {
        let info = try plist("Info.plist")
        #expect(info["SUFeedURL"] as? String == "https://github.com/Merkost/Room/releases/latest/download/appcast.xml")
        let key = try #require(info["SUPublicEDKey"] as? String)
        #expect(Data(base64Encoded: key)?.count == 32)
        #expect(info["SURequireSignedFeed"] as? Bool == true)
        #expect(info["SUVerifyUpdateBeforeExtraction"] as? Bool == true)
        // Sparkle asks the person before it looks on its own.
        #expect(info["SUEnableAutomaticChecks"] == nil)
        #expect(info["SUEnableSystemProfiling"] == nil)
        #expect(RoomUpdateFeed.isConfigured(info))
    }

    @Test func anAppWithoutAFeedOrKeyNeverStartsUpdating() {
        let feed = "https://example.com/appcast.xml"
        #expect(!RoomUpdateFeed.isConfigured(nil))
        #expect(!RoomUpdateFeed.isConfigured(["SUFeedURL": feed]))
        #expect(!RoomUpdateFeed.isConfigured(["SUPublicEDKey": "key"]))
        #expect(!RoomUpdateFeed.isConfigured(["SUFeedURL": "http://example.com/appcast.xml", "SUPublicEDKey": "key"]))
        #expect(!RoomUpdateFeed.isConfigured(["SUFeedURL": feed, "SUPublicEDKey": ""]))
        #expect(RoomUpdateFeed.isConfigured(["SUFeedURL": feed, "SUPublicEDKey": "key"]))
    }

    /// Sparkle finds its callbacks by name, so a slip here would compile and then never run.
    @Test func sparkleCanAskRoomToWaitBeforeRelaunching() {
        let callback = NSSelectorFromString("updater:shouldPostponeRelaunchForUpdate:untilInvokingBlock:")
        #expect(RoomUpdater.shared.responds(to: callback))
        #expect(!RoomUpdater.shared.isAvailable)
    }

    @Test func anIdleRoomRelaunchesAtOnce() {
        var installs = 0
        let gate = RoomUpdateGate(isBusy: { false })
        #expect(!gate.hold { installs += 1 })
        // Sparkle carries on by itself when nothing is held, so the gate must not also run it.
        #expect(installs == 0)
    }

    @Test func aMoveInProgressHoldsTheRelaunchUntilItEnds() async {
        var busy = true
        var installs = 0
        let gate = RoomUpdateGate(isBusy: { busy }, pause: { await Task.yield() })
        #expect(gate.hold { installs += 1 })
        for _ in 0..<20 { await Task.yield() }
        #expect(installs == 0)
        busy = false
        await gate.waiting?.value
        #expect(installs == 1)
    }

    @Test func aSecondRequestReplacesTheFirst() async {
        var busy = true
        var installed: [String] = []
        let gate = RoomUpdateGate(isBusy: { busy }, pause: { await Task.yield() })
        #expect(gate.hold { installed.append("first") })
        let first = gate.waiting
        #expect(gate.hold { installed.append("second") })
        busy = false
        await first?.value
        await gate.waiting?.value
        #expect(installed == ["second"])
    }
    #endif
}
