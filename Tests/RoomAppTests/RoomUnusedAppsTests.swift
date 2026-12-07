import Foundation
import RoomCore
import Testing
@testable import RoomApp

@MainActor
struct RoomUnusedAppsTests {
    @Test func goToFindsTheAppsSheetOnlyInTheDirectEdition() {
        var bar = RoomCommandBar()
        bar.type("Apps you haven't opened")
        let results = bar.results(in: RoomCommandBar.items(values: .init(), availability: .init(foundUnusedApps: true)))
        #if ROOM_APP_STORE
        #expect(results.isEmpty)
        #else
        #expect(results.map(\.target) == [.action(.unusedApps)])
        #endif
    }

    #if !ROOM_APP_STORE
    @Test func showsLookingThenNothingFoundWithoutAZeroOrAnEntryLine() async {
        let model = RoomUnusedAppsModel(find: { [] })
        #expect(model.phase == .looking)
        #expect(model.summary(hide: .off) == nil)
        await model.refresh()
        #expect(model.phase == .empty)
        #expect(model.totalAllocatedBytes == nil)
        #expect(model.summary(hide: .off) == nil)
    }

    @Test func sortsAndTotalsOnlyTheAppsItLists() async {
        let small = app("Paper Mill", bytes: 2_000_000_000)
        let large = app("Northstar Studio", bytes: 10_000_000_000)
        let model = RoomUnusedAppsModel(find: { [small, large] })
        await model.refresh()
        #expect(model.phase == .results)
        #expect(model.apps.map(\.id) == [large.id, small.id])
        #expect(model.totalAllocatedBytes == 12_000_000_000)
        #expect(model.summary(hide: .off) == "2 apps not opened in six months · 12 GB")
        #expect(model.summary(hide: .init(isOn: true)) == RoomUnusedAppsModel.title)
    }

    @Test func aRowNeverUsesDateAddedAsItsLastOpenedDate() {
        let row = RoomUnusedAppRow(app: app("Paper Mill", bytes: 2_000_000_000))
        #expect(row.opened == "No record of it being opened")
        #expect(row.accessibilityLabel(hide: .off) == "Paper Mill, No record of it being opened, 2 GB")
    }

    @Test func hideMasksTheRowAndBlocksTheFinderAction() async {
        let item = app("Northstar Studio", bytes: 10_000_000_000, lastOpened: Date(timeIntervalSince1970: 1_774_000_000))
        let row = RoomUnusedAppRow(app: item)
        let hidden = RoomHideState(isOn: true)
        #expect(row.opened.contains("2026"))
        #expect(row.iconData(hide: .off) == Data([1]))
        #expect(row.iconData(hide: hidden) == nil)
        #expect(row.accessibilityLabel(hide: hidden) == RoomHideSpeech.value("", hide: hidden))
        #expect(row.revealLabel(hide: .off) == "Show Northstar Studio in Finder")
        #expect(row.revealLabel(hide: hidden) == "Show in Finder")
        #expect(!row.canReveal(hide: hidden))
        #expect(!row.canReveal(hide: .init(isOn: true, isPeeking: true)))
        var shown: [URL] = []
        let model = RoomUnusedAppsModel(find: { [item] }, reveal: { shown.append($0) })
        await model.refresh()
        model.showInFinder(item, hide: hidden)
        #expect(shown.isEmpty)
        model.showInFinder(item, hide: .off)
        #expect(shown == [item.url])
    }

    private func app(_ name: String, bytes: Int64, lastOpened: Date? = nil) -> UnusedApp {
        UnusedApp(url: URL(fileURLWithPath: "/Sample/Applications/\(name).app"),
                  bundleIdentifier: "com.example.sample", name: name, allocatedBytes: bytes,
                  lastOpened: lastOpened, dateAdded: .distantPast, iconData: Data([1]))
    }
    #endif
}
