import Foundation
import Synchronization
import Testing
@testable import RoomApp
@testable import RoomCore

@Suite("Folders Room leaves", .serialized) @MainActor
struct RoomDescribeModelTests {
    @Test func savedDescriptionsDependOnTheCurrentReviewOfTheFolder() {
        var item = FolderSubject(name: "Temp", path: "…/Temp", place: .temporary)
        let original = RoomDescriptionCache.fingerprint(item, system: "test")
        item.bytes = 10_000
        item.daysUnchanged = 4
        #expect(RoomDescriptionCache.fingerprint(item, system: "test") == original)
        item.isPartial = true
        #expect(RoomDescriptionCache.fingerprint(item, system: "test") != original)
        item.isPartial = false
        item.bundleOwner = "Example"
        #expect(RoomDescriptionCache.fingerprint(item, system: "test") != original)
        item.bundleOwner = nil
        item.projectTools = ["Swift"]
        #expect(RoomDescriptionCache.fingerprint(item, system: "test") != original)
        item.types = ["png": 30, "txt": 15, "json": 12, "mp4": 3]
        let video = RoomDescriptionCache.fingerprint(item, system: "test")
        item.types["m4a"] = 2
        #expect(RoomDescriptionCache.fingerprint(item, system: "test") != video)
    }

    @Test func ownerAmbiguityAndFutureDatesInvalidateSavedExplanations() {
        var item = FolderSubject(name: "Studio", path: "~/Library/Caches/Studio", place: .appCaches)
        let key = RoomDescriptionCache.key(item)
        let original = RoomDescriptionCache.fingerprint(item, system: "test")
        let now = Date(timeIntervalSince1970: 1_817_000_000)
        var saved = RoomDescriptionCache()
        saved.entries[key] = .init(fingerprint: original, description: FolderDescription(owner: "Studio", kind: .cache),
                                   describedAt: now, seenAt: now)
        #expect(saved.fresh(key, fingerprint: original, now: now) != nil)
        #expect(saved.fresh(key, fingerprint: original, now: now.addingTimeInterval(-10)) == nil)
        item.conflictingOwnerIDs = ["org.first.Studio", "org.second.Studio"]
        let changed = RoomDescriptionCache.fingerprint(item, system: "test")
        #expect(saved.fresh(key, fingerprint: changed, now: now) == nil)
    }

    @Test func aRareSourceFileInvalidatesAnOldAnswerEvenWhenTheDisplayedTypesStayTheSame() {
        var item = FolderSubject(name: "migrations", path: "~/site/migrations", place: .projectFolder,
                                 children: ["earlier"], types: ["other": 50], marks: [.cacheTag])
        let original = RoomDescriptionCache.fingerprint(item, system: "test")
        item.marks.insert(.hasProjectFiles)
        #expect(RoomDescriptionCache.fingerprint(item, system: "test") != original)
        #expect(FolderDescriber.byRules(item).kind == .userData)
    }

    @Test func refreshingAtTheSamePathCannotResurrectThePreviousOwner() async throws {
        let world = try DescribeWorld()
        defer { world.remove() }
        let library = RoomDescriptionLibrary(defaults: world.defaults)
        library.setOn(true)
        var item = try #require(world.items(["io.maker.Studio"]).first)
        var old = FolderSubject(name: item.name, path: "~/Library/Caches/" + item.name, place: .appCaches,
                                ownerCandidates: ["Earlier App"], bundleOwner: "Earlier App")
        old.id = item.id
        library.record(FolderDescription(owner: "Earlier App", kind: .cache, fromModel: true), for: old)
        let next = Mutex("Current App")
        let service = RoomDescriber(availability: { .unsupported }, describe: { _, _ in .unavailable },
            evidence: { requests in
                let name = next.withLock { $0 }
                return Dictionary(uniqueKeysWithValues: requests.map { request in
                    (request.url, FolderSubject(name: request.url.lastPathComponent,
                        path: "~/Library/Caches/" + request.url.lastPathComponent, place: request.place,
                        ownerCandidates: [name], bundleOwner: name))
                })
            })
        let model = RoomDescribeModel(describer: service, library: library)
        model.update([item])
        await model.settle()
        #expect(model.words(at: item.id)?.owner == "Current App")
        #expect(model.description(of: item)?.owner == "Current App")
        #expect(model.words(at: item.id)?.fromModel == false)
        next.withLock { $0 = "Renamed App" }
        item.modifiedAt = Date(timeIntervalSince1970: 1_740_000_000)
        model.update([item])
        await model.settle()
        #expect(model.words(at: item.id)?.owner == "Renamed App")
        #expect(model.description(of: item)?.owner == "Renamed App")
        // A slower request from another screen can complete after this scan.
        library.record(FolderDescription(owner: "Earlier App", kind: .cache, fromModel: true), for: old)
        #expect(model.words(at: item.id)?.owner == "Renamed App")
        #expect(model.wordsByPath[item.id]?.owner == "Renamed App")
        let current = try #require(model.subject(of: item))
        library.record(FolderDescription(owner: "Renamed App", kind: .logs, fromModel: true), for: current)
        #expect(model.words(at: item.id)?.kind == .logs)
        model.update([])
        await model.settle()
        #expect(model.subject(of: item) == nil)
    }

