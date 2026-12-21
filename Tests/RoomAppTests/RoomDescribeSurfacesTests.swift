import Foundation
import Synchronization
import Testing
@testable import RoomApp
@testable import RoomCore

/// Descriptions on Caches, Disk Map and Developer. Whatever is said about a folder, nothing Room can tick or move
/// changes, except that a Disk Map finding may become protected.
@Suite("Descriptions change nothing that can be moved", .serialized) @MainActor
struct RoomDescribeSafetyTests {
    @Test func aDiskMapFindingCanOnlyBecomeProtected() async throws {
        let world = try SurfaceWorld()
        defer { world.remove() }
        try await world.saveMap(folders: [("Keepsakes", 220_000_000), ("Renders", 180_000_000), ("Tiny", 2_000_000)])
        let words = Said()
        let insights = world.insights(describer: world.describer(words))
        await insights.restoreDiskMap()

        try await world.analyze(insights)
        let baseline = try #require(insights.analysisReport)
        #expect(baseline.findings.map(\.disposition) == [.review, .review, .review])

        for description in Self.everyDescription() {
            insights.mapDescriptions.forget()
            words.set { _ in description }
            try await world.analyze(insights)
            let report = try #require(insights.analysisReport)
            #expect(report.findings.map(\.id) == baseline.findings.map(\.id))
            #expect(report.findings.map(\.category) == baseline.findings.map(\.category), "\(description)")
            #expect(report.findings.map(\.item) == baseline.findings.map(\.item))
            for (before, after) in zip(baseline.findings, report.findings) {
                let large = before.item.allocatedBytes >= FolderEvidence.smallestSubject
                #expect(after.disposition == (large && description.suggestsProtection ? .protected : before.disposition),
                        "\(description)")
            }
        }
    }

    @Test func eachDescribedFolderReadsOnTheMapAndNothingElseIsSaidToBeDescribed() async throws {
        let world = try SurfaceWorld()
        defer { world.remove() }
        try await world.saveMap(folders: [("Keepsakes", 220_000_000), ("Renders", 180_000_000)])
        let words = Said()
        words.set { name in
            name == "Keepsakes" ? FolderDescription(kind: .userData, regenerates: .no, certainty: .possibly, fromModel: true)
                : FolderDescription(owner: "Maker", kind: .cache, regenerates: .yes, certainty: .likely, fromModel: true)
        }
        let insights = world.insights(describer: world.describer(words))
        await insights.restoreDiskMap()
        try await world.analyze(insights)

        let findings = try #require(insights.analysisReport?.findings)
        #expect(findings.map(\.disposition) == [.protected, .review], "never a known cache on the model's word")
        let model = insights.mapDescriptions
        #expect(model.words(at: findings[1].item.url.path)?.line == "Likely Maker’s cache · comes back on its own")
        #expect(!model.isOn, "asking on the map leaves the Caches setting alone")
        #expect(insights.analysisStatus?.contains("saved scan") == true)
    }

    @Test func stoppingAMapKeepsWhatWasDescribed() async throws {
        let world = try SurfaceWorld()
        defer { world.remove() }
        try await world.saveMap(folders: [("Keepsakes", 220_000_000), ("Renders", 180_000_000)])
        let words = Said()
        words.set { _ in FolderDescription(kind: .appState, regenerates: .no, certainty: .possibly, fromModel: true) }
        let insights = world.insights(describer: world.describer(words, stopsAfter: 1))
        await insights.restoreDiskMap()
        insights.analyzeStorage()
        try await world.wait { insights.mapDescriptions.done == 1 }
        #expect(insights.isAnalyzingStorage)

        insights.cancelStorageAnalysis()
        #expect(!insights.isAnalyzingStorage && !insights.mapDescriptions.isBusy)
        #expect(insights.analysisStatus == "Stopped. Earlier descriptions kept.")
        #expect(insights.analysisReport?.findings.map(\.disposition) == [.protected, .review])
    }

    #if !ROOM_APP_STORE
    @Test func withoutApplesModelTheLocalOneStillLabelsAndOnlyProtects() async throws {
        let world = try SurfaceWorld()
        defer { world.remove() }
        try await world.saveMap(folders: [("Keepsakes", 220_000_000)])
        let local = StorageAIEngine(
            availability: { StorageAIAvailability(isAvailable: true, reason: "Local labels.", provider: "Local model") },
            generate: { candidates in
                candidates.map { StorageModelLabel(id: $0.id, category: "media", advice: "keep", reason: "userDocument") }
            }, log: { _ in })
        let insights = world.insights(describer: world.describer(Said(), availability: .turnedOff), storageAI: local)
        await insights.restoreDiskMap()
        try await world.analyze(insights)

        let finding = try #require(insights.analysisReport?.findings.first)
        #expect(finding.source == .onDevice && finding.disposition == .protected && finding.category != .media)
        #expect(insights.analysisStatus?.contains("Local labels.") == true)
        #expect(insights.localLabelCount == nil)
    }
    #endif

    @Test func withNoModelAtAllTheMapSaysSo() async throws {
        let world = try SurfaceWorld()
        defer { world.remove() }
        try await world.saveMap(folders: [("Keepsakes", 220_000_000)])
        let none = StorageAIEngine(availability: { StorageAIAvailability(isAvailable: false, reason: "none") }, log: { _ in })
        let insights = world.insights(describer: world.describer(Said(), availability: .turnedOff), storageAI: none)
        await insights.restoreDiskMap()
        try await world.analyze(insights)
        #expect(insights.analysisStatus?.contains("Turn on Apple Intelligence") == true)
        #expect(insights.analysisReport?.findings.map(\.disposition) == [.review])
        #expect(RoomInsightsModel.unavailableNote(.unsupported) == "This Mac can’t use Apple’s model. Room’s own rules are shown.")
    }

    #if !ROOM_APP_STORE
    @Test func cachesTicksAndReviewsTheSameWhateverIsSaid() async throws {
        let world = try SurfaceWorld()
        defer { world.remove() }
        let offered = try world.folder("Library/Caches/com.spotify.client", bytes: 11_000_000, daysOld: 40)
        let unknown = try world.folder("Library/Caches/unfamiliar-tool", bytes: 60_000_000, daysOld: 40)
        let smart = CacheConfiguration.addingSmartSources(to: .init(roots: [], homeDirectory: world.base),
            installedApps: ["Spotify"], appBundles: [InstalledApp(name: "Spotify", bundleID: "com.spotify.client")])
        let configuration = CacheConfiguration.addingDiscoveredSources(to: smart,
            temporaryDirectory: world.base.appendingPathComponent("no-temporary", isDirectory: true))
        let engine = CacheEngine(configuration: configuration, activityDirectory: world.base.appendingPathComponent("activity"),
            processProvider: { [] }, fixtureTrashDirectory: world.base.appendingPathComponent("trash"))
        let words = Said()
        let model = RoomViewModel(engine: engine, cachesCheckStore: RoomCachesCheckStore(defaults: world.defaults),
                                  descriptions: world.model(world.describer(words), automatic: true))
        model.scan()
        try await world.wait { !model.isScanning }
        await model.descriptions.settle()
        #expect(model.descriptions.items.map { $0.url.lastPathComponent } == [unknown.lastPathComponent])
        let row = try #require(model.offeredRows.first)
        #expect(row.previewURL?.lastPathComponent == offered.lastPathComponent)
        let before = Snapshot(model)

        for description in Self.everyDescription() {
            model.descriptions.forget()
            words.set { _ in description }
            model.descriptions.describe()
            await model.descriptions.settle()
            #expect(model.descriptions.words(at: model.descriptions.items[0].id) == description)
            model.selectRecommended()
            #expect(Snapshot(model) == before, "\(description)")
        }
    }

    @Test func developerTicksAndReviewsTheSameWhateverIsSaid() async throws {
        let world = try SurfaceWorld()
        defer { world.remove() }
        _ = try world.folder("code/site/node_modules/library", bytes: 2_000_000, daysOld: 90)
        try Data("{}".utf8).write(to: world.base.appendingPathComponent("code/site/package.json"))
        let held = try world.folder("code/site/fixtures", bytes: 1_000_000, daysOld: 90)
        let words = Said()
        let model = world.developer(describer: world.describer(words), other: held)
        model.scan()
        try await world.wait { !model.isScanning }
        #expect(model.canDescribeOthers && model.otherFolders == nil, "nothing is looked for until asked")
        let projects = try #require(model.projectScan)
        let selection = model.buildSelection
        let selected = model.selectedBuildFolders.map(\.url)
        let bytes = model.selectedBuildBytes

        for description in Self.everyDescription() {
            model.otherDescriptions.forget()
            words.set { _ in description }
            model.describeOthers()
            try await world.wait { model.otherDescriptions.words(at: held.path) == description }
            await model.otherDescriptions.settle()
            #expect(model.projectScan == projects && model.buildSelection == selection, "\(description)")
            #expect(model.selectedBuildFolders.map(\.url) == selected && model.selectedBuildBytes == bytes)
            #expect(!model.selectedBuildFolders.map(\.url).contains(held))
        }
        #expect(!model.otherDescriptions.isOn)
        model.toggleBuildFolders(held.path)
        #expect(model.buildSelection == selection, "an other folder can't be ticked")

        model.scan()
        #expect(model.otherFolders == nil && model.otherDescriptions.items.isEmpty, "a new scan starts over")
        try await world.wait { !model.isScanning }
    }

    @Test func stoppingDeveloperKeepsTheFoldersItFound() async throws {
        let world = try SurfaceWorld()
        defer { world.remove() }
        _ = try world.folder("code/site/node_modules/library", bytes: 100_000, daysOld: 1)
        try Data("{}".utf8).write(to: world.base.appendingPathComponent("code/site/package.json"))
        let held = try world.folder("code/site/fixtures", bytes: 100_000, daysOld: 1)
        let model = world.developer(describer: world.describer(Said(), stopsAfter: 0), other: held)
        model.scan()
        try await world.wait { !model.isScanning }
        model.describeOthers()
        try await world.wait { model.otherDescriptions.isDescribing }

        model.stopDescribingOthers()
        #expect(!model.isLookingForOthers && !model.otherDescriptions.isBusy)
        #expect(model.otherFolders?.folders.map(\.url) == [held])
        model.describeOthers()
        try await world.wait { model.otherDescriptions.isDescribing }
        model.stopDescribingOthers()
    }
    #endif

    /// Every shape of answer a screen could be handed, the boldest included.
    static func everyDescription() -> [FolderDescription] {
        var all: [FolderDescription] = []
        for kind in FolderKind.allCases {
            for regenerates in FolderRegenerates.allCases {
                for certainty in [FolderCertainty.likely, .possibly] {
                    all.append(FolderDescription(owner: "Maker", kind: kind, regenerates: regenerates, certainty: certainty,
                                                 explanation: "Kept for quick loading.", fromModel: true))
                }
            }
        }
        var documents = FolderDescription(fromModel: true)
        documents.marksDocuments = true
        var project = FolderDescription(fromModel: true)
        project.project = "Zig"
        return all + [documents, project]
    }
}

