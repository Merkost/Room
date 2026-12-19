import Foundation
import Testing
import RoomCore
@testable import RoomApp

/// Caches' leftovers, sorted into groups. Nothing here is ever ticked for the person.
@MainActor
struct RoomFoundListTests {
    private func item(_ name: String, gb: Int64, partial: Bool = false) -> RoomLeftItem {
        RoomLeftItem(url: URL(fileURLWithPath: "/Users/someone/Library/Caches/\(name)", isDirectory: true), place: .appCaches,
                     name: name, bytes: gb * 1_000_000_000, files: 10, reason: nil, isPartial: partial)
    }

    private func words(_ kind: FolderKind) -> FolderDescription {
        FolderDescription(kind: kind, regenerates: .yes, certainty: .possibly, fromModel: true)
    }

    private func list(_ items: [RoomLeftItem], _ kinds: [String: FolderKind], protected: [String] = [],
                      running: [RoomRunningApp] = [], canMove: Bool = true,
                      movable: (URL) -> Bool = { _ in true }) -> [RoomFoundGroup] {
        RoomFoundList.make(items: items, words: { kinds[$0.name].map(self.words) },
                           subject: { FolderSubject(name: $0.name,
                               path: "~/Library/\(kinds[$0.name] == .logs ? "Logs" : "Caches")/\($0.name)", place: $0.place) },
                           protected: protected, running: running, canMove: canMove, movable: movable)
    }

    @Test func junkIsGroupedByKindAndTheRestIsLeft() {
        let items = [item("blob", gb: 4), item("logsy", gb: 2), item("saved", gb: 3), item("bigger", gb: 9), item("what", gb: 1)]
        let groups = list(items, ["blob": .cache, "bigger": .cache, "logsy": .logs, "saved": .appState])
        #expect(groups.map(\.category) == [.cache, .logs, nil], "groups in a fixed order, the left ones last")
        #expect(groups[0].rows.map(\.item.name) == ["bigger", "blob"], "largest first")
        #expect(groups[0].bytes == 13_000_000_000)
        #expect(groups[0].rows.allSatisfy { $0.tickable })
        #expect(groups[2].rows.map(\.item.name) == ["saved", "what"])
        #expect(groups[2].rows.allSatisfy { !$0.tickable })
    }

    @Test func protectedAndPartlyReadFoldersAreLeft() {
        let items = [item("held", gb: 2), item("partly", gb: 2, partial: true)]
        let groups = list(items, ["held": .cache, "partly": .cache],
                          protected: ["/Users/someone/Library/Caches/held/work"])
        #expect(groups.map(\.category) == [nil])
        #expect(groups[0].rows.allSatisfy { !$0.tickable })
    }

    @Test func aFolderHoldingAnotherListedPlaceOrOutOfReachIsLeft() {
        var parent = item("studio", gb: 2)
        parent.holdsOtherPlaces = true
        let groups = list([parent], ["studio": .cache])
        #expect(groups.map(\.category) == [nil], "its size leaves that place out, so it must not move as a whole")
        let outside = list([item("elsewhere", gb: 2)], ["elsewhere": .cache], movable: { _ in false })
        #expect(outside.map(\.category) == [nil], "nothing the Trash would refuse is offered")
    }

    @Test func aMakersFolderWaitsForAnyOfItsApps() {
        let running = [RoomRunningApp(bundleID: "com.jetbrains.intellij", name: "IntelliJ IDEA")]
        let row = list([item("JetBrains", gb: 2)], ["JetBrains": .cache], running: running)[0].rows[0]
        #expect(!row.tickable && row.openApp == "IntelliJ IDEA")
    }

    @Test func helpersAndNormalizedNamesNoticeAnAppOpeningAfterReview() {
        let running = [RoomRunningApp(bundleID: "md.compass", name: "North Star")]
        for name in ["md.compass.ShipIt", "MD.COMPASS.helper.Renderer", "NorthStar", "north-star"] {
            let folder = item(name, gb: 2)
            let open = list([folder], [name: .cache], running: running)
            #expect(open[0].rows[0].openApp == "North Star", "\(name)")
            #expect(!RoomFoundList.stillTickable([folder.url], in: open))
            #expect(RoomFoundList.stillTickable([folder.url], in: list([folder], [name: .cache])))
        }
        for name in ["md.compass.backup", "md.compass.Other", "NorthStars", "NorthStarNotes"] {
            #expect(list([item(name, gb: 2)], [name: .cache], running: running)[0].rows[0].tickable, "\(name)")
        }
    }

