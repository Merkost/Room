import Foundation
import Testing
@testable import RoomApp
@testable import RoomCore

@MainActor
struct RoomCleanUpKeptTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private var until: Date { now.addingTimeInterval(180 * 86_400) }

    private func file(_ name: String, in home: URL, modified: Int = 100, bytes: Int64 = PickWorld.gb) -> UntouchedItem {
        var item = UntouchedItem(url: home.appendingPathComponent("Movies/" + name), bytes: bytes,
                                 changedAt: now.addingTimeInterval(-200 * 86_400), isDirectory: false)
        item.stamp = .init(device: 1, inode: 2, modifiedAt: .init(seconds: modified), changedAt: .init(seconds: 100),
                           isDirectory: false)
        return item
    }

    private func items(_ world: PickWorld, keeps: [RoomSortKeep] = []) -> [RoomCleanUpItem] {
        world.cleanUp.items(cache: world.cache, developer: world.developer, folderTrash: world.trash, home: world.home,
                            now: now, keeps: keeps)
    }

    private func own(_ world: PickWorld, keeps: [RoomSortKeep] = []) -> [RoomCleanUpItem] {
        items(world, keeps: keeps).filter { $0.part == .untouched && !$0.isFound }
    }

    @Test func searchReachesTheHiddenRows() async throws {
        let world = try await PickWorld()
        defer { world.remove() }
        world.cleanUp.debugInstall((0..<200).map { file("clip \($0).mov", in: world.home, bytes: Int64(1_000 - $0)) })
        let listed = items(world)
        let hidden = try #require(own(world).last)
        #expect(!RoomCleanUpList.drawn(own(world), all: false, staying: []).rows.contains(hidden))
        let scope = RoomCleanUpSearch.scope(model: world.cache, items: listed, groups: [])
        #expect(await scope.find(hidden.name)?.rows == [hidden.id])
    }

    @Test func aKeptFileStaysWithItsDate() async throws {
        let world = try await PickWorld()
        defer { world.remove() }
        let kept = file("kept.mov", in: world.home), other = file("other.mov", in: world.home)
        world.cleanUp.debugInstall([kept, other])
        let usual = own(world)
        let rows = own(world, keeps: [RoomSortKeep(try #require(RoomSortItem(kept)), keptAt: now)])
        #expect(rows.map(\.id) == usual.map(\.id))
        #expect(rows.map(\.keptUntil) == [until, nil])
        #expect(rows.map(\.note) == [RoomCleanUpList.keptNote(until), usual[1].note])
        #expect(world.cleanUp.ticked.isEmpty)
    }

    @Test func theKeptLineGivesDayAndMonthInThePersonsOrder() throws {
        let date = try #require(Calendar.current.date(from: DateComponents(year: 2027, month: 6, day: 20, hour: 12)))
        #expect(RoomCleanUpList.keptNote(date, locale: Locale(identifier: "en_GB")) == "Kept until 20 June")
        #expect(RoomCleanUpList.keptNote(date, locale: Locale(identifier: "en_US")) == "Kept until June 20")
    }

    @Test func anEditedFileIsNoLongerKept() async throws {
        let world = try await PickWorld()
        defer { world.remove() }
        let edited = file("kept.mov", in: world.home, modified: 101)
        let keep = RoomSortKeep(try #require(RoomSortItem(file("kept.mov", in: world.home))), keptAt: now)
        world.cleanUp.debugInstall([edited])
        let row = try #require(own(world, keeps: [keep]).first)
        #expect(row.keptUntil == nil)
        #expect(row == own(world).first)
    }

    @Test func onlyAStampedItemCanBeMatchedToAKeep() {
        var unstamped = file("a.mov", in: URL(fileURLWithPath: "/sample"))
        #expect(RoomSortItem(unstamped)?.installer == false)
        unstamped.stamp = nil
        #expect(RoomSortItem(unstamped) == nil)
    }

    @Test func tickingAKeptFileEndsTheKeep() async throws {
        let world = try await PickWorld(stamped: true)
        defer { world.remove() }
        let state = RoomStateStore(directory: world.home.appendingPathComponent("state"))
        let writer = RoomStateWriter(store: state)
        let store = RoomSortStore(writer: writer)
        await store.load()
        let kept = file("kept.mov", in: world.home)
        world.cleanUp.debugInstall([kept])
        var sorted = [try #require(RoomSortItem(kept))]
        #if !ROOM_APP_STORE
        let installer = try #require(world.row).item
        sorted.append(try #require(RoomSortItem(installer)))
        #endif
        sorted.forEach { store.remember($0, at: now) }
        let rows = items(world, keeps: store.records).filter { $0.part == .untouched }
        #expect(rows.count == sorted.count)
        #expect(rows.allSatisfy { $0.keptUntil == until })
        func toggle(_ row: RoomCleanUpItem) {
            world.cleanUp.toggle(row, cache: world.cache, developer: world.developer, folderTrash: world.trash,
                                 keeps: store, now: now)
        }
        rows.forEach(toggle)
        #expect(store.records.isEmpty)
        #expect(items(world).filter { $0.part == .untouched }.allSatisfy { $0.isTicked })
        // Unticking doesn't bring a keep back.
        rows.forEach(toggle)
        #expect(store.records.isEmpty)
        await writer.flush(deadline: .seconds(5))
        #expect((await state.load([RoomSortKeep].self, from: .sortKeeps)).value == [])
    }

    // MARK: What the list's search leaves out

    /// Two films in a folder of a temporary home, old enough to be offered, and the map that knows them.
    private struct Films {
        let home = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        let folder: URL
        let map: RoomStoredTree
        let now = Date().addingTimeInterval(400 * 86_400)

        init() throws {
            let folder = home.appendingPathComponent("Movies/Renders", isDirectory: true)
            self.folder = folder
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            func node(_ path: String, _ children: [RoomTreeNode] = []) -> RoomTreeNode {
                .init(name: (path as NSString).lastPathComponent, relativePath: path, allocatedBytes: 1_000_000_000,
                      fileCount: 1, kindBytes: [:], isPartial: false, isDirectory: !children.isEmpty, children: children, other: nil)
            }
            let films = try ["one.mov", "two.mov"].map { name in
                try Data([1]).write(to: folder.appendingPathComponent(name))
                return node("Movies/Renders/" + name)
            }
            map = RoomStoredTree(rootID: "sample", displayPath: "~", scannedAt: .now, cancelled: false, issueCount: 0,
                                 tree: node("", [node("Movies", [node("Movies/Renders", films)])]))
        }

        func keep(_ url: URL) throws -> RoomSortKeep {
            let stamp = try #require(FolderTrashEngine.stamp(of: url))
            return RoomSortKeep(.init(url: url, bytes: 1, changedAt: .now, fileCount: 1, kind: .media, installer: false,
                                      stamp: stamp), keptAt: now)
        }
    }

    @Test func theListNeverOffersAFolderWithSomethingKeptInIt() async throws {
        let films = try Films()
        defer { try? FileManager.default.removeItem(at: films.home) }
        let cleanUp = RoomCleanUpModel()
        func look(keeps: @escaping () -> [RoomSortKeep], now: Date? = nil) async -> [String] {
            await cleanUp.look(in: films.map, home: films.home, excluding: [], inTrash: [], keeps: keeps, scopes: [],
                               now: now ?? films.now, smallest: 1)
            return cleanUp.untouched.map(\.url.lastPathComponent).sorted()
        }
        #expect(await look { [] } == ["Renders"])
        cleanUp.toggle(films.folder.path)
        #expect(cleanUp.ticked.count == 1)
        let film = films.folder.appendingPathComponent("one.mov")
        let keep = try films.keep(film)
        #expect(await look { [keep] } == ["one.mov", "two.mov"])
        #expect(cleanUp.ticked.isEmpty, "the folder's tick went with it")
        let kept = try #require(cleanUp.untouched.first { $0.url.lastPathComponent == "one.mov" })
        #expect(RoomSortKeeps([keep]).keep(for: try #require(RoomSortItem(kept)), now: films.now) == keep)
        // Ended after 180 days.
        #expect(await look(keeps: { [keep] }, now: keep.until) == ["Renders"])
    }

    @Test func aKeptFileRenamedOnlyInCaseIsStillKept() async throws {
        let films = try Films()
        defer { try? FileManager.default.removeItem(at: films.home) }
        let film = films.folder.appendingPathComponent("one.mov"), before = films.folder.appendingPathComponent("One.MOV")
        try #require(rename(film.path, before.path) == 0)
        let keep = try films.keep(before)
        try #require(rename(before.path, film.path) == 0)
        let cleanUp = RoomCleanUpModel()
        func look() async throws -> RoomSortItem {
            await cleanUp.look(in: films.map, home: films.home, excluding: [], inTrash: [], keeps: { [keep] }, scopes: [],
                               now: films.now, smallest: 1)
            #expect(cleanUp.untouched.map(\.url.lastPathComponent).sorted() == ["one.mov", "two.mov"], "and not their folder")
            return try #require(cleanUp.untouched.first { $0.url.lastPathComponent == "one.mov" }.flatMap(RoomSortItem.init))
        }
        #expect(RoomSortKeeps([keep]).keep(for: try await look(), now: films.now) == keep)
        // With something else in it, it isn't what was kept.
        try Data([2, 3]).write(to: film)
        #expect(RoomSortKeeps([keep]).keep(for: try await look(), now: films.now) == nil)
    }

    @Test func aKeepMadeDuringTheSearchCounts() async throws {
        let films = try Films()
        defer { try? FileManager.default.removeItem(at: films.home) }
        let cleanUp = RoomCleanUpModel()
        let new = films.folder.appendingPathComponent("new.txt")
        func look(keeping url: URL) async throws -> (offered: [String], asked: Int) {
            let keep = try films.keep(url)
            var asked = 0
            await cleanUp.look(in: films.map, home: films.home, excluding: [], inTrash: [], keeps: {
                asked += 1
                return asked == 1 ? [] : [keep]
            }, scopes: [], now: films.now, smallest: 1)
            return (cleanUp.untouched.map(\.url.lastPathComponent).sorted(), asked)
        }
        // One of its files, the folder itself, and the folder where only its pieces were found.
        #expect(try await look(keeping: films.folder.appendingPathComponent("one.mov")) == ([], 2))
        #expect(try await look(keeping: films.folder) == (["Renders"], 2))
        try Data([1]).write(to: new)
        try FileManager.default.setAttributes([.modificationDate: films.now], ofItemAtPath: new.path)
        #expect(try await look(keeping: films.home.appendingPathComponent("Movies/Renders/new.txt")) == (["one.mov", "two.mov"], 2))
        #expect(try await look(keeping: films.folder) == ([], 2))
    }

    /// An installer can be a folder, and it can lie in one.
    @Test func anInstallerNeverTakesAKeptFileAlong() async throws {
        let home = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let downloads = home.appendingPathComponent("Downloads")
        let payload = downloads.appendingPathComponent("Setup.pkg/Contents/Payload")
        let inFolder = downloads.appendingPathComponent("Kept/Tool.dmg")
        let plain = downloads.appendingPathComponent("Plain.dmg")
        for file in [payload, inFolder, plain] {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data([1]).write(to: file)
        }
        let package = downloads.appendingPathComponent("Setup.pkg", isDirectory: true)
        let found = [package, inFolder, plain].map { OldInstaller(url: $0, bytes: PickWorld.gb, changedAt: .distantPast) }
        let state = RoomStateStore(directory: home.appendingPathComponent("state"))
        let keeps = RoomSortStore(writer: RoomStateWriter(store: state))
        await keeps.load()
        let ignore = RoomIgnoreStore(state: state)
        let cache = RoomViewModel(engine: CacheEngine(configuration: .init(roots: [], homeDirectory: home),
                                                      activityDirectory: home.appendingPathComponent("receipts")),
                                  ignoreStore: ignore, sortKeeps: keeps, findInstallers: { found })
        func offered() async -> [String] {
            await cache.refreshInstallers()
            return cache.installers.map(\.name)
        }
        func item(_ url: URL) throws -> RoomSortItem {
            .init(url: url, bytes: 1, changedAt: .distantPast, fileCount: 1, kind: .archives, installer: false,
                  stamp: try #require(FolderTrashEngine.stamp(of: url)))
        }
        #expect(await offered() == ["Setup.pkg", "Tool.dmg", "Plain.dmg"])
        // A kept installer stays in the list, where it says so.
        for url in [payload, plain, inFolder.deletingLastPathComponent()] { keeps.remember(try item(url), at: .now) }
        #expect(await offered() == ["Plain.dmg"])
        keeps.records.map(\.path).forEach { path in
            if let kept = try? item(URL(fileURLWithPath: path)) { keeps.forget(kept, at: .now) }
        }
        #expect(await offered() == ["Setup.pkg", "Tool.dmg", "Plain.dmg"])
        // Never Suggest, inside a package, at once and after the next search.
        _ = try await ignore.add([(payload, nil)])
        #expect(!cache.foundGroups(nil).flatMap(\.rows).contains { $0.item.name == "Setup.pkg" })
        #expect(await offered() == ["Tool.dmg", "Plain.dmg"])
    }

    @Test func aTickBeforeTheKeepsAreLoadedLeavesTheSavedFile() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let state = RoomStateStore(directory: root)
        let writer = RoomStateWriter(store: state)
        let first = RoomSortStore(writer: writer)
        await first.load()
        let kept = file("kept.mov", in: root)
        first.remember(try #require(RoomSortItem(kept)), at: now)
        await writer.flush(deadline: .seconds(5))
        let unloaded = RoomSortStore(writer: writer)
        let model = RoomCleanUpModel()
        model.debugInstall([kept])
        model.toggle(kept.id, keeps: unloaded, now: now)
        #expect(model.ticked == [kept.id])
        #expect(!writer.hasPendingWrites)
        #expect((await state.load([RoomSortKeep].self, from: .sortKeeps)).value == first.records)
    }
}