@Suite("Describing only when asked", .serialized) @MainActor
struct RoomDescribeOnRequestTests {
    @Test func askingForGivenFoldersDescribesThemWithoutTurningTheSettingOn() async throws {
        let world = try SurfaceWorld()
        defer { world.remove() }
        let words = Said()
        words.set { _ in FolderDescription(owner: "Maker", kind: .logs, certainty: .possibly, fromModel: true) }
        let library = RoomDescriptionLibrary(defaults: world.defaults, writer: world.writer, system: "test")
        let asked = world.model(world.describer(words), library: library)
        let elsewhere = world.model(world.describer(Said()), library: library)
        let item = world.item("shared")
        asked.describe([item])
        #expect(asked.isPreparing && asked.isBusy)
        await asked.settle()

        #expect(!asked.isBusy && !asked.isOn && asked.words(at: item.id)?.owner == "Maker")
        #expect(elsewhere.words(at: item.id)?.owner == "Maker", "a folder reads the same on every screen")
        await world.writer.flush(deadline: .seconds(5))
        #expect(!FileManager.default.fileExists(atPath: world.state.appendingPathComponent("descriptions.json").path),
                "nothing is saved while the setting is off")

        asked.setOn(false)
        #expect(asked.words(at: item.id)?.fromModel != true && elsewhere.words(at: item.id) == nil)
    }

    @Test func aScreenThatOnlyAsksNeverStartsByItself() async throws {
        let world = try SurfaceWorld()
        defer { world.remove() }
        world.defaults.set(true, forKey: RoomDescribeModel.settingKey)
        let calls = Said()
        let model = world.model(world.describer(calls))
        model.update([world.item("quiet")])
        await model.settle()
        #expect(model.isOn && !model.isBusy && calls.asked.isEmpty)
    }

    @Test func stoppingWhileLookingInsideAsksNothing() async throws {
        let world = try SurfaceWorld()
        defer { world.remove() }
        let calls = Said()
        let model = world.model(world.describer(calls))
        model.describe([world.item("early")])
        model.stop()
        await model.settle()
        try await Task.sleep(for: .milliseconds(50))
        #expect(!model.isBusy && model.items.isEmpty && calls.asked.isEmpty)
    }

    @Test(arguments: [true, false])
    func lowPowerModeEndsOnlyARunRoomStartedItself(startedByRoom: Bool) async throws {
        let world = try SurfaceWorld()
        defer { world.remove() }
        world.defaults.set(true, forKey: RoomDescribeModel.settingKey)
        let low = Mutex(false)
        let model = RoomDescribeModel(describer: world.describer(Said(), stopsAfter: 0), defaults: world.defaults,
            system: "test", calm: { true }, lowPower: { low.withLock { $0 } }, automatic: true)
        if startedByRoom { model.update([world.item("one")]) } else { model.describe([world.item("one")]) }
        await model.preparing?.value
        try #require(model.isDescribing)
        low.withLock { $0 = true }
        model.powerStateChanged()
        #expect(model.isDescribing == !startedByRoom)
        #expect(model.note == (startedByRoom ? "Stopped while Low Power Mode is on." : nil))
        model.stop()
    }
}

