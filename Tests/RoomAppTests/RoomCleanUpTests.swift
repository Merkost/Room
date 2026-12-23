import Foundation
import Testing
@testable import RoomApp
@testable import RoomCore

@MainActor
struct RoomCleanUpTests {
    private let gb: Int64 = 1_000_000_000
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let size = CGSize(width: 900, height: 380)

    private func item(_ id: String, gb size: Double, going: Double = 0, months: Double = 5,
                      part: RoomCleanUpItem.Part = .caches) -> RoomCleanUpItem {
        RoomCleanUpItem(id: id, part: part, name: id, note: "", url: nil, bytes: Int64(size * 1e9), goingBytes: Int64(going * 1e9),
                        kind: .media, changedAt: now.addingTimeInterval(-months * 30.4 * 86_400))
    }

    @Test func theSmallChartKeepsTheNameOfThePackageManager() {
        let downloads = RoomCleanUpItem(id: "npm-downloads", part: .caches, name: "Verified npm downloads",
                                       note: "", url: nil, bytes: gb, kind: .developer)
        #expect(downloads.chartName == "npm downloads")
        #expect(downloads.name == "Verified npm downloads")
        #expect(item("npm-downloads", gb: 1, part: .untouched).chartName == "npm-downloads")
    }

    @Test func selectionUsesOnlyChosenBytesAndOmitsWhatIsPickedOnTheMap() {
        var elsewhere = item("Elsewhere", gb: 12, going: 12, part: .untouched)
        elsewhere.tickable = false
        let plan = RoomCleanUpSelection([elsewhere, item("Some", gb: 9, going: 2), item("None", gb: 12),
                                        item("Build", gb: 3, going: 3, part: .builds)])
        #expect(plan.bytes == 5 * gb && plan.count == 2)
        #expect(plan.groups.map(\.part) == [.caches, .builds])
        #expect(plan.groups.map(\.bytes) == [2 * gb, 3 * gb])
        #expect(RoomCleanUpSelection([]).groups.isEmpty)
    }

    @Test func npmRulesGoUnderDetailsOnlyForAStoreSelectionOfVerifiedDownloads() {
        let npm = RoomCleanupReview.Row(id: "one-item", name: "Download", bytes: 22, consequence: "Digest and age",
            entryIDs: [UUID()], parentFolders: ["/cache/a"], sourceID: "npm-downloads")
        let other = RoomCleanupReview.Row(id: "logs", name: "Logs", bytes: 30, consequence: "Logs go away",
            entryIDs: [UUID()], parentFolders: ["/cache/b"])
        var review = RoomCleanupReview(rows: [npm, other], selected: [npm.id], store: true)
        #expect(review.onlyVerifiedNPM)
        let summary = RoomReviewWords.body(.caches, comesBack: true, verifiedNPM: review.onlyVerifiedNPM)
        #expect(summary.hasPrefix("May download again. Offline installs may fail."))
        #expect(summary.contains("empty Trash"))
        #expect(!summary.contains("SHA512"))
        #expect(review.beforeYouMove(keptBytes: nil, keptExample: nil, format: String.init) == ["Digest and age"])
        review.toggle(other.id)
        #expect(!review.onlyVerifiedNPM)
        review.toggle(other.id)
        review.store = false
        #expect(!review.onlyVerifiedNPM)
    }

    @Test func whatCannotBeTickedHereIsPickedOnTheDiskMap() {
        var build = item("build", gb: 11, part: .builds)
        var movie = item("movie", gb: 33, part: .untouched)
        build.tickable = false
        movie.tickable = false
        let map = RoomCleanUpList.destinations([build, movie])
        #expect(map.mapOnly)
        #expect(map.selectionHint == "Arrows open the Disk Map.")
        let mixed = RoomCleanUpList.destinations([build, movie, item("cache", gb: 0.503, going: 0.2)])
        #expect(mixed.reviewTitle == "45 GB to review")
        #expect(mixed.reviewAccessibility == "45 GB to review in Clean Up. Not free yet.")
        #expect(!mixed.mapOnly)
        #expect(mixed.selectionHint == "Circles select. Arrows open the Disk Map.")
        #expect(RoomCleanUpList.destinations([item("cache", gb: 1)]).selectionHint == "Click to select or deselect.")
        #expect(!RoomCleanUpList.destinations([]).mapOnly)
    }

