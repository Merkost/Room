// The rule is the direct edition's: the App Store engine reads only approved folders and offers none of these.
#if !ROOM_APP_STORE
import Foundation
import Synchronization
import Testing
@testable import RoomCore

/// An installed app's own cache folder is offered, never ticked, and only while every condition holds.
@Suite("Installed apps' caches", .serialized)
struct AppCacheRuleTests {
    private let spotify = InstalledApp(name: "Spotify", bundleID: "com.spotify.client", executable: "Spotify")

    @Test func anOldCacheOfAClosedAppIsOfferedAndNeverTicked() async throws {
        let home = try AppCacheHome()
        defer { home.remove() }
        try home.cache("com.spotify.client", files: ["Data/blob": 11_000_000], daysOld: 40)
        let engine = home.engine(apps: [spotify])
        let report = await engine.scan()
        let group = try #require(report.groups.first { $0.id == "appcache:com.spotify.client" })
        let entry = try #require(group.entries.first)
        #expect(group.entries.count == 1 && entry.name == "com.spotify.client", "the folder moves whole")
        #expect(entry.eligibility.isOffered && entry.eligibility.isSelectable && !entry.eligibility.isEligible)
        #expect(report.eligibleEntries.isEmpty && report.eligibleBytes == 0)
    }

    @Test func tickingItMovesTheFolderAndRestoreBringsItBackEvenAfterTheAppIsGone() async throws {
        let home = try AppCacheHome()
        defer { home.remove() }
        let folder = try home.cache("com.spotify.client", files: ["Data/blob": 11_000_000], daysOld: 40)
        let engine = home.engine(apps: [spotify])
        let entry = try #require(await engine.scan().groups.first?.entries.first)
        let receipt = await engine.clean(entryIDs: [entry.id])
        #expect(receipt.trashedCount == 1, "\(receipt.issues)")
        #expect(!FileManager.default.fileExists(atPath: folder.path))

        let without = home.engine(apps: [])
        let restored = await without.restore(receiptID: receipt.id)
        #expect(restored.restoredCount == 1, "\(restored.issues)")
        #expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent("Data/blob").path))
    }

    @Test func aFolderWithAnythingRecentStaysEvenWhenAsked() async throws {
        let home = try AppCacheHome()
        defer { home.remove() }
        let folder = try home.cache("com.spotify.client", files: ["Data/blob": 11_000_000], daysOld: 40)
        try Data("new".utf8).write(to: folder.appendingPathComponent("Data/today"))
        let engine = home.engine(apps: [spotify])
        let entry = try #require(await engine.scan().groups.first?.entries.first)
        #expect(!entry.eligibility.isSelectable && entry.eligibility.reason?.contains("30 days") == true)
        let receipt = await engine.clean(entryIDs: [entry.id], includingRecent: [entry.id])
        #expect(receipt.trashedCount == 0 && FileManager.default.fileExists(atPath: folder.path))
    }

    @Test func anOpenAppKeepsItsCacheAndOneOpenedAfterTheCheckStopsTheMove() async throws {
        let home = try AppCacheHome()
        defer { home.remove() }
        let folder = try home.cache("com.spotify.client", files: ["blob": 11_000_000], daysOld: 40)
        let running = Names()
        running.set(["/Applications/Spotify.app/Contents/MacOS/Spotify"])
        let engine = home.engine(apps: [spotify], running: running)
        let open = try #require(await engine.scan().groups.first?.entries.first)
        #expect(open.eligibility.isInUse && !open.eligibility.isSelectable)

        running.set([])
        let closed = try #require(await engine.scan().groups.first?.entries.first)
        try #require(closed.eligibility.isOffered)
        running.set(["/Applications/Spotify.app/Contents/MacOS/Spotify"])
        let receipt = await engine.clean(entryIDs: [closed.id])
        #expect(receipt.items.first?.failure == .inUse && FileManager.default.fileExists(atPath: folder.path))
    }