    @Test func mainWindowDefersFolderDropsWhileCleanUpDescribes() async throws {
        let world = try DescribeWorld()
        defer { world.remove() }
        let descriptions = world.model(waits: true)
        let model = RoomViewModel(descriptions: descriptions)
        #if ROOM_APP_STORE
        let root = RoomRootView(model: model, insights: RoomInsightsModel(), memoryActions: MemoryActionsModel(),
                                rooms: RoomRoomsModel(), navigation: RoomWindowNavigation(defaults: world.defaults))
        #else
        let root = RoomRootView(model: model, insights: RoomInsightsModel(), memoryActions: MemoryActionsModel(),
                                rooms: RoomRoomsModel(), navigation: RoomWindowNavigation(defaults: world.defaults),
                                agentWork: AgentWorkModel())
        #endif
        #expect(!root.isRoomBusyForFolderDrop)
        descriptions.update(world.items(["large"]))
        await descriptions.preparing?.value
        descriptions.describe()
        let running = descriptions.running
        #expect(descriptions.isDescribing)
        #expect(root.isRoomBusyForFolderDrop)
        descriptions.stop()
        await running?.value
        #expect(!root.isRoomBusyForFolderDrop)
    }

    @Test func oneInstalledAppInventoryServesEveryBatchAndIsReplacedOnANewScan() async throws {
        let world = try DescribeWorld()
        defer { world.remove() }
        let inventories = Mutex(0)
        let service = RoomDescriber(availability: { .unsupported }, describe: { _, _ in .unavailable },
            prepareEvidence: {
                let pass = inventories.withLock { $0 += 1; return $0 }
                return { requests in
                    Dictionary(uniqueKeysWithValues: requests.map { request in
                        (request.url, FolderSubject(name: request.url.lastPathComponent, path: "~/" + request.url.lastPathComponent,
                            place: request.place, bundleOwner: "App \(pass)"))
                    })
                }
            })
        let model = RoomDescribeModel(describer: service, defaults: world.defaults, most: 72)
        let first = world.items((0..<72).map { "example-\($0)" })
        model.update(first)
        await model.settle()
        #expect(inventories.withLock { $0 } == 1)
        #expect(first.allSatisfy { model.description(of: $0)?.owner == "App 1" })
        model.reset()
        model.update(first)
        await model.settle()
        #expect(inventories.withLock { $0 } == 2)
        #expect(first.allSatisfy { model.description(of: $0)?.owner == "App 2" })
    }

    @Test func nothingIsAskedUntilThePersonAsks() async throws {
        let world = try DescribeWorld()
        defer { world.remove() }
        let model = world.model()
        model.update(world.items(["small", "large"]))
        await model.preparing?.value

        #expect(!model.isOn && !model.isDescribing && world.calls.value.isEmpty)
        #expect(model.items.map(\.name) == ["large", "small"], "largest first")
        #expect(model.availability == .ready && model.undescribed == 2)
        let item = try #require(model.items.first)
        #expect(model.description(of: item)?.line == FolderDescription.unknownLine)
        #expect(model.description(of: item)?.fromModel == false)
    }

    @Test func askingDescribesCountsAndRemembers() async throws {
        let world = try DescribeWorld()
        defer { world.remove() }
        let model = world.model()
        model.update(world.items(["large", "small"]))
        await model.preparing?.value
        model.describe()
        await model.running?.value

        #expect(model.isOn && !model.isDescribing && model.done == 2 && model.total == 2)
        #expect(model.undescribed == 0 && model.hasModelWords)
        let item = try #require(model.items.first)
        #expect(model.description(of: item)?.line == "Possibly Maker’s cache")
        #expect(model.describedDate(of: item) != nil)
        await world.writer.flush(deadline: .seconds(5))

        let second = world.model()
        second.update(world.items(["large", "small"]))
        await second.preparing?.value
        #expect(second.undescribed == 0 && second.hasModelWords)
        #expect(world.calls.value.count == 1, "the second check asked nothing")
    }

