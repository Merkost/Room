import Foundation
import Testing
@testable import RoomCore

struct UntouchedFinderTests {
    private let later = Date().addingTimeInterval(200 * 86_400)

    private func makeHome() throws -> URL {
        let home = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("untouched-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        return home
    }

    @discardableResult private func write(_ path: String, in home: URL, changed: Date? = nil) throws -> URL {
        let url = home.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: url)
        if let changed { try FileManager.default.setAttributes([.modificationDate: changed], ofItemAtPath: url.path) }
        return url
    }

    private func node(_ path: String, gb: Double, directory: Bool = false, _ children: [RoomTreeNode] = []) -> RoomTreeNode {
        RoomTreeNode(name: (path as NSString).lastPathComponent, relativePath: path, allocatedBytes: Int64(gb * 1e9),
                     fileCount: 1, kindBytes: ["media": 5, "documents": 2], isPartial: false, isDirectory: directory,
                     children: children, other: nil)
    }

    private func names(_ home: URL, _ children: [RoomTreeNode], excluding: Set<String> = []) -> [String] {
        UntouchedFinder.find(in: node("", gb: 100, directory: true, children), root: home, excluding: excluding, now: later)
            .map { $0.url.path.replacingOccurrences(of: home.path + "/", with: "") }
    }

