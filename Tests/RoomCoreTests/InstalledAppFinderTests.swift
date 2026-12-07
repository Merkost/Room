import Darwin
import Foundation
import Testing
@testable import RoomCore

#if !ROOM_APP_STORE
@Suite(.serialized)
struct InstalledAppFinderTests {
    @Test func findsAppsAtEitherRootAndOneLevelDown() async throws {
        let box = try AppFixture()
        defer { box.remove() }
        let outer = try box.app("Outside.app", bytes: 101_000_000)
        let inner = try box.app("Utilities/Inside.app", id: "com.example.inside", in: box.userApps, bytes: 101_000_000)
        _ = try box.app("Utilities/Extras/Too Deep.app", bytes: 101_000_000)
        _ = try box.app("Wrapper.bundle/Nested.app", bytes: 101_000_000)
        let result = await box.finder().find(now: box.now)
        #expect(Set(result.map(\.url)) == Set([outer, inner]))
        let row = try #require(result.first { $0.url == outer })
        #expect(row.name == "Fixture App")
        #expect(row.bundleIdentifier == "com.example.editor")
        #expect(row.version == "2.5")
        #expect(row.allocatedBytes >= 101_000_000)
        #expect(row.lastOpened == box.old)
        #expect(row.dateAdded == box.old)
    }

    @Test(arguments: ["com.apple.Example", "COM.APPLE.Example", "app.room.storage", "com.merkost.room", "", "com/example"])
    func excludesProtectedOrInvalidIdentifiers(id: String) async throws {
        let box = try AppFixture()
        defer { box.remove() }
        _ = try box.app("Excluded.app", id: id, bytes: 101_000_000)
        #expect(await box.finder().find(now: box.now).isEmpty)
    }

    @Test func excludesRunningMissingIdentifierAliasesLinksAndRedirectedMetadata() async throws {
        let box = try AppFixture()
        defer { box.remove() }
        let real = try box.app("Real.app", in: box.root, bytes: 101_000_000)
        _ = try box.app("Running.app", bytes: 101_000_000)
        _ = try box.app("Missing.app", id: nil, bytes: 101_000_000)
        let alias = box.apps.appendingPathComponent("Alias.app")
        try URL.writeBookmarkData(real.bookmarkData(options: .suitableForBookmarkFile), to: alias)
        let link = box.apps.appendingPathComponent("Link.app")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        let parentLink = box.apps.appendingPathComponent("Link to parent")
        try FileManager.default.createSymbolicLink(at: parentLink, withDestinationURL: box.root)
        let fake = try box.app("Redirected.app", bytes: 101_000_000)
        let plist = fake.appendingPathComponent("Contents/Info.plist")
        try FileManager.default.removeItem(at: plist)
        try FileManager.default.createSymbolicLink(at: plist, withDestinationURL: real.appendingPathComponent("Contents/Info.plist"))
        let finder = box.finder(isRunning: { url, _ in url.lastPathComponent == "Running.app" })
        #expect(await finder.find(now: box.now).isEmpty)
    }

    @Test func rejectsSystemPathsAndTheWrongVolume() throws {
        let box = try AppFixture()
        defer { box.remove() }
        #expect(AppFiles.isSystemPath(URL(fileURLWithPath: "/System/Applications/Example.app")))
        #expect(AppFiles.isSystemPath(URL(fileURLWithPath: "/system/Applications/Example.app")))
        #expect(!AppFiles.isSystemPath(URL(fileURLWithPath: "/System Apps/Example.app")))
        var source = stat()
        try #require(lstat(box.apps.path, &source) == 0)
        #expect(AppFiles.localDirectory(box.apps, on: source.st_dev) != nil)
        #expect(AppFiles.localDirectory(box.apps, on: source.st_dev ^ 1) == nil)
    }

    @Test func appliesTheAgeCutoffAndKeepsUnknownLastUseUnknown() async throws {
        let box = try AppFixture()
        defer { box.remove() }
        let cutoff = box.now.addingTimeInterval(-180 * 86_400)
        let opened = try box.app("Opened.app", bytes: 101_000_000)
        let noRecord = try box.app("No Record.app", id: "com.example.norecord", bytes: 101_000_000)
        let recentUse = try box.app("Recent Use.app", bytes: 101_000_000)
        let recentAddition = try box.app("Recent Addition.app", bytes: 101_000_000)
        let noDates = try box.app("No Dates.app", bytes: 101_000_000)
        let finder = box.finder(lastOpened: { url in
            switch url {
            case opened: cutoff
            case recentUse: cutoff.addingTimeInterval(1)
            default: nil
            }
        }, dateAdded: { url in
            switch url {
            case recentAddition: cutoff.addingTimeInterval(1)
            case noDates: nil
            default: cutoff
            }
        })
        let result = await finder.find(now: box.now)
        #expect(Set(result.map(\.url)) == Set([opened, noRecord]))
        #expect(result.first { $0.url == noRecord }?.lastOpened == nil)
        #expect(result.first { $0.url == noRecord }?.dateAdded == cutoff)
        #expect(result.first { $0.url == opened }?.lastOpened == cutoff)
    }