    @Test func noPathReachesTheSavedFile() async throws {
        let world = try DescribeWorld()
        defer { world.remove() }
        let model = world.model()
        model.update(world.items(["large"]))
        await model.preparing?.value
        model.describe()
        await model.running?.value
        await world.writer.flush(deadline: .seconds(5))

        let file = world.state.appendingPathComponent("descriptions.json")
        let saved = try String(decoding: Data(contentsOf: file), as: UTF8.self)
        #expect(!saved.contains("large") && !saved.contains(world.base.lastPathComponent))

        model.setOn(false)
        for _ in 0..<200 where FileManager.default.fileExists(atPath: file.path) { try await Task.sleep(for: .milliseconds(10)) }
        #expect(!FileManager.default.fileExists(atPath: file.path), "turning it off forgets the answers")
        let item = try #require(model.items.first)
        #expect(model.description(of: item)?.fromModel == false)
    }

    @Test func onceOnTheNextCheckDescribesByItselfUnlessTheMacIsBusy() async throws {
        let world = try DescribeWorld()
        defer { world.remove() }
        world.defaults.set(true, forKey: RoomDescribeModel.settingKey)
        let busy = world.model(calm: false)
        busy.update(world.items(["large"]))
        await busy.preparing?.value
        #expect(!busy.isDescribing && world.calls.value.isEmpty && busy.undescribed == 1)

        let calm = world.model()
        calm.update(world.items(["large"]))
        await calm.preparing?.value
        await calm.running?.value
        #expect(calm.wordsByPath.values.first?.owner == "Maker")
        #expect(world.calls.value == [["large"]] && calm.undescribed == 0)
        calm.update(world.items(["large"]))
        await calm.preparing?.value
        #expect(world.calls.value.count == 1, "the same folders again change nothing")
    }

    @Test func stoppingKeepsWhatIsDoneAndAnUnavailableModelIsNeverAsked() async throws {
        let world = try DescribeWorld()
        defer { world.remove() }
        let model = world.model(waits: true)
        model.update(world.items(["large"]))
        await model.preparing?.value
        model.describe()
        #expect(model.isDescribing && model.state(of: model.items[0]) == .describing)
        let running = model.running
        model.stop()
        await running?.value
        #expect(!model.isDescribing && model.undescribed == 1 && model.note == nil)

        let off = world.model(availability: .turnedOff)
        off.update(world.items(["small"]))
        await off.preparing?.value
        off.describe()
        #expect(!off.isDescribing && off.availability == .turnedOff)
        #expect(RoomCachesLeftCopy.unavailable(.turnedOff)?.contains("Apple Intelligence") == true)
        #expect(RoomCachesLeftCopy.unavailable(.unsupported) == nil && RoomCachesLeftCopy.unavailable(.ready) == nil)
    }

    @Test func aFailedFolderIsMarkedAndOfferedAgain() async throws {
        let world = try DescribeWorld()
        defer { world.remove() }
        let model = world.model(fails: true)
        model.update(world.items(["large"]))
        await model.preparing?.value
        model.describe()
        await model.running?.value
        #expect(model.state(of: model.items[0]) == .failed && model.undescribed == 1)
        #expect(model.description(of: model.items[0])?.fromModel == false)
    }

    @Test func foldersWhoseShortPathsMatchKeepTheirOwnAnswers() async throws {
        let world = try DescribeWorld()
        defer { world.remove() }
        let model = world.model(shortPath: "…/com.example.app")
        model.update(["temporary", "cache"].map { parent in
            RoomLeftItem(url: world.base.appendingPathComponent(parent + "/com.example.app", isDirectory: true), place: .temporary,
                         name: "com.example.app", bytes: parent == "cache" ? 60_000_000 : 90_000_000, files: 4,
                         modifiedAt: Date(), reason: "No rule")
        })
        await model.preparing?.value
        model.describe()
        await model.running?.value
        #expect(model.undescribed == 0 && model.items.allSatisfy { model.description(of: $0)?.fromModel == true })
    }

