import AppKit
import Foundation
import SwiftUI
import Testing
@testable import RoomApp
@testable import RoomCore

/// A test process has no active app, and SwiftUI gives nothing the keys outside a key window.
private final class KeyWindow: NSWindow {
    override var isKeyWindow: Bool { true }
}

/// The window's side of a door, over a checked home in a temporary folder.
@MainActor
private final class DoorWindow {
    let world: PickWorld
    let insights: RoomInsightsModel
    let navigation: RoomWindowNavigation
    let defaults: UserDefaults
    let keeps: RoomSortStore
    var hidden = false
    private let suite = roomTestSuite(UUID().uuidString)

    init() async throws {
        world = try await PickWorld()
        defaults = try #require(UserDefaults(suiteName: suite))
        let state = RoomStateStore(directory: world.home.appendingPathComponent("State"))
        insights = RoomInsightsModel(access: RoomFileAccess(defaults: defaults), treeStore: RoomTreeStore(state: state),
                                     folderPicker: { _, _, _, _ in nil }, capacityReader: { [world] in world.disk },
                                     homeDirectory: world.home)
        insights.refreshDiskCapacity()
        navigation = RoomWindowNavigation(defaults: defaults)
        navigation.select(.memory)
        keeps = RoomSortStore(writer: RoomStateWriter(store: state))
    }

    func remove() {
        world.remove()
        UserDefaults().removePersistentDomain(forName: suite)
    }

    func take() {
        guard let request = insights.takeCleanUpRequest(whenAvailable: true) else { return }
        world.cleanUp.take(request, disk: world.disk, navigation: navigation)
    }

    func follow(_ link: String) throws {
        try #require(URL(string: link).flatMap(RoomURLRoute.init(url:))).follow(navigation: navigation, insights: insights)
    }

    var overview: RoomOverviewScreen {
        RoomOverviewScreen(insights: insights, navigate: { self.navigation.select($0) }, refresh: {}, cacheModel: world.cache,
                           couldGo: world.cleanUp.items(cache: world.cache, developer: world.developer, folderTrash: world.trash,
                                                        home: world.home), leadsToCleanUp: true)
    }

    /// Clean Up on screen, off the desktop's sight, counting what it opens.
    func showCleanUp(opened: @escaping () -> Void) -> NSWindow {
        _ = NSApplication.shared
        let window = KeyWindow(contentRect: NSRect(x: 100, y: 100, width: 1000, height: 700),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.contentView = NSHostingView(rootView: RoomCachesView(
            model: world.cache, review: opened, inspect: { _ in }, showHidden: {}, restore: { _ in },
            cleanUp: world.cleanUp, developer: world.developer, insights: insights, folderTrash: world.trash, check: {},
            keeps: keeps)
            .environment(\.roomDisk, world.disk)
            .environment(\.roomHide, RoomHideState(isOn: hidden)))
        window.orderBack(nil)
        return window
    }

    #if !ROOM_APP_STORE
    /// Two files of the person's own, beside the installer.
    func addFiles() throws {
        world.cleanUp.debugInstall(try ["Movies/film.mov": 3 * PickWorld.gb, "Music/song.wav": 2 * PickWorld.gb].map { path, bytes in
            let url = world.home.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(path.utf8).write(to: url)
            var item = UntouchedItem(url: url, bytes: bytes, changedAt: .now.addingTimeInterval(-400 * 86_400), isDirectory: false)
            item.stamp = FolderTrashEngine.stamp(of: url)
            return item
        })
    }

    /// The window's search for big files, over the map it has.
    func look() async {
        await world.cleanUp.look(in: insights.homeTree, home: world.home, excluding: world.cache.untouchedExclusions,
                                 inTrash: [], keeps: { self.keeps.records }, scopes: [])
    }

    func ask() {
        insights.requestedCleanUp = .oneByOne
        take()
    }

    var kept: [String] { keeps.records.map { URL(fileURLWithPath: $0.path).lastPathComponent } }
    var own: [String] { world.cleanUp.untouched.map(\.url.lastPathComponent).sorted() }
    #endif
}

#if !ROOM_APP_STORE
private extension NSWindow {
    /// The card holds the only view in Clean Up that listens for sideways swipes.
    var showsCard: Bool {
        func listens(_ view: NSView) -> Bool { view is RoomSortScrollGesture.Monitor || view.subviews.contains(where: listens) }
        return contentView.map(listens) ?? false
    }