@Suite("Where a described folder leads") @MainActor
struct RoomOwnerAppTests {
    /// Real, non-launching bundles exercise the same checks as a LaunchServices result.
    private struct Fixture {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Room-open-\(UUID())", isDirectory: true)

        func app(_ path: String, id: String, flags: [String: String] = [:]) throws -> URL {
            let app = root.appendingPathComponent(path, isDirectory: true)
            let executable = app.appendingPathComponent("Contents/MacOS/Draw")
            try FileManager.default.createDirectory(at: executable.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("fixture".utf8).write(to: executable)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
            var info = ["CFBundleIdentifier": id, "CFBundleExecutable": "Draw", "CFBundlePackageType": "APPL"]
            info.merge(flags) { _, new in new }
            let data = try PropertyListSerialization.data(fromPropertyList: info, format: .binary, options: 0)
            try data.write(to: app.appendingPathComponent("Contents/Info.plist"), options: .atomic)
            return app
        }

        func remove() { try? FileManager.default.removeItem(at: root) }
    }

    @Test func openRechecksThePhysicalBundleEvenWhenTheURLHasNotChanged() throws {
        let fixture = Fixture()
        defer { fixture.remove() }
        let id = "net.example.draw"
        func resolve(_ url: URL) -> RoomOwnerApp? {
            RoomOwnerApp.find(for: "Draw Pro", verifiedID: id, lookup: { _ in url })
        }
        let app = try fixture.app("Renamed.app", id: id.uppercased(), flags: ["CFBundleDisplayName": "Draw Pro"])
        #expect(resolve(app)?.name == "Draw Pro")
        _ = try fixture.app("Renamed.app", id: "net.example.other")
        #expect(resolve(app) == nil)
        for flags in [["LSBackgroundOnly": "true"], ["LSUIElement": "yes"], ["CFBundlePackageType": "XPC!"]] {
            _ = try fixture.app("Renamed.app", id: id, flags: flags)
            #expect(resolve(app) == nil)
        }
        _ = try fixture.app("Renamed.app", id: id)
        let link = fixture.root.appendingPathComponent("Shortcut.app")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: app)
        #expect(resolve(link) == nil)
        try FileManager.default.removeItem(at: app.appendingPathComponent("Contents/MacOS/Draw"))
        #expect(resolve(app) == nil)
        _ = try fixture.app("Renamed.app", id: id)
        try FileManager.default.removeItem(at: app.appendingPathComponent("Contents/Info.plist"))
        #expect(resolve(app) == nil)
    }

