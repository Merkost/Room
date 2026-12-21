import Darwin
import Foundation
import Testing
@testable import RoomCore

#if !ROOM_APP_STORE
@Suite(.serialized)
struct InstalledAppFinderTests {
    @Test func findsAppsAtEitherRootAndOneLevelDownBiggestFirst() async throws {
        let box = try AppFixture()
        defer { box.remove() }
        let outer = try box.app("Outside.app", bytes: 101_000_000)
        let inner = try box.app("Utilities/Inside.app", id: "com.example.inside", in: box.userApps, bytes: 103_000_000)
        _ = try box.app("Utilities/Extras/Too Deep.app", bytes: 105_000_000)
        _ = try box.app("Wrapper.bundle/Nested.app", bytes: 105_000_000)
        let result = await box.finder().find(now: box.now)
        #expect(result.map(\.url) == [inner, outer])
        let row = try #require(result.last)
        #expect(row.name == "Fixture App")
        #expect(row.bundleIdentifier == "com.example.editor")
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

    @Test func excludesRunningAppsAndProcessesWithAnExecutableInsideAnApp() async throws {
        let box = try AppFixture()
        defer { box.remove() }
        _ = try box.app("Running.app", id: "com.example.running", bytes: 101_000_000)
        let helpers = try box.app("Helpers.app", bytes: 101_000_000)
        let closed = try box.app("Helpers.app Extra.app", bytes: 101_000_000)
        let helper = helpers.appendingPathComponent("Contents/Frameworks/Helper.app/Contents/MacOS/Helper")
        let finder = box.finder(running: { .init(bundleIdentifiers: ["COM.EXAMPLE.RUNNING"], executableURLs: [helper]) })
        #expect(await finder.find(now: box.now).map(\.url) == [closed])
    }

    @Test func detectsAnActualRunningHelperWithoutABundleRegistration() async throws {
        let box = try AppFixture()
        defer { box.remove() }
        let app = try box.app("With Helper.app", bytes: 101_000_000)
        let helper = app.appendingPathComponent("Contents/MacOS/Fixture Helper")
        // Built here: macOS kills a copy of a system binary the moment it starts.
        let source = box.root.appendingPathComponent("helper.c")
        try "#include <unistd.h>\nint main(void) { sleep(30); return 0; }\n".write(to: source, atomically: true, encoding: .utf8)
        let compiler = try Process.run(URL(fileURLWithPath: "/usr/bin/xcrun"), arguments: ["clang", source.path, "-o", helper.path])
        compiler.waitUntilExit()
        try #require(compiler.terminationStatus == 0)
        let process = Process()
        process.executableURL = helper
        process.arguments = ["30"]
        try process.run()
        defer {
            if process.isRunning { process.terminate() }
            process.waitUntilExit()
        }
        #expect(InstalledAppFinder.RunningApps.current().contains(app, identifier: "com.example.editor"))
        let finder = box.finder(running: InstalledAppFinder.RunningApps.current)
        #expect(await finder.find(now: box.now).isEmpty)
        #expect(process.isRunning)
    }

    @Test func excludesMenuBarAndBackgroundOnlyApps() async throws {
        let box = try AppFixture()
        defer { box.remove() }
        _ = try box.app("Menu Bar.app", bytes: 101_000_000, flags: ["LSUIElement": true])
        _ = try box.app("Background.app", bytes: 101_000_000, flags: ["LSBackgroundOnly": true])
        let ordinary = try box.app("Ordinary.app", bytes: 101_000_000, flags: ["LSUIElement": false, "LSBackgroundOnly": false])
        #expect(await box.finder().find(now: box.now).map(\.url) == [ordinary])
    }

    @Test func excludesMissingOrRedirectedExecutablesAndBundleMetadata() async throws {
        let box = try AppFixture()
        defer { box.remove() }
        _ = try box.app("Missing ID.app", id: nil, bytes: 101_000_000)
        _ = try box.app("Missing Key.app", bytes: 101_000_000, executable: nil)
        _ = try box.app("Bad Name.app", bytes: 101_000_000, executable: "../Payload")
        let missing = try box.app("Missing File.app", bytes: 101_000_000, executable: "Missing")
        let linked = try box.app("Linked Executable.app", bytes: 101_000_000, executable: "Link")
        let directory = try box.app("Directory Executable.app", bytes: 101_000_000, executable: "Dir")
        let redirected = try box.app("Redirected.app", bytes: 101_000_000)
        let goodExecutable = missing.appendingPathComponent("Contents/MacOS/Fixture")
        try FileManager.default.createSymbolicLink(at: linked.appendingPathComponent("Contents/MacOS/Link"), withDestinationURL: goodExecutable)
        try FileManager.default.createDirectory(at: directory.appendingPathComponent("Contents/MacOS/Dir"), withIntermediateDirectories: false)
        let plist = redirected.appendingPathComponent("Contents/Info.plist")
        try FileManager.default.removeItem(at: plist)
        try FileManager.default.createSymbolicLink(at: plist, withDestinationURL: missing.appendingPathComponent("Contents/Info.plist"))
        #expect(await box.finder().find(now: box.now).isEmpty)
    }

    @Test func excludesAliasesAndLinkedAppsOrParents() async throws {
        let box = try AppFixture()
        defer { box.remove() }
        let real = try box.app("Real.app", in: box.root, bytes: 101_000_000)
        let alias = box.apps.appendingPathComponent("Alias.app")
        try URL.writeBookmarkData(real.bookmarkData(options: .suitableForBookmarkFile), to: alias)
        try FileManager.default.createSymbolicLink(at: box.apps.appendingPathComponent("Link.app"), withDestinationURL: real)
        try FileManager.default.createSymbolicLink(at: box.apps.appendingPathComponent("Linked Parent"), withDestinationURL: box.root)
        #expect(await box.finder().find(now: box.now).isEmpty)
    }

    @Test func rejectsOtherDevicesAndDatalessMetadata() throws {
        let box = try AppFixture()
        defer { box.remove() }
        var source = stat()
        try #require(lstat(box.apps.path, &source) == 0)
        #expect(AppFiles.localDirectory(box.apps, on: source.st_dev) != nil)
        #expect(AppFiles.localDirectory(box.apps, on: source.st_dev ^ 1) == nil)
        source.st_flags |= UInt32(SF_DATALESS)
        #expect(!AppFiles.isLocal(source, on: source.st_dev))
    }

    @Test func appliesTheAgeCutoffAndKeepsUnknownLastUseUnknown() async throws {
        let box = try AppFixture()
        defer { box.remove() }
        let cutoff = box.now.addingTimeInterval(-180 * 86_400)
        let opened = try box.app("Opened.app", bytes: 101_000_000)
        let noRecord = try box.app("No Record.app", bytes: 101_000_000)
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
            case recentAddition, opened: cutoff.addingTimeInterval(1)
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

    @Test func usesAllocatedBundleBytesAlone() async throws {
        let box = try AppFixture()
        defer { box.remove() }
        let small = try box.app("Small.app", bytes: 1)
        let sparse = small.appendingPathComponent("Contents/Payload")
        let handle = try FileHandle(forWritingTo: sparse)
        try handle.truncate(atOffset: 200_000_000)
        try handle.close()
        let caches = box.home.appendingPathComponent("Library/Caches/com.example.editor", isDirectory: true)
        try FileManager.default.createDirectory(at: caches, withIntermediateDirectories: true)
        try Data(repeating: 45, count: 101_000_000).write(to: caches.appendingPathComponent("Payload"))
        #expect(await box.finder().find(now: box.now).isEmpty)
    }

    @Test func aCancelledScanReturnsNoResults() async throws {
        let box = try AppFixture()
        defer { box.remove() }
        _ = try box.app("Editor.app", bytes: 101_000_000)
        let scan = Task {
            while !Task.isCancelled { await Task.yield() }
            return await box.finder().find(now: box.now)
        }
        scan.cancel()
        #expect(await scan.value.isEmpty)
    }
}
#endif

struct InstalledAppEditionBoundaryTests {
    @Test func folderTrashRefusesEveryExistingSourceOutsideHome() async throws {
        let box = try AppFixture()
        defer { box.remove() }
        let app = try box.app("Editor.app")
        let project = try box.app("ExternalProject")
        let sources = [app, app.appendingPathComponent("Contents/Payload"),
                       project, project.appendingPathComponent("Contents/Payload")]
        let requests = try sources.map { source in
            let id = try #require(FolderTrashEngine.identity(of: source))
            return FolderTrashRequest(url: source, bytes: 0, device: id.device, inode: id.inode,
                                      accepted: Set(FolderCaution.allCases))
        }
        let engine = FolderTrashEngine(home: box.home, directory: box.root.appendingPathComponent("receipts"), trash: { _ in
            Issue.record("An outside-home item unexpectedly reached Trash")
            throw CocoaError(.fileWriteNoPermission)
        })
        let receipt = try await engine.move(requests)
        #expect(receipt.items.map(\.status) == Array(repeating: .failed, count: sources.count))
        #expect(sources.allSatisfy { FileManager.default.fileExists(atPath: $0.path) })
    }
}

private struct AppFixture: Sendable {
    let root: URL
    var home: URL { root.appendingPathComponent("home", isDirectory: true) }
    var apps: URL { root.appendingPathComponent("Applications", isDirectory: true) }
    var userApps: URL { home.appendingPathComponent("Applications", isDirectory: true) }
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    var old: Date { now.addingTimeInterval(-181 * 86_400) }

    init() throws {
        let physical = try #require(realpath(FileManager.default.temporaryDirectory.path, nil))
        defer { free(physical) }
        root = URL(fileURLWithPath: String(cString: physical), isDirectory: true)
            .appendingPathComponent("RoomInstalledApps-\(UUID())", isDirectory: true)
        for folder in [apps, userApps] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
    }

    func remove() { try? FileManager.default.removeItem(at: root) }

    func app(_ path: String, id: String? = "com.example.editor", in parent: URL? = nil, bytes: Int = 12,
             executable: String? = "Fixture", flags: [String: Bool] = [:]) throws -> URL {
        let app = (parent ?? apps).appendingPathComponent(path, isDirectory: true)
        let contents = app.appendingPathComponent("Contents", isDirectory: true)
        let binaries = contents.appendingPathComponent("MacOS", isDirectory: true)
        try FileManager.default.createDirectory(at: binaries, withIntermediateDirectories: true)
        var plist: [String: Any] = flags
        plist["CFBundleName"] = "Fixture App"
        plist["CFBundlePackageType"] = "APPL"
        plist["CFBundleIdentifier"] = id
        plist["CFBundleExecutable"] = executable
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: contents.appendingPathComponent("Info.plist"))
        try Data([0]).write(to: binaries.appendingPathComponent("Fixture"))
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binaries.appendingPathComponent("Fixture").path)
        try payload(bytes, at: contents.appendingPathComponent("Payload"))
        return app
    }