    @Test func usesAllocatedBundleAndExactDataBytesForTheThreshold() async throws {
        let box = try AppFixture()
        defer { box.remove() }
        let app = try box.app("Editor.app")
        let primary = try box.data("Caches/com.example.editor", bytes: 100_000_000)
        let matches = [
            ("Application Support/com.example.editor", true), ("Preferences/com.example.editor.plist", false),
            ("Containers/com.example.editor", true), ("Logs/com.example.editor", true),
            ("Saved Application State/com.example.editor.savedState", true), ("HTTPStorages/com.example.editor", true),
            ("WebKit/com.example.editor", true)
        ]
        var expected = Set([primary])
        for (path, folder) in matches { expected.insert(try box.data(path, folder: folder)) }
        for path in ["Caches/com.example.editor.helper", "Preferences/COM.EXAMPLE.EDITOR", "Caches/Fixture App",
                     "Preferences/com.example.editor.helper.plist", "Group Containers/com.example.editor",
                     "LaunchAgents/com.example.editor.plist", "Caches/com.example.editor.plist"] {
            _ = try box.data(path, folder: !path.hasSuffix(".plist"))
        }
        let result = await box.finder().find(now: box.now)
        let row = try #require(result.first)
        #expect(result.map(\.url) == [app])
        #expect(Set(row.data.map(\.url)) == expected)
        #expect(row.allocatedBytes < 100_000_000)
        #expect(row.totalAllocatedBytes >= 100_000_000 && row.totalAllocatedBytes == row.allocatedBytes + row.data.reduce(0) { $0 + $1.allocatedBytes })
    }

    @Test func excludesSmallAndSparseBundlesAndSharedDataEvenWhenTheOtherCopyIsRecent() async throws {
        let box = try AppFixture()
        defer { box.remove() }
        let editor = try box.app("Editor.app", bytes: 101_000_000)
        let second = try box.app("Newer.app", in: box.userApps)
        _ = try box.data("Caches/com.example.editor", bytes: 101_000_000)
        let sparse = try box.app("Sparse.app", id: "com.example.sparse")
        let handle = try FileHandle(forWritingTo: sparse.appendingPathComponent("Contents/Payload"))
        try handle.truncate(atOffset: 2_000_000_000)
        try handle.close()
        _ = try box.app("Small.app", id: "com.example.small")
        let recent = box.now
        let old = box.old
        let found = await box.finder(lastOpened: { $0 == second ? recent : old }).find(now: box.now)
        #expect(found.map(\.url) == [editor])
        #expect(found.first?.data.isEmpty == true)
    }

    @Test func excludesDataWhenItsDirectoryIsLinked() async throws {
        let box = try AppFixture()
        defer { box.remove() }
        _ = try box.app("Editor.app", bytes: 101_000_000)
        let actual = try box.data("Application Support/com.example.editor")
        let caches = box.home.appendingPathComponent("Library/Caches")
        try FileManager.default.createSymbolicLink(at: caches, withDestinationURL: actual.deletingLastPathComponent())
        let found = await box.finder().find(now: box.now)
        #expect(found.first?.data.map(\.url) == [actual])
    }

    @Test func withholdsDataIfLaunchServicesKnowsAboutAnotherCopy() async throws {
        let box = try AppFixture()
        defer { box.remove() }
        let app = try box.app("Editor.app", bytes: 101_000_000)
        let registered = try box.app("Other Editor.app", in: box.root)
        _ = try box.data("Caches/com.example.editor")
        let result = await box.finder(registeredApps: { _ in [app, registered] }).find(now: box.now)
        #expect(result.map(\.url) == [app])
        #expect(result.first?.data.isEmpty == true)
    }