    @Test(arguments: ["Exports/thesis.docx", "work/.git/HEAD", "Keys/vault.kdbx", "Library.photoslibrary/database/x",
                      "Mail/contract.pdf", "worktree/.git", "App/Thing.xcodeproj/project.pbxproj", "Notes/Draft.PAGES"])
    func documentsOrAProjectKeepTheFolder(path: String) async throws {
        let home = try AppCacheHome()
        defer { home.remove() }
        try home.cache("com.spotify.client", files: ["blob": 11_000_000, path: 10], daysOld: 40)
        let entry = try #require(await home.engine(apps: [spotify]).scan().groups.first?.entries.first)
        #expect(!entry.eligibility.isSelectable && entry.eligibility.reason?.contains("personal files") == true)
    }

    @Test(arguments: ["Settings/.env.local", "Auth/ID_ED25519", "Wallet/wallet.dat", "Data/credentials.db",
                      "work/terraform.tfstate.backup", "Build/App.xcarchive/Info.plist", "Keys/auth.p8",
                      "Keys/release.jks", "Keys/upload.keystore", "Keys/id_ed25519_sk", "Auth/adbkey",
                      "Diagnostics/trace.HAR", "Network/capture.pcapng", "VM/Linux.utm/config.plist",
                      "Screen/Recording.cmproj/Media/take.trec", "Snapshots/site.sql.gz", "DB/export.DUMP.xz",
                      "Infra/credentials.tfrc.json", "Team/application_default_credentials.json",
                      "private/.npmrc", "private/.pypirc", "private/.git-credentials", "Cloud/msal_token_cache.json",
                      "Game/slot_01.SAV", "Autosave/Checkpoint.save", "savegame/Player.savegame",
                      "Library/Today.ofocus-backup/records", "Library/Notes.dtbase2/data", "Archive/mail.BAK.gz",
                      "Files/Tasks.backup", "Tables/source.SQL", "Models/user.GGUF", "Adapters/trained.safetensors"])
    func savedDataKeepsAnOldAppCacheOutOfCleanup(path: String) async throws {
        let home = try AppCacheHome()
        defer { home.remove() }
        let folder = try home.cache("com.spotify.client", files: ["blob": 11_000_000, path: 10], daysOld: 40)
        let engine = home.engine(apps: [spotify])
        let entry = try #require(await engine.scan().groups.first?.entries.first)
        #expect(!entry.eligibility.isSelectable && entry.eligibility.reason?.contains("personal files") == true)
        let receipt = await engine.clean(entryIDs: [entry.id], includingRecent: [entry.id])
        #expect(receipt.trashedCount == 0)
        #expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent(path).path))
    }

    @Test func savedWorkAddedAfterAppCacheReviewPreventsTheMove() async throws {
        let home = try AppCacheHome()
        defer { home.remove() }
        let folder = try home.cache("com.spotify.client", files: ["blob": 11_000_000], daysOld: 40)
        let engine = home.engine(apps: [spotify])
        let entry = try #require(await engine.scan().groups.first?.entries.first)
        try #require(entry.eligibility.isOffered)
        // Preserve the age of the folder so a recent-file check alone cannot pass the test.
        try home.cache("com.spotify.client", files: ["Data/keys.p8": 10], daysOld: 40)
        let receipt = await engine.clean(entryIDs: [entry.id])
        #expect(receipt.trashedCount == 0)
        #expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent("Data/keys.p8").path))
    }

    @Test func aSmallFolderIsNotOffered() async throws {
        let home = try AppCacheHome()
        defer { home.remove() }
        try home.cache("com.spotify.client", files: ["blob": 1_000_000], daysOld: 40)
        let entry = try #require(await home.engine(apps: [spotify]).scan().groups.first?.entries.first)
        #expect(!entry.eligibility.isSelectable)
    }

