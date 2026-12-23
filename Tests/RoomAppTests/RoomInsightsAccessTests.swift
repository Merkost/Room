import Foundation
import RoomCore
import Testing
@testable import RoomApp

@Suite("Disk Map remembered access") @MainActor
struct RoomInsightsAccessTests {
    @Test func persistedAncestorApprovalCoversDescendantScanAndRescanWithoutAnotherPicker() async throws {
        let suite = "RoomInsightsAccess-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: roomTestSuite(suite))!
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(suite, isDirectory: true)
        let child = root.appendingPathComponent(".hidden/nested", isDirectory: true)
        try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
        try Data(repeating: 0x43, count: 4096).write(to: child.appendingPathComponent("fixture.bin"))
        defer { defaults.removePersistentDomain(forName: roomTestSuite(suite)); try? FileManager.default.removeItem(at: root) }
        let access = RoomFileAccess(defaults: defaults)
        _ = try access.remember(root)
        let persisted = RoomFileAccess(defaults: defaults)
        let scope = try #require(persisted.folders.first?.url)
        let target = scope.appendingPathComponent(".hidden/nested", isDirectory: true)
        let picks = DiskPickerCalls()
        let treeStore = RoomTreeStore(state: RoomStateStore(directory: root.appendingPathComponent("Test State")))
        let insights = RoomInsightsModel(access: persisted, treeStore: treeStore,
            folderPicker: { _, _, _, _ in picks.count += 1; return nil })
        for _ in 0..<2 {
            insights.scanDisk(url: target)
            for _ in 0..<300 where insights.isScanningDisk { try await Task.sleep(for: .milliseconds(10)) }
            #expect(!insights.isScanningDisk)
            let report = try #require(insights.diskReport)
            #expect(report.url.path == target.path)
            #expect(report.fileCount == 1)
            #expect(report.issues.isEmpty)
            #expect(picks.count == 0)
        }
        let outside = root.deletingLastPathComponent().appendingPathComponent(suite + "-other", isDirectory: true)
        insights.scanDisk(url: outside)
        for _ in 0..<30 where picks.count == 0 { await Task.yield() }
        #expect(picks.count == 1)
        #expect(insights.diskURL?.path == target.path)
        await treeStore.flush()
    }

    @Test func cancellingRememberedHomeApprovalDoesNotInventAHomeGrantOrStartAScan() async throws {
        let suite = "RoomHomeAccess-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: roomTestSuite(suite))!
        defer { defaults.removePersistentDomain(forName: roomTestSuite(suite)) }
        let access = RoomFileAccess(defaults: defaults)
        let picks = DiskPickerCalls()
        let insights = RoomInsightsModel(access: access, folderPicker: { title, message, _, _ in
            picks.count += 1; picks.title = title; picks.message = message
            return nil
        })
        insights.chooseHomeAccess()
        for _ in 0..<30 where picks.count == 0 { await Task.yield() }
        #expect(picks.count == 1)
        #expect(picks.title == "Select your home folder")
        #expect(picks.message.contains("Nothing is changed"))
        #expect(access.folders.isEmpty && !insights.hasRememberedHomeAccess)
        #expect(!insights.isScanningDisk && insights.diskReport == nil)
    }

