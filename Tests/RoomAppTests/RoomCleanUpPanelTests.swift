import Foundation
import Testing
@testable import RoomApp
@testable import RoomCore

/// Clean Up's side panel. The first tests are the spec's "Cases to get right", one each.
struct RoomCleanUpPanelTests {
    private typealias State = RoomCleanUpPanelState
    private static let gb: Int64 = 1_000_000_000
    private var gb: Int64 { Self.gb }
    private let shown = RoomHideState.off, masked = RoomHideState(isOn: true)
    private let hundred = RoomSpaceAmount(wanted: 100 * gb)

    private func disk(free: Int64 = 64 * gb) -> RoomVolumeCapacity {
        RoomVolumeCapacity(capacityBytes: 494 * gb, freeBytes: free, device: 14)!
    }

    private func item(_ id: String, _ part: RoomCleanUpItem.Part, going: Int64, bytes: Int64? = nil, device: UInt64? = 14,
                      tickable: Bool = true, comesBack: Bool = true) -> RoomCleanUpItem {
        var item = RoomCleanUpItem(id: id, part: part, name: id, note: "", url: nil, bytes: bytes ?? max(going, Self.gb), goingBytes: going,
                                   kind: .developer, tickable: tickable, scannedDevice: device, comesBack: comesBack)
        if part == .untouched {
            item.card = RoomSortItem(url: URL(fileURLWithPath: "/sample/" + id), bytes: item.bytes, changedAt: .distantPast,
                                     fileCount: 1, kind: .media, installer: false,
                                     stamp: .init(device: 14, inode: 1, modifiedAt: .init(seconds: 1), changedAt: .init(seconds: 1),
                                                  isDirectory: false))
        }
        return item
    }

    /// 24 GB on this disk: 13 of caches and 11 of builds.
    private var ticked: [RoomCleanUpItem] { [item("caches", .caches, going: 13 * gb), item("builds", .builds, going: 11 * gb)] }

    /// Everything but Trash, which `state` adds from what waits.
    private let links: [RoomCleanUpPanelState.Help] = [.bigFiles(14), .share(6 * gb), .cloud]

    private func state(_ amount: RoomSpaceAmount?, items: [RoomCleanUpItem], disk: RoomVolumeCapacity? = nil, waiting: Int64 = 0,
                       reached: Int64? = nil, hasScan: Bool = true, canAdd: Bool = true, picked: Bool = false,
                       help: [RoomCleanUpPanelState.Help] = [], dockOpensTrash: Bool = false, hide: RoomHideState = .off) -> RoomCleanUpPanelState {
        let disk = disk ?? self.disk()
        return RoomCleanUpPanelState(amount: amount, reached: reached,
                                     reading: amount?.reading(disk: disk, items: items, waiting: waiting), disk: disk,
                                     hasScan: hasScan, canAdd: canAdd, picked: picked, places: items.filter(\.isTicked).count,
                                     help: help + (waiting > 0 ? [.trash(waiting)] : []), dockOpensTrash: dockOpensTrash, hide: hide)
    }

    private func receipt(_ device: UInt64?, bytes: Int64 = gb, state: RoomRestoreState = .ready) -> RoomActivity {
        RoomActivity(id: UUID(), date: .now, bytes: bytes, itemCount: 1, restoredCount: 0, errorCount: 0, canRestore: true,
                     seen: RoomTrashObservation(presentBytes: bytes, goneBytes: 0, restoredBytes: 0, canObserve: true),
                     title: "Cache", details: [.init(name: "Cache", path: "/cache", message: "", isRestored: false,
                                                     canRestore: true, bytes: bytes, device: device, restoreState: state)])
    }

    // MARK: Cases to get right

    @Test func noScanYet() {
        let before = state(nil, items: [], hasScan: false, canAdd: false)
        #expect(before.middle == .none && before.line == nil && before.help.isEmpty)
        let set = state(hundred, items: [], hasScan: false, canAdd: false, help: links)
        #expect(set.middle == .chosen(0, of: 36 * gb))
        #expect(set.pick == .noScan)
        #expect(State.noScanLine == "Pick for me waits for the scan.")
        // Nothing can be said to be short before Room has looked.
        #expect(!set.isShort && set.line == nil && set.help.isEmpty)
    }

