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
        var found: [UntouchedItem] = []
        let taken = ContinuousClock().measure {
            found = UntouchedFinder.findForCleanUp(in: tree, root: home, excluding: [], now: later, smallest: 1)
        }
        print("200 big files found in \(taken)")
        #expect(UntouchedFinder.mostListed == 200)
        #expect(found.count == 200)
    }

    @Test func sortLeavesOutNamesThatChangedCaseSinceTheScan() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        try write("Movies/clip.mov", in: home)
        try write("Movies/Renders/a.mov", in: home)
        func offered(file: String, folder: String) -> [String] {
            var remaining = 1_000
            let tree = node("", gb: 100, directory: true, [node("Movies", gb: 9, directory: true, [
                node("Movies/\(file)", gb: 5),
                node("Movies/\(folder)", gb: 4, directory: true, [node("Movies/\(folder)/a.mov", gb: 4)])])])
            return UntouchedFinder.findForSort(in: tree, root: home, excluding: [], reinstating: [], now: later,
                                               smallest: 1, remaining: &remaining).map(\.0.url.lastPathComponent).sorted()
        }
        #expect(offered(file: "clip.mov", folder: "Renders") == ["Renders", "clip.mov"])
        #expect(offered(file: "Clip.mov", folder: "renders") == [])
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
