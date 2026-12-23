import Foundation
import Synchronization
import Testing
@testable import RoomCore

/// Gradle keeps one cache folder per version. A build holds the folder of its own version and no other.
@Suite("Caches kept per tool version", .serialized)
struct CacheToolVersionTests {
    @Test func aBuildHoldsOnlyItsOwnVersion() async throws {
        let fixture = try GradleFixture()
        defer { fixture.remove() }
        for name in ["9.6.0", "9.6.1", "8.14.3", "modules-2", "build-cache-1"] { try fixture.write("\(name)/data", name) }
        let engine = fixture.engine(running: ["/usr/bin/java"], open: [fixture.daemon("9.6.1")])
        let entries = Dictionary(uniqueKeysWithValues: (await engine.scan().groups.first?.entries ?? []).map { ($0.name, $0) })
        #expect(entries["9.6.1"]?.eligibility.isInUse == true)
        #expect(entries["9.6.1"]?.eligibility.reason?.hasPrefix("Gradle 9.6.1 is running. ") == true)
        #expect(entries["9.6.0"]?.eligibility.isRecent == true, "written a moment ago, so never ticked for the person")
        #expect(entries["8.14.3"]?.eligibility.isRecent == true)
        #expect(entries["modules-2"]?.eligibility.isInUse == true, "every version shares it, so any Java holds it")
        #expect(entries["build-cache-1"]?.eligibility.isInUse == true)

        let ids = Set(entries.values.map(\.id))
        #expect(await engine.heldSpacePlanEntries(ids).isEmpty, "only what can be ticked is ever asked about")
        let receipt = await engine.clean(entryIDs: ids, includingRecent: ids)
        #expect(receipt.trashedCount == 2, "\(receipt.issues)")
        #expect(fixture.names == ["9.6.1", "build-cache-1", "modules-2"])
    }

    @Test func anUntouchedOldVersionIsTickedWhileAnotherBuilds() async throws {
        let fixture = try GradleFixture()
        defer { fixture.remove() }
        try fixture.write("9.3.1/data", "old", age: 30)
        try fixture.write("9.6.1/data", "old too", age: 30)
        let report = await fixture.engine(running: ["java"], open: [fixture.daemon("9.6.1")]).scan()
        #expect(report.eligibleEntries.map(\.name) == ["9.3.1"])
    }

    @Test func aVersionThatStartsAfterTheScanStays() async throws {
        let fixture = try GradleFixture()
        defer { fixture.remove() }
        try fixture.write("9.6.0/data", "cached", age: 30)
        let world = GradleWorld()
        let engine = fixture.engine(world)
        let entry = try #require(await engine.scan().eligibleEntries.first)
        world.open = [fixture.daemon("9.6.0")]
        #expect(await engine.heldSpacePlanEntries([entry.id]) == [entry.id])
        let receipt = await engine.clean(entryIDs: [entry.id])
        #expect(receipt.items.first?.failure == .inUse)
        #expect(fixture.names == ["9.6.0"])
    }

    @Test func anOpenEditorHoldsEveryVersion() async throws {
        for app in ["/Applications/Android Studio.app/Contents/MacOS/studio", "/Applications/IntelliJ IDEA CE.app/Contents/MacOS/idea"] {
            let fixture = try GradleFixture()
            defer { fixture.remove() }
            for name in ["9.6.0", "modules-2"] { try fixture.write("\(name)/data", name, age: 30) }
            let entries = await fixture.engine(running: [app]).scan().groups.first?.entries ?? []
            #expect(entries.count == 2 && entries.allSatisfy(\.eligibility.isInUse), "\(app)")
        }
    }

    /// Android Studio brings its own Java, and builds in Terminal often use it while the app is closed.
    @Test func aBuildOnAnEditorsJavaIsNotTheEditor() async throws {
        let fixture = try GradleFixture()
        defer { fixture.remove() }
        for name in ["9.6.0", "9.6.1", "modules-2"] { try fixture.write("\(name)/data", name, age: 30) }
        let engine = fixture.engine(running: ["/Applications/Android Studio.app/Contents/jbr/Contents/Home/bin/java"],
                                    open: [fixture.daemon("9.6.1")])
        #expect(await engine.scan().eligibleEntries.map(\.name) == ["9.6.0"])
    }