    @Test func theAmountIsAlreadyFree() {
        let enough = state(hundred, items: ticked, disk: disk(free: 142 * gb), help: links)
        #expect(enough.line == "You have 142 GB free, that’s enough")
        #expect(enough.middle == .places(2), "the ring looks as it does without an amount")
        #expect(enough.pick == .nothingMissing && enough.help.isEmpty)
        let reading = hundred.reading(disk: disk(free: 142 * gb), items: ticked, waiting: 0)
        let selection = RoomCleanUpSelection(ticked)
        #expect(RoomCleanUpRing(selection, reading: reading, waiting: 0) == RoomCleanUpRing(selection, reading: nil, waiting: 0))
    }

    @Test func whatsTickedAlreadyCoversIt() throws {
        let items = [item("caches", .caches, going: 40 * gb)]
        let covered = state(hundred, items: items, help: links)
        #expect(covered.middle == .chosen(40 * gb, of: 36 * gb))
        #expect(covered.pick == .nothingMissing && covered.line == nil && covered.help.isEmpty)
        #expect(covered.spoken == "40 of 36 GB chosen")
        let ring = RoomCleanUpRing(.init(items), reading: hundred.reading(disk: disk(), items: items, waiting: 0), waiting: 0)
        #expect(ring.arcs == [.init(kind: .part(.caches), start: 0, end: 1)], "it stops when full")
    }

    @Test func nothingLeftToTick() {
        let short = state(hundred, items: ticked, canAdd: false, help: links)
        #expect(short.middle == .chosen(24 * gb, of: 36 * gb))
        #expect(short.pick == .nothingLeft && short.isShort && short.line == "12 GB short")
        #expect(short.help == links)
        let empty = state(hundred, items: [], canAdd: false, help: [.bigFiles(1)])
        #expect(empty.middle == .chosen(0, of: 36 * gb) && empty.line == "36 GB short" && empty.help == [.bigFiles(1)])
    }

    @Test func moreThanTheDiskHolds() {
        let capacity: Int64 = 494_384_795_648
        #expect(State.typed("900", capacityBytes: capacity) == 494 * gb)
        #expect(State.typed("2 TB", capacityBytes: capacity) == 494 * gb)
        #expect(State.typed("100", capacityBytes: capacity) == 100 * gb)
        #expect(State.typed("0", capacityBytes: capacity) == 0)
        // Whole gigabytes, as on the ruler, and never less than was asked for.
        #expect(State.typed("500 MB", capacityBytes: capacity) == gb)
        #expect(State.typed("a lot", capacityBytes: capacity) == nil)
        #expect(State.typed("", capacityBytes: capacity) == nil)
        #expect(State.stepped(490 * gb, up: true, capacityBytes: capacity) == 494 * gb)
        #expect(State.stepped(494 * gb, up: true, capacityBytes: capacity) == nil)
        #expect(State.stepped(100 * gb, up: false, capacityBytes: capacity) == 90 * gb)
        // Clear forgets the amount. The minus stops before that.
        #expect(State.stepped(10 * gb, up: false, capacityBytes: capacity) == nil)
        #expect(State.stepped(0, up: true, capacityBytes: capacity) == 10 * gb)
    }

    @Test func aTickOnAnotherDisk() {
        let items = ticked + [item("external", .untouched, going: 30 * gb, device: 42)]
        let mixed = state(hundred, items: items, canAdd: false)
        #expect(mixed.middle == .chosen(24 * gb, of: 36 * gb) && mixed.line == "12 GB short")
        // It stays in the group rows, as today.
        #expect(RoomCleanUpSelection(items).groups.map(\.bytes) == [13 * gb, 11 * gb, 30 * gb])
        let ring = RoomCleanUpRing(.init(items), reading: hundred.reading(disk: disk(), items: items, waiting: 0), waiting: 0)
        #expect(ring.arcs.map(\.kind) == [.part(.caches), .part(.builds)])
        // Something is ticked, so what waits in Trash doesn't take the ring over.
        let only = state(hundred, items: [items[2]], waiting: 4 * gb)
        #expect(only.middle == .chosen(0, of: 36 * gb) && !only.waitsInTrash)
    }

