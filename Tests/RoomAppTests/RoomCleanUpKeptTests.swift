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
