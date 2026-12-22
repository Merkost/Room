#if !ROOM_APP_STORE
import Darwin
import Foundation
import Testing
@testable import RoomApp
@testable import RoomCore

/// One by one over a checked home in a temporary folder: two files of the person's own and an old installer.
@MainActor
private final class CardWorld {
    let world: PickWorld
    let store: RoomSortStore
    let film: URL
    let song: URL
    /// Whether a card's file is still the one the list found.
    var isCurrent = true
    /// The file is opened before it's read.
    var opens = false
    /// Runs while that is being read.
    var whileReading: () -> Void = {}
    private(set) var toggled: [String] = []
    private(set) var dropped = 0
    private let diskMap = RoomDiskMapModel()
    private(set) lazy var model = RoomOneByOneModel(
        cleanUp: world.cleanUp, cache: world.cache, developer: world.developer, diskMap: diskMap, store: store,
        rows: { [unowned self] in rows }, toggle: { [unowned self] in toggle($0) },
        read: { [unowned self] in await read($0) }, dropped: { [unowned self] in dropped += 1 })

    init() async throws {
        world = try await PickWorld(stamped: true)
        let state = RoomStateStore(directory: world.home.appendingPathComponent("State"))
        store = RoomSortStore(writer: RoomStateWriter(store: state))
        await store.load()
        film = world.home.appendingPathComponent("Movies/film.mov")
        song = world.home.appendingPathComponent("Music/song.wav")
        world.cleanUp.debugInstall([try Self.file(film, bytes: 3 * PickWorld.gb), try Self.file(song, bytes: 2 * PickWorld.gb)])
    }

    private func read(_ item: RoomSortItem) async -> RoomSortItem? {
        whileReading()
        // Long enough for whatever that started to be turned away.
        for _ in 0..<5 { await Task.yield() }
        guard isCurrent else { return nil }
        var item = item
        if opens, Self.open(item.url), let stamp = FolderTrashEngine.stamp(of: item.url) { item.stamp = stamp }
        return item
    }

    /// macOS writes the day a file was last used beside it, which counts as a change of the file but not of what's in it.
    static func open(_ url: URL) -> Bool {
        setxattr(url.path, "com.apple.lastuseddate#PS", UUID().uuidString, 16, 0, 0) == 0
    }

    static func file(_ url: URL, bytes: Int64) throws -> UntouchedItem {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(url.path.utf8).write(to: url)
        var item = UntouchedItem(url: url, bytes: bytes, changedAt: .now.addingTimeInterval(-400 * 86_400), isDirectory: false)
        item.stamp = FolderTrashEngine.stamp(of: url)
        item.scannedDevice = item.stamp?.device
        return item
    }

    func remove() { world.remove() }

    var rows: [RoomCleanUpItem] {
        world.cleanUp.items(cache: world.cache, developer: world.developer, folderTrash: world.trash, home: world.home,
                            keeps: store.records)
    }
    var cards: [RoomSortItem] { RoomCleanUpModel.cards(rows) }
    var names: [String] { cards.map(\.name) }
    var showing: String? { model.session.current?.name }

    func row(_ name: String) throws -> RoomCleanUpItem { try #require(rows.first { $0.name == name }) }

    /// The list's own tick, as the view makes it.
    func toggle(_ row: RoomCleanUpItem) {
        toggled.append(row.name)
        world.cleanUp.toggle(row, cache: world.cache, developer: world.developer, folderTrash: world.trash, keeps: store)
    }

    func start() { model.start(cards) }

    func choose(_ choice: RoomSortSession.Choice) async {
        await model.choose(choice, forCard: model.cardID)
        // The view passes on every change of the rows.
        model.listChanged(rows)
    }

    func undo() {
        model.undo()
        model.listChanged(rows)
    }
}

@MainActor
struct RoomOneByOneTests {
    private let film = "film.mov", song = "song.wav", installer = "Tool.dmg"