    @Test func aNewScanFinishes() {
        let during = state(hundred, items: [], hasScan: false, canAdd: false)
        let after = state(hundred, items: ticked)
        #expect(during.middle == .chosen(0, of: 36 * gb) && during.pick == .noScan)
        #expect(after.middle == .chosen(24 * gb, of: 36 * gb) && after.pick == .ready)
    }

    @Test func somethingDidntMove() {
        // The caches went to Trash. The builds stayed ticked in the list.
        let after = state(hundred, items: [ticked[1]], waiting: 13 * gb)
        #expect(after.middle == .chosen(11 * gb, of: 36 * gb))
        #expect(after.help == [.trash(13 * gb)] && !after.waitsInTrash)
    }

    @Test func hideIsOn() {
        let hidden = state(hundred, items: ticked, canAdd: true, hide: masked)
        #expect(hidden.pick == .hidden && hidden.middle == .none)
        #expect(state(hundred, items: ticked, canAdd: true, picked: true, hide: masked).pick == .hidden)
    }

    @Test func theAppStoreEdition() {
        let offered = State.offers(bigFiles: 0, share: 0, cloud: false, waiting: 0, store: true)
        let short = state(hundred, items: ticked, canAdd: false, help: offered)
        #expect(short.pick == .nothingLeft && short.line == "12 GB short")
        #expect(short.help.map { $0.title(store: true) } == ["See large files on Disk Map ›"])
        #expect(state(hundred, items: ticked).pick == .ready)
    }

    @Test func theSmallestWindow() {
        #expect(RoomTokens.CleanUp.panelWidth(in: 640) == 224)
        #expect(RoomTokens.CleanUp.panelWidth(in: 900) == 252)
        #expect(RoomTokens.CleanUp.panelWidth(in: 1_600) == 272)
        // The ring gives way down to its smallest size. After that the panel scrolls.
        #expect(RoomTokens.CleanUp.ringSide(in: CGSize(width: 224, height: 300), besides: 260) == RoomTokens.CleanUp.ringSides.lowerBound)
        #expect(RoomTokens.CleanUp.ringSide(in: CGSize(width: 224, height: 400), besides: 230) == 170)
        #expect(RoomTokens.CleanUp.ringSide(in: CGSize(width: 272, height: 900), besides: 200) == RoomTokens.CleanUp.ringSides.upperBound)
    }

    // MARK: The ring and its line

    @Test func theLineIsTheRingsOwnGap() {
        // 35.96 GB needed and 12.44 ticked: what's left is counted from the figures people see.
        let free = 64 * gb + 40_000_000
        let items = [item("caches", .caches, going: 9_140_000_000), item("builds", .builds, going: 3_300_000_000)]
        let short = state(hundred, items: items, disk: disk(free: free), canAdd: false)
        #expect(short.middle == .chosen(12_400_000_000, of: 36 * gb))
        #expect(short.line == "23.6 GB short")
        #expect(short.spoken == "12.4 of 36 GB chosen, 23.6 GB missing")
        // Covered by less than a tenth reads as covered, and missing by less than that still reads as missing.
        let covers = state(hundred, items: [item("a", .caches, going: 35_970_000_000)], disk: disk(free: free))
        #expect(covers.middle == .chosen(36 * gb, of: 36 * gb) && covers.pick == .nothingMissing)
        let misses = state(hundred, items: [item("a", .caches, going: 35_950_000_000)], disk: disk(free: free), canAdd: false)
        #expect(misses.line == "0.1 GB short")
        // The ring counts in one unit, however small or large the amount is.
        let small = state(RoomSpaceAmount(wanted: 64 * gb + 800_000_000), items: [item("a", .caches, going: 300_000_000)], canAdd: false)
        #expect(small.spoken == "0.3 of 0.8 GB chosen, 0.5 GB missing")
    }