    @Test func approvalQueueOnlyNamesTheNextRequiredPath() {
        let required = ["/a/cache", "/b/cache", "/c/cache"].map { URL(fileURLWithPath: $0) }
        let queue = RoomStoreGrantPlan.queue(locations: required, granted: ["/b/cache", "/gone"], hidden: false)
        #expect(queue.next?.path == "/a/cache")
        #expect(queue.progress == "1 of 3 allowed")
        let narrowed = RoomStoreGrantPlan.queue(locations: [required[1]], granted: ["/a/cache", "/b/cache"], hidden: false)
        #expect(narrowed.next == nil)
        #expect(narrowed.progress == "1 of 1 allowed")
        #expect(RoomStoreGrantPlan.queue(locations: required, granted: [], hidden: true).next == nil)
    }

    @Test func tickedDotsLandInTheSpaceYouGetBack() throws {
        let stage = RoomCleanUpStage.make(items: [item("a", gb: 12), item("b", gb: 6, going: 6), item("c", gb: 4, going: 1)],
                                          mode: .rooms, size: size, now: now)
        #expect(stage.tiles.map(\.id) == ["a", "b", "c"])
        #expect(stage.unit == 50_000_000)
        let b = try #require(stage.tiles.first { $0.id == "b" }), c = try #require(stage.tiles.first { $0.id == "c" })
        #expect(b.going == b.home.count && b.home.count == 120)
        #expect(c.going == 20 && c.home.count == 80, "a place ticked in part sends only that part")
        #expect((b.landing + c.landing).allSatisfy { stage.bag.contains(CGPoint(x: $0.x, y: $0.y)) })
        #expect(Set((b.landing + c.landing).map { "\($0.x) \($0.y)" }).count == 140, "no two dots land in one place")
        for tile in stage.tiles {
            #expect(tile.frame.maxX < stage.bag.minX)
            #expect(tile.home.allSatisfy { tile.frame.contains(CGPoint(x: $0.x, y: $0.y)) }, "\(tile.id) keeps its dots inside")
        }
    }

    @Test func oneMoreTickMovesNoDotThatHasLanded() throws {
        func stage(_ a: Double, order: [String]) -> RoomCleanUpStage {
            .make(items: [item("a", gb: 12, going: a), item("b", gb: 6, going: 6)], mode: .rooms, size: size, now: now, order: order)
        }
        let before = stage(0, order: [])
        #expect(before.order == ["b"])
        let after = stage(12, order: before.order)
        #expect(after.order == ["b", "a"], "a is larger, and still joins at the end")
        let landed = try #require(before.tiles.first { $0.id == "b" }).landing
        #expect(try #require(after.tiles.first { $0.id == "b" }).landing == landed)
        #expect(stage(0, order: after.order).order == ["b"])
    }

    @Test func aLongListSharesOneRoomAndLosesNothing() throws {
        let items = RoomCleanUpList.sorted((1...30).map { item("i\($0)", gb: Double($0), going: $0 == 1 ? 1 : 0) })
        let stage = RoomCleanUpStage.make(items: items, mode: .rooms, size: size, now: now)
        #expect(stage.tiles.count == RoomCleanUpStage.mostRooms)
        let rest = try #require(stage.tiles.first { $0.id == RoomCleanUpStage.rest })
        #expect(rest.count == 18)
        #expect(rest.going > 0, "a tick in the shared room still shows")
        #expect(stage.tiles.allSatisfy { $0.frame.width > 40 && $0.frame.height > 30 })
    }

    private func longList(ticked: Int? = nil) -> [RoomCleanUpItem] {
        RoomCleanUpList.sorted((0..<200).map { item("p\($0)", gb: Double(200 - $0), going: $0 == ticked ? 1 : 0) })
    }

    @Test func theListHoldsTwoHundredAndDrawsForty() {
        let items = longList()
        let drawn = RoomCleanUpList.drawn(items, all: false, staying: [])
        #expect(RoomCleanUpList.firstShown == 40)
        #expect(drawn.rows.map(\.id) == items.prefix(40).map(\.id))
        #expect(drawn.hidden == 160)
        let all = RoomCleanUpList.drawn(items, all: true, staying: [])
        #expect(all.rows == items)
        #expect(all.hidden == 0)
        #expect(RoomCleanUpList.drawn(Array(items.prefix(40)), all: false, staying: []).hidden == 0)
    }