    @Test func onlyLargeBlockedFoldersInPlacesRoomReadsAreLeft() {
        let now = Date()
        func entry(_ name: String, _ bytes: Int64, _ eligibility: Eligibility) -> CacheEntry {
            CacheEntry(id: UUID(), url: URL(fileURLWithPath: "/private/tmp/\(name)", isDirectory: true), name: name,
                       byteCount: bytes, modifiedAt: now, eligibility: eligibility, fileCount: 3)
        }
        func group(_ id: String, _ title: String, _ entries: [CacheEntry]) -> CacheGroup {
            CacheGroup(id: id, title: title, subtitle: "", symbol: "folder", category: "developer",
                       rootURL: URL(fileURLWithPath: "/private/tmp", isDirectory: true), consequence: "", entries: entries, issues: [])
        }
        let hidden = entry("hidden", 80_000_000, .blocked("No rule"))
        var file = entry("one-large-file", 90_000_000, .blocked("No rule"))
        file.isDirectory = false
        var single = CacheEntry(id: UUID(), url: URL(fileURLWithPath: "/private/tmp/single", isDirectory: false), name: "single",
                                byteCount: 80_000_000, modifiedAt: now, eligibility: .blocked("No rule"), fileCount: 1)
        single.isDirectory = true
        let groups = [
            group("discovered-app-caches", "Other app caches", [
                entry("big", 90_000_000, .blocked("No rule")), entry("tiny", 1_000_000, .blocked("No rule")),
                entry("recent", 90_000_000, .recent("Used")), entry("ticked", 90_000_000, .eligible), hidden, file, single]),
            group("appcache:com.example.app", "Example", [entry("com.example.app", 60_000_000, .blocked("Changed today"))]),
            group("npm", "npm", [entry("npm", 500_000_000, .blocked("Held"))]),
        ]
        let left = RoomViewModel.leftItems(in: groups, excluding: [hidden.id])
        #expect(left.map(\.name) == ["big", "single", "Example"], "a folder holding one file counts, a large file doesn't")
        #expect(left.map(\.reason) == ["No rule", "No rule", "Changed today"])
    }
}

#if !ROOM_APP_STORE
@Suite("Installed apps’ caches on Caches", .serialized) @MainActor
struct RoomCachesOfferedTests {
    @Test func theyAreListedUntickedAndMoveOnlyWhenTicked() async throws {
        let world = try DescribeWorld()
        defer { world.remove() }
        let folder = world.base.appendingPathComponent("Library/Caches/com.spotify.client", isDirectory: true)
        let file = folder.appendingPathComponent("blob")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(repeating: 7, count: 11_000_000).write(to: file)
        let date = Date(timeIntervalSinceNow: -40 * 86_400)
        for url in [file, folder] { try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path) }
        let trash = world.base.appendingPathComponent("trash", isDirectory: true)
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        let configuration = CacheConfiguration.addingSmartSources(to: .init(roots: [], homeDirectory: world.base),
            installedApps: ["Spotify"], appBundles: [InstalledApp(name: "Spotify", bundleID: "com.spotify.client")])
        let engine = CacheEngine(configuration: configuration, activityDirectory: world.base.appendingPathComponent("activity"),
            processProvider: { [] }, fixtureTrashDirectory: trash, trashProvider: { original in
                let destination = trash.appendingPathComponent(UUID().uuidString)
                try FileManager.default.moveItem(at: original, to: destination)
                return destination
            })
        let model = RoomViewModel(engine: engine, cachesCheckStore: RoomCachesCheckStore(defaults: world.defaults),
                                  descriptions: world.model())
        model.scan()
        for _ in 0..<500 where model.isScanning { try await Task.sleep(for: .milliseconds(10)) }

        let row = try #require(model.offeredRows.first)
        #expect(row.name == "Spotify" && row.note == "unchanged for 40 days")
        #expect(model.recentRows.isEmpty && model.clearableBytes == 0 && model.foundBytes == row.bytes)
        #expect(model.selection.isEmpty, "never ticked for you")
        model.selectRecommended()
        #expect(model.selection.isEmpty)

        model.toggleSelection(id: row.id)
        #expect(model.selectedBytes == row.bytes)
        #expect(model.cleanupRows.first { $0.id == row.id }?.consequence.hasPrefix(
            "An installed app’s cache. You ticked it yourself.") == true)
        await model.cleanSelected()
        #expect(!FileManager.default.fileExists(atPath: folder.path))
        #expect(model.offeredRows.isEmpty && model.foundBytes == 0)
    }
}
#endif

@MainActor
struct RoomDescribeEveryFolderTests {
    private func names(_ count: Int) -> [String] { (0..<count).map { "folder-\(String(format: "%02d", $0))" } }

    @Test func cachesSortsEveryFolderTwentyFourAtATime() async throws {
        let world = try DescribeWorld()
        defer { world.remove() }
        let model = world.model(most: 100)
        model.describe(world.items(names(60)))
        await model.settle()
        #expect(world.calls.value.map(\.count) == [24, 24, 12])
        #expect(model.done == 60 && model.total == 60 && model.undescribed == 0)
    }