    @Test func ticksAndTrashShareTheRing() {
        let shared = state(hundred, items: ticked, waiting: 4 * gb, canAdd: false)
        #expect(shared.middle == .chosen(24 * gb, of: 36 * gb))
        #expect(shared.line == "8 GB short" && shared.help == [.trash(4 * gb)])
        #expect(shared.help.map { $0.title(store: false) } == ["4 GB is waiting in Trash ›"])
        #expect(shared.spoken == "24 of 36 GB chosen, 4 GB in Trash, 8 GB missing")
        let selection = RoomCleanUpSelection(ticked)
        let ring = RoomCleanUpRing(selection, reading: hundred.reading(disk: disk(), items: ticked, waiting: 4 * gb), waiting: 4 * gb)
        #expect(ring.arcs.map(\.kind) == [.part(.caches), .part(.builds), .trash])
        #expect(ring.arcs.map { Int(($0.end * 36).rounded()) } == [13, 24, 28])
        // Before Room has run out of things to add, Trash still has its line.
        let going = state(hundred, items: ticked, waiting: 4 * gb, help: links)
        #expect(going.pick == .ready && going.line == nil && going.help == [.trash(4 * gb)])
        // Without an amount the ring is made of the ticks alone, as today.
        #expect(state(nil, items: ticked, waiting: 4 * gb).help.isEmpty)
        #expect(RoomCleanUpRing(selection, reading: nil, waiting: 4 * gb).arcs.map(\.kind) == [.part(.caches), .part(.builds)])
    }

    @Test(arguments: [false, true]) func afterAMoveThePanelLeadsToTrash(withAmount: Bool) {
        let amount = withAmount ? hundred : nil
        let moved = state(amount, items: [], waiting: 28 * gb)
        #expect(moved.waitsInTrash && moved.opensTrash)
        #expect(moved.middle == .inTrash(28 * gb) && moved.spoken == "28 GB in Trash")
        #expect(moved.trashLine == "You have 64 GB free now, up to 92 GB after that.")
        #expect(moved.help.isEmpty, "the panel says it already")
        let ring = RoomCleanUpRing(.init([]), reading: amount?.reading(disk: disk(), items: [], waiting: 28 * gb), waiting: 28 * gb)
        #expect(ring.arcs == [.init(kind: .trash, start: 0, end: withAmount ? 28.0 / 36 : 1)])
        let left = state(amount, items: [], waiting: 28 * gb, canAdd: false)
        #expect(left.line == (withAmount ? "8 GB short" : nil))
        // Too little to change the figure.
        #expect(state(amount, items: [], waiting: 20_000_000).trashLine == "You have 64 GB free now.")
    }

    @Test func openTrashIsNeverThereTwice() {
        let dock = RoomCachesDock.make(.init(hasReport: true, movedWithNothingLeft: true, waitingBytes: 28 * gb))
        #expect(dock.main == .trash)
        let moved = state(nil, items: [], waiting: 28 * gb, dockOpensTrash: dock.main == .trash)
        #expect(moved.waitsInTrash && !moved.opensTrash)
    }

    @Test func putBackTakesTheOneMoveThatWaits() {
        let here = receipt(14), other = receipt(42), occupied = receipt(14, state: .occupied)
        #expect([here, other, receipt(nil)].waiting(on: disk()) == [here])
        #expect([here].waiting(on: nil).isEmpty)
        #expect(State.putBack([here]) == here)
        #expect(State.putBack([here, receipt(14)]) == nil)
        // History says why this one can't go back.
        #expect(State.putBack([occupied]) == nil)
    }

    @Test func undoAndTheLinksShowTogether() {
        let picked = state(hundred, items: ticked, canAdd: false, picked: true, help: links)
        #expect(picked.undoes && picked.pick == .nothingLeft && picked.line == "12 GB short" && picked.help.count == 3)
        // `picked` is the model's own answer. Without it nothing brings Undo back.
        #expect(!state(hundred, items: ticked, picked: false).undoes)
        let enough = state(hundred, items: [item("a", .caches, going: 40 * gb)], picked: true)
        #expect(enough.undoes && enough.pick == .nothingMissing)
    }

    @Test func aLargerAmountCanBePickedForAgain() {
        // 24 GB covered the first amount. The next one needs 86.
        let more = state(RoomSpaceAmount(wanted: 150 * gb), items: ticked, canAdd: true, picked: true)
        #expect(more.pick == .ready && more.undoes, "the first pick can still be taken back")
        #expect(state(RoomSpaceAmount(wanted: 150 * gb), items: ticked, picked: true, hide: masked).undoes == false)
    }