    @Test func aTickedRowBeyondFortyShows() {
        let items = longList(ticked: 150)
        let drawn = RoomCleanUpList.drawn(items, all: false, staying: ["p90"])
        #expect(drawn.rows.map(\.id) == items.prefix(40).map(\.id) + ["p90", "p150"])
        #expect(drawn.hidden == 158)
    }

    @Test func twoHundredItemsKeepThePictureWithinItsLimits() {
        let items = longList()
        let stage = RoomCleanUpStage.make(items: items, mode: .rooms, size: size, now: now)
        #expect(stage.tiles.count == RoomCleanUpStage.mostRooms)
        #expect(stage.tiles.reduce(0) { $0 + $1.count } == 200)
        #expect(RoomCleanUpList.bytes(items) / stage.unit <= RoomCleanUpStage.mostDots)
    }

    @Test func ageShowsTheActualChangeDateOnlyWhenMeasured() throws {
        let place = item("Compilation cache", gb: 2)
        let changed = try #require(place.changedAt)
        let date = changed.formatted(date: .abbreviated, time: .omitted)
        #expect(place.detail(showDate: true) == date)
        var unknown = place
        unknown.changedAt = nil
        #expect(unknown.detail(showDate: true) == unknown.note)
        #expect(place.detail(showDate: false) == place.note)
    }

    @Test func ageKeepsSelectionsBeyondTheLargestPlaces() throws {
        let items = RoomCleanUpList.sorted((1...30).map { item("p\($0)", gb: Double($0), going: $0 == 1 ? 1 : 0) })
        let stage = RoomCleanUpStage.make(items: items, mode: .age, size: size, now: now)
        #expect(stage.tiles.reduce(0) { $0 + $1.count } == items.count)
        #expect(RoomCleanUpList.sum(stage.tiles.map(\.bytes)) == RoomCleanUpList.bytes(items))
        let rest = try #require(stage.tiles.first { $0.id == RoomCleanUpStage.rest })
        #expect(rest.count == 18)
        #expect(stage.extraIDs == Set(items.suffix(18).map(\.id)))
        #expect(rest.going > 0 && rest.going == rest.landing.count)
        #expect(rest.landing.allSatisfy { stage.bag.contains(CGPoint(x: $0.x, y: $0.y)) })
        let dated = stage.tiles.filter { $0.id != RoomCleanUpStage.rest }
        #expect(dated.allSatisfy { $0.frame.maxY < rest.frame.minY })
        #expect(stage.order == [RoomCleanUpStage.rest])
    }

    @Test func unknownDatesAreNotPlottedAtToday() throws {
        var undated = item("unknown", gb: 40, going: 5)
        undated.changedAt = nil
        let items = [undated, item("today", gb: 5, months: 0), item("then", gb: 2, months: 18)]
        let stage = RoomCleanUpStage.make(items: items, mode: .age, size: size, now: now)
        #expect(!stage.tiles.contains { $0.id == undated.id })
        let rest = try #require(stage.tiles.first { $0.id == RoomCleanUpStage.rest })
        #expect(rest.count == 1 && rest.bytes == 40 * gb)
        #expect(stage.undatedCount == 1 && stage.extraIDs == [undated.id])
        #expect(rest.going == 5 * gb / stage.unit)
        #expect(rest.home.allSatisfy { rest.frame.contains(CGPoint(x: $0.x, y: $0.y)) })
    }

    @Test func aCompactPictureKeepsDenselyPackedDotsInside() {
        let compact = CGSize(width: 720, height: 220)
        let full = [item("big", gb: 795, going: 795), item("small", gb: 4, going: 4)]
        for mode in [RoomCleanUpStage.Mode.age, .rooms] {
            let stage = RoomCleanUpStage.make(items: full, mode: mode, size: compact, now: now)
            #expect(stage.tiles.flatMap(\.landing).allSatisfy { stage.bag.contains(CGPoint(x: $0.x, y: $0.y)) })
            #expect(stage.tiles.flatMap(\.home).allSatisfy { CGRect(origin: .zero, size: compact).contains(CGPoint(x: $0.x, y: $0.y)) })
        }
    }

