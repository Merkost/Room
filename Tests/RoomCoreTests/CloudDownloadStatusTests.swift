import Foundation
import Testing
@testable import RoomCore

/// Room only points to Finder's Remove Download for files iCloud already holds in full.
struct CloudDownloadStatusTests {
    @Test func onlyCurrentUploadedUnpinnedFilesAreRemovable() {
        func classify(_ ubiquitous: Bool? = true, downloading: URLUbiquitousItemDownloadingStatus? = .current,
                      uploaded: Bool? = true, uploading: Bool? = false, pinned: Bool? = false) -> CloudDownloadStatus? {
            CloudDownloadStatus.classify(ubiquitous: ubiquitous, downloading: downloading,
                                         uploaded: uploaded, uploading: uploading, pinned: pinned)
        }
        #expect(classify() == .removable)
        #expect(classify(pinned: true) == .pinned)
        #expect(classify(uploading: true) == .uploading)
        #expect(classify(uploaded: false) == .uploading)
        #expect(classify(downloading: .notDownloaded) == .notDownloaded)
        // Unknown is never offered.
        #expect(classify(false) == nil)
        #expect(classify(nil) == nil)
        #expect(classify(downloading: nil) == nil)
        #expect(classify(downloading: .downloaded) == nil)
        #expect(classify(pinned: nil) == nil)
        #expect(classify(uploaded: nil) == nil)
        #expect(classify(uploading: nil) == nil)
    }

    @Test func aLocalFileIsNotInICloud() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("local.bin")
        try Data([1, 2, 3]).write(to: file)
        #expect(await CloudDownloadStatus.read(file) == nil)
        #expect(CloudDownloadStatus.pinned(file) == false)
    }
}

struct CloudDownloadFinderTests {
    @Test func localFilesAndSkippedFoldersAreNeverListed() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let documents = root.appendingPathComponent("Documents", isDirectory: true)
        try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let big = Data(count: Int(CloudDownloadFinder.smallest) + 1)
        try big.write(to: root.appendingPathComponent("local.mov"))
        try big.write(to: documents.appendingPathComponent("inside.mov"))
        let result = await CloudDownloadFinder.find(in: root, pinned: { _ in false })
        #expect(result.files.isEmpty)
        #expect(result.bytes == 0)
        #expect(!result.partial)
        let late = await CloudDownloadFinder.find(in: root, deadline: .distantPast)
        #expect(late.partial)
    }

    @Test func drivePathIsICloudDrive() {
        let home = URL(fileURLWithPath: "/Users/example", isDirectory: true)
        #expect(CloudDownloadFinder.drive(home: home).path == "/Users/example/Library/Mobile Documents/com~apple~CloudDocs")
    }
}
