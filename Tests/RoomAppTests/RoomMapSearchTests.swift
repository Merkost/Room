import Foundation
import RoomCore
import Testing
@testable import RoomApp

struct RoomMapSearchTests {
    private func node(_ path: String, _ mb: Int64, _ children: [RoomTreeNode] = [],
                      directory: Bool = false, partial: Bool = false, other: Int64 = 0) -> RoomTreeNode {
        let name = path.split(separator: "/").last.map(String.init) ?? "Home"
        return RoomTreeNode(name: name, relativePath: path, allocatedBytes: mb * 1_000_000,
            fileCount: 1, kindBytes: ["media": mb * 1_000_000], isPartial: partial,
            isDirectory: directory || !children.isEmpty, children: children,
            other: other == 0 ? nil : .init(itemCount: 19, allocatedBytes: other * 1_000_000, isPartial: false))
    }

    private var tree: RoomTreeNode {
        node("", 40_000, [
            node("Archive", 20_000, [
                node("Archive/Build.zip", 10_000),
                node("Archive/Build.zip.old", 8_000),
                node("Archive/Café draft.mov", 2_000)
            ]),
            node("Projects", 12_000, [
                node("Projects/Atlas", 5_000, [
                    node("Projects/Atlas/Build.zip", 1_000),
                    node("Projects/Atlas/Notes.md", 100),
                    node("Projects/Atlas/Images", 3_900, directory: true, other: 3_900)
                ]),
                node("Projects/Studio", 7_000, [node("Projects/Studio/Build.zip", 7_000)])
            ]),
            node("Other", 500, [node("Other/Final.mov", 500, partial: true)]),
            node("Sample.app", 6_800, [node("Sample.app/private.mov", 6_800)]),
            node("Small.mov", 50)
        ], other: 650)
    }

    private func source(_ path: String = "", excluding: Set<String> = []) -> RoomMapSearch.Source {
        .init(revision: UUID(), scope: path, rootPath: "/Users/Alex", homePath: "/Users/Alex",
              excluded: excluding, tiles: ["Projects", "Archive", RoomDiskRoomsLayout.other])
    }