    @Test func hiddenDotsDoNotRevealWhichFractionWasChosen() {
        let partial = item("partial", gb: 25, going: 3)
        let full = item("full", gb: 5, going: 5)
        for mode in [RoomCleanUpStage.Mode.rooms, .age] {
            let stage = RoomCleanUpStage.make(items: [partial, full], mode: mode, size: size, now: now, hidden: true)
            #expect(stage.tiles.map(\.going) == stage.tiles.map(\.home.count))
        }
    }

    @Test func aLargeDiskGetsABoundedNumberOfDots() {
        let total = Int64.max
        let unit = RoomCleanUpStage.unit(for: total)
        #expect(total / unit <= RoomCleanUpStage.mostDots)
    }

    @Test func ageReservesAButtonForTheActionEvenOnTinyItems() throws {
        let small = item("download", gb: 0.5, going: 0.25, months: 1)
        var picture = item("picture", gb: 0.025, months: 22, part: .untouched)
        picture.tickable = false
        let full = item("project", gb: 22, going: 22)
        #expect(small.isPartial && !picture.isPartial && !full.isPartial)
        let stage = RoomCleanUpStage.make(items: [small, picture, full], mode: .age, size: size, now: now)
        #expect(stage.showsActions)
        #expect(stage.tiles.count == 3 && stage.extraIDs.isEmpty)
        let axis = try #require(stage.axisY)
        for tile in stage.tiles {
            #expect(!tile.isSmall)
            #expect(tile.buttonFrame.width >= RoomTokens.Screen2.planMinFreeWidth)
            #expect(tile.buttonFrame.height > tile.frame.height)
            #expect(tile.buttonFrame.maxY < axis)
            #expect(tile.buttonFrame.insetBy(dx: -0.001, dy: -0.001).contains(tile.frame))
        }
    }

    @Test func crowdedDatesKeepLabelsAndClickTargetsApart() throws {
        let compact = CGSize(width: 730, height: 220)
        for count in [2, 6, 13, 18] {
            let items = (0..<count).map { item("p\($0)", gb: 795 / Double(count), going: 1, months: 0) }
            let stage = RoomCleanUpStage.make(items: items, mode: .age, size: compact, now: now)
            let axis = try #require(stage.axisY)
            #expect(stage.tiles.reduce(0) { $0 + $1.count } == count)
            var occupied: [CGRect] = []
            for tile in stage.tiles where tile.id != RoomCleanUpStage.rest {
                let hit = tile.buttonFrame
                #expect(hit.maxY < axis && hit.minY >= -0.001)
                #expect(hit.minX >= -0.001 && hit.maxX < stage.bag.minX)
                #expect(!occupied.contains { $0.intersects(hit) })
                occupied.append(hit)
            }
        }
    }

    @Test func smallRoomsStayUsableBesideVeryLargeOnes() {
        for count in [2, 12, 20] {
            let items = (0..<count).map { item("p\($0)", gb: $0 == 0 ? 780 : 0.015) }
            for mode in [RoomCleanUpStage.Mode.rooms, .age] {
                let undated = items.map { item in var copy = item; copy.changedAt = nil; return copy }
                let stage = RoomCleanUpStage.make(items: undated, mode: mode, size: CGSize(width: 766, height: 400), now: now)
                #expect(stage.axisY == nil)
                #expect(stage.tiles.allSatisfy { $0.frame.width >= 44 && $0.frame.height >= 40 })
                for tile in stage.tiles {
                    #expect(tile.home.allSatisfy { tile.frame.contains(CGPoint(x: $0.x, y: $0.y)) })
                }
            }
        }
    }

