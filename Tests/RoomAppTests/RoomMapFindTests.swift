import Foundation
import RoomCore
import Testing
@testable import RoomApp

/// A test holds a search between finishing and replying, then lets it go.
private actor Gate {
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private var credits = 0

    func wait() async {
        if credits > 0 {
            credits -= 1
            return
        }
        await withCheckedContinuation { waiting.append($0) }
    }

    func open() {
        if waiting.isEmpty { credits += 1 } else { waiting.removeFirst().resume() }
    }
}

@MainActor
struct RoomMapFindTests {
    private let home = URL(fileURLWithPath: "/Users/Alex", isDirectory: true)

    private func model() -> RoomDiskMapModel {
        func item(_ path: String, _ children: [RoomTreeNode] = []) -> RoomTreeNode {
            let bytes = Int64(max(children.count, 1)) * 1_000_000_000
            return RoomTreeNode(name: path.split(separator: "/").last.map(String.init) ?? "Home",
                                relativePath: path, allocatedBytes: bytes, fileCount: 1, kindBytes: [:],
                                isPartial: false, isDirectory: !children.isEmpty, children: children, other: nil)
        }
        let tree = item("", [
            item("Photos", [item("Photos/River.mov"), item("Photos/Snow.mov")]),
            item("Studio", [item("Studio/Alps.mov")]),
            item("Film.app", [item("Film.app/Contents", [item("Film.app/Contents/Preview.mov")])])
        ])
        let model = RoomDiskMapModel()
        model.install(.init(rootID: "home", displayPath: "~", scannedAt: Date(), cancelled: false,
                            volumeUUID: nil, issueCount: 0, tree: tree), url: home)
        return model
    }

    private func update(_ find: RoomMapFindState, on model: RoomDiskMapModel) async throws {
        let level = try #require(model.current?.tree.descendant(at: find.scope))
        await find.update(find.request(tiles: level.children.map(\.relativePath)), level: level)
    }

    @Test func returnFromAFileRestoresTheOriginalFolderAndRoomWithoutChangingTicks() async throws {
        let map = model()
        map.ticks.toggle(.init(path: "Photos/River.mov", name: "River.mov", bytes: 1_000_000_000, protection: nil))
        #expect(map.go(to: "Studio"))
        map.select("Studio/Alps.mov")
        let find = RoomMapFindState(model: map, home: home, excluded: [])
        find.query = .init(text: ".mov", content: .files, minimum: .oneGB)
        try await update(find, on: map)
        #expect(find.chosen?.id == "Studio/Alps.mov")
        find.search(in: "")
        #expect(find.chosen == nil)
        try await update(find, on: map)
        #expect(find.results?.items.count == 3)
        #expect(map.levelPath == "Studio" && map.selectedPath == "Studio/Alps.mov")
        find.move(-1)
        #expect(find.chosen?.id == "Photos/River.mov")
        find.move(10)
        #expect(find.chosen?.id == "Studio/Alps.mov")
        find.move(-1)
        let snow = try #require(find.chosen)
        #expect(find.visit(snow, in: map, excluded: []))
        #expect(find.visiting && map.levelPath == "Photos" && map.selectedPath == "Photos/Snow.mov")
        #expect(!find.visit(snow, in: map, excluded: []))
        #expect(find.resume(in: map, excluded: []))
        #expect(map.levelPath == "Studio" && map.selectedPath == "Studio/Alps.mov")
        #expect(!find.visiting && find.chosen == snow && find.scope.isEmpty)
        #expect(find.query == .init(text: ".mov", content: .files, minimum: .oneGB))
        #expect(map.ticks.ticked == ["Photos/River.mov"])
    }

    @Test func tileFocusAndFolderNavigationStaySeparateFromMapSelection() async throws {
        let map = model()
        let find = RoomMapFindState(model: map, home: home, excluded: [])
        find.pickTile("Studio")
        try await update(find, on: map)
        #expect(find.results?.items.count == 2)
        #expect(map.levelPath.isEmpty && map.selectedPath == nil && map.ticks.isEmpty)
        find.query.content = .folders
        try await update(find, on: map)
        let studio = try #require(find.chosen)
        #expect(find.visit(studio, in: map, excluded: []))
        #expect(map.levelPath == "Studio" && map.selectedPath == nil)
        #expect(find.resume(in: map, excluded: []))
        #expect(map.levelPath.isEmpty && find.query.tile == "Studio")
        find.pickTile("Studio")
        #expect(find.query.tile == nil)
        find.query.text = "Film"
        find.clearFilters()
        #expect(find.query == .init(text: "Film"))
        try await update(find, on: map)
        let app = try #require(find.chosen)
        #expect(find.results?.items.count == 1)
        #expect(find.visit(app, in: map, excluded: []))
        #expect(map.levelPath.isEmpty && map.selectedPath == "Film.app")
        map.select("Photos")
        #expect(!find.resume(in: map, excluded: []))
        #expect(map.selectedPath == "Photos")
    }