    @Test func listsBigOldFilesLargestFirstAndOnlyFromPersonalFolders() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        for path in ["Movies/wedding.mov", "Downloads/old.zip", "Downloads/small.zip", "Library/big.db"] {
            try write(path, in: home)
        }
        let found = names(home, [
            node("Movies", gb: 9, directory: true, [node("Movies/wedding.mov", gb: 9)]),
            node("Downloads", gb: 12, directory: true, [node("Downloads/old.zip", gb: 11), node("Downloads/small.zip", gb: 0.1)]),
            node("Library", gb: 50, directory: true, [node("Library/big.db", gb: 50)])])
        #expect(found == ["Downloads/old.zip", "Movies/wedding.mov"])
    }

    @Test func cleanUpFindsUpToTwoHundredWithinItsReads() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let files = try (0..<230).map { index in
            let path = "Movies/clip-\(index).mov"
            try write(path, in: home)
            return node(path, gb: 1)
        }
        let tree = node("", gb: 500, directory: true, [node("Movies", gb: 230, directory: true, files)])
        let found = UntouchedFinder.findForCleanUp(in: tree, root: home, excluding: [], now: later, smallest: 1)
        #expect(UntouchedFinder.mostListed == 200)
        #expect(found.count == 200)
    }

    @Test func cleanUpLeavesOutNamesThatChangedCaseSinceTheScan() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        try write("Movies/clip.mov", in: home)
        try write("Movies/Renders/a.mov", in: home)
        func offered(file: String, folder: String) -> [String] {
            cleanUp(home, [node("Movies", gb: 9, directory: true, [
                node("Movies/\(file)", gb: 5),
                node("Movies/\(folder)", gb: 4, directory: true, [node("Movies/\(folder)/a.mov", gb: 4)])])])
        }
        #expect(offered(file: "clip.mov", folder: "Renders") == ["Movies/Renders", "Movies/clip.mov"])
        #expect(offered(file: "Clip.mov", folder: "renders") == [])
    }

    // MARK: What is kept or left out

    /// What Clean Up's search offers, by name.
    private func cleanUp(_ home: URL, _ children: [RoomTreeNode], excluding: [URL] = [],
                         kept: [String: FolderTrashStamp] = [:], inTrash: Set<String> = [], mostRead: Int = 1_000) -> [String] {
        UntouchedFinder.findForCleanUp(in: node("", gb: 100, directory: true, children), root: home,
                                       excluding: Set(excluding.map(\.path)), kept: kept, inTrash: inTrash, now: later,
                                       smallest: 1, mostRead: mostRead)
            .map { $0.url.path.replacingOccurrences(of: home.path + "/", with: "") }.sorted()
    }

    /// Two films in a folder beside a third.
    private func films() throws -> (home: URL, folder: URL, tree: [RoomTreeNode]) {
        let home = try makeHome()
        let first = try write("Movies/Café/one.mov", in: home)
        try write("Movies/Café/two.mov", in: home)
        try write("Movies/three.mov", in: home)
        return (home, first.deletingLastPathComponent(), [node("Movies", gb: 9, directory: true, [
            node("Movies/Café", gb: 6, directory: true, [node("Movies/Café/one.mov", gb: 3), node("Movies/Café/two.mov", gb: 3)]),
            node("Movies/three.mov", gb: 3)])])
    }

    private let pieces = ["Movies/Café/one.mov", "Movies/Café/two.mov", "Movies/three.mov"]

    @Test func aFolderNeverTakesAKeptFileAlong() throws {
        let (home, folder, tree) = try films()
        defer { try? FileManager.default.removeItem(at: home) }
        #expect(cleanUp(home, tree) == ["Movies/Café", "Movies/three.mov"])
        let film = folder.appendingPathComponent("one.mov")
        let stamp = try #require(FolderTrashEngine.stamp(of: film))
        // The kept file itself is still listed, where it says that it is kept.
        #expect(cleanUp(home, tree, kept: [film.path: stamp]) == pieces)
        for other in ["movies/CAFE\u{301}/ONE.mov", "Movies/Cafe\u{301}/one.mov"] {
            #expect(cleanUp(home, tree, kept: [home.path + "/" + other: stamp]) == pieces, "\(other)")
        }
        #expect(cleanUp(home, tree, kept: [folder.path + " two/one.mov": stamp]).contains("Movies/Café"), "only a name that starts the same")

        // Its place is enough, whatever became of the file.
        try Data("changed".utf8).write(to: film)
        #expect(cleanUp(home, tree, kept: [film.path: stamp]) == pieces)
        try FileManager.default.removeItem(at: film)
        #expect(cleanUp(home, tree, kept: [film.path: stamp]) == Array(pieces.dropFirst()))
        #expect(cleanUp(home, tree) == ["Movies/Café", "Movies/three.mov"])
    }

    @Test func nothingInAKeptFolderIsOffered() throws {
        let (home, folder, tree) = try films()
        defer { try? FileManager.default.removeItem(at: home) }
        // Something new in it, so it can't be offered as one thing.
        let new = try write("Movies/Café/new.txt", in: home, changed: later)
        #expect(cleanUp(home, tree) == pieces)
        let stamp = try #require(FolderTrashEngine.stamp(of: folder))
        #expect(cleanUp(home, tree, kept: [folder.path: stamp]) == ["Movies/three.mov"])
        #expect(cleanUp(home, tree, kept: [home.path + "/MOVIES/cafe\u{301}": stamp]) == ["Movies/three.mov"])
        // A file inside changed. It's the same folder all the same.
        try FileManager.default.setAttributes([.modificationDate: later.addingTimeInterval(-60)], ofItemAtPath: new.path)
        #expect(cleanUp(home, tree, kept: [folder.path: stamp]) == ["Movies/three.mov"])

        // Without the new file it is old enough again, and listed as the kept folder it is.
        try FileManager.default.removeItem(at: new)
        let old = try #require(FolderTrashEngine.stamp(of: folder))
        #expect(cleanUp(home, tree, kept: [folder.path: old]) == ["Movies/Café", "Movies/three.mov"])

        // Another folder in its place was never kept.
        try FileManager.default.moveItem(at: folder, to: home.appendingPathComponent("previous"))
        for name in ["one.mov", "two.mov"] { try write("Movies/Café/" + name, in: home) }
        try write("Movies/Café/new.txt", in: home, changed: later)
        #expect(cleanUp(home, tree, kept: [folder.path: old]) == pieces)
    }

    /// Put Back returns a thing to the folder it came from, so that folder has to stay.
    @Test func aFolderStaysWhileSomethingFromItWaitsInTrash() throws {
        let (home, folder, tree) = try films()
        defer { try? FileManager.default.removeItem(at: home) }
        let film = folder.appendingPathComponent("one.mov")
        try FileManager.default.removeItem(at: film)
        #expect(cleanUp(home, tree) == ["Movies/Café", "Movies/three.mov"])
        #expect(cleanUp(home, tree, inTrash: [film.path]) == ["Movies/Café/two.mov", "Movies/three.mov"])
        #expect(cleanUp(home, tree, inTrash: [home.path + "/movies/CAFE\u{301}/ONE.mov"]) == ["Movies/Café/two.mov", "Movies/three.mov"])
        // Another thing at the place it left can go.
        #expect(cleanUp(home, tree, inTrash: [folder.path]) == ["Movies/Café", "Movies/three.mov"])
    }

    @Test func nothingIsOfferedTogetherWithWhatHoldsIt() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let installer = try write("Downloads/Old/Setup.dmg", in: home)
        try write("Downloads/Old/film.mov", in: home)
        try write("Downloads/Old/Raw/a.dng", in: home)
        let letter = try write("Downloads/Old/Raw/Private/letter.pages", in: home)
        let tree = [node("Downloads", gb: 9, directory: true, [node("Downloads/Old", gb: 9, directory: true, [
            node("Downloads/Old/Setup.dmg", gb: 3), node("Downloads/Old/film.mov", gb: 3),
            node("Downloads/Old/Raw", gb: 3, directory: true, [node("Downloads/Old/Raw/a.dng", gb: 2)])])])]
        #expect(cleanUp(home, tree) == ["Downloads/Old"])
        // Old installers are listed on their own.
        #expect(cleanUp(home, tree, excluding: [installer]) == ["Downloads/Old/Raw", "Downloads/Old/film.mov"])
        // Never Suggest, however far down and however it's spelled.
        let spelled = URL(fileURLWithPath: letter.path.replacingOccurrences(of: "Old/Raw/Private", with: "OLD/raw/private"))
        #expect(cleanUp(home, tree, excluding: [spelled])
            == ["Downloads/Old/Raw/a.dng", "Downloads/Old/Setup.dmg", "Downloads/Old/film.mov"])
        #expect(cleanUp(home, tree, excluding: [letter.deletingLastPathComponent(), installer])
            == ["Downloads/Old/Raw/a.dng", "Downloads/Old/film.mov"])
    }

    @Test func aSearchStaysWithinItsReadsAndACancelledOneFindsNothing() async throws {
        let (home, _, tree) = try films()
        defer { try? FileManager.default.removeItem(at: home) }
        let all = ["Movies/Café", "Movies/three.mov"]
        #expect(cleanUp(home, tree) == all)
        // Too few to read the folder with: neither it nor what comes after it is offered unread.
        for reads in 0...4 { #expect(cleanUp(home, tree, mostRead: reads).isEmpty, "\(reads)") }
        #expect(cleanUp(home, tree, mostRead: 100) == all)
        let cancelled = await Task.detached {
            withUnsafeCurrentTask { $0?.cancel() }
            return self.cleanUp(home, tree)
        }.value
        #expect(cancelled.isEmpty)
    }

    @Test func aSavedMapCannotSupplyStaleSizesOrFollowProtectedPathsIntoCleanUp() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let item = try write("Movies/clip.mov", in: home)
        let tree = node("", gb: 80, directory: true, [node("Movies", gb: 42, directory: true, [node("Movies/clip.mov", gb: 42)])])
        let actual = try #require(UntouchedFinder.findForCleanUp(in: tree, root: home, excluding: [], now: later, smallest: 1).first)
        #expect(actual.bytes > 0 && actual.bytes < 1_000_000)
        let stamp = try #require(actual.stamp)
        let original = try #require(FileIdentity.scanRoot(item))
        #expect(stamp.matchesRoot(original))
        #expect(actual.scannedDevice == stamp.device)
        let blocked = item.roomWithoutSystemAliases.path.uppercased()
        #expect(UntouchedFinder.findForCleanUp(in: tree, root: home, excluding: [blocked], now: later, smallest: 1).isEmpty)
        #expect(UntouchedFinder.findForCleanUp(in: tree, root: home, excluding: [], now: later, smallest: 1, mostRead: 0).isEmpty)
        #expect(UntouchedFinder.findForCleanUp(in: tree, root: home, excluding: [], now: later).isEmpty)
        try FileManager.default.moveItem(at: item, to: home.appendingPathComponent("previous"))
        try write("Movies/clip.mov", in: home)
        let replacement = try #require(FileIdentity.scanRoot(item))
        #expect(!stamp.matchesRoot(replacement))
    }

    @Test func aProtectionMatchesANameHoweverItsAccentsAreStored() {
        #expect(RoomProtectionPath("/Movies/\u{03B1}\u{0345}\u{0301}") == RoomProtectionPath("/Movies/\u{1FB4}"))
    }

    @Test func aFolderWithOneRecentFileIsOpenedInsteadOfOffered() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        try write("Pictures/trip/raw.dng", in: home)
        try write("Pictures/trip/today.txt", in: home, changed: later)
        try write("Pictures/scans/a.tiff", in: home)
        let found = names(home, [node("Pictures", gb: 9, directory: true, [
            node("Pictures/trip", gb: 5, directory: true, [node("Pictures/trip/raw.dng", gb: 4)]),
            node("Pictures/scans", gb: 3, directory: true, [node("Pictures/scans/a.tiff", gb: 3)])])])
        #expect(found == ["Pictures/trip/raw.dng", "Pictures/scans"])
    }

    @Test func nestedBackupsCredentialsAndGameProgressStayOutEvenAfterTheyAge() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let folder = home.appendingPathComponent("Downloads/Archive")
        let tree = node("", gb: 8, directory: true, [
            node("Downloads", gb: 8, directory: true, [node("Downloads/Archive", gb: 8, directory: true)])])
        try write("Downloads/Archive/video.mov", in: home)
        func findsArchive() -> Bool {
            !UntouchedFinder.findForCleanUp(in: tree, root: home, excluding: [], now: later, smallest: 1).isEmpty
        }
        #expect(findsArchive())
        for name in ["credentials.tfrc.json", ".npmrc", "application_default_credentials.json", "level-1.SAV",
                     "Task List.OFOCUS-BACKUP", "Personal.dtbase2", "old.bak", "db.sql.zst", "notes.sqlite3.gz", "remote.backup"] {
            let item = try write("Downloads/Archive/backup/" + name, in: home)
            #expect(!findsArchive(), "\(name)")
            #expect(!UntouchedFinder.isStillUntouched(folder, now: later), "\(name)")
            try FileManager.default.removeItem(at: item)
        }
        #expect(findsArchive())
    }

    @Test func projectsLibrariesHiddenAndListedThingsAreLeftOut() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        try write("Documents/app/package.json", in: home)
        try write("Documents/app/video.mov", in: home)
        try write("Documents/holds/photos.photoslibrary/a", in: home)
        try write("Documents/Photos.photoslibrary/a", in: home)
        try write("Documents/.secret/a", in: home)
        let listed = try write("Documents/listed/tool.dmg", in: home)
        let found = names(home, [node("Documents", gb: 60, directory: true, [
            node("Documents/app", gb: 9, directory: true, [node("Documents/app/video.mov", gb: 9)]),
            node("Documents/holds", gb: 9, directory: true),
            node("Documents/Photos.photoslibrary", gb: 9, directory: true),
            node("Documents/.secret", gb: 9, directory: true),
            node("Documents/listed", gb: 9, directory: true, [node("Documents/listed/tool.dmg", gb: 9)])])],
            excluding: [listed.path])
        #expect(found.isEmpty)
    }

    @Test func finderLookingAtAFolderDoesNotMakeItRecent() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let file = try write("Desktop/shoot/a.mov", in: home)
        try write("Desktop/shoot/.DS_Store", in: home, changed: later)
        let folder = file.deletingLastPathComponent()
        #expect(UntouchedFinder.isStillUntouched(folder, now: later))
        try write("Desktop/shoot/new.mov", in: home, changed: later)
        #expect(!UntouchedFinder.isStillUntouched(folder, now: later))
        #expect(!UntouchedFinder.isStillUntouched(file, now: Date()), "nothing is old yet")
        #expect(!UntouchedFinder.isStillUntouched(home.appendingPathComponent("gone"), now: later))
    }

    @Test func somethingThatChangedSinceTheCheckStaysWhereItIs() async throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let file = try write("Movies/a.mov", in: home)
        let identity = try #require(FolderTrashEngine.identity(of: file))
        func move(now: Date) async throws -> FolderTrashReceipt {
            let engine = FolderTrashEngine(home: home, directory: home.appendingPathComponent("Library/receipts"),
                                           trash: { $0 }, now: { now })
            return try await engine.move([FolderTrashRequest(url: file, bytes: 1, device: identity.device,
                                                             inode: identity.inode, offer: .untouched)])
        }
        #expect(try await move(now: Date()).movedCount == 0)
        #expect(try await move(now: later).movedCount == 1)
    }
}