    @Test func aReplacementAtTheSameLaunchServicesURLRequiresAnotherClick() throws {
        let fixture = Fixture()
        defer { fixture.remove() }
        let id = "io.tools.star"
        let url = try fixture.app("Star.app", id: id)
        func lookup() -> RoomOwnerApp? { RoomOwnerApp.find(for: id, lookup: { _ in url }) }
        let first = try #require(lookup())
        #expect(lookup() == first)
        try FileManager.default.moveItem(at: url, to: fixture.root.appendingPathComponent("Old.app"))
        _ = try fixture.app("Star.app", id: id)
        let second = try #require(lookup())
        #expect(first.name == second.name && first.url == second.url)
        #expect(first != second)
    }

    @Test func identifiersIncludeOnlyFullIDsAndRecognizedHelperParents() {
        #expect(RoomOwnerApp.identifiers(for: "com.microsoft.VSCode.ShipIt")
                == ["com.microsoft.VSCode.ShipIt", "com.microsoft.VSCode"])
        #expect(RoomOwnerApp.identifiers(for: "com.example.app") == ["com.example.app"])
        for other in ["pip", "zoom.us", "My Notes.v2.backup", "com..app", ".hidden.folder"] {
            #expect(RoomOwnerApp.identifiers(for: other).isEmpty, "\(other)")
        }
    }

    @Test func openOwnerDoesNotWalkThroughUnrelatedDottedSuffixes() throws {
        let fixture = Fixture()
        defer { fixture.remove() }
        let app = try fixture.app("Example.app", id: "com.example.app")
        for name in ["com.example.app.backup", "com.example.app.personal.folder", "com.example.app.helper.backup"] {
            #expect(RoomOwnerApp.find(for: name, lookup: { $0 == "com.example.app" ? app : nil }) == nil)
        }
        #expect(RoomOwnerApp.identifiers(for: "com.example.app.helper.Renderer")
            == ["com.example.app.helper.Renderer", "com.example.app"])
    }

    @Test func onlyAnAppAPersonCanOpenIsOffered() throws {
        let fixture = Fixture()
        defer { fixture.remove() }
        let app = try fixture.app("Example.app", id: "com.example.app")
        let found = RoomOwnerApp.find(for: "com.example.app.helper", lookup: { $0 == "com.example.app" ? app : nil })
        #expect(found?.name == "Example")
        let helper = try fixture.app("Example.app/Contents/Library/LoginItems/Helper.app", id: "com.example.app")
        #expect(RoomOwnerApp.find(for: "com.example.app", lookup: { _ in helper }) == nil)
        #expect(RoomOwnerApp.find(for: "com.example.app", lookup: { _ in nil }) == nil)
    }

    @Test func openUsesTheVerifiedIDAndDoesNotSubstituteAnUnrelatedApp() throws {
        let fixture = Fixture()
        defer { fixture.remove() }
        let app = try fixture.app("North Star.app", id: "io.tools.star")
        let owner = RoomOwnerApp.find(for: "NorthStar", verifiedID: "io.tools.star",
            lookup: { $0 == "io.tools.star" ? app : nil })
        #expect(owner?.url.lastPathComponent == "North Star.app" && owner?.name == "North Star")
        #expect(RoomOwnerApp.find(for: "io.tools.star", verifiedID: "io.tools.closed",
                                  lookup: { $0 == "io.tools.star" ? app : nil }) == nil)
        #expect(RoomOwnerApp.find(for: "NorthStar", verifiedID: "io.tools.closed", lookup: { _ in app }) == nil)
    }
}

