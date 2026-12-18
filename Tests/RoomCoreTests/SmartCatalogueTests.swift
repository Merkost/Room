import Darwin
import Foundation
import Testing
@testable import RoomCore

@Suite("Caches found by their shape", .serialized)
struct SmartCatalogueTests {
    @Test func anElectronAppGivesUpOnlyItsRenderingCaches() throws {
        let home = try SmartHome()
        defer { home.remove() }
        let app = "Library/Application Support/Linear/"
        for name in ["Preferences", "Network Persistent State"] { try home.file(app + name) }
        for name in ["Cache/data_0", "Code Cache/js/x", "GPUCache/data_1", "IndexedDB/db", "Local Storage/leveldb/x",
                     "Service Worker/CacheStorage/x", "Partitions/work/Preferences", "Partitions/work/Code Cache/x",
                     "Partitions/work/Network Persistent State"] {
            try home.file(app + name)
        }
        try home.file("Library/Application Support/Notes/Preferences")   // no network state or cache: not Chromium
        try home.file("Library/Application Support/Notes/Cache/x")
        let roots = home.smart().roots.filter { $0.id.hasPrefix("app:") }
        #expect(Set(roots.map(\.subtitle)) == [app + "Cache", app + "Code Cache", app + "GPUCache", app + "Partitions/work/Code Cache"])
        #expect(roots.allSatisfy { $0.title == "Linear" && $0.guardedProcesses == ["linear"] })
        #expect(roots.allSatisfy { $0.runningLock?.path == home.url.appendingPathComponent(app + "SingletonLock").path })
    }

    @Test func anInstalledAppLendsItsRealName() throws {
        let home = try SmartHome()
        defer { home.remove() }
        for name in ["Preferences", "Network Persistent State", "Cache/x"] {
            try home.file("Library/Application Support/YandexMusic/" + name)
        }
        let root = try #require(home.smart(apps: ["Yandex Music", "Safari"]).roots.first { $0.id.hasPrefix("app:") })
        #expect(root.title == "Yandex Music")
        #expect(root.guardedProcesses.contains("yandex music") && root.guardedProcesses.contains("yandexmusic"))
    }