    /// Time for the view to take in a change, its fade included.
    func settle() async { try? await Task.sleep(for: .milliseconds(400)) }
}

private enum CardKey: UInt16 {
    case left = 123, right, down, escape = 53, undo = 6

    @MainActor func press(in window: NSWindow) throws {
        let characters = switch self {
        case .left: "\u{F702}"
        case .right: "\u{F703}"
        case .down: "\u{F701}"
        case .escape: "\u{1B}"
        case .undo: "z"
        }
        let flags: NSEvent.ModifierFlags = switch self {
        case .left, .right, .down: [.numericPad, .function]
        case .escape: []
        case .undo: .command
        }
        let key = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: rawValue))
        if !window.performKeyEquivalent(with: key) { window.sendEvent(key) }
    }
}
#endif

@MainActor
struct RoomCleanUpRequestTests {
    private let gb = PickWorld.gb

    enum Door: CaseIterable { case menuBarGoal, build, shortcut, link }

    @Test(arguments: Door.allCases) func everyDoorFillsTheAmountAndTicksNothing(_ door: Door) async throws {
        let window = try await DoorWindow()
        defer { window.remove() }
        let world = window.world
        try #require(world.nothingTicked)
        for ticked in [false, true] {
            if ticked { world.cache.setSelection(id: "go", selected: true) }
            let ticks = world.ticks
            world.cleanUp.setAmount(nil, disk: world.disk)
            window.navigation.select(.memory)
            switch door {
            case .menuBarGoal:
                RoomMenuBarView(insights: window.insights, cacheModel: world.cache, rooms: RoomRoomsModel(),
                                openRoom: {}, showSettings: {}).openMakeRoom(goal: 11 * gb)
            case .build:
                window.overview.makeRoom(for: RoomBuildNeed(project: "/p/Room", bytes: 8_200_000_000, at: .now))
            case .shortcut:
                let intent = RoomMakeRoomIntent()
                intent.gigabytes = 11
                intent.route.follow(navigation: window.navigation, insights: window.insights)
            case .link:
                try window.follow("room://make-room?free=11")
            }
            #expect(window.insights.requestedCleanUp == .amount(11 * gb), "a door only asks")
            #expect(world.cleanUp.amount == nil && window.navigation.destination == .memory)

            window.take()
            #expect(world.cleanUp.amount == RoomSpaceAmount(wanted: 11 * gb))
            #expect(window.navigation.destination == .clean)
            #expect(world.ticks == ticks)
            #expect(world.cache.untickedByHand.isEmpty && !world.cleanUp.reviewRequested)
            #expect(window.insights.requestedCleanUp == nil)
        }
    }

    @Test func aDoorOpenedTwiceAsksTheSameTwice() async throws {
        let window = try await DoorWindow()
        defer { window.remove() }
        for _ in 0..<2 {
            try window.follow("room://make-room?free=11")
            window.take()
            #expect(window.world.cleanUp.amount == RoomSpaceAmount(wanted: 11 * gb))
            #expect(window.navigation.destination == .clean && window.world.nothingTicked)
        }
    }

    @Test func aLinkWithoutANumberKeepsTheAmount() async throws {
        let window = try await DoorWindow()
        defer { window.remove() }
        window.world.cleanUp.setAmount(30 * gb, disk: window.world.disk)
        try window.follow("room://make-room")
        #expect(window.insights.requestedCleanUp == .amount(nil))
        window.take()
        #expect(window.world.cleanUp.amount == RoomSpaceAmount(wanted: 30 * gb))
        #expect(window.navigation.destination == .clean)
    }