    @Test func theFirstFoldersAreShownWhileTheRestAreStillLookedInto() async throws {
        let world = try DescribeWorld()
        defer { world.remove() }
        let calls = Calls()
        let describer = RoomDescriber(availability: { .ready }, describe: { _, _ in .finished }, evidence: { requests in
            calls.add(requests.map(\.url.lastPathComponent))
            if calls.value.count > 1 { try? await Task.sleep(for: .seconds(30)) }
            return Dictionary(uniqueKeysWithValues: requests.map {
                ($0.url, FolderSubject(name: $0.url.lastPathComponent, path: "~/" + $0.url.lastPathComponent, place: $0.place))
            })
        })
        let model = RoomDescribeModel(describer: describer, defaults: world.defaults, writer: world.writer, system: "test",
                                      automatic: false, most: 100)
        let items = world.items(names(30))
        model.update(items)
        var waited = 0
        while model.subject(of: model.items[0]) == nil, waited < 200 {
            try await Task.sleep(for: .milliseconds(10))
            waited += 1
        }
        #expect(model.subject(of: model.items[0]) != nil, "shown before the second lot is in")
        #expect(model.undescribed == 0, "nothing is offered until everything has been looked into")
        model.stop()
        model.reset()
    }

    @Test func otherScreensStillStopAtTwentyFour() async throws {
        let world = try DescribeWorld()
        defer { world.remove() }
        let model = world.model()
        model.describe(world.items(names(60)))
        await model.settle()
        #expect(world.calls.value.map(\.count) == [24])
    }

    @Test func aBusyModelEndsTheRunAndLeavesTheRestToAsk() async throws {
        let world = try DescribeWorld()
        defer { world.remove() }
        let model = world.model(most: 100, busyFrom: 2)
        model.describe(world.items(names(60)))
        await model.settle()
        #expect(world.calls.value.count == 2, "no third try after busy")
        #expect(model.done == 24 && model.undescribed == 36 && model.note != nil && !model.isDescribing)
    }
}

private final class Calls: Sendable {
    private let state = Mutex<[[String]]>([])
    var value: [[String]] { state.withLock { $0 } }
    func add(_ names: [String]) { state.withLock { $0.append(names) } }
}

@MainActor private struct DescribeWorld {
    let base: URL
    let state: URL
    let defaults: UserDefaults
    let writer: RoomStateWriter
    let calls = Calls()

    init() throws {
        base = URL(fileURLWithPath: "/private/tmp/RoomDescribe-\(UUID().uuidString)", isDirectory: true)
        state = base.appendingPathComponent("State", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defaults = try #require(UserDefaults(suiteName: roomTestSuite(base.lastPathComponent)))
        writer = RoomStateWriter(store: RoomStateStore(directory: state), debounce: .milliseconds(1))
    }

    func items(_ names: [String]) -> [RoomLeftItem] {
        names.map { name in
            RoomLeftItem(url: base.appendingPathComponent(name, isDirectory: true), place: .appCaches, name: name,
                         bytes: name == "large" ? 200_000_000 : 60_000_000, files: 4,
                         modifiedAt: Date(timeIntervalSinceNow: -86_400), reason: "No rule")
        }
    }

    func model(availability: FolderModelAvailability = .ready, calm: Bool = true, waits: Bool = false,
               fails: Bool = false, shortPath: String? = nil, most: Int? = nil, busyFrom: Int? = nil) -> RoomDescribeModel {
        let calls = calls
        let describer = RoomDescriber(
            availability: { availability },
            describe: { subjects, progress in
                calls.add(subjects.map(\.name))
                if waits {
                    try? await Task.sleep(for: .seconds(30))
                    return .cancelled
                }
                if let busyFrom, calls.value.count >= busyFrom { return .busy }
                for subject in subjects {
                    await progress(subject, fails ? .failed : .described(FolderDescription(
                        owner: "Maker", kind: .cache, certainty: .possibly, fromModel: true)))
                }
                return .finished
            },
            evidence: { requests in
                Dictionary(uniqueKeysWithValues: requests.map { request in
                    (request.url, FolderSubject(name: request.url.lastPathComponent,
                        path: shortPath ?? "~/" + request.url.lastPathComponent, place: request.place, bytes: request.bytes,
                        files: request.files))
                })
            })
        return RoomDescribeModel(describer: describer, defaults: defaults, writer: writer, system: "test", calm: { calm },
                                 most: most ?? FolderEvidence.maximumSubjects)
    }

    func remove() {
        UserDefaults(suiteName: roomTestSuite(base.lastPathComponent))?.removePersistentDomain(forName: roomTestSuite(base.lastPathComponent))
        try? FileManager.default.removeItem(at: base)
    }
}