    @Test func onlyAnInstalledThirdPartyAppsOwnFolderGetsTheRule() throws {
        let home = try AppCacheHome()
        defer { home.remove() }
        for name in ["com.spotify.client", "com.gone.app", "com.apple.Safari", "app.room.storage", "node.cache", "com.linear.ShipIt"] {
            try home.cache(name, files: ["blob": 10], daysOld: 40)
        }
        let apps = [spotify, InstalledApp(name: "Safari", bundleID: "com.apple.Safari"),
                    InstalledApp(name: "Room", bundleID: "app.room.storage"), InstalledApp(name: "Node", bundleID: "node.cache"),
                    InstalledApp(name: "Linear", bundleID: "com.linear.ShipIt")]
        let roots = home.configuration(apps: apps).roots.filter { $0.id.hasPrefix("appcache:") }
        #expect(roots.map(\.id) == ["appcache:com.spotify.client"], "the update folder keeps its own rule")
        #expect(roots.first?.guardedProcesses == ["spotify", "com.spotify.client"])
    }

    @Test func everyCopyOfAnAppKeepsTheSharedFolder() async throws {
        let home = try AppCacheHome()
        defer { home.remove() }
        try home.cache("com.spotify.client", files: ["blob": 11_000_000], daysOld: 40)
        let beta = InstalledApp(name: "Spotify Beta", bundleID: "com.spotify.client", executable: "SpotifyBeta")
        let running = Names()
        let engine = home.engine(apps: [beta, spotify], running: running)
        for process in ["Spotify", "SpotifyBeta"] {
            running.set(["/Applications/Any.app/Contents/MacOS/" + process])
            let entry = try #require(await engine.scan().groups.first?.entries.first)
            #expect(entry.eligibility.isInUse, "\(process)")
        }
        #expect(home.configuration(apps: [beta, spotify]).roots.first { $0.id.hasPrefix("appcache:") }?.title == "Spotify")
    }

    @Test func unrelatedCopiesDoNotGiveASharedCacheAnArbitraryName() throws {
        let home = try AppCacheHome()
        defer { home.remove() }
        let id = "io.studio.Orchid"
        try home.cache(id, files: ["blob": 20], daysOld: 40)
        let apps = [InstalledApp(name: "One", bundleID: id, displayName: "Paint"),
                    InstalledApp(name: "Two", bundleID: id, displayName: "Calendar")]
        let roots = home.configuration(apps: apps).roots
        let shared = try #require(roots.first { $0.isAppCache })
        #expect(shared.title == id)
        #expect(Set(shared.guardedProcesses).isSuperset(of: ["one", "two", "paint", "calendar"]))
    }

    @Test func aRenamedBundleUsesItsDisplayNameWithoutAdmittingAliasesForCleanup() throws {
        let home = try AppCacheHome()
        defer { home.remove() }
        for name in ["io.studio.Orchid", "OrchidSuite", "io.studio.Orchid.helper"] {
            try home.cache(name, files: ["blob": 20], daysOld: 40)
        }
        let app = InstalledApp(name: "Custom", bundleID: "io.studio.Orchid", executable: "Garden", displayName: "Orchid Suite")
        let roots = home.configuration(apps: [app]).roots.filter(\.isAppCache)
        #expect(roots.map(\.title) == ["Orchid Suite"])
        #expect(roots.map(\.id) == ["appcache:io.studio.Orchid"])
        #expect(roots.first.map { Set($0.guardedProcesses) } == ["custom", "garden", "orchid suite", "io.studio.orchid"])
    }

    @Test func picturesAndPlainTextAreOrdinaryCacheContents() {
        for name in ["thumb.jpg", "LICENSE.txt", "README.md", "cdn.example.ai", "release.jks.png", "credential-icon",
                     "id_ed25519.svg", "environment", "credentials.json.download", "adbkey.png", "example.har.tmp",
                     "tracking.utm.js", "capture.pcapng.icon", "backup.sql.gz.tmp", "export.db.png", "notes.bak.txt",
                     "archive.ofocus-backup.preview", "research.dtbase2.png", "archive.backups", "example.gguf.json"] {
            #expect(!PersonalFile.matches(name, isDirectory: name == "cdn.example.ai"), "\(name)")
        }
    }