    @Test func aLinkForMoreThanTheDiskStopsAtTheDisk() async throws {
        let window = try await DoorWindow()
        defer { window.remove() }
        try window.follow("room://make-room?free=100000")
        window.take()
        #expect(window.world.cleanUp.amount == RoomSpaceAmount(wanted: 100 * gb))
    }

    private func root(_ model: RoomViewModel, _ insights: RoomInsightsModel) -> RoomRootView {
        #if ROOM_APP_STORE
        RoomRootView(model: model, insights: insights, memoryActions: MemoryActionsModel(),
                     rooms: RoomRoomsModel(), navigation: RoomWindowNavigation())
        #else
        RoomRootView(model: model, insights: insights, memoryActions: MemoryActionsModel(),
                     rooms: RoomRoomsModel(), navigation: RoomWindowNavigation(), agentWork: AgentWorkModel())
        #endif
    }

    @Test func aRequestWaitsForTheReviewAndTheScan() {
        typealias Availability = RoomCommandBar.Availability
        #expect(Availability().canShowCleanUp)
        #expect(Availability(hide: .init(isOn: true)).canShowCleanUp, "the panel masks the amount")
        #expect(!Availability(canOpenFlows: false).canShowCleanUp, "a review or a sheet is open")
        #expect(!Availability(overviewScanVisible: true).canShowCleanUp)
        #expect(!Availability(cleanUpScanning: true).canShowCleanUp)
        #expect(!Availability(isMoving: true).canShowCleanUp)

        let board = RoomScanEverything()
        board.sources = [.caches: .init(unavailable: { nil }, start: {}, stop: {}, read: { _ in .init(finished: true) })]
        RoomScanEverything.debugInjected = board
        defer { board.dismiss(); RoomScanEverything.debugInjected = nil }
        let insights = RoomInsightsModel()
        insights.requestedCleanUp = .amount(20 * gb)
        let busy = RoomViewModel()
        busy.debugScanning(done: 1, total: 2)
        #expect(!root(busy, insights).canTakeCleanUpRequest)
        let idle = root(RoomViewModel(), insights)
        board.start()
        #expect(board.isPresented && !board.isRunning)
        #expect(insights.takeCleanUpRequest(whenAvailable: idle.canTakeCleanUpRequest) == nil)
        #expect(insights.requestedCleanUp == .amount(20 * gb), "it waits")
        board.dismiss()
        #expect(insights.takeCleanUpRequest(whenAvailable: idle.canTakeCleanUpRequest) == .amount(20 * gb))
        #expect(insights.takeCleanUpRequest(whenAvailable: true) == nil)
    }

    @Test func overviewsButtonOpensTheReview() async throws {
        let window = try await DoorWindow()
        defer { window.remove() }
        let world = window.world
        world.cache.setSelection(id: "go", selected: true)
        let button = window.overview.dockMain(running: false)
        #expect(button.title == "Review" && button.figure == RoomFormat.gb(world.cache.selectedBytes))
        #expect(button.enabled && !button.waiting)
        button.perform()
        #expect(window.insights.requestedCleanUp == .review)
        #expect(window.navigation.destination == .memory, "the request shows Clean Up, not the button")
        window.take()
        #expect(window.navigation.destination == .clean)

        var opened = 0
        let ticks = world.ticks
        let shown = window.showCleanUp { opened += 1 }
        defer { shown.close() }
        #expect(await RoomTestWait.until { opened == 1 })
        #expect(world.ticks == ticks && world.cleanUp.amount == nil)
    }

    @Test func bothReviewButtonsSayTheSame() {
        let shown = RoomDockAction.review(33 * gb, hidden: false, enabled: true, identifier: "a") {}
        #expect(shown.title == "Review" && shown.figure == RoomFormat.gb(33 * gb))
        #expect(shown.hint == "Nothing moves before you confirm.")
        #expect(RoomDockAction.review(33 * gb, hidden: true, enabled: true, identifier: "a") {}.figure == nil)
    }

