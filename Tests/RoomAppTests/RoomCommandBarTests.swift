import Foundation
import Testing
@testable import RoomApp
import RoomCore

@MainActor
struct RoomCommandBarTests {
    private var items: [RoomCommandBar.Item] {
        var values = RoomPlaceValue.Input()
        values.freeBytes = 64_000_000_000
        return RoomCommandBar.items(values: values)
    }

    @Test func settingsIsStillFoundAndOpensTheWindow() {
        var bar = RoomCommandBar()
        bar.type("sett")
        let items = RoomCommandBar.items(values: .init())
        #expect(bar.results(in: items).map(\.target) == [.action(.settings)])
    }

    @Test func emptyQueryShowsTheSevenPlaces() {
        let results = RoomCommandBar().results(in: items)
        #expect(results.map(\.title) == ["Overview", "Disk Map", "Clean Up", "Developer", "Memory", "History", "Settings"])
        #expect(results.first?.value == .size("64 GB"), "values go through the formatter and Hide masks them in the view")
    }

    @Test func typingFiltersPlacesRoomsAndActions() {
        var bar = RoomCommandBar()
        bar.type("dev")
        let titles = bar.results(in: items).map(\.title)
        #expect(titles.first == "Developer")
        #expect(titles.count <= RoomCommandBar.maxResults)
        bar.type("make")
        #expect(bar.results(in: items).map(\.title) == ["Make room"])
        #expect(bar.results(in: items).first?.target == .action(.makeRoom))
        bar.type("HIDE")
        #expect(bar.results(in: items).map(\.target) == [.action(.hideSizes)], "case does not matter")
        bar.type("zzz")
        #expect(bar.results(in: items).isEmpty)
        #expect(bar.chosen(in: []) == nil)
    }

    @Test func typingAlsoFindsBigThingsBiggestFirst() {
        func node(_ path: String, _ gb: Int64, _ children: [RoomTreeNode] = []) -> RoomTreeNode {
            RoomTreeNode(name: path.split(separator: "/").last.map(String.init) ?? "", relativePath: path, allocatedBytes: gb * 1_000_000_000,
                         fileCount: 1, kindBytes: [:], isPartial: false, isDirectory: !children.isEmpty, children: children, other: nil)
        }
        let home = node("", 40, [node("Movies", 30, [node("Movies/Wedding.mov", 12), node("Movies/wedding raw", 18)])])
        var bar = RoomCommandBar()
        bar.type("wedding")
        let found = bar.results(in: items, home: home, root: URL(fileURLWithPath: "/Users/me"))
        #expect(found.map(\.target) == [.thing("Movies/wedding raw"), .thing("Movies/Wedding.mov")])
        #expect(found.last?.url?.path == "/Users/me/Movies/Wedding.mov" && found.last?.place == "Movies")
        #expect(bar.results(in: items).isEmpty, "no scan, or names hidden: no files")
        bar.type("m")
        #expect(!bar.results(in: items, home: home, root: URL(fileURLWithPath: "/")).contains { $0.url != nil }, "one letter says too little")
    }

    @Test func arrowsMoveTheHighlightWithinTheList() {
        var bar = RoomCommandBar()
        let results = bar.results(in: items)
        bar.move(-1, count: results.count)
        #expect(bar.highlight == 0)
        bar.move(1, count: results.count)
        bar.move(1, count: results.count)
        #expect(bar.chosen(in: results)?.target == .place(.clean))
        for _ in 0..<20 { bar.move(1, count: results.count) }
        #expect(bar.highlight == results.count - 1)
        bar.type("c")
        #expect(bar.highlight == 0, "typing resets the highlight")
    }

    @Test func goToHasCommandK() {
        let items = RoomMenuModel.make(.init(destination: .overview, window: .main))
        #expect(items.first { $0.id == .goTo }?.shortcut == .init("k"))
    }
}