    @Test func everyFigureInThePanelIsCutTheSameWay() {
        #expect(State.size(9_160_000_000) == "9.1 GB" && State.size(3_360_000_000) == "3.3 GB")
        let items = [item("caches", .caches, going: 9_160_000_000), item("builds", .builds, going: 3_360_000_000)]
        #expect(state(hundred, items: items).middle == .chosen(12_400_000_000, of: 36 * gb))
        let waits = state(hundred, items: [], waiting: 27_960_000_000, canAdd: false)
        #expect(waits.middle == .inTrash(27_900_000_000) && waits.spoken == "27.9 GB in Trash" && waits.line == "8.1 GB short")
        #expect(state(nil, items: [], waiting: 950_000_000).middle == .inTrash(950_000_000), "under a gigabyte nothing is cut")
    }

    @Test func reachingItSaysWhatIsFree() {
        #expect(state(nil, items: [], disk: disk(free: 100 * gb), reached: 100 * gb).line == "You have 100 GB free")
        #expect(state(nil, items: [], disk: disk(free: 103 * gb), reached: 100 * gb).line == "You have 103 GB free")
        #expect(state(nil, items: [], disk: disk(free: 90 * gb), reached: 100 * gb).line == nil)
    }

    @Test func shortfallLinksAppearOnlyWhenTheyWouldHelp() {
        #expect(state(hundred, items: ticked, canAdd: false).help.isEmpty)
        #expect(state(hundred, items: ticked, waiting: 4 * gb, canAdd: true, help: links).help == [.trash(4 * gb)])
        #expect(state(nil, items: ticked, canAdd: false, help: links).help.isEmpty)
        let items = [item("film", .untouched, going: 0), item("folder", .untouched, going: 0), item("going", .untouched, going: gb),
                     item("elsewhere", .untouched, going: 0, device: 42), item("map only", .untouched, going: 0, tickable: false),
                     item("cache", .caches, going: 0)]
        #expect(State.bigFiles(items, on: disk()) == 2)
        var kept = item("kept", .untouched, going: 0)
        kept.keptUntil = .now
        #expect(State.bigFiles(items + [kept], on: disk()) == 2)
        #expect((links + [.trash(4 * gb)]).map { $0.title(store: false) } == [
            "Go through 14 big files ›", "Share space, up to 6 GB ›", "See iCloud downloads ›", "4 GB is waiting in Trash ›"])
        #expect(State.Help.bigFiles(1).title(store: false) == "Go through 1 big file ›")
        #expect(State.offers(bigFiles: 14, share: 6 * gb, cloud: true, waiting: 4 * gb, store: false) == links + [.trash(4 * gb)])
        #expect(State.offers(bigFiles: 0, share: 0, cloud: false, waiting: 0, store: false).isEmpty)
        #expect(State.offers(bigFiles: nil, share: 0, cloud: false, waiting: 0, store: true).isEmpty)
    }

    @Test func theStoreEditionPointsToDiskMap() {
        #expect(State.Help.bigFiles(0).title(store: true) == "See large files on Disk Map ›")
        #expect(State.Help.bigFiles(14).title(store: true) == "See large files on Disk Map ›")
        #if ROOM_APP_STORE
        #expect(State.Help.bigFiles(14).title() == "See large files on Disk Map ›")
        #else
        #expect(State.Help.bigFiles(14).title() == "Go through 14 big files ›")
        #endif
    }

    @Test func hiddenShowsNoFigureAnywhere() {
        let states = [
            state(hundred, items: ticked, waiting: 4 * gb, canAdd: false, help: links, hide: masked),
            state(hundred, items: [], waiting: 28 * gb, hide: masked),
            state(nil, items: [], waiting: 28 * gb, hide: masked),
            state(hundred, items: [], disk: disk(free: 142 * gb), hide: masked),
            state(nil, items: [], disk: disk(free: 142 * gb), reached: 100 * gb, hide: masked),
            state(nil, items: ticked, hide: masked),
        ]
        for state in states {
            #expect(state.middle == .none && state.line == nil && state.trashLine == nil && state.help.isEmpty)
            #expect(state.spoken == nil && !state.isShort)
        }
        // What waits can still be put back or looked at.
        #expect(states[2].waitsInTrash && states[2].opensTrash)
        // Held down, the button shows everything again.
        #expect(state(nil, items: ticked, hide: RoomHideState(isOn: true, isPeeking: true)).middle == .places(2))
    }

    // MARK: The line under the headline

    private func supporting(_ items: [RoomCleanUpItem]) -> String {
        RoomCachesWords.make(.init(hasReport: true, foundBytes: 40 * gb, selectedBytes: RoomCleanUpList.goingBytes(items),
                                   freeBytes: 64 * gb, disk: disk(), selectedDevice: 14,
                                   allComesBack: RoomCleanUpList.allComesBack(items))).supporting
    }

    @Test func theLineSaysNothingOfYoursIsTicked() {
        let sentence = "Things that rebuild or download again. None of your own files are ticked."
        #expect(supporting(ticked) == sentence)
        // What isn't ticked doesn't matter.
        #expect(supporting(ticked + [item("film", .untouched, going: 0, comesBack: false)]) == sentence)
        #expect(supporting([item("film", .untouched, going: 0, comesBack: false)]) == "Pick what you no longer need")
    }

    @Test func anUnknownItemKeepsTodaysLine() {
        let today = "64 GB free now. Up to 89 GB once you empty Trash"
        #expect(supporting(ticked + [item("unknown", .caches, going: gb, comesBack: false)]) == today)
        #expect(supporting(ticked + [item("film", .untouched, going: gb, comesBack: false)]) == today)
    }

    @Test func aGuessNeverCountsAsComingBack() {
        #expect(RoomLossLabel(loss: .rebuilds, proof: .rule).comesBack)
        #expect(RoomLossLabel(loss: .downloadsAgain, proof: .cacheFolder).comesBack)
        #expect(!RoomLossLabel(loss: .rebuilds, proof: .guess).comesBack)
        #expect(!RoomLossLabel(loss: .rebuilds).comesBack)
        #expect(!RoomLossLabel(loss: .goneForGood, proof: .rule).comesBack)
        #expect(!RoomLossLabel(loss: .unknown).comesBack)
    }
}

