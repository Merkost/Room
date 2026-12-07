import Testing
@testable import RoomApp

@Suite("Main menu policy") @MainActor
struct RoomMenuModelTests {
    typealias Menu = RoomMenuModel

    @Test(arguments: Menu.Destination.allCases)
    func contextualCommandsMatchScreen(_ destination: Menu.Destination) {
        let idle = Menu.make(.init(destination: destination, canRescan: true, window: .main))
        let refresh = idle.filter { $0.shortcut == .init("r") }
        #expect(refresh.map(\.id) == (destination.rescan.map { [$0] } ?? []))
        #expect(refresh.allSatisfy { $0.enabled })

        let running = Menu.make(.init(destination: destination, canRescan: true, isScanning: true, window: .main))
        #expect(running.filter { $0.shortcut == .init("r") }.allSatisfy { !$0.enabled })
        #expect(running.first { $0.id == .stop }?.enabled == (destination.canStop ? true : nil))
    }

    @Test func shortcutsAreUniqueAndMatchSidebar() {
        let items = Menu.make(.init(destination: .overview, canRescan: true, window: .main)).filter(\.visible)
        let keys = items.compactMap(\.shortcut)
        #expect(Set(keys).count == keys.count)
        #expect(!keys.contains(.init("r", [.shift, .command])))
        #expect(items.filter { $0.section == .go }.dropFirst(2).prefix(6).map(\.title) == RoomDock.items.map(\.title))
        #expect(items.filter { $0.section == .go }.dropFirst(2).prefix(6).map { $0.shortcut?.key } == RoomDock.items.map(\.shortcut))
    }

    @Test func commandYCanReachHistoryAfterAnUnavailablePreview() {
        let ordinary = Menu.make(.init(window: .main))
        #expect(ordinary.filter { $0.enabled && $0.shortcut == .init("y") }.map(\.id) == [.showHistory])

        for window in [Menu.Window.main, .modal] {
            let preview = Menu.make(.init(window: window, canQuickLook: true))
            #expect(preview.first { $0.id == .quickLook }?.enabled == true)
            #expect(preview.first { $0.id == .quickLook }?.shortcut == nil)
            #expect(preview.filter { $0.enabled && $0.shortcut == .init("y") }.map(\.id)
                    == (window == .main ? [.showHistory] : []))
        }
    }

    @Test func modalAndWorkingGuards() {
        let modal = Menu.make(.init(destination: .overview, canRescan: true, window: .modal))
        #expect(!modal.contains { $0.id == .refreshOverview })
        #expect(modal.first { $0.id == .overview }?.enabled == false)
        #expect(modal.first { $0.id == .pin }?.enabled == false)
        #expect(modal.first { $0.id == .settings }?.native == true)

        let working = Menu.make(.init(destination: .disk, canRescan: true, canEnclose: true, window: .main, isWorking: true))
        #expect(working.first { $0.id == .rescanDisk }?.enabled == false)
        #expect(working.first { $0.id == .enclosing }?.enabled == false)
        #expect(working.first { $0.id == .welcome }?.enabled == false)
        #expect(working.first { $0.id == .caches }?.enabled == true)
    }

    @Test func deferredAndEditionRules() {
        let direct = Menu.make(.init(edition: .direct))
        let store = Menu.make(.init(edition: .store))
        #expect(direct == store)
        let deferred = ["Show Inspector", "Customise Overview…"]
        #expect(direct.allSatisfy { !deferred.contains($0.title) })
        #expect(direct.first { $0.id == .monitor }?.enabled == true)
        #expect(Menu.make(.init(menuBarEnabled: false)).first { $0.id == .monitor }?.enabled == false)
    }

    @Test func pinnedRoomsRequireARouteAndInspectorReflectsItsState() {
        let empty = Menu.make(.init(destination: .overview, window: .main))
        #expect(!empty.contains { $0.id == .pinnedRooms })
        let modal = Menu.make(.init(window: .modal, hasPinnedRooms: true))
        #expect(modal.first { $0.id == .pinnedRooms }?.enabled == false)
        let settings = Menu.make(.init(window: .settings, hasPinnedRooms: true))
        #expect(settings.first { $0.id == .pinnedRooms }?.enabled == true)
        let busy = Menu.make(.init(window: .main, hasPinnedRooms: true, canOpenPinnedRooms: false))
        #expect(busy.first { $0.id == .pinnedRooms }?.enabled == false)
        let disk = Menu.make(.init(destination: .disk, canInspectDisk: true, diskInspectorVisible: true, window: .main))
        #expect(disk.first { $0.id == .showDiskInspector }?.title == "Hide Inspector")
    }
}
