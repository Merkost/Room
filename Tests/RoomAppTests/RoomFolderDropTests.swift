import Darwin
import Foundation
import RoomCore
import Testing
@testable import RoomApp

struct RoomFolderDropTests {
    @Test func validatesExactlyOneReadableFolder() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("Example.txt")
        try Data([0]).write(to: file)
        let link = folder.appendingPathComponent("Link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: folder)

        #expect(await RoomFolderDrop.validate([folder]) == .success(folder))
        #expect(await RoomFolderDrop.validate([folder, file]) == .failure(.multiple))
        #expect(await RoomFolderDrop.validate([file]) == .failure(.notFolder))
        #expect(await RoomFolderDrop.validate([link]) == .failure(.notFolder))
        #expect(await RoomFolderDrop.validate([folder.appendingPathComponent("Missing")]) == .failure(.unreadable))
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: folder.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path) }
        if geteuid() != 0 {
            #expect(await RoomFolderDrop.validate([folder]) == .failure(.unreadable))
        }
    }

    @Test @MainActor func droppedFolderStartsDiskMapWithRememberedReadAccess() async throws {
        let directory = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let folder = directory.appendingPathComponent("Example", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = folder.appendingPathComponent("Sample.txt")
        try Data(repeating: 0x43, count: 4096).write(to: file)
        let suite = roomTestSuite("RoomFolderDrop-\(UUID())")
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let access = RoomFileAccess(defaults: defaults)
        let insights = RoomInsightsModel(access: access,
            treeStore: RoomTreeStore(state: RoomStateStore(directory: directory.appendingPathComponent("State"))),
            folderPicker: { _, _, _, _ in Issue.record("The drop already granted access."); return nil },
            diskFallbackConfiguration: { _, root in CacheConfiguration(roots: [], homeDirectory: root) },
            homeDirectory: directory)

        #expect(await insights.mapDroppedFolder([file]) == .notFolder)
        #expect(access.folders.isEmpty)
        #expect(insights.requestedDestination == nil)
        #expect(await insights.mapDroppedFolder([folder]) == nil)
        #expect(await RoomTestWait.until(timeout: .seconds(10)) { !insights.isScanningDisk })
        #expect(insights.requestedDestination == .disk)
        let approved = try #require(access.folders.first?.url)
        let identifierKey: Set<URLResourceKey> = [.fileResourceIdentifierKey]
        let originalID = try #require(folder.resourceValues(forKeys: identifierKey).fileResourceIdentifier as? NSObject)
        #expect(try approved.resourceValues(forKeys: identifierKey).fileResourceIdentifier as? NSObject == originalID)
        #expect(insights.diskReport?.url.path == approved.path)
        #expect(insights.diskReport?.fileCount == 1)
        #expect(access.scope(for: approved)?.path == approved.path)
        await insights.treeStore.flush()
    }

    @Test @MainActor func dropRechecksBusyAfterPreparingAccess() async throws {
        var busy = false
        let fixture = try DropFixture(bookmarkCreator: { url in
            busy = true
            return try url.bookmarkData(options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess],
                                        includingResourceValuesForKeys: nil, relativeTo: nil)
        })
        defer { fixture.remove() }

        #expect(await fixture.insights.mapDroppedFolder([fixture.folder], isRoomBusy: { busy }) == .busy)
        #expect(fixture.access.folders.isEmpty)
        #expect(fixture.insights.requestedDestination == nil)
        #expect(!fixture.insights.isScanningDisk)
    }

    @Test @MainActor func alreadyBusyDropNeverPreparesAccess() async throws {
        let fixture = try DropFixture(bookmarkCreator: { _ in
            Issue.record("A busy Room should not try to remember the drop.")
            throw CocoaError(.fileReadNoPermission)
        })
        defer { fixture.remove() }

        #expect(await fixture.insights.mapDroppedFolder([fixture.folder], isRoomBusy: { true }) == .busy)
        #expect(fixture.access.folders.isEmpty)
        #expect(fixture.insights.requestedDestination == nil)
    }

    #if ROOM_APP_STORE
    @Test @MainActor func storeDropRefusesWhenItCannotMakeAReadBookmark() async throws {
        let fixture = try DropFixture(bookmarkCreator: { _ in throw CocoaError(.fileReadNoPermission) })
        defer { fixture.remove() }

        #expect(await fixture.insights.mapDroppedFolder([fixture.folder], implicitlyScoped: true) == .readAccess)
        #expect(fixture.insights.requestedDestination == nil)
        #expect(!fixture.insights.isScanningDisk)
        #expect(fixture.access.folders.isEmpty)
    }

    @Test @MainActor func storeDropRefusesWhenTheNewReadBookmarkResolvesStale() async throws {
        let fixture = try DropFixture(freshBookmarkResolvesStale: true)
        defer { fixture.remove() }

        #expect(await fixture.insights.mapDroppedFolder([fixture.folder]) == .readAccess)
        #expect(fixture.insights.requestedDestination == nil)
        #expect(!fixture.insights.isScanningDisk)
        #expect(fixture.access.folders.isEmpty)
    }
    #endif

    @Test @MainActor func dropRefreshesAStaleApprovalForTheSameDirectory() async throws {
        let fixture = try DropFixture()
        defer { fixture.remove() }
        let originalID = try fixture.makeApprovalStale()

        #expect(await fixture.insights.mapDroppedFolder([fixture.folder]) == nil)
        #expect(fixture.access.folders.map(\.id) == [originalID])
        #expect(fixture.access.unavailableFolders.isEmpty)
        #expect(await RoomTestWait.until(timeout: .seconds(10)) { !fixture.insights.isScanningDisk })
        await fixture.insights.treeStore.flush()
    }

    @Test @MainActor func dropLeavesAReplacementAtTheSamePathForExplicitRenewal() async throws {
        let fixture = try DropFixture()
        defer { fixture.remove() }
        let originalID = try fixture.makeApprovalStale()
        try FileManager.default.moveItem(at: fixture.folder, to: fixture.root.appendingPathComponent("Renamed"))
        try FileManager.default.createDirectory(at: fixture.folder, withIntermediateDirectories: false)

        #expect(await fixture.insights.mapDroppedFolder([fixture.folder]) == .renewAccess)
        #expect(fixture.access.folders.isEmpty)
        #expect(fixture.access.unavailableFolders.map(\.id) == [originalID])
        #expect(fixture.insights.requestedDestination == nil)
        #expect(!fixture.insights.isScanningDisk)
    }

    @Test @MainActor func dropLeavesAnUnverifiedOldApprovalForExplicitRenewal() async throws {
        let fixture = try DropFixture()
        defer { fixture.remove() }
        let originalID = try fixture.makeApprovalStale(legacy: true)

        #expect(await fixture.insights.mapDroppedFolder([fixture.folder]) == .renewAccess)
        let unavailable = try #require(fixture.access.unavailableFolders.first)
        #expect(unavailable.id == originalID)
        #expect(fixture.access.folders.isEmpty)
        try fixture.access.renew(id: unavailable.id, approvedURL: fixture.folder)
        #expect(fixture.access.folders.map(\.id) == [originalID])
    }
}