    @Test func theCardsAreExactlyTheListsRows() async throws {
        let cards = try await CardWorld()
        defer { cards.remove() }
        let listed = cards.rows.filter { $0.part == .untouched }
        #expect(cards.cards.map(\.name) == listed.map(\.name))
        #expect(cards.cards.map(\.url.path) == listed.compactMap(\.url?.path))
        #expect(cards.cards.map(\.bytes) == listed.map(\.bytes))
        #expect(cards.names == [film, song, installer] && cards.cards.map(\.installer) == [false, false, true])
        cards.start()
        #expect(cards.model.session.choices.map(\.item) == cards.cards && cards.model.session.left == 3)

        // The panel counts the same ones.
        let world = cards.world
        #expect(RoomCleanUpPanelState.bigFiles(cards.rows, on: world.disk) == 3)
        cards.toggle(try cards.row(film))
        cards.store.remember(try #require(try cards.row(installer).card), at: .now)
        #expect(cards.names == [song])
        #expect(RoomCleanUpPanelState.bigFiles(cards.rows, on: world.disk) == 1)
        // This edition can't tick them without somewhere to move them to.
        let mapped = world.cleanUp.items(cache: world.cache, developer: world.developer, folderTrash: nil, home: world.home)
        #expect(mapped.contains { $0.name == song } && !RoomCleanUpModel.cards(mapped).contains { $0.name == song })
    }

    @Test func aRowWithoutAStampHasNoCard() async throws {
        let cards = try await CardWorld()
        defer { cards.remove() }
        var unread = try CardWorld.file(cards.film, bytes: PickWorld.gb)
        unread.stamp = nil
        cards.world.cleanUp.debugInstall([unread])
        #expect(cards.rows.contains { $0.name == film } && cards.names == [installer])
    }

    @Test func aTrashedCardIsTheListsTickAndTheReviewsRow() async throws {
        let cards = try await CardWorld()
        defer { cards.remove() }
        let world = cards.world
        cards.start()
        let stamps = cards.cards.map(\.stamp)
        for name in [film, song, installer] {
            #expect(cards.showing == name)
            await cards.choose(.trash)
            #expect(try cards.row(name).isTicked)
        }
        #expect(cards.toggled == [film, song, installer], "through the list's own toggle, once each")
        #expect(world.cleanUp.ticked == [cards.film.path, cards.song.path] && world.installerTicked)
        let chosen = world.cleanUp.folderSelection(cache: world.cache, developer: world.developer, found: world.rows)
        let review = try #require(chosen.review(using: world.trash))
        #expect(Set(review.requests.map(\.url.lastPathComponent)) == [film, song, installer])
        #expect(review.requests.count == 3 && review.requests.allSatisfy { request in
            stamps.contains { $0 == request.expectedStamp }
        })
        #expect(FileManager.default.fileExists(atPath: cards.film.path), "a tick moves nothing")
    }

    @Test func laterComesBackNextTime() async throws {
        let cards = try await CardWorld()
        defer { cards.remove() }
        let ticks = cards.world.ticks
        cards.start()
        await cards.choose(.later)
        #expect(cards.showing == song && cards.model.session.left == 2)
        #expect(cards.world.ticks == ticks && cards.store.records.isEmpty && cards.toggled.isEmpty)
        cards.start()
        #expect(cards.showing == film && cards.model.session.left == 3 && !cards.model.session.canUndo)
    }

    @Test func keepUnticksAndSkipsTheCard() async throws {
        let cards = try await CardWorld()
        defer { cards.remove() }
        let world = cards.world
        // A folder with a ticked project inside it.
        let folder = world.project.appendingPathComponent("raw.mov")
        var item = try CardWorld.file(folder, bytes: 9 * PickWorld.gb)
        item = UntouchedItem(url: world.project, bytes: item.bytes, changedAt: item.changedAt, isDirectory: true, fileCount: 3)
        item.stamp = FolderTrashEngine.stamp(of: world.project)
        world.cleanUp.debugInstall([item] + world.cleanUp.untouched)
        world.developer.tick([world.project.path])
        try #require(world.projectTicked)

        cards.start()
        #expect(cards.showing == world.project.lastPathComponent)
        await cards.choose(.keep)
        #expect(!world.projectTicked, "nothing kept stays ticked")
        #expect(cards.showing == film && cards.names == [film, song, installer])
        #expect(try cards.row(world.project.lastPathComponent).keptUntil != nil, "the list still has it")
        cards.undo()
        #expect(try cards.row(world.project.lastPathComponent).keptUntil == nil)
        #expect(!world.projectTicked, "what Keep took away elsewhere stays away")
        await cards.choose(.keep)
        cards.start()
        #expect(cards.showing == film)
    }