/// The amount field: what each way into and out of it leaves behind.
struct RoomAmountDraftTests {
    private let gb: Int64 = 1_000_000_000, capacity: Int64 = 494_384_795_648

    private func typing(_ text: String, from amount: Int64?) -> RoomAmountDraft {
        var draft = RoomAmountDraft()
        draft.amountChanged(to: amount)
        draft.begin(amount)
        draft.text = text
        return draft
    }

    @Test func typingIsFollowed() {
        var draft = typing("100", from: nil)
        #expect(draft.follow(nil, capacityBytes: capacity) == 100 * gb)
        // The amount comes back from the model while more is typed. It leaves the text alone.
        draft.text = "1005"
        draft.amountChanged(to: 100 * gb)
        #expect(draft.text == "1005")
        draft.text = "120.5"
        #expect(draft.follow(100 * gb, capacityBytes: capacity) == 121 * gb && draft.text == "120.5")
        #expect(draft.end(121 * gb, capacityBytes: capacity) == 121 * gb && draft.text == "121")
        draft.begin(121 * gb)
        draft.text = "0"
        #expect(draft.follow(121 * gb, capacityBytes: capacity) == nil)
    }

    @Test func leavingTakesWhatIsInTheField() {
        var typed = typing("2 TB", from: 100 * gb)
        #expect(typed.end(100 * gb, capacityBytes: capacity) == 494 * gb && typed.text == "494")
        var erased = typing(" ", from: 100 * gb)
        #expect(erased.end(100 * gb, capacityBytes: capacity) == nil && erased.text.isEmpty)
        var nonsense = typing("a lot", from: 100 * gb)
        #expect(nonsense.end(100 * gb, capacityBytes: capacity) == 100 * gb && nonsense.text == "100")
        // Left once, it has nothing more to say.
        #expect(erased.end(80 * gb, capacityBytes: capacity) == 80 * gb)
    }

    @Test func escapeGoesBack() {
        var draft = typing("300", from: 100 * gb)
        _ = draft.follow(100 * gb, capacityBytes: capacity)
        #expect(draft.revert() == 100 * gb && draft.text == "100" && !draft.isTyping)
        var empty = typing("300", from: nil)
        #expect(empty.revert() == nil && empty.text.isEmpty)
    }