@Suite("Describing copy") @MainActor
struct RoomDescribeCopyTests {
    private var lines: [String] {
        [RoomMapDescribeCopy.fromModel, RoomMapDescribeCopy.fromRules, RoomMapDescribeCopy.changesNothing,
         RoomMapDescribeCopy.failed, RoomCachesLeftCopy.offer, RoomDeveloperOtherCopy.title, RoomDeveloperOtherCopy.offer,
         RoomDeveloperOtherCopy.looking, RoomDeveloperOtherCopy.none, RoomDeveloperOtherCopy.partial,
         RoomDeveloperOtherCopy.stays, RoomDeveloperOtherCopy.home, RoomDeveloperOtherCopy.unknownProjects,
         RoomCachesLeftCopy.source(fromModel: true, described: "1 Jan"),
         RoomCachesLeftCopy.source(fromModel: false, described: nil)]
            + [0, 1, 2].compactMap(RoomMapDescribeCopy.uncovered)
            + [false, true].compactMap { RoomMapDescribeCopy.entry(atRoot: true, hidden: false, described: $0) }
            + [.ready, .turnedOff, .notReady, .unsupported].flatMap { availability in
                [RoomDescribeModel.settingHint(availability), RoomCachesLeftCopy.unavailable(availability),
                 RoomInsightsModel.unavailableNote(availability)].compactMap { $0 }
            }
    }