    @Test func ageKeepsEveryClusterApartAndOnThePicture() {
        let items = [item("a", gb: 12, months: 14), item("b", gb: 9, months: 24), item("c", gb: 6, months: 8), item("d", gb: 3, months: 0),
                     item("e", gb: 2, months: 0), item("f", gb: 40, months: 90)]
        let stage = RoomCleanUpStage.make(items: items, mode: .age, size: size, now: now)
        #expect(stage.tiles.count == 6)
        for (index, tile) in stage.tiles.enumerated() {
            #expect(tile.frame.minX >= -0.5 && tile.frame.maxX <= stage.bag.minX + 0.5, "\(tile.id) \(tile.frame)")
            for other in stage.tiles.dropFirst(index + 1) {
                let distance = hypot(tile.frame.midX - other.frame.midX, tile.frame.midY - other.frame.midY)
                #expect(distance > (tile.frame.width + other.frame.width) / 2, "\(tile.id) touches \(other.id)")
            }
        }
    }

    @Test func hideGivesNoSizeAway() {
        let stage = RoomCleanUpStage.make(items: [item("a", gb: 40), item("b", gb: 1)], mode: .rooms, size: size, now: now, hidden: true)
        let areas = stage.tiles.map { $0.frame.width * $0.frame.height }
        #expect(Set(stage.tiles.map(\.home.count)).count == 1)
        #expect(abs(areas[0] - areas[1]) < areas[0] * 0.02)
    }

    @Test func nothingToShowDrawsNothing() {
        #expect(RoomCleanUpStage.make(items: [], mode: .rooms, size: size, now: now) == RoomCleanUpStage())
        #expect(RoomCleanUpStage.make(items: [item("a", gb: 1)], mode: .age, size: .zero, now: now) == RoomCleanUpStage())
    }

