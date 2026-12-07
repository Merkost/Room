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
}