    @Test func saysNothingAboutAIAndSuggestsNoRemoval() {
        for line in lines {
            // Apple Intelligence is the name of the system setting.
            let words = line.replacingOccurrences(of: "Apple Intelligence", with: "")
            #expect(words.range(of: #"\b(AI|smart|intelligen\w*|magic|safe to)\b"#,
                                options: [.regularExpression, .caseInsensitive]) == nil, "\(line)")
            #expect(RoomCopyLint.lint(["line": line]).isEmpty, "\(line)")
        }
    }

    @Test func theMapOffersDescriptionsAtItsRootAndNeverUnderHide() {
        #expect(RoomMapDescribeCopy.entry(atRoot: true, hidden: false, described: false) == "Describe large folders…")
        #expect(RoomMapDescribeCopy.entry(atRoot: true, hidden: false, described: true) == "What these are")
        #expect(RoomMapDescribeCopy.entry(atRoot: false, hidden: false, described: false) == nil)
        #expect(RoomMapDescribeCopy.entry(atRoot: true, hidden: true, described: true) == nil)
    }

    @Test func progressCountsAndAnUnknownCountIsNeverNone() {
        #expect(RoomMapDescribeCopy.uncovered(nil) == nil)
        #expect(RoomMapDescribeCopy.progress(preparing: false, describing: true, done: 3, total: 12, folders: 12,
                                             localItems: nil) == "Describing 4 of 12")
        #expect(RoomMapDescribeCopy.progress(preparing: false, describing: false, done: 0, total: 0, folders: 0,
                                             localItems: 3, brief: true) == "Labelling 3 items")
        #expect(RoomDeveloperOtherCopy.progress(looking: false, preparing: false, done: 12, total: 12, folders: 12)
                == "Describing 12 of 12")
        #expect(RoomDeveloperOtherCopy.progress(looking: false, preparing: true, done: 0, total: 0, folders: 1)
                == "Looking inside 1 folder")
        #expect(RoomDeveloperOtherCopy.progress(looking: true, preparing: false, done: 0, total: 0, folders: 0)
                == "Looking for other large folders")
    }

    @Test func projectsComeFirstThenHomeThenUnknownOnes() {
        func folder(_ path: String, _ place: FolderPlace, _ bytes: Int64, project: String? = nil) -> DeveloperOtherFolders.Folder {
            .init(url: URL(fileURLWithPath: path), place: place, project: project.map { URL(fileURLWithPath: $0) },
                  bytes: bytes, files: 1)
        }
        let groups = RoomDeveloperOtherGroup.make([
            folder("/h/zig", .unknownProject, 900), folder("/h/.tool", .homeData, 800),
            folder("/h/b/big", .projectFolder, 700, project: "/h/b"), folder("/h/a/one", .projectFolder, 400, project: "/h/a"),
            folder("/h/a/two", .projectFolder, 400, project: "/h/a"),
        ])
        #expect(groups.map(\.title) == ["a", "b", RoomDeveloperOtherCopy.home, RoomDeveloperOtherCopy.unknownProjects])
        #expect(groups.map(\.titleIsName) == [true, true, false, false])
        #expect(groups.first?.folders.map { $0.url.lastPathComponent } == ["one", "two"])
        #expect(RoomDeveloperOtherGroup.make([]).isEmpty)
    }
}