    @Test func withNothingTickedOverviewOpensCleanUp() async throws {
        let window = try await DoorWindow()
        defer { window.remove() }
        try #require(window.world.nothingTicked)
        let button = window.overview.dockMain(running: false)
        #expect(button.title == "Clean Up" && button.figure == nil && button.enabled)
        button.perform()
        #expect(window.navigation.destination == .clean)
        #expect(window.insights.requestedCleanUp == nil && !window.world.cleanUp.reviewRequested)
    }

    @Test func aReviewRequestIsUsedOnce() async throws {
        let window = try await DoorWindow()
        defer { window.remove() }
        let world = window.world
        var opened = 0
        func visit() async {
            let shown = window.showCleanUp { opened += 1 }
            _ = await RoomTestWait.until { !world.cleanUp.reviewRequested }
            _ = await RoomTestWait.staysTrue(turns: 50) { true }
            shown.close()
        }
        // Nothing is ticked, so there is no Review to press, and it isn't kept for later.
        window.insights.requestedCleanUp = .review
        window.take()
        #expect(world.cleanUp.reviewRequested)
        await visit()
        #expect(opened == 0 && !world.cleanUp.reviewRequested)
        world.cache.setSelection(id: "go", selected: true)
        await visit()
        #expect(opened == 0)

        window.insights.requestedCleanUp = .review
        window.take()
        await visit()
        #expect(opened == 1)
        await visit()
        #expect(opened == 1, "going away and back doesn't open it again")
    }

    @Test func noLinkCanAskForAReviewOrOneByOne() async throws {
        let window = try await DoorWindow()
        defer { window.remove() }
        window.world.cache.setSelection(id: "go", selected: true)
        for link in ["room://make-room", "room://make-room?free=20", "room://clean-up", "room://review", "room://clean-up?review",
                     "room://make-room?review=1", "room://one-by-one", "room://clean-up?one-by-one", "room://overview",
                     "room://history"] {
            guard let route = URL(string: link).flatMap(RoomURLRoute.init(url:)) else { continue }
            route.follow(navigation: window.navigation, insights: window.insights)
            #expect(window.insights.requestedCleanUp != .review, "\(link)")
            #if !ROOM_APP_STORE
            #expect(window.insights.requestedCleanUp != .oneByOne, "\(link)")
            #endif
            window.take()
            #expect(!window.world.cleanUp.reviewRequested, "\(link)")
            #if !ROOM_APP_STORE
            #expect(!window.world.cleanUp.oneByOneRequested, "\(link)")
            #endif
        }
        for gigabytes in [nil, 20] {
            let intent = RoomMakeRoomIntent()
            intent.gigabytes = gigabytes
            #expect(intent.route == .makeRoom(freeBytes: gigabytes.map { Int64($0) * gb }))
        }
    }

    // MARK: One by one

    #if ROOM_APP_STORE
    @Test func theStoreEditionHasNoOneByOne() async throws {
        let window = try await DoorWindow()
        defer { window.remove() }
        var bar = RoomCommandBar()
        for words in ["one by one", "sort through"] {
            bar.type(words)
            #expect(bar.results(in: RoomCommandBar.items(values: .init())).isEmpty, "\(words)")
        }
        let door = root(RoomViewModel(), window.insights).oneByOne
        #expect(door == nil)
        window.overview.openWay(.untouched)
        #expect(window.navigation.destination == .clean && window.insights.requestedCleanUp == nil)
    }
    #else
    @Test func untouchedOnOverviewOpensOneByOne() async throws {
        let window = try await DoorWindow()
        defer { window.remove() }
        let insights = window.insights
        var overview = window.overview
        overview.oneByOne = root(RoomViewModel(), insights).oneByOne
        overview.openWay(.untouched)
        #expect(insights.requestedCleanUp == .oneByOne)
        #expect(window.navigation.destination == .memory, "a door only asks")
        window.take()
        #expect(window.navigation.destination == .clean && window.world.cleanUp.oneByOneRequested)
        #expect(window.world.nothingTicked && window.world.cleanUp.amount == nil)
        for part in RoomCleanUpItem.Part.allCases where part != .untouched {
            window.navigation.select(.memory)
            overview.openWay(part)
            #expect(window.navigation.destination == .clean && insights.requestedCleanUp == nil, "\(part)")
        }
        // While Clean Up can't show it, there is only the list.
        let busy = RoomViewModel()
        busy.debugScanning(done: 1, total: 2)
        overview.oneByOne = root(busy, insights).oneByOne
        window.navigation.select(.memory)
        overview.openWay(.untouched)
        #expect(window.navigation.destination == .clean && insights.requestedCleanUp == nil)

        func hint(_ part: RoomCleanUpItem.Part, hasOneByOne: Bool) -> String {
            RoomOverviewWays(ways: [], open: { _ in }, hasOneByOne: hasOneByOne).hint(part)
        }
        #expect(hint(.untouched, hasOneByOne: true) == "Opens One by one in Clean Up")
        #expect(hint(.untouched, hasOneByOne: false) == "Opens Clean Up")
        #expect(hint(.caches, hasOneByOne: true) == "Opens Clean Up")
    }