    @Test func aFileAndItsFolderCanMatchInEitherOrder() async throws {
        let worker = RoomMapSearch.Worker()
        let data = source()
        func ids(_ text: String) async throws -> [String] {
            let result = await worker.results(for: .init(source: data, query: .init(text: text)), level: tree)
            return try #require(result).items.map(\.id)
        }
        #expect(try await ids("Atlas Build") == ["Projects/Atlas/Build.zip"])
        #expect(try await ids("  build  \n ATLAS \t") == ["Projects/Atlas/Build.zip"])
        #expect(try await ids("studio notes").isEmpty)
        #expect(try await ids("archive/cafe") == ["Archive/Café draft.mov"])
        #expect(try await ids("Build.zip") == [
            "Archive/Build.zip", "Projects/Studio/Build.zip", "Projects/Atlas/Build.zip", "Archive/Build.zip.old"
        ])
        #expect(try await ids("file:///Users/Alex/Archive/Caf%C3%A9%20draft.mov") == ["Archive/Café draft.mov"])
        #expect(try await ids("~/Archive/Cafe\\ draft.mov") == ["Archive/Café draft.mov"])
        #expect(try await ids("\"/Users/Alex/Archive/Café draft.mov\"") == ["Archive/Café draft.mov"])
        #expect(try await ids("/Users/Alex2/Archive/Build.zip").isEmpty)
        #expect(try await ids("/Users/Alex/../Alex/Archive/Build.zip").isEmpty)
        #expect(try await ids("private.mov").isEmpty)
    }

    @Test func scopeFiltersAndExactThresholdsPreserveParentNames() async throws {
        let level = try #require(tree.descendant(at: "Projects"))
        let worker = RoomMapSearch.Worker()
        let data = source("Projects")
        let files = RoomMapSearch.Query(text: "build", content: .files, minimum: .oneGB)
        let matches = try #require(await worker.results(for: .init(source: data, query: files), level: level))
        #expect(matches.items.map(\.parent) == ["Projects/Studio", "Projects/Atlas"])
        #expect(matches.items.map(\.bytes) == [7_000_000_000, 1_000_000_000])
        #expect(matches.grouped && !matches.partial)
        #expect(await worker.results(for: .init(source: data, query: files), level: tree) == nil)
        let folders = RoomMapSearch.Query(content: .folders)
        let onlyFolders = try #require(await worker.results(for: .init(source: data, query: folders), level: level))
        #expect(onlyFolders.items.allSatisfy { $0.isDirectory })
        #expect(onlyFolders.items.filter(\.opens).map(\.id) == ["Projects/Studio", "Projects/Atlas"])
        let all = source()
        let big = try #require(await worker.results(for: .init(source: all, query: .init(content: .files, minimum: .tenGB)), level: tree))
        #expect(big.items.map(\.id) == ["Archive/Build.zip"])
    }

    @Test func aParentAndItsChildrenLightOnlyTheirActualShare() async throws {
        let worker = RoomMapSearch.Worker()
        let data = source()
        let all = try #require(await worker.results(for: .init(source: data, query: .init()), level: tree))
        #expect(all.shares == ["Projects": 12_000_000_000, "Archive": 20_000_000_000,
                               RoomDiskRoomsLayout.other: 7_350_000_000])
        #expect(all.grouped && all.partial)
        #expect(all.items.first { $0.id == "Sample.app" }?.opens == false)
        let inside = try #require(await worker.results(for: .init(source: data, query: .init(text: "atlas")), level: tree))
        #expect(inside.items.count == 4 && inside.shares == ["Projects": 5_000_000_000])
        let shifted = RoomMapSearch.Query(text: "mov", tile: RoomDiskRoomsLayout.other)
        let other = try #require(await worker.results(for: .init(source: data, query: shifted), level: tree))
        #expect(other.items.map(\.id) == ["Other/Final.mov", "Small.mov"])
        #expect(other.shares == [RoomDiskRoomsLayout.other: 550_000_000])
        #expect(other.items.first?.partial == true)
    }

    @Test func modifiedMapsAndMovesInvalidateTheIndexEvenWhenTheNamesStayTheSame() async throws {
        let worker = RoomMapSearch.Worker()
        let query = RoomMapSearch.Query(text: "Build.zip")
        let first = source()
        let all = try #require(await worker.results(for: .init(source: first, query: query), level: tree))
        #expect(all.items.count == 4)
        let after = RoomMapSearch.Source(revision: first.revision, scope: first.scope, rootPath: first.rootPath,
                                         homePath: first.homePath, excluded: ["Archive", "Projects/Studio/Build.zip"],
                                         tiles: first.tiles)
        let moved = try #require(await worker.results(for: .init(source: after, query: query), level: tree))
        #expect(moved.items.map(\.id) == ["Projects/Atlas/Build.zip"])
        // Only the revision differs: a replaced map must not be answered from the old names.
        let replaced = RoomMapSearch.Source(revision: UUID(), scope: after.scope, rootPath: after.rootPath,
                                            homePath: after.homePath, excluded: after.excluded, tiles: after.tiles)
        let smaller = node("", 10, [node("Build.zip", 10)])
        let refreshed = try #require(await worker.results(for: .init(source: replaced, query: query), level: smaller))
        #expect(refreshed.items.map(\.bytes) == [10_000_000])
    }

    /// A node whose name is set on its own, so the name checks decide rather than the path check.
    private func named(_ name: String, path: String? = nil, _ mb: Int64 = 1) -> RoomTreeNode {
        RoomTreeNode(name: name, relativePath: path ?? name, allocatedBytes: mb * 1_000_000, fileCount: 1, kindBytes: [:],
                     isPartial: false, isDirectory: false, children: [], other: nil)
    }

    @Test func invalidPathsAndEmptyItemsAreNeverOffered() async throws {
        let worker = RoomMapSearch.Worker()
        let invalid = node("", 10, [
            node("../escape", 1), node("wrong/parent", 1), node("a\0b", 1), node("", 1), node("empty", 0),
            node("/bad", 1), node("valid", 5),
            named(".."), named("."), named(""), named("a/b"), named("a\0b"), named("b.txt", path: "elsewhere/b.txt")
        ])
        let found = try #require(await worker.results(for: .init(source: source(), query: .init()), level: invalid))
        #expect(found.items.map(\.id) == ["valid"])
    }

    @Test func goToNeverOffersAnInvalidNameEither() {
        let home = node("", 10, [named("a/b"), named("a\0b"), named("b..", path: "elsewhere/b.."), named("b.txt", 5)])
        #expect(RoomMapSearch.quickMatches("b", in: home, root: "/Users/Alex", limit: 10).map(\.relativePath) == ["b.txt"])
    }

    @Test func theSizeFilterNamesItsSteps() {
        #expect(RoomMapSearch.Minimum.allCases.map(\.title) == ["Any size", "100 MB+", "1 GB+", "10 GB+"])
    }

    @Test func aRoomOrAFilterCountsAsNarrowingButWordsDoNot() {
        #expect(RoomMapSearch.Query(text: "atlas").narrowed == false)
        #expect(RoomMapSearch.Query(tile: "Projects").narrowed)
        #expect(RoomMapSearch.Query(minimum: .oneGB).narrowed)
        #expect(RoomMapSearch.Query(content: .folders).narrowed)
    }
}
