import Darwin
import Foundation
import Synchronization
import Testing
@testable import RoomCore

@Suite("Filesystem safety", .serialized)
struct CacheEngineTests {
    @Test func cleanReportsEachItemAfterItsReceiptIsSaved() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        _ = try fixture.write("cache/first", "cached")
        _ = try fixture.write("cache/second", "cached")
        let engine = fixture.engine(root: fixture.root())
        let report = await engine.scan()
        let ids = Set(report.eligibleEntries.map(\.id))
        try #require(ids.count == 2)
        let seen = Mutex<Set<UUID>>([])
        let receipt = await engine.clean(entryIDs: ids) { id, status in
            // Read durable bytes directly. Engine history repairs interrupted pending items,
            // so it is deliberately not used to inspect an active cleanup.
            let files = (try? FileManager.default.contentsOfDirectory(at: fixture.base.appendingPathComponent("activity"),
                includingPropertiesForKeys: nil)) ?? []
            let saved = files.compactMap { try? JSONDecoder().decode(ActivityReceipt.self, from: Data(contentsOf: $0)) }
                .flatMap(\.items).first { $0.id == id }
            #expect(saved?.status == status && status == .trashed)
            let firstUpdate = seen.withLock { $0.insert(id).inserted }
            #expect(firstUpdate)
        }
        #expect(receipt.trashedCount == 2 && seen.withLock { $0 } == ids)
    }

    @Test("History on another engine never overwrites an in-progress receipt")
    func historyKeepsInProgressReceiptOnOtherEngine() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        _ = try fixture.write("cache/first", "cached")
        _ = try fixture.write("cache/second", "cached")
        let cleaner = fixture.engine(root: fixture.root())
        let reader = fixture.engine(root: fixture.root())
        let ids = Set(await cleaner.scan().eligibleEntries.map(\.id))
        try #require(ids.count == 2)
        let midRun = Mutex<[ActivityReceipt]>([])
        let receipt = await cleaner.clean(entryIDs: ids) { _, _ in
            let seen = await reader.history()
            midRun.withLock { $0 = seen }
        }
        #expect(midRun.withLock { $0.flatMap(\.items).allSatisfy { $0.failure != .other } })
        let after = await reader.history().first { $0.id == receipt.id }
        #expect(after?.trashedCount == 2)
        #expect(after?.canRestore == true)
    }

    @Test("A receipt written by a newer Room with unknown failure values still decodes")
    func unknownFailureValuesDecodeAsOther() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        _ = try fixture.write("cache/archive", "previous")
        let engine = fixture.engine()
        let scan = await engine.scan()
        let receipt = await engine.clean(entryIDs: Set(scan.eligibleEntries.map(\.id)))
        try fixture.tamper(receipt.id) { items in items[0]["failure"] = "someFutureCase" }
        let history = await fixture.engine().history()
        #expect(history.first { $0.id == receipt.id }?.items.first?.failure == .other)
        #expect(try JSONDecoder().decode(RoomRestoreSkip.self, from: Data("\"future\"".utf8)) == .other)
        #expect(try JSONDecoder().decode(RoomMoveFailure.self, from: Data("\"inUse\"".utf8)) == .inUse)
    }

    @Test("The production catalogue contains only explicit cache locations")
    func explicitCatalogue() {
        let configuration = CacheConfiguration.standard
        let paths = configuration.roots.map(\.url.path)
        let home = configuration.homeDirectory.path
        #expect(!paths.contains(home + "/Library/Caches"))
        #expect(!paths.contains(home + "/.codex"))
        #expect(!paths.contains(home + "/.claude"))
        #expect(!paths.contains(home + "/.codex/tmp"))
        #expect(!paths.contains(home + "/.claude/cache"))
        #expect(paths.contains(home + "/.claude/cache/changelog.md"))
        #expect(configuration.roots.allSatisfy { $0.minimumAge >= 7 * 86_400 })
        #expect(configuration.roots.filter { $0.id == "codex-logs" || $0.id == "claude-debug" }
            .allSatisfy { $0.minimumAge == 30 * 86_400 })
        #expect(Set(configuration.roots.map(\.id)).count == configuration.roots.count)
        #expect(!configuration.protectedLocations.isEmpty)
    }

    @Test("Physical paths and directory URLs without trailing slashes stay valid")
    func physicalPathNormalization() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let file = try fixture.write("cache/archive", "cache")
        let root = CacheRoot(id: "no-slash", title: "Cache", subtitle: "", symbol: "archivebox", category: "developer",
            url: URL(fileURLWithPath: fixture.cache.path, isDirectory: false), consequence: "Rebuilds", minimumAge: 0)
        #expect(root.url.path == fixture.cache.path)
        let engine = fixture.engine(root: root)
        let report = await engine.scan()
        #expect(report.eligibleEntries.count == 1, "\(report.issues)")
        let receipt = await engine.clean(entryIDs: Set(report.eligibleEntries.map(\.id)))
        #expect(receipt.trashedCount == 1, "\(receipt.issues)")
        #expect(await engine.restore(receiptID: receipt.id).restoredCount == 1)
        #expect(FileManager.default.fileExists(atPath: file.path))
    }

    @Test("Only allowlisted children are offered and protected data cannot be selected")
    func allowlistAndProtectedData() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let cache = try fixture.write("cache/archive", "rebuildable")
        let protected = try fixture.write("protected/conversation.jsonl", "important user work")
        let configuration = CacheConfiguration(roots: [fixture.root()], protectedLocations: [
            ProtectedLocation(id: "protected", title: "Conversations", url: protected.deletingLastPathComponent(), reason: "User work")
        ], homeDirectory: fixture.base)
        let engine = fixture.engine(configuration: configuration)
        let report = await engine.scan()
        #expect(report.issues.isEmpty, "\(report.issues)")
        #expect(report.groups.count == 1)
        #expect(report.eligibleEntries.map(\.url) == [cache])
        #expect(report.protectedData.first?.byteCount ?? 0 > 0)
        let forged = await engine.clean(entryIDs: [UUID()])
        #expect(forged.items.isEmpty)
        #expect(!forged.issues.isEmpty)
        #expect(FileManager.default.fileExists(atPath: protected.path))
    }

    @Test("Protected size budgets return lower bounds without limiting cache verification")
    func boundedProtectedMeasurement() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        for name in ["a", "b", "c"] {
            _ = try fixture.write("cache/complete/\(name)", String(repeating: "cache", count: 4096))
            _ = try fixture.write("protected/\(name)", String(repeating: "protected", count: 1024))
        }
        let protected = fixture.base.appendingPathComponent("protected", isDirectory: true)
        let configuration = CacheConfiguration(roots: [fixture.root(processes: ["room-phase-ordering-fixture"])], protectedLocations: [
            ProtectedLocation(id: "protected", title: "Protected work", url: protected, reason: "User work stays in place.")
        ], homeDirectory: fixture.base)
        let complete = await fixture.engine(configuration: configuration, protectedTimeLimit: 60).scan()
        let fullProtected = try #require(complete.protectedData.first)
        #expect(!fullProtected.isPartial)
        let marker = ScanMarker()
        let engine = fixture.engine(configuration: configuration, protectedNodeLimit: 2, protectedTimeLimit: 60,
            processes: {
                Thread.sleep(forTimeInterval: 0.01)
                marker.mark()
                return []
            })
        let limited = await engine.scan()
        let partial = try #require(limited.protectedData.first)
        #expect(partial.isPartial)
        #expect(limited.isPartial)
        #expect(limited.issues.isEmpty)
        #expect(partial.byteCount > 0)
        #expect(partial.byteCount < fullProtected.byteCount)
        #expect(partial.reason.contains("lower bound"))
        #expect(limited.eligibleEntries.count == 1)
        #expect(limited.eligibleEntries.first?.fileCount == 3)
        #expect(limited.eligibleBytes == complete.eligibleBytes)
        let afterProcessCheck = try #require(marker.date)
        #expect(limited.scannedAt >= afterProcessCheck)
        let receipt = await engine.clean(entryIDs: Set(limited.eligibleEntries.map(\.id)))
        #expect(receipt.trashedCount == 1)
        #expect(await engine.restore(receiptID: receipt.id).restoredCount == 1)
        #expect(FileManager.default.fileExists(atPath: protected.appendingPathComponent("c").path))
    }

    @Test("Symlink entries and symlink descendants are never followed or cleaned")
    func symbolicLinks() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let outside = try fixture.write("outside/important", "outside")
        let safeFolder = try fixture.directory("cache/with-link")
        try FileManager.default.createSymbolicLink(at: safeFolder.appendingPathComponent("linked"), withDestinationURL: outside)
        try FileManager.default.createSymbolicLink(at: fixture.cache.appendingPathComponent("direct-link"), withDestinationURL: outside)
        let report = await fixture.engine().scan()
        #expect(report.groups.first?.entries.count == 2)
        #expect(report.eligibleEntries.isEmpty)
        #expect(report.groups.first?.totalBytes == 0)
        #expect(report.groups.first?.entries.allSatisfy { $0.eligibility.reason?.contains("symbolic") == true } == true)
        #expect(try String(contentsOf: outside, encoding: .utf8) == "outside")
    }

    @Test("A symlink cache root is never enumerated")
    func symbolicLinkRoot() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let outside = try fixture.write("outside/important", "outside")
        try FileManager.default.moveItem(at: fixture.cache, to: fixture.base.appendingPathComponent("previous-cache", isDirectory: true))
        try FileManager.default.createSymbolicLink(at: fixture.cache, withDestinationURL: outside.deletingLastPathComponent())
        let report = await fixture.engine().scan()
        #expect(report.groups.first?.entries.isEmpty == true)
        #expect(report.issues.first?.message.contains("symbolic link") == true)
        #expect(try String(contentsOf: outside, encoding: .utf8) == "outside")
    }

    @Test("Shared hard links are kept out of reclaimable space")
    func sharedHardLinks() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let original = try fixture.write("outside-shared", "shared storage")
        try FileManager.default.linkItem(at: original, to: fixture.cache.appendingPathComponent("cached-link"))
        let report = await fixture.engine().scan()
        #expect(report.groups.first?.entries.count == 1)
        #expect(report.eligibleBytes == 0)
        #expect(report.groups.first?.entries.first?.eligibility.reason?.contains("hard links") == true)
        #expect(try String(contentsOf: original, encoding: .utf8) == "shared storage")
    }

    @Test("Unreadable descendants produce a partial report and block the whole item")
    func unreadableDirectory() async throws {
        let fixture = try Fixture()
        let directory = try fixture.directory("cache/locked")
        _ = try fixture.write("cache/locked/file", "cache")
        defer {
            _ = chmod(directory.path, 0o700)
            fixture.remove()
        }
        #expect(chmod(directory.path, 0) == 0)
        let report = await fixture.engine().scan()
        #expect(report.groups.first?.entries.count == 1)
        #expect(report.eligibleEntries.isEmpty)
        #expect(report.isPartial)
        #expect(report.issues.contains { $0.url.path == directory.path })
    }

    @Test("A fresh descendant keeps its entire cache entry in place")
    func modificationAgeAppliesToDescendants() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let directory = try fixture.directory("cache/build")
        _ = try fixture.write("cache/build/new", "fresh")
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -60 * 86_400)], ofItemAtPath: directory.path)
        let report = await fixture.engine(root: fixture.root(age: 7 * 86_400)).scan()
        #expect(report.eligibleEntries.isEmpty)
        #expect(report.groups.first?.entries.first?.eligibility.reason?.contains("7 days") == true)
    }

    @Test("An active runtime and a failed runtime check both fail closed")
    func runtimeGuards() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        _ = try fixture.write("cache/archive", "cache")
        let root = fixture.root(processes: ["claude"])
        let active = fixture.engine(root: root, processes: { ["/Applications/Claude.app/Contents/MacOS/Claude"] })
        let activeReport = await active.scan()
        #expect(activeReport.groups.first?.entries.count == 1)
        #expect(activeReport.eligibleEntries.isEmpty)
        let unavailable = fixture.engine(root: root, processes: { throw FixtureError.expected })
        let report = await unavailable.scan()
        #expect(report.eligibleEntries.isEmpty)
        #expect(report.isPartial)
    }

    @Test("Each review uses a fresh process list, even with many children of one cache")
    func aHelperCanHoldEveryChildAfterTheScan() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        for i in 0..<12 { _ = try fixture.write("cache/item-\(i)", "cache") }
        let runtime = RuntimeState()
        runtime.names = ["/Applications/Canvas Backup.app/Contents/MacOS/Paint", "io.engine.render.backup"]
        let root = fixture.root(processes: ["Canvas", "io.engine.render"])
        let engine = fixture.engine(root: root, processes: { runtime.names })
        let ids = Set(await engine.scan().eligibleEntries.map(\.id))
        #expect(ids.count == 12)
        #expect(await engine.heldSpacePlanEntries(ids).isEmpty)
        for name in ["IO.Engine.Render", "/Applications/CANVAS.app/Contents/XPCServices/Paint.xpc/Contents/MacOS/Engine"] {
            runtime.names = [name]
            #expect(await engine.heldSpacePlanEntries(ids) == ids)
        }
        runtime.names = []
        #expect(await engine.heldSpacePlanEntries(ids).isEmpty)
        runtime.names = ["io.engine.render"]
        let receipt = await engine.clean(entryIDs: ids)
        #expect(receipt.trashedCount == 0)
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.cache.path).count == 12)
    }

    @Test("A runtime that starts after review prevents the Trash move")
    func runtimeStartsAfterScan() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let file = try fixture.write("cache/archive", "cache")
        let runtime = RuntimeState()
        let engine = fixture.engine(root: fixture.root(processes: ["codex"]), processes: { runtime.names })
        let report = await engine.scan()
        #expect(report.eligibleEntries.count == 1)
        runtime.names = ["/Applications/Codex.app/Contents/MacOS/Codex"]
        let receipt = await engine.clean(entryIDs: Set(report.eligibleEntries.map(\.id)))
        #expect(receipt.trashedCount == 0)
        #expect(!receipt.issues.isEmpty)
        #expect(FileManager.default.fileExists(atPath: file.path))
    }

    @Test("An unknown native executable inside a cache prevents scan eligibility")
    func containedNativeExecutableAtScan() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let executable = try fixture.write("cache/package/bin/native-mcp", "native tool fixture")
        let archive = try fixture.write("cache/archive", "cache")
        let engine = fixture.engine(root: fixture.root(processes: ["node"]), processes: { [executable.path] })
        let report = await engine.scan()
        #expect(report.groups.first?.entries.count == 2)
        #expect(report.eligibleEntries.isEmpty)
        #expect(report.groups.first?.entries.allSatisfy { $0.eligibility.reason?.contains("A cached tool") == true } == true)
        #expect(FileManager.default.fileExists(atPath: archive.path))
    }

    @Test("A native executable that starts inside a cache after scanning prevents every move")
    func containedNativeExecutableStartsAfterScan() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let executable = try fixture.write("cache/package/bin/native-mcp", "native tool fixture")
        let archive = try fixture.write("cache/archive", "cache")
        let runtime = RuntimeState()
        let engine = fixture.engine(root: fixture.root(processes: ["node"]), processes: { runtime.names })
        let report = await engine.scan()
        #expect(report.eligibleEntries.count == 2)
        runtime.names = [executable.path]
        let receipt = await engine.clean(entryIDs: Set(report.eligibleEntries.map(\.id)))
        #expect(receipt.trashedCount == 0)
        #expect(receipt.items.count == 2)
        #expect(receipt.items.allSatisfy { $0.status == .failed })
        #expect(receipt.issues.allSatisfy { $0.message.contains("A cached tool") })
        #expect(FileManager.default.fileExists(atPath: executable.path))
        #expect(FileManager.default.fileExists(atPath: archive.path))
    }

    @Test("A cache prefix in a different folder name does not falsely block cleanup")
    func containedExecutableRequiresPathComponentBoundary() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let archive = try fixture.write("cache/archive", "cache")
        let outside = try fixture.write("cache-other/native-mcp", "outside tool fixture")
        let engine = fixture.engine(root: fixture.root(processes: ["node"]), processes: { [outside.path] })
        let report = await engine.scan()
        #expect(report.eligibleEntries.count == 1)
        #expect(report.eligibleEntries.first?.url == archive)
        let receipt = await engine.clean(entryIDs: Set(report.eligibleEntries.map(\.id)))
        #expect(receipt.trashedCount == 1)
        #expect(FileManager.default.fileExists(atPath: outside.path))
        #expect(await engine.restore(receiptID: receipt.id).restoredCount == 1)
    }

    @Test("Versioned executables and desktop helper names are guarded",
        arguments: ["/usr/bin/python3", "/opt/bin/python3.14", "/opt/bin/pip3", "Codex (Service)",
                    "/Applications/ChatGPT.app/Contents/MacOS/ChatGPT"])
    func runtimeExecutableVariants(name: String) async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        _ = try fixture.write("cache/archive", "cache")
        let engine = fixture.engine(root: fixture.root(processes: ["python", "pip", "codex", "chatgpt"]), processes: { [name] })
        let report = await engine.scan()
        #expect(report.groups.first?.entries.count == 1)
        #expect(report.eligibleEntries.isEmpty)
    }

    @Test("Content modified after scanning stays in place even when the age gate is disabled")
    func staleItem() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let file = try fixture.write("cache/archive", "old")
        let engine = fixture.engine()
        let report = await engine.scan()
        try Data("newer contents".utf8).write(to: file)
        let receipt = await engine.clean(entryIDs: Set(report.eligibleEntries.map(\.id)))
        #expect(receipt.trashedCount == 0)
        #expect(try String(contentsOf: file, encoding: .utf8) == "newer contents")
    }

    @Test("A newly added descendant invalidates the reviewed tree")
    func newDescendantAfterScan() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        _ = try fixture.write("cache/build/a", "old")
        let engine = fixture.engine()
        let report = await engine.scan()
        let newFile = try fixture.write("cache/build/nested/new", "new")
        let receipt = await engine.clean(entryIDs: Set(report.eligibleEntries.map(\.id)))
        #expect(receipt.trashedCount == 0)
        #expect(FileManager.default.fileExists(atPath: newFile.path))
    }

    @Test("Replacing a cache root with a symlink cannot redirect cleanup")
    func replacedRootSymlink() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        _ = try fixture.write("cache/archive", "reviewed")
        let outside = try fixture.write("outside/archive", "precious")
        let engine = fixture.engine()
        let report = await engine.scan()
        try FileManager.default.moveItem(at: fixture.cache, to: fixture.base.appendingPathComponent("original-cache"))
        try FileManager.default.createSymbolicLink(at: fixture.cache, withDestinationURL: outside.deletingLastPathComponent())
        let receipt = await engine.clean(entryIDs: Set(report.eligibleEntries.map(\.id)))
        #expect(receipt.trashedCount == 0)
        #expect(try String(contentsOf: outside, encoding: .utf8) == "precious")
    }

    @Test("Replacing a reviewed item with a symlink cannot redirect cleanup")
    func replacedItemSymlink() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let file = try fixture.write("cache/archive", "reviewed")
        let outside = try fixture.write("outside/archive", "precious")
        let engine = fixture.engine()
        let report = await engine.scan()
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: outside)
        let receipt = await engine.clean(entryIDs: Set(report.eligibleEntries.map(\.id)))
        #expect(receipt.trashedCount == 0)
        #expect(try String(contentsOf: outside, encoding: .utf8) == "precious")
    }

    @Test func restoringOneItemPreservesTheRestAcrossWindowsAndRelaunches() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let first = try fixture.write("cache/first", "first")
        let second = try fixture.write("cache/second", "second")
        _ = try fixture.write("cache/third", "third")
        let window = fixture.engine()
        let scan = await window.scan()
        let receipt = await window.clean(entryIDs: Set(scan.eligibleEntries.map(\.id)))
        try #require(receipt.trashedCount == 3)
        let a = try #require(receipt.items.first { $0.originalURL.path == first.path })
        let b = try #require(receipt.items.first { $0.originalURL.path == second.path })
        let restored = await fixture.engine().restore(receiptID: receipt.id, scope: .only([a]))
        #expect(restored.restoredCount == 1 && restored.skips.isEmpty)
        #expect(try String(contentsOf: first, encoding: .utf8) == "first")
        #expect(!FileManager.default.fileExists(atPath: second.path))
        #expect(restored.receipt.items.first { $0.id == b.id } == b)
        let later = await window.restore(receiptID: receipt.id, scope: .only([b]))
        #expect(later.restoredCount == 1 && later.receipt.trashedCount == 1)
        #expect(try String(contentsOf: second, encoding: .utf8) == "second")
        let relaunched = fixture.engine()
        let saved = try #require(await relaunched.history().first)
        #expect(saved.items.filter { $0.status == .restored }.count == 2)
        let repeatAttempt = await relaunched.restore(receiptID: receipt.id, scope: .only([a]))
        #expect(repeatAttempt.restoredCount == 0 && !repeatAttempt.issues.isEmpty)
        #expect(repeatAttempt.receipt.trashedCount == 1)
        let rest = await relaunched.restore(receiptID: receipt.id)
        #expect(rest.restoredCount == 1 && !rest.receipt.canRestore)
    }

    @Test func invalidOrAmbiguousSelectionsNeverBroadenOrChangeTheReceipt() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        _ = try fixture.write("cache/first", "first")
        _ = try fixture.write("cache/second", "second")
        let engine = fixture.engine()
        let scan = await engine.scan()
        let receipt = await engine.clean(entryIDs: Set(scan.eligibleEntries.map(\.id)))
        try #require(receipt.trashedCount == 2)
        let item = receipt.items[0]
        var substituted = item
        substituted.trashURL = receipt.items[1].trashURL
        for selection in [[], [item, item], [substituted], [receipt.items[1], substituted]] {
            let report = await engine.restore(receiptID: receipt.id, scope: .only(selection))
            #expect(report.restoredCount == 0 && !report.issues.isEmpty)
            #expect(report.receipt.items == receipt.items)
            await #expect(throws: (any Error).self) {
                try await engine.restoreAuthorizationLocations(receiptID: receipt.id, scope: .only(selection))
            }
        }
        try fixture.tamper(receipt.id) { items in items.append(items[0]) }
        let replayed = await engine.restore(receiptID: receipt.id, scope: .only([item]))
        #expect(replayed.restoredCount == 0)
        #expect(!FileManager.default.fileExists(atPath: item.originalURL.path))
    }

    @Test func failedFinalWriteSurvivesSwitchingFromScanToRecoveryEngine() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        _ = try fixture.write("cache/first", "cached")
        _ = try fixture.write("cache/second", "cached")
        let blocked = URL(fileURLWithPath: fixture.activity.path, isDirectory: false)
        let scanner = CacheEngine(configuration: .init(roots: [fixture.root()], homeDirectory: fixture.base),
            activityDirectory: fixture.activity, processProvider: { [] }, fixtureTrashDirectory: fixture.trash,
            trashProvider: { url in
                let destination = fixture.trash.appendingPathComponent(url.lastPathComponent)
                try FileManager.default.moveItem(at: url, to: destination)
                try FileManager.default.moveItem(at: fixture.activity, to: fixture.base.appendingPathComponent("parked"))
                try Data("unwritable".utf8).write(to: blocked)
                return destination
            })
        let ids = Set(await scanner.scan().eligibleEntries.map(\.id))
        let receipt = await scanner.clean(entryIDs: ids)
        try #require(receipt.finalWriteFailed && receipt.trashedCount == 1)
        let moved = try #require(receipt.items.first { $0.status == .trashed })
        let untouched = try #require(receipt.items.first { $0.failure == .receiptNotSaved })
        #expect(try String(contentsOf: untouched.originalURL, encoding: .utf8) == "cached")
        #expect(moved.trashFingerprint != nil && moved.trashIdentity != nil)
        let recovery = fixture.engine()
        #expect(await recovery.history() == [receipt])
        #expect(await fixture.engine(activityDirectory: fixture.base.appendingPathComponent("elsewhere")).history().isEmpty)
        try FileManager.default.removeItem(at: blocked)
        let result = await recovery.restore(receiptID: receipt.id, scope: .only([moved]))
        try #require(result.restoredCount == 1 && !result.receipt.finalWriteFailed)
        #expect(try String(contentsOf: moved.originalURL, encoding: .utf8) == "cached")
        #expect(await scanner.history().first?.items.first?.status == .restored)
        try FileManager.default.removeItem(at: fixture.activity)
        #expect(await scanner.history().isEmpty)
    }

    @Test(arguments: [false, true])
    func cacheRecoveryNeedsTheOriginalTrashDirectory(isFolder: Bool) async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let fm = FileManager.default
        let original = try fixture.write(isFolder ? "cache/sample/content" : "cache/sample", "only copy")
        let scanner = fixture.engine()
        let ids = Set(await scanner.scan().eligibleEntries.map(\.id))
        let receipt = await scanner.clean(entryIDs: ids)
        let item = try #require(receipt.items.first)
        let sample = try #require(item.trashURL)
        let archive = fixture.base.appendingPathComponent("old-trash", isDirectory: true)
        try fm.moveItem(at: fixture.trash, to: archive)
        try fm.createDirectory(at: fixture.trash, withIntermediateDirectories: false)
        let parked = archive.appendingPathComponent(sample.lastPathComponent)
        let reader = fixture.engine()
        // An empty replacement is not evidence that the user emptied Trash.
        #expect(RoomTrashProbe.state(of: item, home: fixture.base) == .unknown)
        try fm.moveItem(at: parked, to: sample)
        #expect(RoomTrashProbe.state(of: item, home: fixture.base) == .unknown)
        #expect(await reader.verifiedTrashURL(receiptID: receipt.id, item: item) == nil)
        #expect(await reader.recoveryOptions(receipt)[item.id] == .unavailable)
        try Data("new".utf8).write(to: item.originalURL, options: .withoutOverwriting)
        #expect(await reader.recoveryOptions(receipt)[item.id] == .unavailable)
        try fm.removeItem(at: item.originalURL)
        let report = await reader.restore(receiptID: receipt.id, scope: .only([item]))
        #expect(report.restoredCount == 0 && report.skips[.changed] == 1)
        #expect(!fm.fileExists(atPath: original.path))
        let file = isFolder ? sample.appendingPathComponent("content") : sample
        try #require(try String(contentsOf: file, encoding: .utf8) == "only copy")
        try fm.moveItem(at: sample, to: parked)
        try fm.removeItem(at: fixture.trash)
        try fm.moveItem(at: archive, to: fixture.trash)
        let retry = await fixture.engine().restore(receiptID: receipt.id)
        #expect(retry.restoredCount == 1)
        #expect(try String(contentsOf: original, encoding: .utf8) == "only copy")
    }

    @Test func cacheRestoreWorksWithSearchAndWriteAccessButNoDirectoryListing() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let original = try fixture.write("cache/sample", "selected")
        let engine = fixture.engine()
        let ids = Set(await engine.scan().eligibleEntries.map(\.id))
        let receipt = await engine.clean(entryIDs: ids)
        let item = try #require(receipt.items.first)
        let moved = try #require(item.trashURL)
        try #require(chmod(fixture.trash.path, 0o300) == 0)
        defer { _ = chmod(fixture.trash.path, 0o700) }
        #expect(await engine.verifiedTrashURL(receiptID: receipt.id, item: item)?.path == moved.path)
        let outcome = await engine.restore(receiptID: receipt.id, scope: .only([item]), approvedTrashItems: [moved])
        #expect(outcome.restoredCount == 1)
        #expect(try String(contentsOf: original, encoding: .utf8) == "selected")
    }

    @Test func aNewFileArrivingAtTheFinalCheckWinsTheDestination() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let original = try fixture.write("cache/archive", "older")
        let arrivals = Mutex(false)
        let engine = fixture.engine(root: fixture.root(processes: ["fixturetool"]), processes: {
            let insert = arrivals.withLock { pending in
                defer { pending = false }
                return pending
            }
            if insert {
                try Data("newer".utf8).write(to: original, options: .withoutOverwriting)
            }
            return []
        })
        let ids = Set(await engine.scan().eligibleEntries.map(\.id))
        let receipt = await engine.clean(entryIDs: ids)
        let moved = try #require(receipt.items.first?.trashURL)
        arrivals.withLock { $0 = true }
        let report = await engine.restore(receiptID: receipt.id)
        #expect(report.restoredCount == 0 && report.skips[.occupied] == 1)
        #expect(try String(contentsOf: moved, encoding: .utf8) == "older")
        #expect(try String(contentsOf: original, encoding: .utf8) == "newer")
    }

    @Test func olderCacheReceiptsStillRestoreToAnUnoccupiedPath() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let url = try fixture.write("cache/sample", "cache")
        let engine = fixture.engine()
        let ids = Set(await engine.scan().eligibleEntries.map(\.id))
        let receipt = await engine.clean(entryIDs: ids)
        try fixture.tamper(receipt.id) { items in
            items[0].removeValue(forKey: "trashParentInode")
            items[0].removeValue(forKey: "originalParentIdentity")
        }
        let restored = await fixture.engine().restore(receiptID: receipt.id)
        #expect(restored.restoredCount == 1)
        #expect(try String(contentsOf: url, encoding: .utf8) == "cache")
    }

    @Test func missingOrUnreadableHistoryNeverOffersAnOldRestore() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let file = try fixture.write("cache/first", "cached")
        let engine = fixture.engine()
        let ids = Set(await engine.scan().eligibleEntries.map(\.id))
        let receipt = await engine.clean(entryIDs: ids)
        let item = try #require(receipt.items.first)
        let trash = try #require(item.trashURL)
        let record = fixture.activity.appendingPathComponent(receipt.id.uuidString + ".json")
        let saved = try Data(contentsOf: record)
        #expect(await engine.history().map(\.id) == [receipt.id])
        try FileManager.default.removeItem(at: record)
        #expect(await engine.history().isEmpty)
        #expect(await engine.restore(receiptID: receipt.id, scope: .only([item])).restoredCount == 0)
        try saved.write(to: record)
        #expect(await engine.history().map(\.id) == [receipt.id])
        try Data("{".utf8).write(to: record, options: .atomic)
        #expect(await engine.history().isEmpty)
        #expect(await engine.restore(receiptID: receipt.id, scope: .only([item])).restoredCount == 0)
        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(try String(contentsOf: trash, encoding: .utf8) == "cached")
    }

    @Test func historyDistinguishesFinderRestoresFromMissingFiles() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        _ = try fixture.write("cache/first", "first")
        _ = try fixture.write("cache/second", "second")
        _ = try fixture.write("cache/third", "third")
        let engine = fixture.engine()
        let scan = await engine.scan()
        let receipt = await engine.clean(entryIDs: Set(scan.eligibleEntries.map(\.id)))
        try #require(receipt.trashedCount == 3)
        let a = receipt.items[0], b = receipt.items[1], c = receipt.items[2]
        try FileManager.default.moveItem(at: #require(a.trashURL), to: a.originalURL)
        try FileManager.default.removeItem(at: #require(b.trashURL))
        let options = await engine.recoveryOptions(receipt)
        #expect(options[a.id] == .putBack)
        #if ROOM_APP_STORE
        // The sandbox may report a stale bookmark as inaccessible.
        #expect(options[b.id] == .gone || options[b.id] == .unavailable || options[b.id] == .needsAccess)
        #else
        #expect(options[b.id] == .gone)
        #endif
        #expect(options[c.id] == .ready)
    }

    @Test func aSelectedCollisionDoesNotTryAnotherFile() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let first = try fixture.write("cache/first", "first")
        let second = try fixture.write("cache/second", "second")
        let engine = fixture.engine()
        let scan = await engine.scan()
        let receipt = await engine.clean(entryIDs: Set(scan.eligibleEntries.map(\.id)))
        let item = try #require(receipt.items.first { $0.originalURL.path == first.path })
        _ = try fixture.write("cache/first", "replacement")
        let result = await engine.restore(receiptID: receipt.id, scope: .only([item]))
        #expect(result.restoredCount == 0 && result.skips == [.occupied: 1])
        #expect(try String(contentsOf: first, encoding: .utf8) == "replacement")
        #expect(!FileManager.default.fileExists(atPath: second.path))
        #expect(result.receipt.items.filter { $0.message != nil }.map(\.id) == [item.id])
    }

    @Test("Receipts persist, restore protects new files, and retry restores the previous item")
    func persistenceAndRestoreCollision() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let file = try fixture.write("cache/archive", "previous")
        let first = fixture.engine()
        let scan = await first.scan()
        let receipt = await first.clean(entryIDs: Set(scan.eligibleEntries.map(\.id)))
        #expect(receipt.trashedCount == 1)
        #expect(!FileManager.default.fileExists(atPath: file.path))
        let relaunched = fixture.engine()
        #expect(await relaunched.history().first?.id == receipt.id)
        let id = try #require(receipt.items.first?.id)
        #expect(await relaunched.recoveryOptions(receipt)[id] == .ready)
        _ = try fixture.write("cache/archive", "newer")
        #expect(await relaunched.recoveryOptions(receipt)[id] == .occupied)
        let collision = await relaunched.restore(receiptID: receipt.id)
        #expect(collision.restoredCount == 0)
        #expect(try String(contentsOf: file, encoding: .utf8) == "newer")
        #expect(collision.receipt.canRestore)
        try FileManager.default.removeItem(at: file)
        let restored = await relaunched.restore(receiptID: receipt.id)
        #expect(restored.restoredCount == 1)
        #expect(try String(contentsOf: file, encoding: .utf8) == "previous")
        #expect(!restored.receipt.canRestore)
    }

    @Test("A partial Trash receipt stays visible and directs manual Finder recovery")
    func partialRecoveryReceipt() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        _ = try fixture.write("cache/archive", "previous")
        let engine = fixture.engine()
        let scan = await engine.scan()
        #expect(scan.eligibleEntries.count == 1)
        let receipt = await engine.clean(entryIDs: Set(scan.eligibleEntries.map(\.id)))
        #expect(receipt.trashedCount == 1)
        try fixture.tamper(receipt.id) { items in
            items[0].removeValue(forKey: "trashIdentity")
            items[0].removeValue(forKey: "trashFingerprint")
        }
        let relaunched = fixture.engine()
        let history = await relaunched.history()
        #expect(history.first?.canRestore == true)
        let result = await relaunched.restore(receiptID: receipt.id)
        #expect(result.restoredCount == 0)
        #expect(result.issues.first?.message.contains("Finder") == true)
        #expect(result.receipt.items.first?.status == .trashed)
    }

    @Test("Receipts cannot restore to an unallowlisted original path")
    func tamperedOriginalPath() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        _ = try fixture.write("cache/archive", "previous")
        let engine = fixture.engine()
        let scan = await engine.scan()
        let receipt = await engine.clean(entryIDs: Set(scan.eligibleEntries.map(\.id)))
        let outside = fixture.base.appendingPathComponent("outside-target")
        try fixture.tamper(receipt.id) { items in items[0]["originalURL"] = outside.absoluteString }
        let result = await fixture.engine().restore(receiptID: receipt.id)
        #expect(result.restoredCount == 0)
        #expect(!FileManager.default.fileExists(atPath: outside.path))
    }

    @Test("Receipts cannot retrieve a file from outside Trash")
    func tamperedTrashPath() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        _ = try fixture.write("cache/archive", "previous")
        let outside = try fixture.write("outside-important", "precious")
        let engine = fixture.engine()
        let scan = await engine.scan()
        let receipt = await engine.clean(entryIDs: Set(scan.eligibleEntries.map(\.id)))
        try fixture.tamper(receipt.id) { items in items[0]["trashURL"] = outside.absoluteString }
        let result = await fixture.engine().restore(receiptID: receipt.id)
        #expect(result.restoredCount == 0)
        #expect(try String(contentsOf: outside, encoding: .utf8) == "precious")
    }

    @Test("Changes to descendants in Trash prevent automatic restoration")
    func changedTrashTree() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        _ = try fixture.write("cache/build/nested/file", "previous")
        let engine = fixture.engine()
        let scan = await engine.scan()
        let receipt = await engine.clean(entryIDs: Set(scan.eligibleEntries.map(\.id)))
        let trash = try #require(receipt.items.first?.trashURL)
        try Data("changed".utf8).write(to: trash.appendingPathComponent("nested/file"))
        let restored = await engine.restore(receiptID: receipt.id)
        #expect(restored.restoredCount == 0)
        #expect(FileManager.default.fileExists(atPath: trash.path))
    }

    @Test("Root-only extended attribute changes in Trash preserve file and folder recovery", arguments: [false, true])
    func trashRootMetadataDrift(isDirectory: Bool) async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let original = try fixture.write(isDirectory ? "cache/build/nested/file" : "cache/archive", "previous cache payload")
        let engine = fixture.engine()
        let scan = await engine.scan()
        let receipt = await engine.clean(entryIDs: Set(scan.eligibleEntries.map(\.id)))
        #expect(receipt.trashedCount == 1)
        let item = try #require(receipt.items.first)
        let trash = try #require(item.trashURL)
        let recorded = try #require(item.trashIdentity)
        try addFixtureExtendedAttribute(trash)
        var current = stat()
        #expect(lstat(trash.path, &current) == 0)
        #expect(current.st_ctimespec.tv_sec != recorded.changedSeconds || current.st_ctimespec.tv_nsec != recorded.changedNanoseconds)
        #expect(UInt64(UInt32(bitPattern: current.st_dev)) == recorded.device)
        #expect(UInt64(current.st_ino) == recorded.inode)
        #expect(current.st_mode == recorded.mode)
        #expect(Int64(current.st_size) == recorded.byteCount)
        #expect(Int64(current.st_mtimespec.tv_sec) == recorded.modifiedSeconds)
        #expect(Int64(current.st_mtimespec.tv_nsec) == recorded.modifiedNanoseconds)
        if !isDirectory {
            try fixture.tamper(receipt.id) { items in items[0].removeValue(forKey: "originalParentIdentity") }
        }
        // Reloading the exact recorded fingerprint also exercises existing
        // receipts: normalization must not require a new fingerprint format.
        let restored = await fixture.engine().restore(receiptID: receipt.id)
        #expect(restored.restoredCount == 1, "\(restored.issues)")
        #expect(try Data(contentsOf: original) == Data("previous cache payload".utf8))
    }

    @Test("Root ctime tolerance never ignores size, mtime, mode or inode changes", arguments: ["size", "mtime", "mode", "inode"])
    func changedTrashRoot(field: String) async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let original = try fixture.write("cache/archive", "previous cache payload")
        let engine = fixture.engine()
        let scan = await engine.scan()
        let receipt = await engine.clean(entryIDs: Set(scan.eligibleEntries.map(\.id)))
        let trash = try #require(receipt.items.first?.trashURL)
        let identity = try #require(receipt.items.first?.trashIdentity)
        try addFixtureExtendedAttribute(trash)
        switch field {
        case "size":
            try Data("different and much larger replacement payload".utf8).write(to: trash)
            try restoreFixtureMtime(trash, identity: identity)
        case "mtime": try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_000_000_000)], ofItemAtPath: trash.path)
        case "mode": #expect(chmod(trash.path, mode_t(identity.mode ^ 0o100)) == 0)
        case "inode":
            let holding = fixture.trash.appendingPathComponent("previous-inode", isDirectory: false)
            try FileManager.default.moveItem(at: trash, to: holding)
            try Data("previous cache payload".utf8).write(to: trash)
            #expect(chmod(trash.path, mode_t(identity.mode)) == 0)
            try restoreFixtureMtime(trash, identity: identity)
        default: Issue.record("Unexpected test field")
        }
        let restored = await fixture.engine().restore(receiptID: receipt.id)
        #expect(restored.restoredCount == 0)
        #expect(!restored.issues.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: original.path))
        #expect(FileManager.default.fileExists(atPath: trash.path))
    }

    @Test("Root ctime normalization leaves descendant-only xattr changes strictly rejected")
    func changedTrashDescendantMetadata() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let original = try fixture.write("cache/build/nested/file", "previous cache payload")
        let engine = fixture.engine()
        let scan = await engine.scan()
        let receipt = await engine.clean(entryIDs: Set(scan.eligibleEntries.map(\.id)))
        let trash = try #require(receipt.items.first?.trashURL)
        try addFixtureExtendedAttribute(trash)
        try addFixtureExtendedAttribute(trash.appendingPathComponent("nested/file", isDirectory: false))
        let restored = await fixture.engine().restore(receiptID: receipt.id)
        #expect(restored.restoredCount == 0)
        #expect(!FileManager.default.fileExists(atPath: original.path))
        #expect(FileManager.default.fileExists(atPath: trash.path))
    }

    @Test("A new hardlink in Trash cannot hide behind root-only ctime drift")
    func changedTrashLinkCount() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let original = try fixture.write("cache/archive", "previous cache payload")
        let engine = fixture.engine()
        let scan = await engine.scan()
        let receipt = await engine.clean(entryIDs: Set(scan.eligibleEntries.map(\.id)))
        let trash = try #require(receipt.items.first?.trashURL)
        try FileManager.default.linkItem(at: trash, to: fixture.base.appendingPathComponent("extra-link", isDirectory: false))
        let restored = await fixture.engine().restore(receiptID: receipt.id)
        #expect(restored.restoredCount == 0)
        #expect(!FileManager.default.fileExists(atPath: original.path))
        #expect(FileManager.default.fileExists(atPath: trash.path))
    }

    @Test("A Trash source replaced during the final owner check is never restored")
    func replacedTrashSourceDuringOwnerCheck() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let original = try fixture.write("cache/archive", "reviewed cache payload")
        let state = RestoreMutationState()
        let engine = fixture.engine(root: fixture.root(processes: ["fixturetool"]), processes: {
            try state.replaceIfArmed()
            return []
        })
        let scan = await engine.scan()
        let receipt = await engine.clean(entryIDs: Set(scan.eligibleEntries.map(\.id)))
        let trash = try #require(receipt.items.first?.trashURL)
        state.target.withLock { $0 = trash }
        let restored = await engine.restore(receiptID: receipt.id)
        #expect(restored.restoredCount == 0)
        #expect(!restored.issues.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: original.path))
        #expect(try Data(contentsOf: trash) == Data("unreviewed replacement".utf8))
    }

    @Test("A receipt write failure prevents every cleanup move")
    func receiptWriteFailure() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let file = try fixture.write("cache/archive", "cache")
        let unusableActivityDirectory = try fixture.write("bad-activity", "not a folder")
        let engine = fixture.engine(activityDirectory: unusableActivityDirectory)
        let scan = await engine.scan()
        let receipt = await engine.clean(entryIDs: Set(scan.eligibleEntries.map(\.id)))
        #expect(receipt.trashedCount == 0)
        #expect(!receipt.issues.isEmpty)
        #expect(FileManager.default.fileExists(atPath: file.path))
    }

    @Test("A cancelled scan never leaves eligible cleanup IDs")
    func cancellation() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        _ = try fixture.write("cache/archive", "cache")
        let engine = fixture.engine()
        let task = Task { await engine.scan() }
        task.cancel()
        let result = await task.value
        #expect(result.cancelled)
        let receipt = await engine.clean(entryIDs: Set(result.groups.flatMap(\.entries).map(\.id)))
        #expect(receipt.trashedCount == 0)
    }

    @Test("A single-file root cannot broaden into its sibling user data")
    func singleFileScope() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let allowed = try fixture.write("cache/changelog.md", "changelog")
        let protected = try fixture.write("cache/user-work", "precious")
        let root = CacheRoot(id: "single", title: "Changelog", subtitle: "", symbol: "doc", category: "agents",
            url: allowed, consequence: "Downloads again", minimumAge: 0, scope: .singleFile)
        let engine = fixture.engine(root: root)
        let scan = await engine.scan()
        #expect(scan.eligibleEntries.map(\.url) == [allowed])
        let receipt = await engine.clean(entryIDs: Set(scan.eligibleEntries.map(\.id)))
        #expect(receipt.trashedCount == 1)
        #expect(try String(contentsOf: protected, encoding: .utf8) == "precious")
        #expect(await engine.restore(receiptID: receipt.id).restoredCount == 1)
    }

    @Test("System Trash and restore operate on isolated file and folder fixtures only", arguments: [false, true])
    func actualSystemTrashRoundTrip(isDirectory: Bool) async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let name = "room-test-\(UUID().uuidString)"
        let file: URL
        if isDirectory {
            file = try fixture.directory("cache/\(name)")
            _ = try fixture.write("cache/\(name)/nested/file.txt", "temporary Room integration fixture")
        } else {
            file = try fixture.write("cache/\(name).txt", "temporary Room integration fixture")
        }
        let engine = CacheEngine(configuration: CacheConfiguration(roots: [fixture.root()], homeDirectory: fixture.base),
            activityDirectory: fixture.activity, processProvider: { [] })
        let scan = await engine.scan()
        let receipt = await engine.clean(entryIDs: Set(scan.eligibleEntries.map(\.id)))
        #expect(receipt.trashedCount == 1, "System Trash errors: \(receipt.issues)")
        #expect(receipt.issues.isEmpty, "System Trash metadata errors: \(receipt.issues)")
        let trashURL = try #require(receipt.items.first?.trashURL)
        defer {
            if FileManager.default.fileExists(atPath: trashURL.path) {
                try? FileManager.default.moveItem(at: trashURL, to: fixture.base.appendingPathComponent("returned-system-trash-fixture"))
            }
        }
        #expect(trashURL != file)
        #expect(FileManager.default.fileExists(atPath: trashURL.path))
        let result = await engine.restore(receiptID: receipt.id)
        #expect(result.restoredCount == 1, "Restore errors: \(result.issues)")
        #expect(FileManager.default.fileExists(atPath: file.path))
        #expect(!FileManager.default.fileExists(atPath: trashURL.path))
    }
}