    @Test func undoRestoresTickAndKeep() async throws {
        let cards = try await CardWorld()
        defer { cards.remove() }
        cards.start()
        for choice in [RoomSortSession.Choice.trash, .keep, .later] {
            await cards.choose(choice)
            #expect(cards.showing == song)
            #expect(try cards.row(film).isTicked == (choice == .trash))
            #expect(try (cards.row(film).keptUntil != nil) == (choice == .keep))
            let card = cards.model.cardID
            cards.undo()
            #expect(cards.showing == film && cards.model.cardID != card)
            #expect(try !cards.row(film).isTicked && cards.row(film).keptUntil == nil)
            #expect(!cards.model.session.canUndo && cards.names == [film, song, installer])
        }
        // Each step back is one choice.
        await cards.choose(.trash)
        await cards.choose(.keep)
        cards.undo()
        #expect(cards.showing == song && cards.store.records.isEmpty)
        #expect(try cards.row(film).isTicked)
        cards.undo()
        #expect(cards.showing == film && cards.world.cleanUp.ticked.isEmpty)
    }

    @Test func aPickedInstallersCardLeaves() async throws {
        let cards = try await CardWorld()
        defer { cards.remove() }
        cards.start()
        await cards.choose(.later)
        await cards.choose(.later)
        #expect(cards.showing == installer)
        let card = cards.model.cardID
        cards.world.wantMuch()
        await cards.world.pick()
        try #require(cards.world.installerTicked)
        cards.model.listChanged(cards.rows)
        #expect(cards.model.isFinished && cards.model.cardID != card)
        // A click on the old card arrives late.
        await cards.model.choose(.keep, forCard: card)
        #expect(cards.store.records.isEmpty && cards.world.installerTicked)
    }