    @Test func aLiveMeasurementSurvivesReviewButNotAReplacementAtTheSamePath() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("Measure-\(UUID())")
        let movie = base.appendingPathComponent("Movies/Render.mov")
        let manager = FileManager.default
        try manager.createDirectory(at: movie.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: base) }
        try Data([42]).write(to: movie)
        let model = RoomCleanUpModel()
        var file = UntouchedItem(url: movie, bytes: 5 * gb, changedAt: now, isDirectory: false)
        let original = try #require(FolderTrashEngine.stamp(of: movie))
        file.stamp = original
        model.debugInstall([file])
        model.toggle(file.id)
        model.debugInstall([file])
        #expect(model.ticked == [file.id])
        #if !ROOM_APP_STORE
        let trash = RoomFolderTrashModel(home: base, directory: base.appendingPathComponent("Receipts")) { _ in
            throw CocoaError(.fileWriteNoPermission)
        }
        let review = try #require(trash.review(untouched: [file]))
        #expect(review.requests.first?.expectedStamp == file.stamp)
        #expect(review.requests.first?.offer == .untouched)
        #endif
        try manager.moveItem(at: movie, to: base.appendingPathComponent("Earlier.mov"))
        try Data([42]).write(to: movie)
        #if !ROOM_APP_STORE
        #expect(trash.review(untouched: [file]) == nil)
        #endif
        let changed = try #require(FolderTrashEngine.stamp(of: movie))
        #expect(changed != original)
        file.stamp = changed
        model.debugInstall([file])
        #expect(model.ticked.isEmpty)
    }

    @Test func ownFilesAreNeverTickedAndForgetTheirTickWhenGone() async throws {
        let model = RoomCleanUpModel()
        let file = UntouchedItem(url: URL(fileURLWithPath: "/Users/someone/Movies/a.mov"), bytes: 5 * gb, changedAt: now, isDirectory: false)
        model.debugInstall([file])
        #expect(model.ticked.isEmpty)
        model.toggle(file.id)
        #expect(model.ticked == [file.id])
        model.toggle("/somewhere/else")
        #expect(model.ticked == [file.id])
        model.debugInstall([])
        #expect(model.ticked.isEmpty)
    }

    @Test func newInstallersAndExclusionsImmediatelyRetireOlderChoices() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let ignore = RoomIgnoreStore(state: .init(directory: home.appendingPathComponent("state")))
        let engine = CacheEngine(configuration: .init(roots: [], homeDirectory: home),
                                 activityDirectory: home.appendingPathComponent("receipts"))
        let installer = OldInstaller(url: home.appendingPathComponent("Downloads/Café/Setup.dmg"),
                                     bytes: gb, changedAt: now)
        let cache = RoomViewModel(engine: engine, ignoreStore: ignore, findInstallers: { [installer] })
        let developer = RoomDeveloperModel(home: home)
        let clean = RoomCleanUpModel()
        func folder(_ name: String) -> UntouchedItem {
            UntouchedItem(url: home.appendingPathComponent("Downloads/" + name), bytes: 2 * gb,
                          changedAt: now, isDirectory: true)
        }
        let parent = folder("CAFE\u{301}"), kept = folder("Handbook"), other = folder("Handbook v2")
        clean.debugInstall([parent, kept, other])
        for item in clean.untouched { clean.toggle(item.id) }
        func selected() -> [String] {
            clean.folderSelection(cache: cache, developer: developer, found: []).own.map(\.id)
        }
        let request = FolderTrashRequest(url: parent.url, bytes: parent.bytes, device: 1, inode: 2, offer: .untouched)
        #expect(selected() == [parent.id, kept.id, other.id])
        #expect(clean.stillLists([request], cache: cache))
        await cache.refreshInstallers()
        #expect(!clean.stillLists([request], cache: cache))
        #expect(selected() == [kept.id, other.id])
        _ = try await ignore.add([(kept.url.appendingPathComponent("photos"), nil), (installer.url, nil)])
        #expect(selected() == [other.id])
        #expect(cache.foundGroups(nil).flatMap(\.rows).isEmpty)
    }

    #if !ROOM_APP_STORE
    @Test func anExclusionAddedAfterReviewStopsTheMove() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
        let url = home.appendingPathComponent("Movies/Archive.mov")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        try Data([17]).write(to: url)
        let state = RoomStateStore(directory: home.appendingPathComponent("state"))
        let ignore = RoomIgnoreStore(state: state)
        let trash = RoomFolderTrashModel(home: home, directory: home.appendingPathComponent("receipts")) { _ in
            Issue.record("An excluded file reached the Trash operation")
            throw CocoaError(.fileWriteNoPermission)
        }
        trash.ignoreStore = ignore
        let item = UntouchedItem(url: url, bytes: gb, changedAt: now, isDirectory: false)
        let review = try #require(trash.review(untouched: [item]))
        _ = try await ignore.add([(url.deletingLastPathComponent(), nil)])
        #expect(await trash.move(review) == nil)
        #expect(trash.message == "Your exclusions changed. Review the selection again.")
        #expect(FileManager.default.fileExists(atPath: url.path))
    }
    #endif

    @Test func notesSayWhereHowOldAndThatItMayBeTheOnlyCopy() {
        let home = URL(fileURLWithPath: "/Users/someone")
        let folder = UntouchedItem(url: home.appendingPathComponent("Pictures/Trip"), bytes: gb,
                                   changedAt: now.addingTimeInterval(-240 * 86_400), isDirectory: true, fileCount: 212)
        #expect(RoomCleanUpList.untouchedNote(folder, home: home, now: now)
            == "In Pictures, 212 files, unchanged for 8 months. This may be your only copy.")
    }

    @Test func severalReviewsBecomeOneAndASingleOneKeepsItsWords() {
        func review(_ name: String, origin: String?) -> RoomFolderTrashModel.Review {
            .init(requests: [FolderTrashRequest(url: URL(fileURLWithPath: "/" + name), bytes: 1, device: 1, inode: 1)], names: [name], origin: origin)
        }
        let builds = review("a", origin: RoomFolderTrashModel.Review.developer), own = review("b", origin: nil)
        #expect(RoomFolderTrashModel.Review.joining([nil, builds], chosen: [])?.isBuildFolders == true)
        let both = RoomFolderTrashModel.Review.joining([builds, nil, own], chosen: [])
        #expect(both?.names == ["a", "b"] && both?.requests.count == 2 && both?.isCleanUp == true)
        #expect(RoomFolderTrashModel.Review.joining([nil, nil], chosen: []) == nil)
        let gone = RoomFolderTrashModel.Review.joining([builds, nil], chosen: [(URL(fileURLWithPath: "/gone"), "gone")])
        #expect(gone?.dropped == ["gone"], "a ticked file that is no longer there is said, not skipped")
        #expect(RoomFolderTrashModel.Review.joining([nil], chosen: [(URL(fileURLWithPath: "/gone"), "gone")])?.requests.isEmpty == true)
    }
}