    @Test func oldQueriesMapsAndMovesCannotActivateStaleRows() async throws {
        let map = model()
        let original = try #require(map.current)
        let find = RoomMapFindState(model: map, home: home, excluded: [])
        find.query.text = "Alps"
        let old = find.request(tiles: [])
        find.query.text = ""
        try await update(find, on: map)
        let first = try #require(find.chosen)
        let everything = find.shown?.items
        #expect(!find.accepts(first, in: map, excluded: ["Photos"]))
        find.query.text = "Snow"
        await find.update(old, level: original.tree)
        #expect(find.shown?.items == everything && find.chosen == nil)
        #expect(!find.visit(first, in: map, excluded: []))
        try await update(find, on: map)
        let snow = try #require(find.chosen)
        map.install(original, url: home)
        #expect(!find.visit(snow, in: map, excluded: []))
        let replacement = RoomMapFindState(model: map, home: home, excluded: [])
        map.removeCurrent()
        #expect(!replacement.isCurrent(map, excluded: []))
    }

    @Test func aClosedSearchRejectsLateRepliesEvenWhenTheQueryWasEmpty() async throws {
        let map = model()
        let find = RoomMapFindState(model: map, home: home, excluded: [])
        let request = find.request(tiles: [])
        let level = try #require(map.level)
        try await update(find, on: map)
        find.move(1)
        find.clear()
        await find.update(request, level: level)
        #expect(find.results == nil && find.chosen == nil)
        #expect(find.cursor == nil && find.query.text.isEmpty && find.scope.isEmpty)
        #expect(!find.isCurrent(map, excluded: []))
    }

    @Test func typingKeepsTheLastRowsOnScreenButNothingCanActOnThem() async throws {
        let map = model()
        let find = RoomMapFindState(model: map, home: home, excluded: [])
        find.query.text = "snow"
        try await update(find, on: map)
        let snow = try #require(find.chosen)
        find.query.text = "river"
        #expect(find.shown?.items == [snow])
        #expect(find.results == nil && find.chosen == nil && find.cursor == nil)
        #expect(!find.move(1))
        #expect(!find.accepts(snow, in: map, excluded: []))
        #expect(!find.visit(snow, in: map, excluded: []))
        #expect(map.levelPath.isEmpty && map.selectedPath == nil)
        try await update(find, on: map)
        #expect(find.results?.items.map(\.id) == ["Photos/River.mov"])
        find.query.text = "snow"
        #expect(find.results == nil && find.shown?.items.map(\.id) == ["Photos/River.mov"])
        try await update(find, on: map)
        #expect(find.results?.items == [snow])
        find.search(in: "Studio")
        #expect(find.shown == nil && find.results == nil)
    }

    @Test func aSearchStillRunningWhenTheWordsChangeOrFindClosesNeverDeliversAReply() async throws {
        let started = Gate()
        let release = Gate()
        let worker = RoomMapSearch.Worker {
            await started.open()
            await release.wait()
        }
        let map = model()
        let find = RoomMapFindState(model: map, home: home, excluded: [], worker: worker)
        let level = try #require(map.level)
        let tiles = level.children.map(\.relativePath)

        find.query.text = "snow"
        let first = Task { await find.update(find.request(tiles: tiles), level: level) }
        await started.wait()
        find.query.text = "river"
        await release.open()
        await first.value
        #expect(find.shown == nil && find.results == nil)

        // Back to empty words, so closing Find is the only thing that can turn this reply away.
        find.query = .init()
        let second = Task { await find.update(find.request(tiles: tiles), level: level) }
        await started.wait()
        find.clear()
        await release.open()
        await second.value
        #expect(find.shown == nil && find.results == nil && find.chosen == nil)
    }

    @Test func temporaryAliasesAndMovedParentsSuppressOnlyTheirOwnDescendants() async throws {
        let folder = URL(fileURLWithPath: "/tmp/Test Home", isDirectory: true)
        let moved = RoomMapSearch.exclusions(under: folder, moved: [
            "/private/tmp/Test Home/Photos", "/tmp/Test Home/Studio/./Alps.mov",
            "/tmp/Test Home2/Film.app", "/tmp/Test Home/../else/Studio"
        ])
        #expect(moved == ["Photos", "Studio/Alps.mov"])
        #expect(RoomMapSearch.exclusions(under: home, moved: ["/Users"]) == [""])
        let map = model()
        #expect(map.go(to: "Photos"))
        let find = RoomMapFindState(model: map, home: folder, excluded: moved)
        try await update(find, on: map)
        #expect(find.results?.items.isEmpty == true)
        find.search(in: "")
        try await update(find, on: map)
        #expect(find.results?.items.map(\.id) == ["Film.app", "Studio"])
    }
}