    @Test func aOneByOneRequestOnlyShowsCleanUp() async throws {
        let window = try await DoorWindow()
        defer { window.remove() }
        try window.addFiles()
        window.insights.requestedCleanUp = .oneByOne
        #expect(window.navigation.destination == .memory && !window.world.cleanUp.oneByOneRequested)
        window.take()
        #expect(window.navigation.destination == .clean)
        #expect(window.world.cleanUp.oneByOneRequested && window.world.nothingTicked)
        #expect(window.world.cleanUp.amount == nil && !window.world.cleanUp.reviewRequested)
        // Leaving Clean Up before it could start.
        window.world.cleanUp.forgetOneByOne()
        #expect(!window.world.cleanUp.oneByOneRequested)
    }

    /// Clean Up with its searches done, asked for One by one, once the card has the keys.
    private func open(_ window: DoorWindow) async throws -> NSWindow {
        window.ask()
        let shown = window.showCleanUp {}
        shown.makeKey()
        #expect(await RoomTestWait.until { shown.showsCard })
        #expect(!window.world.cleanUp.oneByOneRequested)
        await shown.settle()
        return shown
    }

    @Test(arguments: [false, true]) func theCardAnswersToKeys(hidden: Bool) async throws {
        let window = try await DoorWindow()
        defer { window.remove() }
        let world = window.world
        window.hidden = hidden
        try window.addFiles()
        await window.look()
        let shown = try await open(window)
        defer { shown.close() }
        try CardKey.down.press(in: shown)
        await shown.settle()
        #expect(shown.showsCard && world.nothingTicked && window.kept.isEmpty)
        try CardKey.right.press(in: shown)
        #expect(await RoomTestWait.until { window.kept == ["song.wav"] })
        #expect(await RoomTestWait.until { !shown.showsCard }, "that was the last one")
        #expect(world.nothingTicked && window.own == ["film.mov", "song.wav"])
    }

    @Test func escapeReturnsToTheList() async throws {
        let window = try await DoorWindow()
        defer { window.remove() }
        try window.addFiles()
        await window.look()
        let shown = try await open(window)
        defer { shown.close() }
        try CardKey.escape.press(in: shown)
        #expect(await RoomTestWait.until { !shown.showsCard })
        try CardKey.right.press(in: shown)
        await shown.settle()
        #expect(window.kept.isEmpty && window.world.nothingTicked)
        // It opens again from the start.
        window.ask()
        #expect(await RoomTestWait.until { shown.showsCard })
        await shown.settle()
        try CardKey.right.press(in: shown)
        #expect(await RoomTestWait.until { window.kept == ["film.mov"] })
        await shown.settle()
        try CardKey.undo.press(in: shown)
        #expect(await RoomTestWait.until { window.kept.isEmpty })
        #expect(shown.showsCard)
    }