private struct Fixture {
    let base: URL
    var cache: URL { base.appendingPathComponent("cache", isDirectory: true) }
    var trash: URL { base.appendingPathComponent("fixture-trash", isDirectory: true) }
    var activity: URL { base.appendingPathComponent("activity", isDirectory: true) }

    init() throws {
        // An explicit physical path avoids macOS's /var and /tmp symlink aliases.
        base = URL(fileURLWithPath: "/private/tmp", isDirectory: true)
            .appendingPathComponent("RoomTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
    }

    func directory(_ relative: String) throws -> URL {
        let url = base.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func write(_ relative: String, _ content: String) throws -> URL {
        let url = base.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(content.utf8).write(to: url)
        return url
    }

    func root(age: TimeInterval = 0, processes: [String] = []) -> CacheRoot {
        CacheRoot(id: "fixture", title: "Fixture", subtitle: "Isolated test cache", symbol: "archivebox",
            category: "developer", url: cache, consequence: "Test only", minimumAge: age, guardedProcesses: processes)
    }

    func engine(root: CacheRoot? = nil, configuration: CacheConfiguration? = nil,
                activityDirectory: URL? = nil,
                protectedNodeLimit: Int = 25_000, protectedTimeLimit: TimeInterval = 1,
                processes: @escaping @Sendable () throws -> [String] = { [] }) -> CacheEngine {
        let trash = self.trash
        return CacheEngine(configuration: configuration ?? CacheConfiguration(roots: [root ?? self.root()], homeDirectory: base),
            activityDirectory: activityDirectory ?? activity, processProvider: processes, fixtureTrashDirectory: trash,
            protectedMeasurementNodeLimit: protectedNodeLimit, protectedMeasurementTimeLimit: protectedTimeLimit,
            trashProvider: { original in
                let destination = trash.appendingPathComponent(UUID().uuidString + "-" + original.lastPathComponent)
                try FileManager.default.moveItem(at: original, to: destination)
                return destination
            })
    }

    func tamper(_ id: UUID, change: (inout [[String: Any]]) -> Void) throws {
        let url = activity.appendingPathComponent("\(id.uuidString).json")
        var object = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        var items = try #require(object["items"] as? [[String: Any]])
        change(&items)
        object["items"] = items
        try JSONSerialization.data(withJSONObject: object).write(to: url)
    }

    func remove() { try? FileManager.default.removeItem(at: base) }
}

private final class RuntimeState: Sendable {
    private let state = Mutex<[String]>([])
    var names: [String] {
        get { state.withLock { $0 } }
        set { state.withLock { $0 = newValue } }
    }
}

private enum FixtureError: Error { case expected }

private final class ScanMarker: Sendable {
    private let value = Mutex<Date?>(nil)
    var date: Date? { value.withLock { $0 } }
    func mark() { value.withLock { $0 = Date() } }
}

private func addFixtureExtendedAttribute(_ url: URL) throws {
    let data = Data("OS-style metadata only".utf8)
    let result = data.withUnsafeBytes { bytes in
        setxattr(url.path, "com.room.fixture-recovery", bytes.baseAddress, bytes.count, 0, XATTR_NOFOLLOW)
    }
    #expect(result == 0, "Fixture xattr mutation failed: \(String(cString: strerror(errno)))")
}

private func restoreFixtureMtime(_ url: URL, identity: FileIdentity) throws {
    var times = [timespec(tv_sec: 0, tv_nsec: Int(UTIME_OMIT)),
        timespec(tv_sec: Int(identity.modifiedSeconds), tv_nsec: Int(identity.modifiedNanoseconds))]
    let result = times.withUnsafeMutableBufferPointer {
        utimensat(AT_FDCWD, url.path, $0.baseAddress, AT_SYMLINK_NOFOLLOW)
    }
    #expect(result == 0, "Fixture mtime mutation failed")
}

private final class RestoreMutationState: Sendable {
    let target = Mutex<URL?>(nil)
    func replaceIfArmed() throws {
        guard let url = target.withLock({ value in let result = value; value = nil; return result }) else { return }
        let holding = url.deletingLastPathComponent().appendingPathComponent("previous-reviewed-item", isDirectory: false)
        try FileManager.default.moveItem(at: url, to: holding)
        try Data("unreviewed replacement".utf8).write(to: url)
    }
}