    @Test func anAmountReachedWithTheCursorInTheFieldStaysForgotten() {
        var draft = typing("100", from: nil)
        _ = draft.follow(nil, capacityBytes: capacity)
        draft.amountChanged(to: 100 * gb)
        draft.amountChanged(to: nil)
        #expect(draft.text.isEmpty)
        var escaped = draft
        #expect(escaped.revert() == nil)
        #expect(draft.end(nil, capacityBytes: capacity) == nil)
        // A link's amount wins over a half-typed one.
        var linked = typing("3", from: 100 * gb)
        linked.amountChanged(to: 250 * gb)
        #expect(linked.text == "250" && linked.end(250 * gb, capacityBytes: capacity) == 250 * gb)
    }

    @Test func theStepsGoFromWhatIsShown() {
        #expect(typing("100", from: nil).stepped(nil, up: true, capacityBytes: capacity) == 110 * gb)
        #expect(typing("a lot", from: 50 * gb).stepped(50 * gb, up: false, capacityBytes: capacity) == 40 * gb)
        #expect(RoomAmountDraft().stepped(nil, up: true, capacityBytes: capacity) == 10 * gb)
    }

    @Test func nothingIsPickedForAnAmountNobodySees() {
        #expect(!typing("", from: 100 * gb).isAmount && !typing("a lot", from: 100 * gb).isAmount)
        #expect(typing("90", from: 100 * gb).isAmount)
        #expect(RoomAmountDraft().isAmount, "the field isn't in use")
    }
}

/// The same panel over a checked home in a temporary folder.
@MainActor
struct RoomCleanUpPanelWorldTests {
    private let gb = PickWorld.gb

    @Test func thePanelAsksWhatAPickWouldAdd() async throws {
        let world = try await PickWorld()
        defer { world.remove() }
        world.wantMuch()
        #expect(world.canAdd)
        await world.pick()
        #expect(world.cleanUp.lastPick == world.pickable)
        #expect(!world.canAdd, "everything there is was added")
        world.undo()
        #expect(world.canAdd)
    }

    @Test func whatWasUntickedByHandIsNothingToAdd() async throws {
        let world = try await PickWorld()
        defer { world.remove() }
        world.wantMuch()
        await world.pick()
        world.cache.toggleSelection(id: "go")
        #expect(!world.canUndo && !world.canAdd)
    }

    @Test func keepDependenciesShowsOnlyWhileItsOn() async throws {
        let world = try await PickWorld()
        defer { world.remove() }
        world.developer.keepDependencies = true
        #expect(!world.holdsDependencies, "without an amount nothing needs explaining")
        world.wantMuch()
        #if ROOM_APP_STORE
        // Its caches here rebuild, and it can't move a project's folders.
        #expect(!world.holdsDependencies)
        #else
        #expect(world.holdsDependencies)
        await world.pick()
        #expect(!world.projectTicked && world.holdsDependencies)
        #expect(!world.canAdd)
        world.developer.keepDependencies = false
        #expect(!world.holdsDependencies)
        #expect(world.canAdd, "the project may go again")
        #endif
    }

    @Test func aNewScanKeepsTheAmount() async throws {
        let world = try await PickWorld()
        defer { world.remove() }
        world.wantMuch()
        let amount = try #require(world.cleanUp.amount)
        await world.pick()
        world.cache.debugInstall(await world.engine.scan())
        #expect(world.cleanUp.amount == amount && !world.canUndo)
    }

    /// The view asks again only when this changes, so each of these must change it.
    @Test func whateverChangesTheAnswerChangesTheQuestion() async throws {
        let world = try await PickWorld()
        defer { world.remove() }
        #expect(world.question() == nil, "without an amount there is nothing to ask")
        world.wantMuch()
        var last = try #require(world.question())
        let kept = RoomSortItem(url: world.installer, bytes: gb, changedAt: .distantPast, fileCount: 1, kind: .documents,
                                installer: true, stamp: .init(device: 1, inode: 2, modifiedAt: .init(seconds: 100),
                                                              changedAt: .init(seconds: 100), isDirectory: false))
        func changed(_ what: String, _ change: () async throws -> Void) async throws {
            #expect(world.question() == last, "nothing changed before: \(what)")
            try await change()
            let next = try #require(world.question())
            #expect(next != last, "\(what)")
            last = next
        }
        // How large the amount is changes nothing.
        world.cleanUp.setAmount(60 * gb, disk: world.disk)
        try await changed("a tick") { world.cache.toggleSelection(id: "go") }
        try await changed("Keep dependencies") { world.developer.keepDependencies.toggle() }
        try await changed("a new scan") { world.cache.debugInstall(await world.engine.scan()) }
        try await changed("a pick") { await world.pick() }
        #expect(world.question(keeps: [.init(kept, keptAt: .now)]) != last)
    }