@MainActor private final class DropFixture {
    let root: URL
    let folder: URL
    let access: RoomFileAccess
    let insights: RoomInsightsModel
    private let suite: String
    private let defaults: UserDefaults
    private static let staleBookmark = Data("Stale bookmark".utf8)

    init(freshBookmarkResolvesStale: Bool = false, bookmarkCreator: ((URL) throws -> Data)? = nil) throws {
        suite = roomTestSuite("RoomFolderDrop-\(UUID())")
        defaults = try #require(UserDefaults(suiteName: suite))
        root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        folder = root.appendingPathComponent("Example", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let folder = folder
        access = RoomFileAccess(defaults: defaults, bookmarkResolver: { data in
            if data == Self.staleBookmark { return RoomBookmarkResolution(url: folder, isStale: true) }
            var stale = false
            let url = try URL(resolvingBookmarkData: data, options: [.withSecurityScope, .withoutUI, .withoutMounting],
                              relativeTo: nil, bookmarkDataIsStale: &stale)
            return RoomBookmarkResolution(url: url, isStale: stale || freshBookmarkResolvesStale)
        }, bookmarkCreator: bookmarkCreator)
        insights = RoomInsightsModel(access: access,
            treeStore: RoomTreeStore(state: RoomStateStore(directory: root.appendingPathComponent("State"))),
            folderPicker: { _, _, _, _ in Issue.record("A drop should not open the picker."); return nil },
            diskFallbackConfiguration: { _, root in CacheConfiguration(roots: [], homeDirectory: root) },
            homeDirectory: root)
    }

    func makeApprovalStale(legacy: Bool = false) throws -> String {
        _ = try access.remember(folder)
        let id = try #require(access.folders.first?.id)
        let data = try #require(defaults.data(forKey: "RoomApprovedFolderBookmarks"))
        var records = try #require(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        records[0]["bookmark"] = Self.staleBookmark.base64EncodedString()
        if legacy { records[0]["identity"] = nil }
        defaults.set(try JSONSerialization.data(withJSONObject: records), forKey: "RoomApprovedFolderBookmarks")
        return id
    }

    func remove() {
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: root)
    }
}
