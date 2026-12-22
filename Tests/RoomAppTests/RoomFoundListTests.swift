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

    @Test func eachHeldRowExplainsTheDecisionThatDisabledIt() throws {
        let held = item("Held", gb: 2)
        var parent = item("Parent", gb: 1)
        parent.holdsOtherPlaces = true
        let items = [held, parent, item("partial", gb: 2, partial: true), item("private", gb: 4),
                     item("settings", gb: 3), item("unknown", gb: 2), item("unavailable", gb: 1)]
        let groups = list(items, ["Held": .cache, "Parent": .cache, "private": .userData,
                                  "settings": .appState, "unavailable": .cache],
                          protected: [held.id.lowercased() + "/Child"], movable: { $0.lastPathComponent != "unavailable" })
        #expect(groups.map(\.category) == [nil])
        let rows = try #require(groups.last?.rows)
        let reasons = Dictionary(uniqueKeysWithValues: rows.map { ($0.item.name, $0.hold) }).compactMapValues { $0 }
        #expect(reasons["Held"] == .protectedLocation)
        #expect(reasons["Parent"] == .containsPlace)
        #expect(reasons["partial"] == .folder(.partial))
        #expect(reasons["private"] == .folder(.personalFiles))
        #expect(reasons["settings"] == .folder(.appData))
        #expect(reasons["unknown"] == .folder(.unidentified))
        #expect(reasons["unavailable"] == .unavailable)
        #expect(rows.allSatisfy { !$0.tickable && $0.hold?.line.isEmpty == false })
    }

    @Test func anInstallerCannotBypassTheSameProtectionAsAFolder() throws {
        let held = RoomLeftItem(url: URL(fileURLWithPath: "/tmp/Tools/Café/One.dmg"), place: .mapped,
                                name: "One.dmg", bytes: 100_000_000, files: 1, reason: nil)
        let other = RoomLeftItem(url: URL(fileURLWithPath: "/tmp/Tools/Café2/Two.dmg"), place: .mapped,
                                 name: "Two.dmg", bytes: 200_000_000, files: 1, reason: nil)
        let groups = RoomFoundList.make(items: [], words: { _ in nil }, subject: { _ in nil },
                                       installers: [held, other], protected: ["/private/tmp/tools/Cafe\u{301}"],
                                       running: [], canMove: true)
        #expect(groups.flatMap(\.rows).filter(\.tickable).map(\.item.name) == ["Two.dmg"])
        #expect(!RoomFoundList.stillTickable([held.url], in: groups))
    }

    @Test func theSourceOfAHoldIsSpecificWithoutExposingANameOrPath() throws {
        let file = item("Personal Name", gb: 3)
        for (marks, reason): (Set<FolderMark>, FolderCategory.HoldReason) in [
            ([.hasGit], .project), ([.hasPersonalFiles], .personalFiles), ([.hasApps], .apps),
            ([.hasOtherDatabase], .database), ([.hasModelFiles], .models),
            ([.hasPersonalFiles, .hasCredentials], .credentials), ([.hasPersonalFiles, .hasSavedProgress], .savedProgress),
            ([.hasPersonalFiles, .hasBackups], .backup)
        ] {
            let subject = FolderSubject(name: file.name, path: file.id, place: .appCaches, marks: marks)
            let groups = RoomFoundList.make(items: [file], words: { _ in self.words(.cache) },
                                            subject: { _ in subject }, protected: [], running: [], canMove: true)
            let hold = try #require(groups.first?.rows.first?.hold)
            #expect(hold == .folder(reason))
            #expect(!hold.line.contains(file.name) && !hold.line.contains("/"))
        }
    }

    @Test func holdExplainsAnUnknownFolderWithoutRepeatingThePlaceholder() {
        let unknown = FolderDescription()
        let known = FolderDescription(owner: "Studio", kind: .cache)
        #expect(RoomCachesLeftCopy.display(unknown, hold: .folder(.project)) == nil)
        #expect(RoomCachesLeftCopy.display(known, hold: .changed) == nil)
        #expect(RoomCachesLeftCopy.display(known, hold: .folder(.database)) == known)
        #expect(RoomCachesLeftCopy.display(unknown, hold: nil) == unknown)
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
        let backup = "md.compass.backup"
        let held = list([item(backup, gb: 2)], [backup: .cache], running: running)[0].rows[0]
        #expect(held.openApp == nil && !held.tickable, "A backup stays even when no app owns it")
        for name in ["md.compass.backdrop", "md.compass.Other", "NorthStars", "NorthStarNotes"] {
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
        #expect(groups[0].rows[0].hold?.line == "Pick it on the Disk Map to move it.")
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

    @Test func aReplacementAtTheSamePathCannotInheritAnEarlierChoice() async throws {
        #if !ROOM_APP_STORE
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("Found-\(UUID())").resolvingSymlinksInPath()
        let home = base.appendingPathComponent("home", isDirectory: true)
        let cache = home.appendingPathComponent("Library/Caches/blob", isDirectory: true)
        let receipts = base.appendingPathComponent("receipts")
        let trash = RoomFolderTrashModel(home: home, directory: receipts) { _ in
            Issue.record("A changed folder must not reach the Trash")
            throw CocoaError(.fileWriteUnknown)
        }
        let manager = FileManager.default
        try manager.createDirectory(at: cache, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: base) }
        func read() throws -> RoomLeftItem {
            let identity = try #require(FileIdentity.scanRoot(cache))
            return RoomLeftItem(url: cache, place: .appCaches, name: "blob", bytes: 100_000_000,
                                files: 1, reason: nil, scannedIdentity: identity)
        }
        var selection = RoomFoundSelection()
        let first = try read()
        let oldRow = list([first], ["blob": .cache])[0].rows[0]
        selection.toggle(oldRow)
        let initial = try #require(trash.review(found: [oldRow]))
        try manager.moveItem(at: cache, to: base.appendingPathComponent("previous"))
        try manager.createDirectory(at: cache, withIntermediateDirectories: true)
        let next = try read()
        let groups = list([next], ["blob": .cache])
        #expect(selection.chosen(in: groups).isEmpty)
        #expect(!RoomFoundList.stillTickable(initial.requests, in: groups))
        #expect(trash.review(found: [oldRow]) == nil)
        let subject = try #require(FolderEvidence.subjects(for: [
            .init(url: cache, place: .appCaches, bytes: 100_000_000, files: 1, modifiedAt: nil)
        ], home: home, owners: [:])[cache])
        let stale = RoomFoundList.make(items: [first], words: { _ in self.words(.cache) },
                                       subject: { _ in subject }, protected: [], running: [], canMove: true)
        #expect(stale.first?.rows.first?.hold == .changed)
        let replacement = groups[0].rows[0]
        selection.toggle(replacement)
        #expect(selection.chosen(in: groups) == [replacement])
        let current = try #require(trash.review(found: [replacement]))
        #expect(RoomFoundList.stillTickable(current.requests, in: groups))
        let extra = cache.appendingPathComponent("new.bin")
        try Data([12, 34]).write(to: extra)
        let result = try #require(await trash.move(current.accepting(await trash.cautions(for: current))))
        #expect(result.items.first?.status == .failed)
        #expect(manager.fileExists(atPath: extra.path))
        #endif
    }

    @Test func installerReviewKeepsTheObservedContentsAndCategory() throws {
        #if !ROOM_APP_STORE
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("Installer-\(UUID())")
        let url = base.appendingPathComponent("Downloads/Suite.pkg", isDirectory: true)
        let manager = FileManager.default
        try manager.createDirectory(at: url, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: base) }
        let part = url.appendingPathComponent("Contents.bin")
        try Data(repeating: 42, count: 11_000_000).write(to: part)
        let later = Date().addingTimeInterval(40 * 86_400)
        let measured = try #require(OldInstallerFinder.find(in: [url.deletingLastPathComponent()], now: later).first)
        let installer = RoomLeftItem(url: url, place: .mapped, name: "Suite.pkg", bytes: measured.bytes,
                                     files: measured.fileCount, reason: nil, stamp: measured.stamp)
        let row = RoomFoundRow(item: installer, category: .installers, tickable: true)
        let trash = RoomFolderTrashModel(home: base, directory: base.appendingPathComponent("Receipts")) { _ in
            throw CocoaError(.fileWriteNoPermission)
        }
        let review = try #require(trash.review(found: [row]))
        #expect(review.requests.first?.expectedStamp == measured.stamp)
        #expect(review.requests.first?.offer == .installer)
        #expect(RoomFoundList.stillTickable(review.requests, in: [.init(category: .installers, rows: [row])]))
        try Data(repeating: 16, count: 11_000_000).write(to: part)
        var replacement = installer
        let updated = try #require(FolderTrashEngine.stamp(of: url))
        #expect(updated != installer.stamp)
        replacement.stamp = updated
        let changed = RoomFoundRow(item: replacement, category: .installers, tickable: true)
        #expect(!RoomFoundList.stillTickable(review.requests, in: [.init(category: .installers, rows: [changed])]))
        var selection = RoomFoundSelection()
        selection.toggle(row)
        #expect(!selection.isTicked(changed))
        #endif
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
