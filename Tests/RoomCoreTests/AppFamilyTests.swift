import Foundation
import Testing
@testable import RoomCore

@Suite("Installed app families")
struct AppFamilyTests {
    private func subject(_ path: String, index: InstalledFolderOwners) -> FolderSubject {
        let name = String(path.split(separator: "/").last!)
        var item = FolderSubject(name: name, path: "~/" + path, place: .mapped)
        index.identify(&item, folder: name)
        return item
    }

    #if !ROOM_APP_STORE
    private struct Fixture {
        let home = URL(fileURLWithPath: "/private/tmp/Room-family-\(UUID().uuidString)", isDirectory: true)
        var apps: URL { home.appendingPathComponent("Applications") }
        var installed: [InstalledApp] { InstalledApp.all(in: [apps]) }
        var index: InstalledFolderOwners { InstalledFolderOwners(bundles: Dictionary(grouping: installed, by: \.bundleID)) }

        @discardableResult
        func bundle(_ path: String, _ id: String, executable: String? = "Engine") throws -> URL {
            let url = apps.appendingPathComponent(path)
            let contents = url.appendingPathComponent("Contents")
            let bin = contents.appendingPathComponent("MacOS")
            try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
            let fields = ["CFBundleIdentifier": id, "CFBundleExecutable": executable ?? "Missing",
                          "CFBundlePackageType": url.pathExtension == "app" ? "APPL" : "XPC!"]
            let data = try PropertyListSerialization.data(fromPropertyList: fields, format: .binary, options: 0)
            try data.write(to: contents.appendingPathComponent("Info.plist"))
            if let executable {
                let file = bin.appendingPathComponent(executable)
                try Data("fixture".utf8).write(to: file)
                try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
            }
            return url
        }
    }