    @Test func oldPartsOfAVersionInUseStayWhileOtherVersionsAreSplit() async throws {
        let fixture = try GradleFixture()
        defer { fixture.remove() }
        for name in ["9.6.0", "9.6.1"] {
            try fixture.write("\(name)/transforms/old/data", name, age: 30)
            try fixture.write("\(name)/transforms/new/data", name)
        }
        let world = GradleWorld()
        world.running = ["/usr/bin/java"]
        world.open = [fixture.daemon("9.6.1")]
        let engine = fixture.engine(world, depth: 3)
        let report = await engine.scan()
        #expect(report.eligibleEntries.map(\.name) == ["9.6.0/transforms/old"])
        #expect(report.groups.first?.entries.first { $0.name == "9.6.1" }?.eligibility.isInUse == true)

        let ids = Set(report.eligibleEntries.map(\.id))
        world.open.append(fixture.daemon("9.6.0"))
        #expect(await engine.heldSpacePlanEntries(ids) == ids, "a part belongs to the version it is in")
        #expect(await engine.clean(entryIDs: ids).trashedCount == 0)
    }

    @Test func aToolRunningFromInsideAVersionHoldsThatVersion() async throws {
        let fixture = try GradleFixture()
        defer { fixture.remove() }
        for name in ["9.6.0", "9.6.1"] { try fixture.write("\(name)/transforms/aapt2", name, age: 30) }
        let tool = fixture.cache.appendingPathComponent("9.6.1/transforms/aapt2").path
        let report = await fixture.engine(running: [tool]).scan()
        #expect(report.eligibleEntries.map(\.name) == ["9.6.0"])
    }

    @Test func nothingMovesWhenOpenFilesCannotBeChecked() async throws {
        let fixture = try GradleFixture()
        defer { fixture.remove() }
        try fixture.write("9.6.0/data", "cached", age: 30)
        let world = GradleWorld()
        world.fails = true
        let engine = fixture.engine(world)
        let refused = try #require(await engine.scan().groups.first?.entries.first)
        #expect(refused.eligibility.isInUse && !refused.eligibility.isSelectable)

        world.fails = false
        let entry = try #require(await engine.scan().eligibleEntries.first)
        world.fails = true
        #expect(await engine.heldSpacePlanEntries([entry.id]) == [entry.id])
        #expect(await engine.clean(entryIDs: [entry.id]).trashedCount == 0)
        #expect(fixture.names == ["9.6.0"])
    }

    @Test func versionsAreReadFromFolderNames() {
        let versions = ["9.6.1", "8.14", "9.0-rc-1", "9.0-milestone-10", "9.8.0-20261201010203+0000"]
        for name in versions { #expect(CacheToolVersions.gradle.version(ofFolder: name) == name) }
        for name in ["modules-2", "jars-9", "build-cache-1", "journal-1", "transforms-4", "9", "9.", ".9.6", "9.6.1.2", "9.6.1 copy", "9.6.x", "CACHEDIR.TAG"] {
            #expect(CacheToolVersions.gradle.version(ofFolder: name) == nil, "\(name)")
        }
    }

    @Test func aProcessTellsItsVersionByTheFilesItHoldsOpen() {
        let cache = URL(fileURLWithPath: "/Users/sample/.gradle/caches")
        func held(_ files: [String]) -> CacheToolVersions.Use { CacheToolVersions.gradle.use(cache: cache, openFiles: [files]) }
        // The daemon's own jars, wherever Gradle was installed.
        #expect(held(["/opt/homebrew/Cellar/gradle/9.6.1/libexec/lib/gradle-daemon-main-9.6.1.jar"]) == .versions(["9.6.1"]))
        #expect(held(["/x/gradle-base-services-9.0-rc-1.jar"]) == .versions(["9.0-rc-1"]))
        // A worker or another tool reading out of the cache.
        #expect(held(["/Users/sample/.gradle/caches/9.7.1/transforms/ab/classes.jar"]) == .versions(["9.7.1"]))
        #expect(held(["/Users/sample/.gradle/caches/modules-2/files-2.1/a.jar", "/Users/sample/Games/world.dat"]) == .versions([]))
        #expect(held(["/Users/sample/project/gradle-plugin-1.2.jar.txt", "/Users/sample/.gradle/caches-old/9.7.1/a"]) == .versions([]))
        // Android's build plugin, not Gradle.
        #expect(held(["/Users/sample/.gradle/caches/modules-2/files-2.1/gradle-8.11.1.jar", "/x/gradle-api-8.11.1.jar"]) == .versions([]))
        // The wrapper is about to start a version it hasn't opened yet.
        #expect(held(["/Users/sample/project/gradle/wrapper/gradle-wrapper.jar"]) == .everyVersion)
        #expect(held(["/Users/sample/project/gradle/wrapper/gradle-wrapper.jar", "/x/gradle-cli-main-9.6.1.jar"]) == .versions(["9.6.1"]))
        #expect(CacheToolVersions.gradle.use(cache: cache, openFiles: [["/x/gradle-core-9.6.0.jar"], ["/x/gradle-core-9.7.1.jar"]])
            == .versions(["9.6.0", "9.7.1"]))
    }