    @Test func aWaitingCardLeavesQuietly() async throws {
        let cards = try await CardWorld()
        defer { cards.remove() }
        cards.start()
        let card = cards.model.cardID
        cards.toggle(try cards.row(song))
        cards.model.listChanged(cards.rows)
        #expect(cards.model.cardID == card && cards.showing == film && cards.model.session.left == 2)
        // Unticked again it waits for the next time, as anything new does.
        cards.toggle(try cards.row(song))
        cards.model.listChanged(cards.rows)
        #expect(cards.model.session.left == 2)
        cards.store.remember(try #require(try cards.row(installer).card), at: .now)
        cards.model.listChanged(cards.rows)
        #expect(cards.model.session.left == 1)
        // Another file under the same name.
        cards.world.cleanUp.debugInstall([try CardWorld.file(cards.film, bytes: PickWorld.gb), cards.world.cleanUp.untouched[1]])
        cards.model.listChanged(cards.rows)
        #expect(cards.model.isFinished && cards.names == [song, film])
    }

    @Test func undoSkipsWhatWasTickedElsewhere() async throws {
        let cards = try await CardWorld()
        defer { cards.remove() }
        cards.start()
        await cards.choose(.trash)
        await cards.choose(.trash)
        cards.toggle(try cards.row(song))
        cards.model.listChanged(cards.rows)
        cards.undo()
        #expect(cards.showing == film && cards.world.cleanUp.ticked.isEmpty, "the untick in the list was theirs")
        #expect(!cards.model.session.canUndo)

        // A keep the list ended, and one set aside that is ticked by now.
        cards.start()
        await cards.choose(.keep)
        cards.toggle(try cards.row(film))
        cards.model.listChanged(cards.rows)
        #expect(!cards.model.session.canUndo && cards.store.records.isEmpty)
        await cards.choose(.later)
        cards.toggle(try cards.row(song))
        cards.model.listChanged(cards.rows)
        cards.undo()
        #expect(cards.showing == installer)
        #expect(cards.world.cleanUp.ticked == [cards.film.path, cards.song.path])
    }

    @Test func anEditedFileIsDroppedNotTicked() async throws {
        let cards = try await CardWorld()
        defer { cards.remove() }
        cards.start()
        let card = cards.model.cardID
        cards.isCurrent = false
        await cards.choose(.trash)
        #expect(cards.dropped == 1 && cards.toggled.isEmpty && cards.world.nothingTicked)
        #expect(!cards.rows.contains { $0.name == film } && cards.rows.contains { $0.name == song })
        #expect(cards.showing == song && cards.model.cardID != card)
        #expect(!cards.model.session.canUndo, "a dropped card isn't a step")
        #expect(cards.model.lastDropped, "the next card says so")
        // Only Trash asks.
        await cards.choose(.keep)
        #expect(cards.showing == installer && cards.dropped == 1 && !cards.model.lastDropped)
    }

    @Test func aDroppedInstallerIsReadAgain() async throws {
        let cards = try await CardWorld()
        defer { cards.remove() }
        cards.start()
        await cards.choose(.later)
        await cards.choose(.later)
        cards.isCurrent = false
        let search = cards.world.search
        let before = search.installerSearches.withLock { $0 }
        await cards.choose(.trash)
        #expect(cards.dropped == 1 && cards.model.isFinished && !cards.world.installerTicked)
        #expect(cards.world.cleanUp.untouched.count == 2)
        #expect(await RoomTestWait.until { search.installerSearches.withLock { $0 } == before + 1 })
    }

    @Test func aFileThatWasOnlyOpenedIsTickedAsItIsNow() async throws {
        let cards = try await CardWorld()
        defer { cards.remove() }
        cards.opens = true
        cards.start()
        for name in [film, song, installer] {
            let found = try #require(try cards.row(name).card)
            await cards.choose(.trash)
            let row = try cards.row(name)
            #expect(row.isTicked && row.card?.stamp != found.stamp, "\(name)")
            #expect(cards.model.session.canUndo && cards.dropped == 0)
            cards.undo()
            #expect(try !cards.row(name).isTicked && cards.showing == name, "\(name)")
            await cards.choose(.later)
        }
        // What the review would ask to move is the file as it is now.
        cards.start()
        await cards.choose(.trash)
        let chosen = cards.world.cleanUp.folderSelection(cache: cards.world.cache, developer: cards.world.developer,
                                                         found: cards.world.rows).review(using: cards.world.trash)
        #expect(try chosen?.requests.map(\.expectedStamp) == [cards.row(film).card?.stamp])
    }

    @Test func aTickedFileOpenedLaterStaysInTheReviewAndAnEditedOneDoesNot() async throws {
        let cards = try await CardWorld()
        defer { cards.remove() }
        let cleanUp = cards.world.cleanUp, cache = cards.world.cache
        let later = Date().addingTimeInterval(200 * 86_400), home = cards.world.home
        // With the sizes and dates the files really have, as a search lists them.
        cleanUp.debugInstall(try [cards.film, cards.song].map { url in
            var remaining = 100
            let live = try #require(FolderTrashEngine.observe(url, offering: .untouched, under: home, remaining: &remaining))
            var item = UntouchedItem(url: url, bytes: live.bytes, changedAt: live.newest, isDirectory: false)
            item.stamp = live.stamp
            item.scannedDevice = live.stamp.device
            return item
        })
        for name in [film, song] { cards.toggle(try cards.row(name)) }
        let found = try #require(try cards.row(film).card)
        #expect(cleanUp.tickedAndTouched(cache: cache).isEmpty)

        #expect(CardWorld.open(cards.film))
        let handle = try FileHandle(forWritingTo: cards.song)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("more".utf8))
        try handle.close()
        let touched = cleanUp.tickedAndTouched(cache: cache)
        #expect(Set(touched.map(\.name)) == [film, song])

        await cleanUp.renewOpened(touched, cache: cache) { await $0.current(under: home, now: later) }
        let opened = try cards.row(film)
        #expect(opened.isTicked && opened.card?.stamp != found.stamp)
        #expect(cleanUp.tickedAndTouched(cache: cache).map(\.name) == [song])
        let review = cleanUp.folderSelection(cache: cache, developer: cards.world.developer, found: cards.world.rows)
            .review(using: cards.world.trash)
        #expect(review?.requests.map(\.expectedStamp) == [opened.card?.stamp])
    }