    @Test(arguments: ["running", "replacement", "identifier", "outside", "link", "parentLink", "recent"])
    func rechecksTheReviewedBundleImmediatelyBeforeMoving(change: String) async throws {
        let box = try AppFixture()
        defer { box.remove() }
        let bundle = try box.app("Utilities/Editor.app", bytes: 101_000_000)
        let result = await box.finder().find(now: box.now)
        let app = try #require(result.first)
        var request = app.trashRequest(accepted: [.package])
        switch change {
        case "replacement":
            try FileManager.default.moveItem(at: bundle, to: box.root.appendingPathComponent("Old.app"))
            _ = try box.app("Utilities/Editor.app", bytes: 101_000_000)
        case "identifier":
            try box.writePlist(at: bundle, id: "com.example.other")
        case "outside":
            let other = try box.app("Elsewhere.app", in: box.root, bytes: 101_000_000)
            let identity = try #require(FolderTrashEngine.identity(of: other))
            request = FolderTrashRequest(url: other, bytes: request.bytes, device: identity.device, inode: identity.inode,
                                         accepted: request.accepted, offer: request.offer)
        case "link":
            let elsewhere = box.root.appendingPathComponent("Elsewhere.app")
            try FileManager.default.moveItem(at: bundle, to: elsewhere)
            try FileManager.default.createSymbolicLink(at: bundle, withDestinationURL: elsewhere)
        case "parentLink":
            let parent = bundle.deletingLastPathComponent()
            let actual = box.root.appendingPathComponent("Elsewhere")
            try FileManager.default.moveItem(at: parent, to: actual)
            try FileManager.default.createSymbolicLink(at: parent, withDestinationURL: actual)
        default: break
        }
        let engine = box.engine(finder: box.finder(lastOpened: { [now = box.now, old = box.old] _ in change == "recent" ? now : old },
                                                   isRunning: { _, _ in change == "running" }))
        let receipt = try await engine.move([request])
        #expect(receipt.items.map(\.status) == [.failed])
        #expect(try FileManager.default.contentsOfDirectory(atPath: box.trash.path).isEmpty)
    }

    @Test func requiresSeparateDataCautionAndRechecksNewDuplicate() async throws {
        let box = try AppFixture()
        defer { box.remove() }
        _ = try box.app("Editor.app", bytes: 101_000_000)
        let url = try box.data("Preferences/com.example.editor.plist", folder: false)
        let result = await box.finder().find(now: box.now)
        let data = try #require(result.first?.data.first)
        let engine = box.engine()
        #expect(await engine.cautions(for: data.trashRequest()) == [.library, .onlyAppDataCopy])
        let withoutCaution = try await engine.move([data.trashRequest(accepted: [.library])])
        #expect(withoutCaution.items.map(\.status) == [.failed])
        _ = try box.app("Duplicate.app", in: box.userApps)
        let duplicated = try await engine.move([data.trashRequest(accepted: [.library, .onlyAppDataCopy])])
        #expect(duplicated.items.map(\.status) == [.failed])
        #expect(FileManager.default.fileExists(atPath: url.path))
    }

    @Test func restoresBundleAndDataAfterRelaunchWithoutOverwriting() async throws {
        let box = try AppFixture()
        defer { box.remove() }
        let bundle = try box.app("Utilities/Editor.app", bytes: 101_000_000)
        let dataURL = try box.data("Application Support/com.example.editor")
        let found = await box.finder().find(now: box.now)
        let app = try #require(found.first)
        let data = try #require(app.data.first)
        let engine = box.engine()
        let bundleRequest = app.trashRequest(accepted: await engine.cautions(for: app.trashRequest()))
        let dataRequest = data.trashRequest(accepted: await engine.cautions(for: data.trashRequest()))
        let receipt = try await engine.move([bundleRequest, dataRequest], origin: "unusedApps")
        #expect(receipt.items.map(\.status) == [.trashed, .trashed])
        #expect(!FileManager.default.fileExists(atPath: bundle.path))
        #expect(!FileManager.default.fileExists(atPath: dataURL.path))
        let newEngine = box.engine()
        try Data("replacement".utf8).write(to: dataURL)
        try FileManager.default.createSymbolicLink(atPath: bundle.path, withDestinationPath: box.root.appendingPathComponent("Missing").path)
        let blocked = try #require(await newEngine.restore(receiptID: receipt.id))
        #expect(blocked.items.map(\.status) == [.trashed, .trashed])
        #expect(try String(contentsOf: dataURL, encoding: .utf8) == "replacement")
        #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: bundle.path)) != nil)
        try FileManager.default.removeItem(at: bundle)
        try FileManager.default.removeItem(at: dataURL)
        let restored = try #require(await newEngine.restore(receiptID: receipt.id))
        #expect(restored.items.map(\.status) == [.restored, .restored])
        #expect(FileManager.default.fileExists(atPath: bundle.appendingPathComponent("Contents/Info.plist").path))
        #expect(FileManager.default.fileExists(atPath: dataURL.appendingPathComponent("Payload").path))
    }