    #if !ROOM_APP_STORE
    @Test func filesOpenInARealProcessAreFound() throws {
        let fixture = try GradleFixture()
        defer { fixture.remove() }
        let file = try fixture.write("9.6.1/fileHashes.lock", "lock")
        let me = try #require(OpenFilesByProcess.name(of: getpid()))
        let before = try OpenFilesByProcess.paths(ofProcessesNamed: [me])
        #expect(!before.joined().contains { $0.hasSuffix(file.lastPathComponent) && $0.contains(fixture.base.lastPathComponent) })
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        let after = try OpenFilesByProcess.paths(ofProcessesNamed: [me])
        #expect(after.joined().contains(file.path))
        #expect(try OpenFilesByProcess.paths(ofProcessesNamed: ["no-such-process"]).isEmpty)
    }
    #endif

    @Test func theCatalogueKeepsGradleByVersion() {
        let root = CacheConfiguration.standard(home: URL(fileURLWithPath: "/Users/sample")).roots.first { $0.id == "gradle" }
        #expect(root?.toolVersions == .gradle)
        #expect(root?.guardedProcesses.contains("idea") == true)
    }
}

private final class GradleWorld: Sendable {
    private struct State { var running: [String] = []; var open: [[String]] = []; var fails = false }
    private let state = Mutex(State())
    var running: [String] { get { state.withLock { $0.running } } set { state.withLock { $0.running = newValue } } }
    var open: [[String]] { get { state.withLock { $0.open } } set { state.withLock { $0.open = newValue } } }
    var fails: Bool { get { state.withLock { $0.fails } } set { state.withLock { $0.fails = newValue } } }
}

private struct GradleFixture {
    let base: URL
    var cache: URL { base.appendingPathComponent("cache", isDirectory: true) }
    var names: [String] { ((try? FileManager.default.contentsOfDirectory(atPath: cache.path)) ?? []).sorted() }

    init() throws {
        base = URL(fileURLWithPath: "/private/tmp", isDirectory: true)
            .appendingPathComponent("RoomGradle-\(UUID().uuidString)", isDirectory: true)
        for name in ["cache", "fixture-trash"] {
            try FileManager.default.createDirectory(at: base.appendingPathComponent(name), withIntermediateDirectories: true)
        }
    }

    /// `age` in days sets the change date of the file and every folder above it, up to the cache.
    @discardableResult
    func write(_ relative: String, _ content: String, age: Double = 0) throws -> URL {
        let file = cache.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(content.utf8).write(to: file)
        var url = file
        while age > 0, url.path != cache.path {
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -age * 86_400)], ofItemAtPath: url.path)
            url.deleteLastPathComponent()
        }
        return file
    }

    func daemon(_ version: String) -> [String] { ["/Users/sample/.gradle/wrapper/dists/gradle-\(version)-bin/ab/gradle-\(version)/lib/gradle-daemon-main-\(version).jar"] }

    func engine(running: [String], open: [[String]] = []) -> CacheEngine {
        let world = GradleWorld()
        world.running = running
        world.open = open
        return engine(world)
    }

    func engine(_ world: GradleWorld, depth: Int = 1) -> CacheEngine {
        let trash = base.appendingPathComponent("fixture-trash", isDirectory: true)
        let root = CacheRoot(id: "gradle", title: "Gradle", subtitle: "", symbol: "shippingbox", category: "developer",
            url: cache, consequence: "Test only", minimumAge: 7 * 86_400, guardedProcesses: ["gradle", "java", "studio", "idea"],
            candidateDepth: depth, toolVersions: .gradle)
        return CacheEngine(configuration: CacheConfiguration(roots: [root], homeDirectory: base),
            activityDirectory: base.appendingPathComponent("activity", isDirectory: true),
            processProvider: { world.running },
            openFilesProvider: { _ in
                if world.fails { throw CocoaError(.fileReadNoPermission) }
                return world.open
            },
            fixtureTrashDirectory: trash,
            trashProvider: { original in
                let destination = trash.appendingPathComponent(UUID().uuidString)
                try FileManager.default.moveItem(at: original, to: destination)
                return destination
            })
    }

    func remove() { try? FileManager.default.removeItem(at: base) }
}