    /// Files this new aren't ones the list would find, so the check before a tick turns them away.
    @Test func trashChecksTheFileBeforeItTicks() async throws {
        let window = try await DoorWindow()
        defer { window.remove() }
        try window.addFiles()
        await window.look()
        let shown = try await open(window)
        defer { shown.close() }
        try CardKey.left.press(in: shown)
        #expect(await RoomTestWait.until { window.own == ["song.wav"] })
        #expect(window.world.nothingTicked && shown.showsCard)
        await shown.settle()
        try CardKey.right.press(in: shown)
        #expect(await RoomTestWait.until { window.kept == ["song.wav"] })
    }

    @Test func aNewScanClosesTheCard() async throws {
        let window = try await DoorWindow()
        defer { window.remove() }
        try window.addFiles()
        await window.look()
        let shown = try await open(window)
        defer { shown.close() }
        window.world.cache.debugScanning(done: 1, total: 2)
        #expect(await RoomTestWait.until { !shown.showsCard })
    }

    @Test func aOneByOneRequestWaitsForTheSearches() async throws {
        let window = try await DoorWindow()
        defer { window.remove() }
        let world = window.world
        try window.addFiles()
        #expect(world.cleanUp.isSearching(window.insights.homeTree), "nothing was searched yet")
        window.ask()
        let shown = window.showCleanUp {}
        defer { shown.close() }
        await shown.settle()
        #expect(world.cleanUp.oneByOneRequested && !shown.showsCard)
        await window.look()
        #expect(!world.cleanUp.isSearching(window.insights.homeTree))
        #expect(await RoomTestWait.until { shown.showsCard })
        #expect(!world.cleanUp.oneByOneRequested)
    }

    /// The choice between List, Rooms and Age is kept, so it changes only when there is a card to show.
    @Test(arguments: [false, true]) func oneByOneSwitchesToTheListOnlyForACard(hasCards: Bool) async throws {
        let key = "RoomCleanUpView", before = UserDefaults.standard.string(forKey: key)
        defer { UserDefaults.standard.set(before, forKey: key) }
        let window = try await DoorWindow()
        defer { window.remove() }
        if hasCards { try window.addFiles() }
        await window.look()
        UserDefaults.standard.set(RoomCleanUpStage.Mode.rooms.rawValue, forKey: key)
        window.ask()
        let shown = window.showCleanUp {}
        defer { shown.close() }
        #expect(await RoomTestWait.until { !window.world.cleanUp.oneByOneRequested })
        await shown.settle()
        #expect(shown.showsCard == hasCards)
        #expect(UserDefaults.standard.string(forKey: key) == (hasCards ? "list" : "rooms"))
    }
    #endif

    // MARK: The review and History

    @Test func theReviewStillNamesTheTarget() async throws {
        let world = try await PickWorld()
        defer { world.remove() }
        let disk = try #require(world.disk)
        #expect(world.cleanUp.reviewGoal(on: disk) == nil, "no amount, no target")
        world.cleanUp.setAmount(50 * gb, disk: disk)
        let goal = try #require(world.cleanUp.reviewGoal(on: disk))
        #expect(goal == RoomSpacePlanGoal(disk: disk, freeTarget: 50 * gb))
        #expect(goal.line == "Target 50 GB free")
        #expect(goal.status(disk: disk, reclaim: .empty, hasSelection: false) == .short(49 * gb))
        #expect(world.cleanUp.reviewGoal(on: nil) == nil)
        // What the disk has already is nothing to work towards.
        world.free = 50 * gb
        #expect(world.cleanUp.reviewGoal(on: world.disk) == nil)
    }

    /// A review of build folders holds this and closes its button when it changes.
    @Test func aNewScanOfEitherKindIsNotTheReviewsScan() async throws {
        let world = try await PickWorld()
        defer { world.remove() }
        func scan() -> RoomSpacePlanScan? {
            .current(cache: world.cache, developer: world.developer, folderTrash: world.trash, disk: world.disk)
        }
        let reviewed = try #require(scan())
        world.cache.toggleSelection(id: "go")
        #expect(scan() == reviewed, "a tick isn't a scan")
        #if !ROOM_APP_STORE
        world.developer.debugInstall(projects: .init(projects: world.projects.projects, partial: false,
                                                     scannedAt: .now.addingTimeInterval(60)))
        #expect(scan() != reviewed)
        #endif
        let projects = scan()
        world.cache.debugInstall(await world.engine.scan())
        #expect(scan() != projects)
    }

