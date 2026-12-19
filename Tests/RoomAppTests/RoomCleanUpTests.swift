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

    @Test func selectionUsesOnlyChosenBytesAndOmitsFinderOnlyPlaces() {
        var finder = item("Finder", gb: 12, going: 12, part: .untouched)
        finder.tickable = false
        let plan = RoomCleanUpSelection([finder, item("Some", gb: 9, going: 2), item("None", gb: 12),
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

    @Test func distinguishesRoomReviewFromFinderWithoutCountingTheSelectionTwice() {
        var build = item("build", gb: 11, part: .builds)
        var movie = item("movie", gb: 33, part: .untouched)
        build.tickable = false
        movie.tickable = false
        let finder = RoomCleanUpList.destinations([build, movie])
        #expect(finder.title == "44 GB in Finder")
        #expect(finder.finderOnly)
        #expect(finder.selectionHint == "Arrows open Finder.")
        let mixed = RoomCleanUpList.destinations([build, movie, item("cache", gb: 0.503, going: 0.2)])
        #expect(mixed.title == "503 MB in Room · 44 GB in Finder")
        #expect(mixed.reviewTitle == "45 GB to review")
        #expect(mixed.reviewAccessibility == "45 GB to review in Clean Up. Not free yet.")
        #expect(!mixed.finderOnly)
        #expect(mixed.selectionHint == "Circles select. Arrows open Finder.")
        #expect(RoomCleanUpList.destinations([item("cache", gb: 1)]).selectionHint == "Click to select or deselect.")
        #expect(RoomCleanUpList.destinations([]).title.isEmpty)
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