    @Test func namesThatCouldLeaveTheFolderAreRefused() {
        for name in ["com.example/..", "..", "com..app", "com.a b.c", "com.apple.x", "APP.ROOM.STORAGE", "two.parts"] {
            #expect(!CacheRoot.isOfferableAppCacheName(name), "\(name)")
        }
        #expect(CacheRoot.isOfferableAppCacheName("com.tinyspeck.slackmacgap"))
        #expect(CacheRoot.appCache(recovering: "appcache:../../Documents", home: URL(fileURLWithPath: "/private/tmp")) == nil)
        #expect(CacheRoot.appCache(recovering: "fixture", home: URL(fileURLWithPath: "/private/tmp")) == nil)
    }

    @Test func installedAppsAreReadFromTheirOwnInfoFilesOneFolderDeep() throws {
        let home = try AppCacheHome()
        defer { home.remove() }
        try home.app("Applications/Spotify.app", id: "com.spotify.client", executable: "Spotify")
        try home.app("Applications/Setapp/Paste.app", id: "com.example.paste", executable: "Paste")
        try home.app("Applications/A/B/Deep.app", id: "com.example.deep", executable: "Deep")
        let apps = InstalledApp.all(in: [home.url.appendingPathComponent("Applications")])
        #expect(Set(apps.map(\.bundleID)) == ["com.spotify.client", "com.example.paste"])
        #expect(apps.first { $0.name == "Spotify" }?.executable == "Spotify")
    }
}

private final class Names: Sendable {
    private let state = Mutex<[String]>([])
    var value: [String] { state.withLock { $0 } }
    func set(_ names: [String]) { state.withLock { $0 = names } }
}

private struct AppCacheHome {
    let url: URL

    init() throws {
        url = URL(fileURLWithPath: "/private/tmp/RoomAppCache-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url.appendingPathComponent("fixture-trash"), withIntermediateDirectories: true)
    }

    /// Writes the files, then dates the whole tree, since a folder's own date counts too.
    @discardableResult
    func cache(_ name: String, files: [String: Int], daysOld: Double) throws -> URL {
        let folder = url.appendingPathComponent("Library/Caches/" + name, isDirectory: true)
        for (path, size) in files {
            let file = folder.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(repeating: 7, count: size).write(to: file)
        }
        let date = Date(timeIntervalSinceNow: -daysOld * 86_400)
        let inside = (FileManager.default.enumerator(atPath: folder.path)?.allObjects as? [String] ?? [])
        for path in inside.sorted(by: >) {
            try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: folder.appendingPathComponent(path).path)
        }
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: folder.path)
        return folder
    }

    func app(_ path: String, id: String, executable: String) throws {
        let contents = url.appendingPathComponent(path + "/Contents", isDirectory: true)
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        let data = try PropertyListSerialization.data(fromPropertyList:
            ["CFBundleIdentifier": id, "CFBundleExecutable": executable], format: .xml, options: 0)
        try data.write(to: contents.appendingPathComponent("Info.plist"))
    }

    func configuration(apps: [InstalledApp]) -> CacheConfiguration {
        CacheConfiguration.addingSmartSources(to: CacheConfiguration(roots: [], homeDirectory: url),
                                              installedApps: apps.map(\.name), appBundles: apps)
    }

    func engine(apps: [InstalledApp], running: Names = Names()) -> CacheEngine {
        let trash = url.appendingPathComponent("fixture-trash", isDirectory: true)
        return CacheEngine(configuration: configuration(apps: apps), activityDirectory: url.appendingPathComponent("activity"),
            processProvider: { running.value }, fixtureTrashDirectory: trash,
            trashProvider: { original in
                let destination = trash.appendingPathComponent(UUID().uuidString)
                try FileManager.default.moveItem(at: original, to: destination)
                return destination
            })
    }

    func remove() { try? FileManager.default.removeItem(at: url) }
}
#endif
