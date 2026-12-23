import Foundation
import Testing
@testable import RoomApp
import RoomCore

@MainActor
struct RoomCommandBarTests {
    private var items: [RoomCommandBar.Item] {
        var values = RoomPlaceValue.Input()
        values.freeBytes = 64_000_000_000
        return RoomCommandBar.items(values: values, availability: .init(hasCapacity: true))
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
        bar.type("HIDE")
        #expect(bar.results(in: items).map(\.target) == [.action(.hideSizes)], "case does not matter")
        bar.type("zzz")
        #expect(bar.results(in: items).isEmpty)
        #expect(bar.chosen(in: []) == nil)
    }

    @Test func makeRoomInGoToFindsCleanUp() {
        var bar = RoomCommandBar()
        for words in ["make room", "Make Room", "make", "room"] {
            bar.type(words)
            #expect(bar.results(in: items).map(\.target) == [.place(.clean)], "\(words)")
            #expect(bar.results(in: items).map(\.title) == ["Clean Up"], "it shows the place's own name")
        }
        bar.type("m")
        let titles = bar.results(in: items).map(\.title)
        #expect(titles.first == "Disk Map" && titles.last == "Clean Up", "a title comes before a word that isn't shown")
        bar.type("clean")
        #expect(bar.results(in: items).map(\.title) == ["Clean Up"], "once, however it was found")
        bar.type("make rooms")
        #expect(bar.results(in: items).isEmpty)
    }

    #if !ROOM_APP_STORE
    @Test func sortThroughInGoToFindsOneByOne() {
        var bar = RoomCommandBar()
        for words in ["one by one", "One by One", "sort through", "Sort", "through"] {
            bar.type(words)
            let found = bar.results(in: items)
            #expect(found.map(\.target) == [.action(.oneByOne)], "\(words)")
            #expect(found.map(\.title) == ["One by one"], "it shows its own name")
            #expect(found.map(\.value) == [.words("Clean Up")])
        }
    }
    #endif

    @Test func goToUsesTheNamesOfTheScreenActions() {
        var bar = RoomCommandBar()
        bar.type("share a picture")
        #expect(bar.results(in: items).map(\.title) == ["Share a picture"])
        bar.type("choose a folder to scan")
        #expect(bar.results(in: items).map(\.title) == ["Choose a folder to scan…"])
        bar.type("exact copies")
        #expect(bar.results(in: items).map(\.title) == ["Exact copies…"])
    }

    @Test func goToOffersExactCopies() {
        var bar = RoomCommandBar()
        bar.type("copies")
        func found(_ availability: RoomCommandBar.Availability) -> [RoomCommandBar.Target] {
            bar.results(in: RoomCommandBar.items(values: .init(), availability: availability)).map(\.target)
        }

        let item = bar.results(in: RoomCommandBar.items(values: .init())).first
        #expect(item?.title == "Exact copies…")
        #expect(item?.glyph == .layers)
        #expect(item?.value == .words("Clean Up"))
        #expect(found(.init()) == [.action(.exactCopies)])
        #expect(found(.init(canOpenFlows: false)).isEmpty)
        #expect(found(.init(overviewScanVisible: true)).isEmpty)
        #expect(found(.init(cleanUpScanning: true)).isEmpty)
        #expect(found(.init(isMoving: true)).isEmpty)
        #expect(found(.init(hide: .init(isOn: true))).isEmpty)
        #expect(found(.init(hide: .init(isOn: true, isPeeking: true))).isEmpty, "Hide on, even while peeking")
    }

    @Test func goToOffersOnlyTheActionsAvailableOnScreen() {
        func titles(_ availability: RoomCommandBar.Availability) -> Set<String> {
            Set(RoomCommandBar.items(values: .init(), availability: availability).map(\.title))
        }

        var state = RoomCommandBar.Availability(canChooseFolder: false)
        #expect(!titles(state).contains("Share a picture"))
        #expect(!titles(state).contains("Choose a folder to scan…"))
        #expect(!titles(state).contains("Apps you haven't opened"))

        state.canChooseFolder = true
        state.hasCapacity = true
        state.foundUnusedApps = true
        #expect(titles(state).isSuperset(of: ["Share a picture", "Choose a folder to scan…"]))
        #if ROOM_APP_STORE
        #expect(titles(state).isDisjoint(with: ["One by one", "Apps you haven't opened"]))
        #else
        #expect(titles(state).isSuperset(of: ["One by one", "Apps you haven't opened"]))
        #endif

        state.hide = .init(isOn: true, isPeeking: true)
        #expect(!titles(state).contains("Share a picture"), "peeking does not expose the share action")
        state.hide = .off
        state.isMoving = true
        #expect(!titles(state).contains("One by one"))
        state.isMoving = false
        state.overviewScanVisible = true
        #expect(titles(state).isDisjoint(with: ["One by one", "Share a picture"]))
        state.overviewScanVisible = false
        state.cleanUpScanning = true
        #expect(titles(state).isDisjoint(with: ["One by one", "Apps you haven't opened"]))
        #expect(titles(state).contains("Share a picture"), "an individual Clean Up scan leaves Overview available")

        state.canOpenFlows = false
        #expect(titles(state).isDisjoint(with: ["One by one", "Share a picture",
                                               "Choose a folder to scan…", "Apps you haven't opened"]))
    }

    @Test func goToFindsNamesInTheRightFolderAndKeepsPackagesWhole() {
        func entry(_ path: String, _ size: Int64, _ children: [RoomTreeNode] = []) -> RoomTreeNode {
            RoomTreeNode(name: path.split(separator: "/").last.map(String.init) ?? "Home",
                relativePath: path, allocatedBytes: size, fileCount: 1, kindBytes: [:],
                isPartial: false, isDirectory: !children.isEmpty, children: children, other: nil)
        }
        let home = entry("", 80, [
            entry("Photos.photoslibrary", 40, [entry("Photos.photoslibrary/Atlas.mov", 40)]),
            entry("Archives", 30, [entry("Archives/Final.mov", 30)]),
            entry("Café", 10, [entry("Café/Final.mov", 10)])
        ])
        let root = URL(fileURLWithPath: "/Users/me", isDirectory: true)
        var bar = RoomCommandBar()
        func matches(_ query: String) -> [String] {
            bar.type(query)
            return bar.results(in: items, home: home, root: root).compactMap { $0.url?.path }
        }
        #expect(matches("final café") == ["/Users/me/Café/Final.mov"])
        #expect(matches("~/cafe/final.mov") == ["/Users/me/Café/Final.mov"])
        #expect(matches("Atlas.mov").isEmpty)
        #expect(matches("final.mov") == ["/Users/me/Archives/Final.mov", "/Users/me/Café/Final.mov"])
        #expect(matches("photoslibrary") == ["/Users/me/Photos.photoslibrary"])
        #expect(matches("archives") == ["/Users/me/Archives"])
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
        #expect(bar.results(in: items).isEmpty, "no scan: no files")
        let root = URL(fileURLWithPath: "/Users/me")
        #expect(bar.results(in: items, home: home, root: root, hide: .init(isOn: true)).isEmpty, "names hidden: no files")
        #expect(bar.results(in: items, home: home, root: root, hide: .init(isOn: true, isPeeking: true)).map(\.target)
                == [.thing("Movies/wedding raw"), .thing("Movies/Wedding.mov")], "held to peek: names are shown")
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