    @Test func appRestoreRefusesAReplacedParent() async throws {
        let box = try AppFixture()
        defer { box.remove() }
        let bundle = try box.app("Utilities/Editor.app", bytes: 101_000_000)
        let found = await box.finder().find(now: box.now)
        let app = try #require(found.first)
        let engine = box.engine()
        let receipt = try await engine.move([app.trashRequest(accepted: [.package])])
        #expect(receipt.items.map(\.status) == [.trashed])
        let parent = bundle.deletingLastPathComponent()
        try FileManager.default.moveItem(at: parent, to: box.root.appendingPathComponent("Old Utilities"))
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: false)
        let restored = try #require(await box.engine().restore(receiptID: receipt.id))
        #expect(restored.items.map(\.status) == [.trashed])
        #expect(!FileManager.default.fileExists(atPath: bundle.path))
    }

    @Test func appRestoreRefusesARecordedSourceOutsideTrash() async throws {
        let box = try AppFixture()
        defer { box.remove() }
        _ = try box.app("Editor.app", bytes: 101_000_000)
        let found = await box.finder().find(now: box.now)
        let app = try #require(found.first)
        var receipt = try await box.engine().move([app.trashRequest(accepted: [.package])])
        let source = try #require(receipt.items.first?.trashPath)
        let elsewhere = box.root.appendingPathComponent("Elsewhere.app")
        try FileManager.default.moveItem(atPath: source, toPath: elsewhere.path)
        receipt.items[0].trashPath = elsewhere.path
        try JSONEncoder().encode(receipt).write(to: box.receipts.appendingPathComponent(receipt.id.uuidString + ".json"))
        let restored = try #require(await box.engine().restore(receiptID: receipt.id))
        #expect(restored.items.map(\.status) == [.trashed])
        #expect(FileManager.default.fileExists(atPath: elsewhere.path))
    }

    @Test func showsTheFinderFallbackWhenMacOSRefusesTheApp() async throws {
        let box = try AppFixture()
        defer { box.remove() }
        let bundle = try box.app("Editor.app", bytes: 101_000_000)
        let found = await box.finder().find(now: box.now)
        let app = try #require(found.first)
        let engine = box.engine(trash: { _ in throw CocoaError(.fileWriteNoPermission) })
        let receipt = try await engine.move([app.trashRequest(accepted: [.package])])
        #expect(receipt.items.map(\.status) == [.failed])
        #expect(receipt.items.first?.message == "macOS did not let this move. Drag it to Trash in Finder.")
        #expect(FileManager.default.fileExists(atPath: bundle.path))
    }
}
#endif

struct InstalledAppEditionBoundaryTests {
    @Test func ordinaryRequestCannotMoveAnAppOutsideHome() async throws {
        let box = try AppFixture()
        defer { box.remove() }
        let app = try box.app("Editor.app")
        let id = try #require(FolderTrashEngine.identity(of: app))
        let request = FolderTrashRequest(url: app, bytes: 0, device: id.device, inode: id.inode,
                                         accepted: Set(FolderCaution.allCases))
        let engine = FolderTrashEngine(home: box.home, directory: box.receipts, trash: box.moveToTrash)
        let receipt = try await engine.move([request], origin: "unusedApps")
        #expect(receipt.items.map(\.status) == [.failed])
        #expect(FileManager.default.fileExists(atPath: app.path))
        #expect(try FileManager.default.contentsOfDirectory(atPath: box.trash.path).isEmpty)
    }

    #if ROOM_APP_STORE
    @Test(arguments: ["Editor.app", "com.example.editor.app"])
    func ordinaryRequestCannotMoveAnAppInHomeInStoreEdition(name: String) async throws {
        let box = try AppFixture()
        defer { box.remove() }
        let app = try box.app(name, in: box.userApps)
        let id = try #require(FolderTrashEngine.identity(of: app))
        let request = FolderTrashRequest(url: app, bytes: 0, device: id.device, inode: id.inode,
                                         accepted: Set(FolderCaution.allCases))
        let engine = FolderTrashEngine(home: box.home, directory: box.receipts, trash: box.moveToTrash)
        let receipt = try await engine.move([request], origin: "unusedApps")
        #expect(receipt.items.map(\.status) == [.failed])
        #expect(FileManager.default.fileExists(atPath: app.path))
    }