    enum Change: CaseIterable { case tick, otherAmount, newScan, move }

    @Test(arguments: Change.allCases) func whatIsInUseIsRememberedUntilSomethingChanges(_ change: Change) async throws {
        let world = try await PickWorld()
        defer { world.remove() }
        world.search.running.withLock { $0 = ["sampletool"] }
        world.wantMuch()
        #expect(world.canAdd, "what the scan found is all it looks at")
        await world.pick()
        #expect(world.cache.selection.isEmpty && world.cleanUp.lastPick == world.pickable.subtracting(["go", "ccache"]))
        #expect(!world.canAdd)
        switch change {
        case .tick: world.cache.toggleSelection(id: "go")
        case .otherAmount: world.cleanUp.setAmount(40 * gb, disk: world.disk)
        case .newScan:
            // A scan sees open tools itself, so theirs can go only once they are closed.
            world.search.running.withLock { $0 = [] }
            world.cache.debugInstall(await world.engine.scan())
            world.untickAll()
        case .move: world.cleanUp.forgetPick()
        }
        #expect(world.canAdd)
    }

    @Test func aWholeDerivedDataKeepsTodaysLine() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let cleanUp = RoomCleanUpModel()
        let developer = RoomDeveloperModel(unreferencedStore: .init(directory: home), home: home)
        for (rule, comesBack) in [("go-build", true), ("claude-debug", false), ("nobody-knows", false), ("xcode-derived", false)] {
            let entry = CacheEntry(id: UUID(), url: home.appendingPathComponent("entry"), name: "entry", byteCount: gb,
                                   modifiedAt: .distantPast, eligibility: .eligible, fileCount: 1)
            let group = CacheGroup(id: rule, title: rule, subtitle: "", symbol: "folder", category: "developer",
                                   rootURL: home, consequence: "", entries: [entry], issues: [])
            let cache = RoomViewModel(engine: CacheEngine(configuration: .init(roots: [], homeDirectory: home),
                                                          activityDirectory: home.appendingPathComponent("Receipts")))
            cache.debugInstall(.init(id: UUID(), scannedAt: Date(), groups: [group], protectedData: [], issues: [],
                                     volume: .init(totalBytes: 10 * gb, availableBytes: gb), cancelled: false))
            let id = try #require(cache.sources.first?.id)
            if !cache.selection.contains(id) { cache.toggleSelection(id: id) }
            let items = cleanUp.items(cache: cache, developer: developer, folderTrash: nil, home: home)
            try #require(items.filter(\.isTicked).isEmpty == false)
            #expect(RoomCleanUpList.allComesBack(items) == comesBack, "\(rule)")
        }
    }

    @Test func whatIsTickedInEachPlaceComesBackOrNot() async throws {
        let world = try await PickWorld()
        defer { world.remove() }
        func ticked() -> [RoomCleanUpItem] {
            world.cleanUp.items(cache: world.cache, developer: world.developer, folderTrash: world.trash, home: world.home)
        }
        #expect(!RoomCleanUpList.allComesBack(ticked()), "nothing is ticked")
        world.cache.toggleSelection(id: "go")
        #expect(RoomCleanUpList.allComesBack(ticked()))
        #if !ROOM_APP_STORE
        world.developer.toggleBuildFolders(world.project.path)
        #expect(RoomCleanUpList.allComesBack(ticked()), "an old build comes back too")
        world.cache.found.toggle(try #require(world.row))
        #expect(!RoomCleanUpList.allComesBack(ticked()), "an installer is the person's own file")
        #endif
    }
}