    /// Preserve real allocated sizes and independent inodes. On APFS even a
    /// seven-app test only needs the disk blocks of one large fixture.
    private func payload(_ bytes: Int, at url: URL) throws {
        let seed = root.appendingPathComponent("Shared payload")
        let large = bytes >= 100_000_000
        let cloned = large && clonefile(seed.path, url.path, 0) == 0
        if !cloned { try Data().write(to: url) }
        let file = try FileHandle(forWritingTo: url)
        defer { try? file.close() }
        var remaining = bytes - Int(try file.seekToEnd())
        if remaining < 0 { try file.truncate(atOffset: UInt64(bytes)) }
        if remaining > 0 {
            let block = Data(repeating: 35, count: min(remaining, 1_000_000))
            while remaining > 0 {
                let slice = block.prefix(remaining)
                try file.write(contentsOf: slice)
                remaining -= slice.count
            }
        }
        if large && !cloned { _ = clonefile(url.path, seed.path, 0) }
    }

    #if !ROOM_APP_STORE
    func finder(lastOpened: (@Sendable (URL) -> Date?)? = nil, dateAdded: (@Sendable (URL) -> Date?)? = nil,
                running: @escaping @Sendable () -> InstalledAppFinder.RunningApps = { .init() }) -> InstalledAppFinder {
        InstalledAppFinder(roots: [apps, userApps], lastOpened: lastOpened ?? { [old] _ in old },
                           dateAdded: dateAdded ?? { [old] _ in old }, running: running)
    }
    #endif
}