    @Test func appReceiptCannotPutAnAppBackInStoreEdition() async throws {
        let box = try AppFixture()
        defer { box.remove() }
        let app = try box.app("Editor.app", in: box.userApps)
        let id = try #require(FolderTrashEngine.identity(of: app))
        let source = try box.moveToTrash(app)
        let item = FolderTrashItem(originalPath: app.path, trashPath: source.path, bytes: 0,
                                   device: id.device, inode: id.inode, status: .trashed, message: nil)
        let receipt = FolderTrashReceipt(id: UUID(), date: box.now, items: [item], origin: "unusedApps")
        try FileManager.default.createDirectory(at: box.receipts, withIntermediateDirectories: true)
        try JSONEncoder().encode(receipt).write(to: box.receipts.appendingPathComponent(receipt.id.uuidString + ".json"))
        let engine = FolderTrashEngine(home: box.home, directory: box.receipts, trash: box.moveToTrash)
        let restored = try #require(await engine.restore(receiptID: receipt.id))
        #expect(restored.items.map(\.status) == [.trashed])
        #expect(FileManager.default.fileExists(atPath: source.path))
        #expect(!FileManager.default.fileExists(atPath: app.path))
    }
    #endif
}

private struct AppFixture: Sendable {
    let root: URL
    var home: URL { root.appendingPathComponent("home", isDirectory: true) }
    var apps: URL { root.appendingPathComponent("Applications", isDirectory: true) }
    var userApps: URL { home.appendingPathComponent("Applications", isDirectory: true) }
    var receipts: URL { root.appendingPathComponent("receipts", isDirectory: true) }
    var trash: URL { root.appendingPathComponent("trash", isDirectory: true) }
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    var old: Date { now.addingTimeInterval(-181 * 86_400) }

    init() throws {
        let temp = try #require(realpath(FileManager.default.temporaryDirectory.path, nil))
        defer { free(temp) }
        root = URL(fileURLWithPath: String(cString: temp), isDirectory: true)
            .appendingPathComponent("RoomInstalledApps-\(UUID())", isDirectory: true)
        for folder in [apps, userApps, trash] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
    }

    func remove() { try? FileManager.default.removeItem(at: root) }

    func app(_ path: String, id: String? = "com.example.editor", in parent: URL? = nil, bytes: Int = 12) throws -> URL {
        let app = (parent ?? apps).appendingPathComponent(path, isDirectory: true)
        let contents = app.appendingPathComponent("Contents", isDirectory: true)
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        try writePlist(at: app, id: id)
        try Data(repeating: 35, count: bytes).write(to: contents.appendingPathComponent("Payload"))
        return app
    }

    func writePlist(at app: URL, id: String?) throws {
        var plist = ["CFBundleName": "Fixture App", "CFBundleShortVersionString": "2.5", "CFBundlePackageType": "APPL"]
        plist["CFBundleIdentifier"] = id
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: app.appendingPathComponent("Contents/Info.plist"))
    }

    func data(_ path: String, bytes: Int = 12, folder: Bool = true) throws -> URL {
        let url = home.appendingPathComponent("Library/" + path, isDirectory: folder)
        try FileManager.default.createDirectory(at: folder ? url : url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 45, count: bytes).write(to: folder ? url.appendingPathComponent("Payload") : url)
        return url
    }

    func moveToTrash(_ url: URL) throws -> URL {
        let destination = trash.appendingPathComponent(UUID().uuidString + "-" + url.lastPathComponent)
        try FileManager.default.moveItem(at: url, to: destination)
        return destination
    }

    #if !ROOM_APP_STORE
    func finder(lastOpened: (@Sendable (URL) -> Date?)? = nil, dateAdded: (@Sendable (URL) -> Date?)? = nil,
                isRunning: @escaping @Sendable (URL, String) -> Bool = { _, _ in false },
                registeredApps: @escaping @Sendable (String) -> [URL] = { _ in [] }) -> InstalledAppFinder {
        InstalledAppFinder(home: home, roots: [apps, userApps], lastOpened: lastOpened ?? { [old] _ in old },
                           dateAdded: dateAdded ?? { [old] _ in old }, isRunning: isRunning, registeredApps: registeredApps)
    }

    func engine(finder: InstalledAppFinder? = nil, trash: (@Sendable (URL) throws -> URL)? = nil) -> FolderTrashEngine {
        FolderTrashEngine(home: home, directory: receipts, appFinder: finder ?? self.finder(),
                          trash: trash ?? moveToTrash, trashDirectory: self.trash, now: { [now] in now })
    }
    #endif
}