/// What a describer under test answers, and what it was asked.
private final class Said: Sendable {
    private let state = Mutex<(answer: @Sendable (String) -> FolderDescription, asked: [String])>(
        ({ _ in FolderDescription(fromModel: true) }, []))

    var asked: [String] { state.withLock { $0.asked } }
    func set(_ answer: @escaping @Sendable (String) -> FolderDescription) { state.withLock { $0.answer = answer } }
    func say(_ name: String) -> FolderDescription {
        state.withLock { held in
            held.asked.append(name)
            return held.answer(name)
        }
    }
}

#if !ROOM_APP_STORE
/// Everything about Caches that ticking, reviewing and moving are read from.
@MainActor private struct Snapshot: @MainActor Equatable {
    let selection: Set<String>
    let figures: [Int64]
    let sources: [String]
    let rows: [RoomCacheRow]
    let review: [RoomCleanupReview.Row]

    init(_ model: RoomViewModel) {
        selection = model.selection
        figures = [model.selectedBytes, model.clearableBytes, model.foundBytes, model.heldBytes, model.totalBytes]
        sources = model.sources.map {
            "\($0.id) \($0.bytes) \($0.eligibleBytes) \($0.entryCount) \($0.selectableCount) \($0.blockedReason ?? "")"
        }
        rows = model.recentRows + model.offeredRows + model.inUseRows
        review = model.cleanupRows
    }
}
#endif

@MainActor private struct SurfaceWorld {
    let base: URL
    let state: URL
    let defaults: UserDefaults
    let writer: RoomStateWriter
    let access: RoomFileAccess

    init() throws {
        base = URL(fileURLWithPath: "/private/tmp/RoomSurfaces-\(UUID().uuidString)", isDirectory: true)
        state = base.appendingPathComponent("State", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defaults = try #require(UserDefaults(suiteName: roomTestSuite(base.lastPathComponent)))
        writer = RoomStateWriter(store: RoomStateStore(directory: state), debounce: .milliseconds(1))
        access = RoomFileAccess(defaults: defaults)
    }

    func remove() {
        defaults.removePersistentDomain(forName: roomTestSuite(base.lastPathComponent))
        try? FileManager.default.removeItem(at: base)
    }

    @discardableResult
    func folder(_ path: String, bytes: Int, daysOld: Double) throws -> URL {
        let folder = base.appendingPathComponent(path, isDirectory: true)
        let file = folder.appendingPathComponent("blob")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(repeating: 7, count: bytes).write(to: file)
        let date = Date(timeIntervalSinceNow: -daysOld * 86_400)
        for url in [file, folder] { try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path) }
        return folder
    }

    func item(_ name: String) -> RoomLeftItem {
        RoomLeftItem(url: base.appendingPathComponent(name, isDirectory: true), place: .mapped, name: name,
                     bytes: 90_000_000, files: 3, reason: nil)
    }

    /// Answers one folder at a time; with `stopsAfter`, it then waits until it is cancelled.
    func describer(_ said: Said, availability: FolderModelAvailability = .ready, stopsAfter: Int? = nil) -> RoomDescriber {
        RoomDescriber(
            availability: { availability },
            describe: { subjects, progress in
                guard availability == .ready else { return .unavailable }
                for (index, subject) in subjects.enumerated() {
                    if index == stopsAfter {
                        try? await Task.sleep(for: .seconds(30))
                        return .cancelled
                    }
                    await progress(subject, .described(said.say(subject.name)))
                }
                return .finished
            },
            evidence: { requests in
                Dictionary(uniqueKeysWithValues: requests.map { request in
                    (request.url, FolderSubject(name: request.url.lastPathComponent,
                        path: "~/" + request.url.lastPathComponent, place: request.place, bytes: request.bytes,
                        files: request.files))
                })
            })
    }

