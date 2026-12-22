import Foundation
@testable import RoomCore
import Testing
@testable import RoomApp

@Suite("Disk Map retention")
struct RoomTreeStoreTests {
    private let root = RoomTreeLocation(approvalID: "approved-folder", relativePath: "Projects")
    private let day: TimeInterval = 86_400
    private let firstDate = Date(timeIntervalSince1970: 1_795_000_000)

    @Test func dailyScansKeepAnOlderReferenceAcrossRelaunch() async throws {
        let state = makeStorage()
        defer { try? FileManager.default.removeItem(at: state.directory) }
        var store = RoomTreeStore(state: state)
        for n in 0...7 {
            await store.record(makeMap("root", date: firstDate + Double(n) * day), location: root, isHome: true)
            await store.flush()
            store = RoomTreeStore(state: RoomStateStore(directory: state.directory))
        }
        let pair = try #require(await store.homeEntry())
        #expect(pair.current.scannedAt == firstDate + 7 * day)
        #expect(pair.previous?.scannedAt == firstDate)
        #expect(pair.recent?.scannedAt == firstDate + 6 * day)
        #expect(RoomCompare.isAvailable(current: pair.current, previous: pair.recent))
        var partial = makeMap("root", date: firstDate + 8 * day)
        partial.lostRoot = true
        await store.record(partial, location: root, isHome: true)
        #expect(await store.home()?.scannedAt == firstDate + 7 * day)
    }

    @Test func compareRequiresTwoCompleteMapsOfOneIdentifiedVolume() {
        let current = makeMap("root", date: firstDate + 7 * day)
        let earlier = makeMap("root", date: firstDate)
        #expect(RoomCompare.isAvailable(current: current, previous: earlier))
        var alien = earlier
        alien.volumeUUID = "other"
        #expect(!RoomCompare.isAvailable(current: current, previous: alien))
        alien.volumeUUID = nil
        #expect(!RoomCompare.isAvailable(current: current, previous: alien))
        var partial = earlier
        partial.lostRoot = true
        #expect(!RoomCompare.isAvailable(current: current, previous: partial))
        var catalog = RoomTreeCatalog()
        catalog.record(alien, now: firstDate)
        catalog.record(current, now: current.scannedAt)
        #expect(catalog.entries["root"]?.previous == nil)
    }

    @Test func unknownAndIncompleteReadsDoNotDisplaceAnIdentifiedBaseline() {
        var catalog = RoomTreeCatalog()
        let saved = makeMap("home", date: firstDate)
        catalog.record(saved, now: firstDate)
        var next = makeMap("home", date: firstDate + day)
        next.volumeUUID = nil
        let unknownSaved = catalog.record(next, now: next.scannedAt)
        #expect(!unknownSaved)
        next.volumeUUID = "volume"
        next.lostRoot = true
        let partialSaved = catalog.record(next, now: next.scannedAt)
        #expect(!partialSaved)
        #expect(catalog.entries["home"]?.current == saved)
        next.volumeUUID = "other"
        next.lostRoot = nil
        let otherDiskSaved = catalog.record(next, now: next.scannedAt)
        #expect(otherDiskSaved)
        #expect(catalog.entries["home"]?.previous == nil)
        #expect(catalog.entries["home"]?.recent == nil)
    }