    @Test func aRenamedAppProtectsItsDownloadsAndRenderCachesWithEveryProcessName() async throws {
        let home = try SmartHome()
        defer { home.remove() }
        let support = "Library/Application Support/io.studio.orchid"
        for path in [support + "/Preferences", support + "/GPUCache/x",
                     "Library/Caches/io.Studio.Orchid.ShipIt/update.zip",
                     "Library/Application Support/Caches/orchid-suite-updater/update.zip"] {
            try home.file(path)
        }
        let copies = ["Personal", "Work"].map {
            InstalledApp(name: $0, bundleID: "io.studio.Orchid", executable: $0 + "Engine", displayName: "Orchid Suite")
        }
        func catalogue(_ apps: [InstalledApp]) -> CacheConfiguration {
            CacheConfiguration.addingSmartSources(to: CacheConfiguration(roots: [], homeDirectory: home.url),
                                                   installedApps: [], appBundles: apps)
        }
        let config = catalogue(copies)
        let roots = config.roots.filter { $0.id.hasPrefix("update-") || $0.id.hasPrefix("app:") }
        #expect(roots.count == 3)
        #expect(Set(config.roots.map(\.id)) == Set(catalogue([]).roots.map(\.id)))
        for root in roots {
            #expect(root.title == (root.id.hasPrefix("app:") ? "Orchid Suite" : "Orchid Suite update"))
            #expect(Set(root.guardedProcesses).isSuperset(of: ["personalengine", "workengine", "orchid suite",
                                                                "io.studio.orchid", "work", "personal"]))
        }
        let engine = CacheEngine(configuration: config, activityDirectory: home.url.appendingPathComponent("activity"),
                                 processProvider: { ["/Applications/Work.app/Contents/MacOS/WorkEngine"] })
        let open = await engine.scan().groups.flatMap(\.entries)
        #expect(open.count == 3 && open.allSatisfy(\.eligibility.isInUse))
    }

    @Test func conflictingOwnersStillProtectEveryPlausibleRunningApp() async throws {
        let home = try SmartHome()
        defer { home.remove() }
        let profile = "Library/Application Support/io.studio.orchid"
        for path in [profile + "/Preferences", profile + "/GPUCache/data",
                     "Library/Caches/io.Studio.Orchid.ShipIt/update.zip",
                     "Library/Caches/windmill-updater/update.zip",
                     "Library/Caches/slate-app-updater/update.zip"] {
            try home.file(path)
        }
        let installed = [
            InstalledApp(name: "Personal", bundleID: "io.studio.Orchid", executable: "DrawEngine", displayName: "Windmill"),
            InstalledApp(name: "Work", bundleID: "io.studio.Orchid", executable: "PaintEngine", displayName: "Slate App"),
            InstalledApp(name: "Other", bundleID: "io.other.slate", executable: "NoteEngine", displayName: "Slate-App"),
        ]
        let config = CacheConfiguration.addingSmartSources(to: CacheConfiguration(roots: [], homeDirectory: home.url),
                                                           installedApps: [], appBundles: installed)
        let roots = config.roots.filter { $0.id.hasPrefix("app:") || $0.id.hasPrefix("update-") }
        #expect(roots.count == 4)
        for root in roots {
            #expect(root.title == (root.id.hasPrefix("app:") ? "io.studio.orchid" : "App update"))
            #expect(Set(root.guardedProcesses).isSuperset(of: ["drawengine", "paintengine", "io.studio.orchid"]))
            #expect(root.guardedProcesses.contains("noteengine") == root.subtitle.contains("slate-app-updater"))
        }
        for executable in ["DrawEngine", "PaintEngine"] {
            let engine = CacheEngine(configuration: config, activityDirectory: home.url.appendingPathComponent("activity"),
                                     processProvider: { ["/private/tools/" + executable] })
            let entries = await engine.scan().groups.flatMap(\.entries)
            #expect(entries.count == 4 && entries.allSatisfy(\.eligibility.isInUse), "\(executable)")
        }
    }

    @Test func punctuationDoesNotTurnAProfileIntoADifferentProduct() {
        let installed = CacheConfiguration.appNames(["C++", "North Star", "North-Star", "Desk+", "Space Lab"])
        #expect(CacheConfiguration.appIdentity("C", installed: installed).title == "C")
        #expect(CacheConfiguration.appIdentity("Desk", installed: installed).title == "Desk")
        #expect(CacheConfiguration.appIdentity("northstar", installed: installed).title == "Northstar")
        #expect(CacheConfiguration.appIdentity("spacelab", installed: installed).title == "Space Lab")
    }

    @Test func appsTheCatalogueAlreadyNamesKeepTheirRows() throws {
        let home = try SmartHome()
        defer { home.remove() }
        for name in ["Preferences", "Network Persistent State", "Cache/x", "GPUCache/x"] {
            try home.file("Library/Application Support/Slack/" + name)
        }
        let known = CacheRoot(id: "slack-http-render-cache", title: "Slack", subtitle: "", symbol: "app", category: "apps",
            url: home.url.appendingPathComponent("Library/Application Support/Slack/Cache"), consequence: "")
        let roots = home.smart(roots: [known]).roots
        #expect(!roots.contains { $0.id.hasPrefix("app:") })
    }

    @Test func downloadedUpdatesAreFoundAndNamedForTheirApp() throws {
        let home = try SmartHome()
        defer { home.remove() }
        try home.file("Library/Caches/com.linear.ShipIt/update.zip")
        try home.file("Library/Caches/@lineardesktop-updater/pending/Linear.zip")
        try home.file("Library/Caches/com.anthropic.claudefordesktop.ShipIt/update.zip")
        try home.file("Library/Caches/com.example.Notes/data")
        let roots = home.smart().roots.filter { $0.id.hasPrefix("update-") }
        #expect(Set(roots.map(\.title)) == ["Linear update", "Claude update"])
        #expect(roots.count == 3)
        #expect(roots.first { $0.subtitle.hasSuffix("claudefordesktop.ShipIt") }?.guardedProcesses.contains("claude") == true)
    }

    @Test func xcodeDeviceSupportKeepsAMonthOfVersions() throws {
        let home = try SmartHome()
        defer { home.remove() }
        try home.file("Library/Developer/Xcode/iOS DeviceSupport/iPhone 17.0 (21A329)/Symbols/x")
        let root = try #require(home.smart().roots.first { $0.id == "xcode-device-support-ios" })
        #expect(root.minimumAge == 30 * 86_400)
        #expect(root.guardedProcesses.contains("xcode"))
    }

    @Test func aHeldLockMeansTheAppIsOpenAndACrashedOneDoesNot() throws {
        let home = try SmartHome()
        defer { home.remove() }
        let held = home.url.appendingPathComponent("held")
        try FileManager.default.createSymbolicLink(atPath: held.path, withDestinationPath: "My-Mac.local-\(getpid())")
        let stale = home.url.appendingPathComponent("stale")
        try FileManager.default.createSymbolicLink(atPath: stale.path, withDestinationPath: "My-Mac.local-999999")
        #expect(CacheEngine.lockIsHeld(held))
        #expect(!CacheEngine.lockIsHeld(stale))
        #expect(!CacheEngine.lockIsHeld(home.url.appendingPathComponent("missing")))
    }

    @Test func anOpenAppsCacheCannotBeTicked() async throws {
        let home = try SmartHome()
        defer { home.remove() }
        try home.file("cache/old")
        let old = Date(timeIntervalSinceNow: -30 * 86_400)
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: home.url.appendingPathComponent("cache/old").path)
        let lock = home.url.appendingPathComponent("SingletonLock")
        try FileManager.default.createSymbolicLink(atPath: lock.path, withDestinationPath: "My-Mac.local-\(getpid())")
        let root = CacheRoot(id: "app:x:y", title: "Linear", subtitle: "", symbol: "app", category: "apps",
            url: home.url.appendingPathComponent("cache"), consequence: "Test", guardedProcesses: ["linear"], runningLock: lock)
        let engine = CacheEngine(configuration: CacheConfiguration(roots: [root], homeDirectory: home.url),
                                 activityDirectory: home.url.appendingPathComponent("activity"), processProvider: { [] })
        let open = try #require(await engine.scan().groups.first?.entries.first)
        #expect(open.eligibility.isInUse)
        try FileManager.default.removeItem(at: lock)
        let closed = try #require(await engine.scan().groups.first?.entries.first)
        #expect(closed.eligibility.isEligible)
    }

    @Test func folderNamesReadAsWords() {
        #expect(CacheConfiguration.readable("YandexMusic") == "Yandex Music")
        #expect(CacheConfiguration.readable("appium-inspector") == "Appium Inspector")
        #expect(CacheConfiguration.readable("1Password") == "1Password")
        #expect(CacheConfiguration.readable("Linear") == "Linear")
    }

    @Test func updateOwnersReadAsAppNames() {
        #expect(CacheConfiguration.updateOwner("com.linear.ShipIt").title == "Linear update")
        #expect(CacheConfiguration.updateOwner("@lineardesktop-updater").title == "Linear update")
        #expect(CacheConfiguration.updateOwner("apidog-updater").title == "Apidog update")
        #expect(CacheConfiguration.updateOwner("com.anthropic.claudefordesktop.ShipIt").title == "Claude update")
    }

    private struct SmartHome {
        let url: URL
        init() throws {
            url = URL(fileURLWithPath: "/private/tmp/RoomSmart-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }
        func file(_ path: String) throws {
            let file = url.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("x".utf8).write(to: file)
        }
        func smart(roots: [CacheRoot] = [], apps: [String] = []) -> CacheConfiguration {
            CacheConfiguration.addingSmartSources(to: CacheConfiguration(roots: roots, homeDirectory: url), installedApps: apps)
        }
        func remove() { try? FileManager.default.removeItem(at: url) }
    }
}