    @Test func anAmountAddsNoTicksToTheReview() async throws {
        let world = try await PickWorld()
        defer { world.remove() }
        world.cache.setSelection(id: "go", selected: true)
        let snapshot = try #require(world.cache.cacheReviewSnapshot), ticks = world.ticks
        world.wantMuch()
        #expect(world.cache.cacheReviewSnapshot == snapshot && world.ticks == ticks)
        #expect(world.cache.isCurrentCleanupReview(snapshot))

        #if !ROOM_APP_STORE
        let files = FileManager.default
        let folder = world.home.appendingPathComponent("Other", isDirectory: true)
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        let review = try #require(world.trash.review([(folder, "Other", gb, .live(folder))]))
        let rows = snapshot.reclaimRows(in: world.cache)
        #expect(rows.flatMap(\.entryIDs).count == 2 && rows.map(\.id) == ["go"])
        let goal = try #require(world.cleanUp.reviewGoal(on: world.disk))
        let named = Set(rows.flatMap(\.entryIDs))
        let sheet = RoomFolderReviewSheet(review: review, model: world.trash, caches: .init(rows: rows) { chosen in
            #expect(chosen == named)
            return await world.cache.cleanSelected(reviewedIDs: chosen, showsAlert: false)
        }, goal: goal) { _, _ in }
        let outcome = try #require(await sheet.moveReviewedItems(cautions: [[]]))
        // Everything named went, and nothing else.
        #expect(outcome.isComplete(cacheIDs: named, folderCount: 1))
        #expect(!files.fileExists(atPath: folder.path))
        #expect(files.fileExists(atPath: world.home.appendingPathComponent("ccache/only/entry").path))
        #expect(files.fileExists(atPath: world.installer.path) && files.fileExists(atPath: world.project.path))
        #endif
    }

    @Test func historyStillSaysWhatIsNeeded() async throws {
        let world = try await PickWorld()
        defer { world.remove() }
        world.cleanUp.setAmount(50 * gb, disk: world.disk)
        let goal = try #require(world.cleanUp.reviewGoal(on: world.disk))
        #expect(RoomSpacePlanProgress(goal: goal, folders: nil, caches: nil) == nil)
        let stayed = ActivityReceipt(id: UUID(), date: .now, items: [], issues: [])
        #expect(RoomSpacePlanProgress(goal: goal, folders: nil, caches: stayed) == nil, "nothing moved")

        #if !ROOM_APP_STORE
        world.cache.setSelection(id: "go", selected: true)
        let ids = world.cache.selectedEntryIDs
        let caches = try #require(await world.cache.cleanSelected(reviewedIDs: ids, showsAlert: false))
        let folder = world.home.appendingPathComponent("Other", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let review = try #require(world.trash.review([(folder, "Other", gb, .live(folder))]))
        let folders = try #require(await world.trash.move(review))
        #expect(RoomSpacePlanProgress(goal: nil, folders: folders, caches: caches) == nil, "no amount, no line")
        let progress = try #require(RoomSpacePlanProgress(goal: goal, folders: folders, caches: caches))
        #expect(progress.receipts == [folders.id, caches.id])
        let activity = world.cache.activity + world.trash.activity
        world.free = 2 * gb
        #expect(progress.line(in: activity, disk: world.disk) == "2 GB free now. 48 GB still needed.")
        world.free = 50 * gb
        #expect(progress.line(in: activity, disk: world.disk) == "50 GB free now. Target reached.")
        world.volume = "other"
        #expect(progress.line(in: activity, disk: world.disk) == nil)
        #endif
    }
}