    @Test func remountingTwoDisksAtOnePathKeepsTheirOwnReferencesAcrossRestarts() async throws {
        let state = makeStorage()
        defer { try? FileManager.default.removeItem(at: state.directory) }
        let disks = ["A", "B", "A", "B", "A"]
        for (index, volume) in disks.enumerated() {
            let store = RoomTreeStore(state: RoomStateStore(directory: state.directory))
            var current = makeMap("same-path", date: firstDate + Double(index) * day)
            current.volumeUUID = volume
            await store.record(current, location: root, isHome: false)
            await store.flush()
            let map = try #require(await store.lastOpened())
            #expect(map.current == current)
            if index < 2 {
                #expect(map.previous == nil)
            } else {
                #expect(map.previous?.volumeUUID == volume)
                #expect(map.previous?.scannedAt == firstDate + Double(index % 2) * day)
                if index == 4 { #expect(map.recent?.scannedAt == firstDate + 2 * day) }
            }
        }

        let store = RoomTreeStore(state: RoomStateStore(directory: state.directory))
        await store.forget(approvalID: root.approvalID)
        await store.flush()
        #expect(await store.lastOpened() == nil)
        let stored = try FileManager.default.contentsOfDirectory(atPath: state.directory.appendingPathComponent("trees").path)
        #expect(stored.filter { $0 != "index.json" }.isEmpty)
    }

    @Test func remountsStayInBudgetWithoutFlushingAndForgetClearsThem() async throws {
        let state = makeStorage()
        defer { try? FileManager.default.removeItem(at: state.directory) }
        let store = RoomTreeStore(state: state)
        let home = RoomTreeLocation(approvalID: "home", relativePath: "")
        await store.record(makeMap("home", date: firstDate), location: home, isHome: true)
        let sequence = (0...9).map(String.init) + ["8", "9", "8", "0"]
        for (index, volume) in sequence.enumerated() {
            var current = makeMap("shared", date: firstDate + Double(index) * day)
            current.volumeUUID = volume
            await store.record(current, location: root, isHome: false)
            let result = try #require(await store.lastOpened())
            #expect(result.current == current)
            if index < 10 || index == 13 { #expect(result.previous == nil) }
            else { #expect(result.previous?.volumeUUID == volume) }
        }
        await store.flush()
        let treePath = state.directory.appendingPathComponent("trees").path
        let contents = try FileManager.default.contentsOfDirectory(atPath: treePath)
        #expect(contents.filter { $0 != "index.json" }.count == 8)
        let reopened = RoomTreeStore(state: RoomStateStore(directory: state.directory))
        #expect(await reopened.home()?.rootID == "home")
        await reopened.forget(approvalID: root.approvalID)
        await reopened.flush()
        #expect(await reopened.lastOpened()?.current.rootID == "home")
        #expect(try FileManager.default.contentsOfDirectory(atPath: treePath).filter { $0 != "index.json" }.count == 1)
    }

    @Test func coldUpdatesToDistinctRootsAreIndependent() async throws {
        let state = makeStorage()
        defer { try? FileManager.default.removeItem(at: state.directory) }
        let store = RoomTreeStore(state: state)
        let ids = (1...6).map { "folder-\($0)" }
        for id in ids {
            let location = RoomTreeLocation(approvalID: root.approvalID, relativePath: id)
            await store.record(makeMap(id, date: firstDate), location: location, isHome: false)
        }
        await store.flush()
        let reopened = RoomTreeStore(state: RoomStateStore(directory: state.directory))
        _ = await reopened.root(for: ids[0])
        let updated = firstDate + day
        await withTaskGroup(of: Void.self) { group in
            for id in ids {
                let scan = makeMap(id, date: updated)
                let location = RoomTreeLocation(approvalID: root.approvalID, relativePath: id)
                group.addTask { await reopened.record(scan, location: location, isHome: false) }
            }
        }
        await reopened.flush()
        let saved = RoomTreeStore(state: RoomStateStore(directory: state.directory))
        for id in ids {
            let disk = try #require(await saved.entry(for: id))
            #expect(disk.current.scannedAt == updated)
            #expect(disk.previous?.scannedAt == firstDate)
        }
    }

    @Test func relaunchShowsLastMapAndNewestEligiblePrevious() async throws {
        let state = makeStorage()
        defer { try? FileManager.default.removeItem(at: state.directory) }
        let store = RoomTreeStore(state: state)

        await store.record(makeMap("root", date: firstDate), location: root, isHome: true)
        await store.record(makeMap("root", date: firstDate + day), location: root, isHome: true)
        await store.record(makeMap("root", date: firstDate + 5 * day), location: root, isHome: true)
        await store.flush()

        let reopened = RoomTreeStore(state: state)
        let restored = try #require(await reopened.lastOpened())
        #expect(restored.current.scannedAt == firstDate + 5 * day)
        #expect(restored.previous?.scannedAt == firstDate + day)
        #expect(restored.root.location.relativePath == "Projects")
        #expect(await reopened.home()?.rootID == "root")
    }

    @Test func stoppedMapDoesNotReplaceCompleteMap() async throws {
        let state = makeStorage()
        defer { try? FileManager.default.removeItem(at: state.directory) }
        let store = RoomTreeStore(state: state)
        await store.record(makeMap("root", date: firstDate), location: root, isHome: true)
        await store.record(makeMap("root", date: firstDate + day, cancelled: true), location: root, isHome: true)
        await store.flush()

        let reopened = RoomTreeStore(state: state)
        #expect(await reopened.current(rootID: "root")?.cancelled == false)
        #expect(await reopened.current(rootID: "root")?.scannedAt == firstDate)
    }

    @Test @MainActor func folderRefreshCannotImportUnknownOrDifferentDisksOrIncompleteReads() throws {
        let model = RoomDiskMapModel()
        let url = URL(fileURLWithPath: "/tmp/root", isDirectory: true)
        var original = makeMap("root", date: firstDate)
        original.tree.scannedDevice = 14
        var folder = leaf("cache", directory: true)
        folder.scannedDevice = 14
        original.tree.children = [folder]
        let child = url.appendingPathComponent("cache", isDirectory: true)
        for (volume, device, partial) in [
            ("volume" as String?, 18 as UInt64?, false), ("other", 14, false), (nil, 14, false),
            ("volume", nil, false), ("volume", 14, true),
        ] {
            model.install(original, url: url)
            var fresh = makeMap("new", date: firstDate + day)
            fresh.tree.scannedDevice = device
            fresh.tree.allocatedBytes = 12_288
            fresh.lostRoot = partial
            let result = DiskTreeReport(report: fresh.metadataReport(for: child), tree: fresh.tree, volumeID: volume)
            model.replaceSubtree(at: "cache", with: result)
            #expect(model.current == original)
        }
    }

    @Test func aRescannedFolderReplacesTheCurrentMapWithoutAddingHistory() async throws {
        let state = makeStorage()
        defer { try? FileManager.default.removeItem(at: state.directory) }
        let store = RoomTreeStore(state: state)
        var map = makeMap("root", date: firstDate + 5 * day)
        map.tree.children = [leaf("cache", directory: true)]
        map.tree.scannedDevice = 14
        map.tree.children[0].scannedDevice = 14
        await store.record(makeMap("root", date: firstDate), location: root, isHome: true)
        await store.record(map, location: root, isHome: true)
        await store.flush()
        var fresh = leaf("", directory: true)
        fresh.allocatedBytes = 12_288
        fresh.scannedDevice = 14
        let child = URL(fileURLWithPath: "/tmp/Projects/cache", isDirectory: true)
        let report = makeMap("fresh", date: firstDate + 6 * day).metadataReport(for: child)
        let complete = DiskTreeReport(report: report, tree: fresh, volumeID: map.volumeUUID)
        let wrongDisk = DiskTreeReport(report: report, tree: fresh, volumeID: "another disk")

        // A relaunch has a state store of its own: the old one refuses writes it takes for stale.
        let relaunched = RoomTreeStore(state: RoomStateStore(directory: state.directory))
        #expect(await relaunched.splice(replacing: map, at: "cache", with: wrongDisk) == nil)
        #expect(await relaunched.splice(replacing: map, at: "missing", with: complete) == nil)
        let spliced = await relaunched.splice(replacing: map, at: "cache", with: complete)
        #expect(spliced?.tree.descendant(at: "cache")?.allocatedBytes == 12_288)
        #expect(await relaunched.splice(replacing: map, at: "cache", with: complete) == nil, "A stale result cannot overwrite the new sizes")
        await relaunched.flush()

        let reopened = RoomTreeStore(state: RoomStateStore(directory: state.directory))
        #expect(await reopened.home()?.tree.descendant(at: "cache")?.allocatedBytes == 12_288)
        #expect(await reopened.current(rootID: "root")?.scannedAt == firstDate + 5 * day)
        #expect(await reopened.previous(rootID: "root")?.scannedAt == firstDate)
    }

    @Test func changedDateAndForgetUseTheApprovedAncestor() async throws {
        let state = makeStorage()
        defer { try? FileManager.default.removeItem(at: state.directory) }
        let store = RoomTreeStore(state: state)
        let rootURL = URL(fileURLWithPath: "/private/example/owner", isDirectory: true)
        await store.setApprovals([root.approvalID: rootURL])
        await store.record(makeMap("root", date: firstDate), location: root, isHome: true)
        await store.markChanged(under: rootURL.appendingPathComponent("Projects2"), at: firstDate + day)
        #expect(await store.root(for: "root")?.changedAt == nil)
        await store.markChanged(under: rootURL.appendingPathComponent("Projects/fixture.txt"), at: firstDate + day)
        await store.flush()
        #expect(await store.root(for: "root")?.changedAt == firstDate + day)
        let storedNames = try FileManager.default.contentsOfDirectory(at: state.directory.appendingPathComponent("trees"),
            includingPropertiesForKeys: nil)
        for url in storedNames {
            #expect(try String(contentsOf: url, encoding: .utf8).contains(rootURL.path) == false)
        }
        await store.forget(approvalID: root.approvalID)
        await store.flush()
        #expect(await store.current(rootID: "root") == nil)
        #expect(await RoomTreeStore(state: state).home() == nil)
    }

    @MainActor @Test func retainedNavigationPreservesRootAndHandlesDepthCap() throws {
        let rootURL = URL(fileURLWithPath: "/root", isDirectory: true)
        let model = RoomDiskMapModel()
        var tree = leaf("", directory: true)
        var child = leaf("child", directory: true)
        child.children = [leaf("child/depth-capped", directory: true)]
        tree.children = [child]
        var map = makeMap("root", date: firstDate)
        map.tree = tree
        model.install(map, url: rootURL)
        #expect(model.go(to: "child"))
        #expect(model.level?.relativePath == "child")
        #expect(model.rootURL == rootURL)
        #expect(!model.go(to: "child/depth-capped"))
        model.stepOut()
        #expect(model.levelPath.isEmpty)
        #expect(model.current == map)
    }

    @MainActor @Test func cleanupTargetChangesWithSelectionAndWithSamePathRescan() throws {
        let url = URL(fileURLWithPath: "/sample", isDirectory: true)
        let model = RoomDiskMapModel()
        var map = makeMap("sample", date: firstDate)
        map.tree.children = [leaf("cache", directory: false), leaf("other", directory: false)]
        model.install(map, url: url)
        #expect(model.cleanupTarget?.includesContents == false)
        model.select("cache")
        let original = try #require(model.cleanupTarget)
        #expect(original.url == url.appendingPathComponent("cache") && original.includesContents)
        model.select("other")
        #expect(model.cleanupTarget != original)
        model.select("cache")
        #expect(model.cleanupTarget == original)
        model.begin(url: url)
        #expect(model.cleanupTarget != original)
        model.install(map, url: url)
        model.select("cache")
        #expect(model.cleanupTarget?.url == original.url && model.cleanupTarget != original)
        model.removeCurrent()
        #expect(model.cleanupTarget == nil)
    }

    private func makeStorage() -> RoomStateStore {
        RoomStateStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
    }

    private func makeMap(_ id: String, date: Date, cancelled: Bool = false) -> RoomStoredTree {
        RoomStoredTree(rootID: id, displayPath: "~/Projects", scannedAt: date, cancelled: cancelled,
            volumeUUID: "volume", issueCount: 0, tree: leaf("", directory: true))
    }

    private func leaf(_ path: String, directory: Bool) -> RoomTreeNode {
        var node = RoomTreeNode(name: path.split(separator: "/").last.map(String.init) ?? "Projects",
            relativePath: path, allocatedBytes: 4_096, fileCount: 1,
            kindBytes: ["documents": 4_096], isPartial: false, isDirectory: directory, children: [], other: nil)
        node.readInFull = true
        return node
    }
}