    @Test func componentsBelongToTheContainingAppEvenWithUnrelatedIDs() throws {
        let fixture = Fixture()
        defer { try? FileManager.default.removeItem(at: fixture.home) }
        try fixture.bundle("Canvas.app", "com.studio.Canvas")
        let components = [
            "PlugIns/Share.appex": "net.extension.Share", "Library/LoginItems/Sync.app": "io.background.sync",
            "XPCServices/Draw.xpc": "net.plugin.render", "Frameworks/Canvas Helper.app": "io.render.agent",
        ]
        for (path, id) in components { try fixture.bundle("Canvas.app/Contents/" + path, id) }
        let index = fixture.index
        #expect(fixture.installed.map(\.bundleID) == ["com.studio.Canvas"])
        for id in components.values {
            for path in ["Library/Caches/" + id.uppercased(), "Library/Logs/" + id,
                         "Library/Containers/" + id + "/Data/Library/Caches"] {
                let item = subject(path, index: index)
                #expect(item.ownerBundleID == "com.studio.Canvas", "\(path)")
                #expect(FolderDescriber.byRules(item).owner == "Canvas", "\(path)")
                #expect(item.allowsOwnerLookup)
            }
            let running = InstalledFolderOwners.Running([(id, "Share")])
            #expect(running.owner(of: subject("Library/Caches/com.studio.Canvas", index: index)) == "Share")
            #expect(running.owner(of: subject("Library/Logs/io.background.sync", index: index)) == "Share")
        }
        for path in ["Documents/net.extension.Share", "Library/Group Containers/net.extension.Share",
                     "Library/Caches/net.extension.Share.archive", "Library/Logs/Sync"] {
            let item = subject(path, index: index)
            #expect(item.ownerBundleID == nil && FolderDescriber.byRules(item).owner == nil, "\(path)")
        }
        let item = subject("Library/Application Support/Canvas", index: index)
        let prompt = try StorageAIEngine.describePrompt(StorageAIEngine.inputs([item]))
        for id in components.values { #expect(!prompt.localizedCaseInsensitiveContains(id)) }
    }

    @Test func ambiguousComponentsBlockLaunchingAndProtectEveryPossibleOwner() throws {
        let fixture = Fixture()
        defer { try? FileManager.default.removeItem(at: fixture.home) }
        for name in ["Canvas", "Writer"] {
            try fixture.bundle(name + ".app", "io.studio." + name)
            try fixture.bundle(name + ".app/Contents/PlugIns/Shared.appex", "io.shared.plugin")
        }
        for standalone in [false, true] {
            if standalone { try fixture.bundle("Other.app", "io.shared.plugin") }
            let index = fixture.index
            for path in ["Library/Caches/io.shared.plugin", "Library/Containers/io.shared.plugin/Data/Library/Caches"] {
                let item = subject(path, index: index)
                #expect(item.ownerBundleID == nil && FolderDescriber.byRules(item).owner == nil)
                #expect(!item.allowsOwnerLookup)
                for id in ["io.studio.Canvas", "io.studio.Writer", "io.shared.plugin"] {
                    #expect(InstalledFolderOwners.Running([(id, "Active")]).owner(of: item) == "Active")
                }
            }
        }
    }

    @Test func discoverySkipsLinksMissingExecutablesAndArbitraryChildren() throws {
        let fixture = Fixture()
        defer { try? FileManager.default.removeItem(at: fixture.home) }
        let app = try fixture.bundle("Canvas.app", "io.studio.canvas")
        try fixture.bundle("Canvas.app/Contents/PlugIns/Incomplete.appex", "io.fixture.missing", executable: nil)
        try fixture.bundle("Canvas.app/Contents/Resources/Extra.app", "io.fixture.nested")
        let external = try fixture.bundle("Canvas.app/Contents/Resources/External.appex", "io.fixture.link")
        try FileManager.default.createSymbolicLink(at: app.appendingPathComponent("Contents/PlugIns/Bad.appex"),
                                                  withDestinationURL: external)
        let outside = try fixture.bundle("Canvas.app/Contents/Other/Outside.xpc", "io.fixture.outside")
        try FileManager.default.createSymbolicLink(at: app.appendingPathComponent("Contents/XPCServices"),
                                                  withDestinationURL: outside.deletingLastPathComponent())
        try fixture.bundle("Missing.app", "io.missing.host", executable: nil)
        try fixture.bundle("Missing.app/Contents/PlugIns/Share.appex", "io.fixture.nohost")
        try fixture.bundle("Canvas.app/Contents/PlugIns/Group.appex", "group.io.studio")
        try fixture.bundle("Canvas.app/Contents/PlugIns/Spoof.appex", "com.apple.spoof")
        let index = fixture.index
        for id in ["io.fixture.missing", "io.fixture.nested", "io.fixture.link", "io.fixture.outside",
                   "io.fixture.nohost", "group.io.studio", "com.apple.spoof"] {
            #expect(subject("Library/Caches/" + id, index: index).ownerBundleID == nil, "\(id)")
        }
    }

    @Test func componentEvidenceOnlyAddsProtectionToExistingCacheRules() throws {
        let fixture = Fixture()
        defer { try? FileManager.default.removeItem(at: fixture.home) }
        try fixture.bundle("Canvas.app", "com.studio.Canvas")
        try fixture.bundle("Canvas.app/Contents/Library/LoginItems/Sync.app", "io.background.sync", executable: "CanvasSync")
        for folder in ["com.studio.Canvas", "io.background.sync", "io.background.sync.ShipIt"] {
            try FileManager.default.createDirectory(at: fixture.home.appendingPathComponent("Library/Caches/" + folder),
                                                    withIntermediateDirectories: true)
        }
        let apps = fixture.installed
        #expect(apps.map(\.bundleID) == ["com.studio.Canvas"])
        let config = CacheConfiguration.addingSmartSources(to: CacheConfiguration(roots: [], homeDirectory: fixture.home),
                                                           installedApps: apps.map(\.name), appBundles: apps)
        #expect(!config.roots.contains { $0.id == "appcache:io.background.sync" })
        let parent = try #require(config.roots.first { $0.id == "appcache:com.studio.Canvas" })
        #expect(parent.guardedProcesses.contains("io.background.sync"))
        let update = try #require(config.roots.first { $0.url.lastPathComponent == "io.background.sync.ShipIt" })
        #expect(update.title == "Canvas update")
        #expect(update.guardedProcesses.contains("com.studio.canvas"))
    }

    @Test func openStaysWithTheInstallationThatSuppliedTheOwner() throws {
        let fixture = Fixture()
        defer { try? FileManager.default.removeItem(at: fixture.home) }
        let id = "io.studio.canvas"
        let original = try fixture.bundle("Canvas.app", id)
        try fixture.bundle("Canvas.app/Contents/XPCServices/Render.xpc", "net.engine.render")
        let item = subject("Library/Caches/net.engine.render", index: fixture.index)
        #expect(InstalledFolderOwners.openableApp(at: original, matching: id, subject: item)?.name == "Canvas")
        let outside = try fixture.bundle("Second.app", id)
        #expect(InstalledFolderOwners.openableApp(at: outside, matching: id, subject: item) == nil)
        try FileManager.default.moveItem(at: original, to: fixture.home.appendingPathComponent("Moved.app"))
        let replacement = try fixture.bundle("Canvas.app", id)
        #expect(InstalledFolderOwners.openableApp(at: replacement, matching: id, subject: item) == nil)
        let fresh = subject("Library/Caches/io.studio.canvas", index: fixture.index)
        #expect(!fresh.allowsOwnerLookup)
    }

    @Test func onlyThePhysicalHostCanHoldAReviewedFolderThroughAnUnregisteredProcess() throws {
        let fixture = Fixture()
        defer { try? FileManager.default.removeItem(at: fixture.home) }
        let app = try fixture.bundle("Canvas.app", "io.studio.canvas")
        let helper = try fixture.bundle("Canvas.app/Contents/XPCServices/Render.xpc", "net.engine.render")
        let index = fixture.index
        let item = subject("Library/Caches/net.engine.render", index: index)
        let active = InstalledAppFinder.RunningApps(executableURLs: [helper.appendingPathComponent("Contents/MacOS/Engine")])
        let unrelated = InstalledAppFinder.RunningApps(executableURLs: [
            app.deletingLastPathComponent().appendingPathComponent("Other.app/Contents/MacOS/Engine"),
        ])
        #expect(InstalledFolderOwners.Running([]).owner(of: item) == nil)
        let live = InstalledAppFinder.activeOwners(for: [item], running: { active })
        let other = InstalledAppFinder.activeOwners(for: [item], running: { unrelated })
        #expect(InstalledFolderOwners.Running(live).owner(of: item) == "Canvas")
        #expect(InstalledFolderOwners.Running(other).owner(of: item) == nil)
        let prompt = try StorageAIEngine.describePrompt(StorageAIEngine.inputs([item]))
        #expect(!prompt.contains(fixture.home.lastPathComponent))
    }
    #endif

    @Test func browserProfilesNeedBothTheRightAppAndARecognizedStoragePath() {
        let index = InstalledFolderOwners([
            "com.google.Chrome": "Google Chrome", "com.google.Chrome.canary": "Chrome Canary",
            "com.brave.Browser": "Brave", "com.microsoft.edgemac": "Microsoft Edge", "org.mozilla.firefox": "Firefox",
            "net.example.cache": "Cache", "net.example.logs": "Logs", "net.example.gpu": "GPUCache",
        ])
        let cases = [
            "Caches/Google/Chrome/Profile 12/Cache/Cache_Data": "com.google.Chrome",
            "Application Support/Google/Chrome/Guest Profile/Code Cache/wasm": "com.google.Chrome",
            "Caches/Google/Chrome Canary/Default/Cache": "com.google.Chrome.canary",
            "Application Support/BraveSoftware/Brave-Browser/Profile 2/GPUCache": "com.brave.Browser",
            "Caches/Microsoft Edge/Profile 1/Cache": "com.microsoft.edgemac",
            "Caches/Firefox/Profiles/abcdefgh.default-release/cache2/entries": "org.mozilla.firefox",
            "Application Support/Microsoft Edge/Logs": "com.microsoft.edgemac",
        ]
        for (path, id) in cases {
            let item = subject("Library/" + path, index: index)
            #expect(item.ownerBundleID == id, "\(path)")
            #expect(item.ownerCandidates.isEmpty && item.bundleOwner == nil)
        }
        for path in ["Documents/Google/Chrome/Default/Cache", "Library/Caches/Google/Chrome/Profile work/Cache",
                     "Library/Caches/Google/Chrome/Test/Profile 1/Cache", "Library/Caches/Google/Chrome/Default/Bookmarks",
                     "Library/Caches/Google/Chrome/Profile 1/Cache/Documents", "Library/Caches/Google/Chrome Old/Default/Cache",
                     "Library/Caches/Firefox/Profiles/backup/cache2/entries", "Library/Caches/Firefox/Profiles/a.b/Documents"] {
            #expect(subject(path, index: index).ownerBundleID == nil, "\(path)")
        }
        #expect(subject("Library/Caches/Google/Chrome/Default/Cache", index: InstalledFolderOwners([:])).ownerBundleID == nil)
    }

    @Test func aLongIdentifierIsComparedInFullWithoutLengtheningThePrompt() {
        let prefix = "com.example." + String(repeating: "long", count: 42)
        let id = prefix + ".render"
        let index = InstalledFolderOwners([id: "Canvas", prefix + ".other": "Paper"])
        for (folder, expected) in [(id, "Canvas"), (prefix + ".other", "Paper"), (prefix + ".backup", nil)] {
            let path = "~/Library/Caches/" + folder
            var item = FolderSubject(name: String(folder.prefix(80)), path: String(path.prefix(160)), place: .appCaches)
            index.identify(&item, folder: folder, storagePath: path)
            #expect(item.installedAppName == expected)
            #expect(item.name.count == 80 && item.path.count == 160)
        }
    }

    @Test func webContentTemporaryStorageRequiresTheFullInstalledID() {
        let index = InstalledFolderOwners(["com.apple.Safari": "Safari"])
        for (name, expected) in [("com.apple.WebKit.WebContent+com.apple.Safari", "Safari"),
                                 ("com.apple.WebKit.WebContent+com.apple.Safari.personal", nil),
                                 ("com.apple.WebKit.WebContent+Safari", nil), ("Safari", nil)] {
            var item = FolderSubject(name: name, path: "…/" + name, place: .temporary)
            index.identify(&item, folder: name)
            #expect(item.installedAppName == expected)
            #expect(item.allowsOwnerLookup == (expected != nil))
            let copy = subject("Documents/" + name, index: index)
            #expect(copy.ownerBundleID == nil && !copy.allowsOwnerLookup)
        }
    }

    @Test func anAmbiguousParentKeepsTheWholeProfileProtected() {
        let index = InstalledFolderOwners(["io.first.draw": "Draw", "io.second.draw": "Draw"])
        let item = subject("Library/Application Support/Draw/Default/Code Cache/js", index: index)
        #expect(item.ownerBundleID == nil && !item.allowsOwnerLookup)
        for id in ["io.first.draw", "io.second.draw"] {
            #expect(InstalledFolderOwners.Running([(id, "Drawing")]).owner(of: item) == "Drawing")
        }
    }
}