    @Test func anOpenHelperAlsoKeepsItsParentAppCache() {
        let running = [RoomRunningApp(bundleID: "com.maker.Editor.helper.Renderer", name: "Renderer")]
        let name = "com.maker.Editor"
        let row = list([item(name, gb: 1)], [name: .cache], running: running)[0].rows[0]
        #expect(!row.tickable && row.openApp == "Renderer")
        #expect(list([item("com.maker.Reader", gb: 1)], ["com.maker.Reader": .cache],
                     running: running)[0].rows[0].tickable)
    }

    @Test(arguments: [false, true])
    func aLocalizedRunningAppStillKeepsItsNameBasedCache(shared: Bool) throws {
        let home = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let url = home.appendingPathComponent("Library/Caches/NorthStar", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        let entry = RoomLeftItem(url: url, place: .appCaches, name: "NorthStar", bytes: 1_000_000_000, files: 1, reason: nil)
        let request = FolderEvidence.Request(url: url, place: .appCaches, bytes: entry.bytes, files: 1, modifiedAt: nil)
        var owners = ["com.maker.studio": "North Star"]
        if shared { owners["io.other.star"] = "North-Star" }
        let found = try #require(FolderEvidence.subjects(for: [request], home: home, owners: owners)[url])
        if shared {
            #expect(found.ownerBundleID == nil && !found.allowsOwnerLookup)
            #expect(FolderDescriber.byRules(found).owner == nil)
        }
        let groups = RoomFoundList.make(items: [entry], words: { _ in self.words(.cache) }, subject: { _ in found },
            protected: [], running: [RoomRunningApp(bundleID: "com.maker.studio", name: "Étoile du Nord")], canMove: true)
        #expect(groups[0].rows[0].openApp == "Étoile du Nord")
        #expect(!RoomFoundList.stillTickable([url], in: groups))
        let unrelated = RoomFoundList.make(items: [entry], words: { _ in self.words(.cache) }, subject: { _ in found },
            protected: [], running: [RoomRunningApp(bundleID: "io.other.product", name: "Other")], canMove: true)
        #expect(RoomFoundList.stillTickable([url], in: unrelated))
    }

    @Test func aTickDoesNotOutliveWhatItWasMadeFor() {
        let items = [item("blob", gb: 4)]
        var selection = RoomFoundSelection()
        selection.toggle(list(items, ["blob": .cache])[0].rows[0])
        #expect(selection.chosen(in: list(items, ["blob": .logs])).isEmpty, "ticked as a cache, now listed as logs")
        selection.keep([])
        #expect(selection.chosen(in: list(items, ["blob": .cache])).isEmpty, "it does not come back ticked")
    }

    @Test func theReviewStopsWhenSomethingIsNoLongerTickable() {
        let items = [item("blob", gb: 4)]
        let url = items[0].url
        #expect(RoomFoundList.stillTickable([url], in: list(items, ["blob": .cache])))
        let opened = list(items, ["blob": .cache], running: [RoomRunningApp(bundleID: "x.blob", name: "blob")])
        #expect(!RoomFoundList.stillTickable([url], in: opened))
    }

    @Test func oldInstallersLeadAsTheirOwnGroup() {
        let installer = RoomLeftItem(url: URL(fileURLWithPath: "/Users/someone/Downloads/Tool.dmg"), place: .mapped,
                                     name: "Tool.dmg", bytes: 900_000_000, files: 1, reason: "Unchanged since 3 Oct")
        let groups = RoomFoundList.make(items: [item("blob", gb: 4)], words: { _ in self.words(.cache) },
            subject: { FolderSubject(name: $0.name, path: "~/Library/Caches/\($0.name)", place: $0.place) },
            installers: [installer], protected: [], running: [], canMove: true)
        #expect(groups.map(\.category) == [.installers, .cache])
        #expect(groups[0].rows[0].tickable)
        #expect(RoomFoundSelection().chosen(in: groups).isEmpty, "not ticked for anyone")
        let store = RoomFoundList.make(items: [], words: { _ in nil }, subject: { _ in nil }, installers: [installer],
                                       protected: [], running: [], canMove: false)
        #expect(store.first?.rows.first?.tickable == false)
    }

    @Test func aFinishedCheckLooksForInstallers() async {
        let model = RoomViewModel(engine: CacheEngine(configuration: CacheConfiguration(roots: [],
                homeDirectory: FileManager.default.temporaryDirectory), activityDirectory:
                FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)),
            findInstallers: { [OldInstaller(url: URL(fileURLWithPath: "/Users/someone/Downloads/Tool.dmg"),
                                            bytes: 900_000_000, changedAt: Date(timeIntervalSince1970: 0))] })
        #expect(model.installers.isEmpty)
        await model.refreshInstallers()
        #expect(model.installers.map(\.name) == ["Tool.dmg"])
        #expect(model.installers.first?.reason?.hasPrefix("Unchanged since ") == true)
    }

    @Test func anOpenAppsFolderWaitsInItsGroup() {
        let items = [item("com.example.player", gb: 2)]
        let running = [RoomRunningApp(bundleID: "com.example.Player", name: "Player")]
        let row = list(items, ["com.example.player": .cache], running: running)[0].rows[0]
        #expect(!row.tickable && row.openApp == "Player")
    }

    @Test func theStoreEditionShowsGroupsWithoutTicks() {
        let groups = list([item("blob", gb: 4)], ["blob": .cache], canMove: false)
        #expect(groups.map(\.category) == [.cache])
        #expect(!groups[0].rows[0].tickable)
    }

    @Test func onlyWhatIsStillTickableCountsAsTicked() {
        let items = [item("blob", gb: 4), item("saved", gb: 3)]
        let groups = list(items, ["blob": .cache, "saved": .appState])
        var selection = RoomFoundSelection()
        #expect(selection.chosen(in: groups).isEmpty, "nothing starts ticked")
        for row in groups.flatMap(\.rows) { selection.toggle(row) }
        #expect(selection.chosen(in: groups).map(\.item.name) == ["blob"])
        let later = list(items, ["blob": .userData])
        #expect(selection.chosen(in: later).isEmpty, "a folder that is no longer junk drops out")
    }

    @Test func ticksReviewAsFoundFoldersWithTheirOwnWords() async throws {
        #if !ROOM_APP_STORE
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("Found-\(UUID().uuidString)").resolvingSymlinksInPath()
        let home = base.appendingPathComponent("home", isDirectory: true)
        let cache = home.appendingPathComponent("Library/Caches/blob", isDirectory: true)
        let trash = base.appendingPathComponent("trash", isDirectory: true)
        for url in [cache, trash] { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
        defer { try? FileManager.default.removeItem(at: base) }
        let model = RoomFolderTrashModel(home: home, directory: base.appendingPathComponent("receipts")) { source in
            let destination = trash.appendingPathComponent(UUID().uuidString)
            try FileManager.default.moveItem(at: source, to: destination)
            return destination
        }
        let row = RoomFoundRow(item: RoomLeftItem(url: cache, place: .appCaches, name: "blob", bytes: 4_000_000_000,
                                                  files: 1, reason: nil), category: .cache, tickable: true)
        let review = try #require(model.review(found: [row]))
        #expect(review.requests.map(\.offer) == [.folder(.appCaches)], "looked at again at the move")
        #expect(review.isFound)
        #expect(RoomReviewWords.body(.foundFolders).contains("can be wrong"))
        let receipt = try #require(await model.move(review.accepting(await model.cautions(for: review))))
        #expect(model.activity.first?.title == "blob")
        #expect(model.trashedPaths == [cache.path])
        await model.restore(receipt.id)
        #expect(model.trashedPaths.isEmpty, "put back, so it is listed again")
        #endif
    }
}