    @Test func openingAnUnmappedApprovalWaitsForExplicitMapAndAllowsRescan() async throws {
        let suite = "RoomOpenMap-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: roomTestSuite(suite)))
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(suite, isDirectory: true)
        let folder = root.appendingPathComponent("Samples", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data([0x43]).write(to: folder.appendingPathComponent("sample.bin"))
        defer {
            defaults.removePersistentDomain(forName: roomTestSuite(suite))
            try? FileManager.default.removeItem(at: root)
        }
        let access = RoomFileAccess(defaults: defaults)
        let approved = try access.remember(folder)
        let picks = DiskPickerCalls()
        let insights = RoomInsightsModel(access: access,
            treeStore: RoomTreeStore(state: RoomStateStore(directory: root.appendingPathComponent("State"))),
            folderPicker: { _, _, _, _ in
                picks.count += 1
                return nil
            })

        insights.openDiskMap(rootURL: approved, requestNavigation: false)
        let deadline = ContinuousClock.now + .seconds(5)
        while insights.diskMap.pendingFolder == nil && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(insights.diskMap.pendingFolder == approved)
        #expect(insights.diskReport == nil && !insights.isScanningDisk)
        #expect(!insights.canRescanDisk)

        insights.scanDisk(url: approved)
        #expect(insights.isScanningDisk && !insights.canChooseDiskLocation)
        let scanDeadline = ContinuousClock.now + .seconds(10)
        while insights.isScanningDisk && ContinuousClock.now < scanDeadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(insights.diskReport?.fileCount == 1)
        #expect(insights.diskMap.pendingFolder == nil)
        #expect(insights.canRescanDisk)

        insights.rescanDisk()
        #expect(insights.isScanningDisk)
        let rescanDeadline = ContinuousClock.now + .seconds(10)
        while insights.isScanningDisk && ContinuousClock.now < rescanDeadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(!insights.isScanningDisk && insights.canRescanDisk)
        #expect(insights.diskReport?.fileCount == 1)
        #expect(picks.count == 0)
        await insights.treeStore.flush()
    }

    @Test func mapYourMacShowsDiskMapWhenThePickerApprovesAnotherFolder() async throws {
        let suite = "RoomMapYourMac-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: roomTestSuite(suite)))
        let directory = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(suite)
        let folder = directory.appendingPathComponent("Example", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(repeating: 0x43, count: 4096).write(to: folder.appendingPathComponent("test-data.bin"))
        defer {
            defaults.removePersistentDomain(forName: roomTestSuite(suite))
            try? FileManager.default.removeItem(at: directory)
        }
        let calls = DiskPickerCalls()
        let insights = RoomInsightsModel(access: RoomFileAccess(defaults: defaults),
            treeStore: RoomTreeStore(state: RoomStateStore(directory: directory.appendingPathComponent("State"))),
            folderPicker: { _, _, _, _ in
                calls.count += 1
                try? await Task.sleep(for: .milliseconds(25))
                return folder
            })
        insights.scanHome()
        insights.scanHome()

        let deadline = ContinuousClock.now + .seconds(10)
        while (insights.diskReport == nil || insights.isScanningDisk) && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(calls.count == 1)
        #expect(insights.requestedDestination == .disk)
        #expect(insights.diskReport?.url.standardizedFileURL.path == folder.standardizedFileURL.path)
        #expect(insights.diskReport?.fileCount == 1)
    }
}

@Suite("Onboarding: Scan your home folder") @MainActor
struct RoomOnboardingMapHomeTests {
    /// A made-up home and state folder, so nothing here reads or writes the real ones.
    private struct Sandbox {
        let root: URL
        let home: URL
        let state: URL

        init(_ name: String) throws {
            let made = FileManager.default.temporaryDirectory.appendingPathComponent(name, isDirectory: true)
            try FileManager.default.createDirectory(at: made.appendingPathComponent("Home/Projects"), withIntermediateDirectories: true)
            // The real path, as approved folders are kept: /private/var rather than its /var alias.
            root = URL(fileURLWithPath: made.path.withCString { realpath($0, nil).map { String(cString: $0) } ?? made.path },
                       isDirectory: true)
            home = root.appendingPathComponent("Home", isDirectory: true)
            state = root.appendingPathComponent("State", isDirectory: true)
            try Data(repeating: 0x43, count: 4096).write(to: home.appendingPathComponent("Projects/first.bin"))
        }

        func remove() { try? FileManager.default.removeItem(at: root) }

        @MainActor func model(access: RoomFileAccess, everything: Bool = false,
                              picker: @escaping @MainActor (String, String, String, URL?) async -> URL?) -> RoomInsightsModel {
            RoomInsightsModel(access: access, treeStore: RoomTreeStore(state: RoomStateStore(directory: state)),
                folderPicker: picker, readsEverything: { everything }, capacityReader: { nil },
                diskFallbackConfiguration: { _, root in CacheConfiguration(roots: [], homeDirectory: root) },
                homeDirectory: home)
        }
    }

    @Test func selectingHomeStartsTheScanWithoutAskingAgain() async throws {
        // With Full Disk Access there is nothing to select.
        for everything in [false, true] {
            let suite = "RoomOnboardingMapHome-\(UUID().uuidString)"
            let defaults = try #require(UserDefaults(suiteName: roomTestSuite(suite)))
            let sandbox = try Sandbox(suite)
            defer {
                defaults.removePersistentDomain(forName: roomTestSuite(suite))
                sandbox.remove()
            }
            let picks = DiskPickerCalls()
            let home = sandbox.home
            let insights = sandbox.model(access: RoomFileAccess(defaults: defaults), everything: everything) { title, _, _, _ in
                picks.count += 1
                picks.title = title
                return home
            }

            insights.scanHome()
            #expect(await RoomTestWait.until { !insights.isChoosingDiskFolder })
            #expect(picks.count == (everything ? 0 : 1))
            #expect(everything || picks.title == "Select your home folder")
            // A small made-up home can finish before this looks, so a finished map counts as started too. It counts while
            // it's still being saved as well, when the scan goes on and the mapping has ended.
            #expect(insights.isScanningDisk || insights.diskReport != nil)
            #expect(!insights.isScanningDisk || insights.isMappingHome || insights.diskReport != nil)
            #expect(insights.requestedDestination == nil)
            insights.cancelDiskScan()
            #expect(await RoomTestWait.until(timeout: .seconds(10)) { !insights.isScanningDisk })
            await insights.treeStore.flush()
        }
    }

    @Test func cancelledPickerStartsNothing() async throws {
        let suite = "RoomOnboardingMapHomeCancel-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: roomTestSuite(suite)))
        let sandbox = try Sandbox(suite)
        defer {
            defaults.removePersistentDomain(forName: roomTestSuite(suite))
            sandbox.remove()
        }
        let access = RoomFileAccess(defaults: defaults)
        let picks = DiskPickerCalls()
        let insights = sandbox.model(access: access) { _, _, _, initial in
            picks.count += 1
            picks.title = initial?.path ?? ""
            return nil
        }

        insights.scanHome()
        #expect(await RoomTestWait.until { picks.count == 1 && !insights.isChoosingDiskFolder })
        #expect(picks.title == sandbox.home.path)
        #expect(access.folders.isEmpty && !insights.isScanningDisk && insights.diskReport == nil)
        #expect(insights.requestedDestination == nil)
    }
}

@Suite("Rescanning part of the home map") @MainActor
struct RoomHomeRescanTests {
    @Test func aStoppedHomeRescanKeepsTheSavedCompleteMap() async throws {
        let fixture = try HomeMapFixture()
        defer { fixture.remove() }
        let insights = fixture.model()
        try await fixture.mapHome(insights)
        let complete = try #require(insights.homeTree)
        #expect(!complete.cancelled)

        insights.scanHome()
        insights.cancelDiskScan()
        #expect(await RoomTestWait.until(timeout: .seconds(10)) { !insights.isScanningDisk })
        #expect(insights.diskMap.current?.cancelled == true, "Disk Map shows what the stopped walk measured")
        #expect(insights.homeTree == complete)
        await insights.refreshHomeMap()
        #expect(insights.homeTree == complete)
        await insights.treeStore.flush()

        // The same after a relaunch, before anything has read the saved map.
        let relaunched = fixture.model()
        relaunched.scanHome()
        relaunched.cancelDiskScan()
        #expect(await RoomTestWait.until(timeout: .seconds(10)) { !relaunched.isScanningDisk })
        #expect(relaunched.homeTree?.cancelled == false)
        #expect(relaunched.homeTree?.tree.fileCount == 1)
        await relaunched.treeStore.flush()
    }

    @Test func aDownloadsLinkSwitchesAwayFromAnotherRootToTheApprovedHomeMap() async throws {
        let fixture = try HomeMapFixture()
        defer { fixture.remove() }
        let downloads = fixture.home.appendingPathComponent("Downloads", isDirectory: true)
        try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
        try Data(repeating: 42, count: 8192).write(to: downloads.appendingPathComponent("item"))
        let insights = fixture.model()
        try await fixture.mapHome(insights)
        insights.scanDisk(url: fixture.projects)
        #expect(await RoomTestWait.until { !insights.isScanningDisk })
        #expect(insights.diskMap.rootURL == fixture.projects)
        insights.openHomeLocation("Downloads")
        #expect(await RoomTestWait.until { insights.diskMap.levelPath == "Downloads" })
        #expect(insights.diskMap.rootURL == fixture.home)
        #expect(insights.requestedDestination == .disk)
        await insights.treeStore.flush()
    }

    @Test func whatCleanUpFoundOpensOnTheMapWhereItCanBeTicked() async throws {
        let fixture = try HomeMapFixture()
        defer { fixture.remove() }
        let renders = fixture.home.appendingPathComponent("Movies/Renders", isDirectory: true)
        try FileManager.default.createDirectory(at: renders, withIntermediateDirectories: true)
        let clip = renders.appendingPathComponent("clip.mov")
        try Data(repeating: 42, count: 8192).write(to: clip)
        let insights = fixture.model()
        try await fixture.mapHome(insights)

        #expect(insights.showOnDiskMap(clip))
        #expect(await RoomTestWait.until { insights.diskMap.selectedPath == "Movies/Renders/clip.mov" })
        #expect(insights.diskMap.levelPath == "Movies/Renders" && insights.requestedDestination == .disk)
        // A folder is chosen in the folder it is in, where it can be ticked whole. A project opens, to show its builds.
        #expect(insights.showOnDiskMap(renders))
        #expect(await RoomTestWait.until { insights.diskMap.selectedPath == "Movies/Renders" })
        #expect(insights.diskMap.levelPath == "Movies")
        #expect(insights.showOnDiskMap(fixture.projects, inside: true))
        #expect(await RoomTestWait.until { insights.diskMap.levelPath == "Projects" })
        #expect(insights.diskMap.selectedPath == nil)
        #expect(!insights.showOnDiskMap(fixture.directory), "outside home there is no map to open")
        #expect(!insights.showOnDiskMap(fixture.home))
        await insights.treeStore.flush()
    }

    @Test func whatTheHomeMapDoesNotNameIsScannedInTheFolderItIsIn() async throws {
        let fixture = try HomeMapFixture()
        defer { fixture.remove() }
        let insights = fixture.model()
        try await fixture.mapHome(insights)
        let installer = fixture.home.appendingPathComponent("Downloads/Setup.dmg")
        try FileManager.default.createDirectory(at: installer.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 42, count: 8192).write(to: installer)

        #expect(insights.showOnDiskMap(installer))
        #expect(insights.isScanningDisk && insights.requestedDestination == .disk)
        #expect(await RoomTestWait.until(timeout: .seconds(10)) { !insights.isScanningDisk })
        #expect(insights.diskMap.rootURL?.lastPathComponent == "Downloads")
        #expect(insights.diskMap.current?.tree.descendant(at: "Setup.dmg") != nil)
        await insights.treeStore.flush()
    }

    @Test func quickRefreshDropsItsRememberedFoldersOnRevocationOrForgetHistory() async throws {
        for removeAccess in [false, true] {
            let f = try HomeMapFixture()
            defer { f.remove() }
            let model = f.model()
            try await f.mapHome(model)
            #expect(model.canQuickRefresh && !model.quickRefreshReady)
            model.quickRefreshDisk()
            #expect(await RoomTestWait.until(timeout: .seconds(10)) { !model.isScanningDisk })
            #expect(model.quickRefreshReady)
            try Data([1, 2]).write(to: f.home.appendingPathComponent("added.bin"))
            model.quickRefreshDisk()
            #expect(await RoomTestWait.until(timeout: .seconds(10)) { !model.isScanningDisk })
            #expect(model.diskReport?.fileCount == 2)
            #expect(model.quickRefreshReady)
            let approval = try #require(model.accessFolders.first?.id)
            if removeAccess { model.forgetAccessFolder(id: approval) }
            else { await model.clearDiskHistory() }
            #expect(!model.canQuickRefresh && !model.quickRefreshReady)
            model.quickRefreshDisk()
            #expect(!model.isScanningDisk && model.diskReport == nil)
            await model.treeStore.flush()
        }
    }

    @Test func scanAgainPreparesOnlyRepeatedLargeLocalMapsAndBacksOffAfterChurn() async throws {
        let f = try HomeMapFixture()
        defer { f.remove() }
        let model = f.model()
        try await f.mapHome(model)
        #expect(model.rescanAction == .full && !model.offersQuickRefresh)
        for index in 0..<16 {
            let dir = f.projects.appendingPathComponent("Build-\(index)", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
            for file in 0..<256 { try Data([1]).write(to: dir.appendingPathComponent("\(file).bin")) }
        }
        try await f.mapHome(model)
        #expect(model.rescanAction == .full)
        func repeatScan() async {
            model.rescanDisk()
            #expect(await RoomTestWait.until(timeout: .seconds(25)) { !model.isScanningDisk })
            #expect(model.diskReport?.fileCount == 4_097)
            #expect(model.diskMap.current?.isPartial == false)
        }
        await repeatScan()
        #expect(model.rescanAction == .prepare && model.offersQuickRefresh)
        await repeatScan()
        #expect(model.quickRefreshReady && model.rescanAction == .verify)
        await repeatScan()
        #expect(model.quickRefreshReady && model.rescanAction == .verify)
        for index in 0..<12 {
            try Data(repeating: 2, count: 6).write(to: f.projects.appendingPathComponent("Build-\(index)/0.bin"))
        }
        await repeatScan()
        let expected: Int64 = 4_096 + 4_096 + 12 * 5
        let fresh = await DiskMapEngine().scanTree(url: f.home)
        #expect(model.diskReport?.logicalBytes == expected)
        #expect(model.diskReport?.logicalBytes == fresh.report.logicalBytes)
        #expect(model.diskMap.current?.tree == fresh.tree)
        #expect(model.rescanAction == .full && !model.quickRefreshReady)
        await repeatScan()
        #expect(model.rescanAction == .full)
        model.fullRescanDisk()
        #expect(await RoomTestWait.until(timeout: .seconds(25)) { !model.isScanningDisk })
        #expect(!model.quickRefreshReady && model.rescanAction == .full)
        await model.treeStore.flush()
    }

    @Test func reapprovingTheSamePathCannotReuseAPreviousMapGrant() async throws {
        let f = try HomeMapFixture()
        defer { f.remove() }
        let model = f.model()
        try await f.mapHome(model)
        model.quickRefreshDisk()
        #expect(await RoomTestWait.until(timeout: .seconds(10)) { !model.isScanningDisk })
        #expect(model.quickRefreshReady)
        let previous = try #require(model.diskMap.current)
        let oldID = try #require(f.access.folders.first?.id)
        f.access.forget(id: oldID)
        _ = try f.access.remember(f.home)
        #expect(f.access.folders.first?.id != oldID)
        #expect(!model.canQuickRefresh && !model.quickRefreshReady)
        model.rescanDisk()
        #expect(!model.isScanningDisk && model.quickRefreshNote != nil)
        #expect(model.diskMap.current == previous)
        try await f.mapHome(model)
        #expect(!model.quickRefreshReady && model.canQuickRefresh)
    }

    @Test func scanAgainKeepsTheLastMapWhenTheFolderWasReplaced() async throws {
        let f = try HomeMapFixture()
        defer { f.remove() }
        let model = f.model()
        try await f.mapHome(model)
        let previous = try #require(model.diskMap.current)
        try FileManager.default.moveItem(at: f.home, to: f.directory.appendingPathComponent("Former"))
        try FileManager.default.createDirectory(at: f.home, withIntermediateDirectories: false)
        model.rescanDisk()
        #expect(await RoomTestWait.until(timeout: .seconds(10)) { !model.isScanningDisk })
        #expect(model.diskMap.current == previous)
        #expect(!model.quickRefreshReady && model.quickRefreshNote != nil)
        await model.treeStore.flush()
    }

    @Test func rescanningAFolderKeepsTheMapOnScreenAndSavesItsNewSizes() async throws {
        let fixture = try HomeMapFixture()
        defer { fixture.remove() }
        let insights = fixture.model()
        try await fixture.mapHome(insights)
        let first = try #require(insights.homeTree)
        let firstKey = try #require(insights.settledMapRevision)
        try Data(repeating: 0x43, count: 8192).write(to: fixture.projects.appendingPathComponent("second.bin"))

        insights.rescanMappedFolder("Projects")
        #expect(insights.isScanningDisk)
        #expect(insights.diskMap.blueprint?.phase == nil, "the folder's progress must not be drawn as the whole map")
        #expect(insights.diskMap.current == first)
        #expect(await RoomTestWait.until(timeout: .seconds(10)) { !insights.isScanningDisk })

        #expect(insights.diskMap.blueprint?.phase == nil)
        #expect(insights.diskProgress == nil)
        #expect(insights.diskMap.current?.tree.fileCount == 2)
        #expect(insights.homeTree?.tree.fileCount == 2)
        #expect(insights.homeTree?.scannedAt == first.scannedAt)
        let replacedKey = try #require(insights.settledMapRevision)
        #expect(replacedKey != firstKey, "a folder scanned again also counts as a new map")
        await insights.refreshHomeMap()
        #expect(insights.settledMapRevision == replacedKey)
        await insights.treeStore.flush()

        let reopened = RoomTreeStore(state: RoomStateStore(directory: fixture.state))
        #expect(await reopened.home()?.tree.fileCount == 2)
        #expect(await reopened.previous(rootID: first.rootID) == nil)
        await insights.clearDiskHistory()
        #expect(insights.settledMapRevision == nil)
    }
}

@MainActor
private struct HomeMapFixture {
    let directory: URL
    let home: URL
    let projects: URL
    let state: URL
    let access: RoomFileAccess
    private let suite: String
    private let defaults: UserDefaults

    init() throws {
        suite = "RoomHomeRescan-\(UUID())"
        defaults = try #require(UserDefaults(suiteName: roomTestSuite(suite)))
        directory = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(suite, isDirectory: true)
        let folder = directory.appendingPathComponent("Home", isDirectory: true)
        state = directory.appendingPathComponent("State", isDirectory: true)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("Projects"), withIntermediateDirectories: true)
        try Data(repeating: 0x43, count: 4096).write(to: folder.appendingPathComponent("Projects/first.bin"))
        access = RoomFileAccess(defaults: defaults)
        home = try access.remember(folder)
        projects = home.appendingPathComponent("Projects", isDirectory: true)
    }

    func model() -> RoomInsightsModel {
        RoomInsightsModel(access: access, treeStore: RoomTreeStore(state: RoomStateStore(directory: state)),
            folderPicker: { _, _, _, _ in
                Issue.record("A previously approved test folder must not need another approval.")
                return nil
            },
            capacityReader: { nil },
            diskFallbackConfiguration: { _, root in CacheConfiguration(roots: [], homeDirectory: root) },
            homeDirectory: home)
    }

    func mapHome(_ insights: RoomInsightsModel) async throws {
        insights.scanHome()
        #expect(await RoomTestWait.until(timeout: .seconds(10)) { !insights.isScanningDisk })
        await insights.treeStore.flush()
    }

    func remove() {
        defaults.removePersistentDomain(forName: roomTestSuite(suite))
        try? FileManager.default.removeItem(at: directory)
    }
}

@MainActor private final class DiskPickerCalls {
    var count = 0
    var title = ""
    var message = ""
}