    @Test func aListReadAgainMeanwhileKeepsItsOwnStamps() async throws {
        let cards = try await CardWorld()
        defer { cards.remove() }
        let cleanUp = cards.world.cleanUp, cache = cards.world.cache
        cards.toggle(try cards.row(film))
        #expect(CardWorld.open(cards.film))
        let touched = cleanUp.tickedAndTouched(cache: cache)
        #expect(touched.map(\.name) == [film])
        var stale = try #require(touched.first)
        stale.stamp = try #require(FolderTrashEngine.stamp(of: cards.song))
        await cleanUp.renewOpened(touched, cache: cache) { _ in
            cleanUp.debugInstall([try! CardWorld.file(cards.film, bytes: 3 * PickWorld.gb)])
            return stale
        }
        #expect(try cards.row(film).card?.stamp == FolderTrashEngine.stamp(of: cards.film))
    }

    @Test func aReviewOrMoveThatBeginsDuringTheReadLeavesTheCard() async throws {
        let cards = try await CardWorld()
        defer { cards.remove() }
        cards.start()
        let card = cards.model.cardID
        for current in [true, false] {
            cards.isCurrent = current
            cards.whileReading = { cards.model.isPaused = true }
            await cards.choose(.trash)
            #expect(cards.world.nothingTicked && cards.dropped == 0 && cards.toggled.isEmpty)
            #expect(cards.model.cardID == card && cards.showing == film && !cards.model.isReading)
            await cards.choose(.keep)
            cards.undo()
            #expect(cards.store.records.isEmpty && cards.model.cardID == card, "nothing answers behind a sheet")
            cards.model.isPaused = false
        }
        cards.whileReading = {}
        cards.isCurrent = true
        await cards.choose(.trash)
        #expect(cards.world.cleanUp.ticked == [cards.film.path], "and it can be chosen afterwards")
    }