    func model(_ describer: RoomDescriber, library: RoomDescriptionLibrary? = nil, automatic: Bool = false) -> RoomDescribeModel {
        RoomDescribeModel(describer: describer, defaults: defaults, writer: writer, system: "test", calm: { true },
                          library: library, automatic: automatic)
    }

    // MARK: Disk Map

    /// A saved map of folders that exist only in the map.
    func saveMap(folders: [(name: String, bytes: Int64)]) async throws {
        let root = base.appendingPathComponent("Mapped", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        _ = try access.remember(root)
        let approval = try #require(access.folders.first)
        let children = folders.map { name, bytes in
            RoomTreeNode(name: name, relativePath: name, allocatedBytes: bytes, fileCount: 12, kindBytes: ["documents": bytes],
                         isPartial: false, isDirectory: true, children: [], other: nil)
        }
        let total = folders.reduce(0) { $0 + $1.bytes }
        let tree = RoomTreeNode(name: "Mapped", relativePath: "", allocatedBytes: total, fileCount: 12 * folders.count,
            kindBytes: ["documents": total], isPartial: false, isDirectory: true, children: children, other: nil)
        let store = RoomTreeStore(state: RoomStateStore(directory: base.appendingPathComponent("Maps")))
        let map = RoomStoredTree(rootID: "saved", displayPath: "Mapped", scannedAt: Date(timeIntervalSince1970: 1_800_000_000),
            cancelled: false, volumeUUID: nil, issueCount: 0, tree: tree)
        await store.record(map, location: RoomTreeLocation(approvalID: approval.id, relativePath: ""), isHome: false)
        await store.flush()
    }

    func insights(describer: RoomDescriber, storageAI: StorageAIEngine? = nil) -> RoomInsightsModel {
        let none = StorageAIEngine(availability: { StorageAIAvailability(isAvailable: false, reason: "none") }, log: { _ in })
        return RoomInsightsModel(access: access,
            treeStore: RoomTreeStore(state: RoomStateStore(directory: base.appendingPathComponent("Maps"))),
            folderPicker: { _, _, _, _ in
                Issue.record("Describing must not show a folder picker.")
                return nil
            }, storageAI: storageAI ?? none, mapDescriptions: model(describer))
    }

    func analyze(_ insights: RoomInsightsModel) async throws {
        try #require(insights.canAnalyzeStorage)
        insights.analyzeStorage()
        try await wait { !insights.isAnalyzingStorage }
    }

    // MARK: Developer

    #if !ROOM_APP_STORE
    /// A Developer page over this world's home whose search for other folders finds `other`.
    func developer(describer: RoomDescriber, other: URL) -> RoomDeveloperModel {
        let found = DeveloperOtherFolders.Folder(url: other, place: .projectFolder,
            project: other.deletingLastPathComponent(), bytes: 400_000_000, files: 1, modifiedAt: Date(), tools: ["Node"])
        return RoomDeveloperModel(access: access, defaults: defaults, unreferencedStore: .init(directory: base), home: base,
            discovery: RoomDeveloperDiscovery(projects: { home, skipped in
                DeveloperProjectFinder.find(home: home, excluding: skipped)
            }, buildFolders: { home, skipped, progress in
                await DeveloperProjectScanner.scan(home: home, excluding: skipped, progress: progress)
            }, otherFolders: { _, _, _, _ in .init(folders: [found], partial: false) }),
            scanner: { _, _ in
                DeveloperResourcesReport(id: UUID(), scannedAt: Date(), androidDevices: [], gradleResources: [],
                    projectWrappers: [], issues: [], cancelled: false, isPartial: false)
            }, descriptions: model(describer))
    }
    #endif

    func wait(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(20))
        while !condition() && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        try #require(condition())
    }
}