    /// The check a move to Trash makes, months from now so that today's files are old enough.
    @Test func onlyTheSameFileIsCurrent() async throws {
        let cards = try await CardWorld()
        defer { cards.remove() }
        let later = Date().addingTimeInterval(200 * 86_400), home = cards.world.home
        let items = cards.cards
        for item in items {
            #expect(await item.current(under: home, now: later) == item, "\(item.name)")
            #expect(await item.current(under: home) == nil, "\(item.name) is too new")
        }
        let handle = try FileHandle(forWritingTo: cards.film)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("more".utf8))
        try handle.close()
        #expect(await items[0].current(under: home, now: later) == nil, "edited")
        try FileManager.default.removeItem(at: cards.song)
        #expect(await items[1].current(under: home, now: later) == nil, "gone")
        try Data("another".utf8).write(to: cards.song)
        #expect(await items[1].current(under: home, now: later) == nil, "another file under the same name")
    }

    @Test(arguments: [false, true]) func openingAFileIsNotAChange(_ inFolder: Bool) async throws {
        let cards = try await CardWorld()
        defer { cards.remove() }
        let later = Date().addingTimeInterval(200 * 86_400), home = cards.world.home
        let url = inFolder ? cards.film.deletingLastPathComponent() : cards.film
        var remaining = 100
        let live = try #require(FolderTrashEngine.observe(url, offering: .untouched, under: home, remaining: &remaining))
        let item = RoomSortItem(url: url, bytes: live.bytes, changedAt: live.newest, fileCount: live.files, kind: .media,
                                installer: false, stamp: live.stamp)
        try #require(CardWorld.open(cards.film))
        let opened = try #require(await item.current(under: home, now: later))
        #expect(opened.stamp != item.stamp && opened.id == item.id && opened.bytes == item.bytes)
        #expect(await opened.current(under: home, now: later) == opened)

        try Data("other words".utf8).write(to: cards.film, options: [])
        #expect(await item.current(under: home, now: later) == nil, "written to")
        try Data("one more".utf8).write(to: home.appendingPathComponent("Movies/second.mov"))
        #expect(await item.current(under: home, now: later) == nil)
    }

    @Test func nothingQueuesWhileAFileIsRead() async throws {
        let cards = try await CardWorld()
        defer { cards.remove() }
        cards.start()
        await cards.choose(.later)
        let card = cards.model.cardID
        var tries: [Task<Void, Never>] = []
        cards.whileReading = { [model = cards.model] in
            #expect(model.isReading)
            model.undo()
            for choice in [RoomSortSession.Choice.trash, .later, .keep] {
                tries.append(Task { await model.choose(choice, forCard: card) })
            }
        }
        await cards.model.choose(.trash, forCard: card)
        for one in tries { await one.value }
        #expect(cards.showing == installer && cards.toggled == [song])
        #expect(cards.store.records.isEmpty && !cards.model.isReading)
    }

    @Test func aCardThatLeftWhileItWasReadIsNotTicked() async throws {
        let cards = try await CardWorld()
        defer { cards.remove() }
        for current in [true, false] {
            cards.isCurrent = current
            cards.start()
            cards.whileReading = { cards.model.close() }
            await cards.choose(.trash)
            #expect(cards.world.nothingTicked && cards.dropped == 0 && cards.toggled.isEmpty)

            // The list went on without it.
            cards.start()
            cards.whileReading = { cards.model.listChanged(cards.rows.filter { $0.name != "film.mov" }) }
            await cards.model.choose(.trash, forCard: cards.model.cardID)
            #expect(cards.world.nothingTicked && cards.dropped == 0 && cards.showing == song)
        }
        cards.whileReading = {}
        cards.isCurrent = true
        await cards.choose(.trash)
        #expect(cards.world.cleanUp.ticked == [cards.song.path], "the next card answers again")
    }

    @Test func theLastCardReturnsToTheList() async throws {
        let cards = try await CardWorld()
        defer { cards.remove() }
        cards.start()
        for choice in [RoomSortSession.Choice.trash, .later, .keep] {
            #expect(!cards.model.isFinished)
            await cards.choose(choice)
        }
        #expect(cards.model.isFinished && cards.model.session.left == 0)
        #expect(cards.names == [song], "only the one set aside is there next time")
    }

    @Test func hiddenCardsCanStillBeChosen() async throws {
        let cards = try await CardWorld()
        defer { cards.remove() }
        let hide = RoomHideState(isOn: true)
        for item in cards.cards {
            let spoken = item.spoken(home: cards.world.home, now: .now, hide: hide)
            #expect(spoken == "File, hidden" && item.previewURL(hide: hide) == nil)
            let shown = RoomOneByOneWords(item, home: cards.world.home, now: .now)
            for (text, kind) in shown.masked {
                let hidden = RoomHideMask.display(text, kind: kind, hide: hide)
                #expect(hidden != text && !hidden.contains(item.name) && !hidden.contains(RoomFormat.gb(item.bytes)))
            }
            #expect(!shown.caution.contains(item.name))
        }
    }

    @Test func theCardSaysWhatTheFileIs() async throws {
        let cards = try await CardWorld()
        defer { cards.remove() }
        let own = RoomOneByOneWords(cards.cards[0], home: cards.world.home, now: .now)
        #expect(own.name == film && own.size == RoomFormat.gb(3 * PickWorld.gb) && own.place == "Movies")
        #expect(own.age == RoomCacheRow.unchangedNote(newest: cards.cards[0].changedAt, now: .now))
        #expect(own.caution == "This may be your only copy.")
        let old = RoomOneByOneWords(cards.cards[2], home: cards.world.home, now: .now)
        #expect(old.place == "Downloads" && old.caution == "An installer you can probably download again.")
    }
}
#endif
