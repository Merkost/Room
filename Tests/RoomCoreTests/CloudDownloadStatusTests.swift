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

struct CloudDownloadRecheckTests {
    typealias Finder = CloudDownloadFinder

    private static let available: Finder.Reader = { _ in (.removable, Finder.smallest) }

    private func samples(_ paths: [String]) throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        for path in paths {
            let file = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data([1, 2, 3]).write(to: file)
        }
        return root
    }

    @Test func aShortListKeepsTheFullTotalAndStableOrder() throws {
        let names = (1...30).map { String(format: "clip-%02d", $0) }
        let root = try samples(names.reversed())
        defer { try? FileManager.default.removeItem(at: root) }
        let read: Finder.Reader = { url in (.removable, Finder.smallest + (url.lastPathComponent == "clip-28" ? 1 : 0)) }
        let result = Finder.find(in: root, limit: 3, deadline: .distantFuture, read: read)
        #expect(!result.partial)
        #expect(result.files.map(\.name) == ["clip-28", "clip-01", "clip-02"])
        #expect(result.bytes == 30 * Finder.smallest + 1)
        for limit in [-1, 0] {
            let summary = Finder.find(in: root, limit: limit, deadline: .distantFuture, read: read)
            #expect(summary.files.isEmpty)
            #expect(summary.bytes == result.bytes)
        }
    }

    @Test func accountsForPartialReadsAndLeavesPrivateOrUnclearItemsOut() throws {
        let root = try samples(["Desktop/photo", "DOCUMENTS/budget", "Documents/notes", ".private/video",
                                "Media/Documents/inbox", "pinned", "uploading", "dataless", "small", "error", "local"])
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("other"),
                                                   withDestinationURL: root.appendingPathComponent("Desktop"))
        let result = Finder.find(in: root, limit: 20, deadline: .distantFuture, read: { url in
            switch url.lastPathComponent {
            case "local": return nil
            case "pinned": return (.pinned, Finder.smallest)
            case "uploading": return (.uploading, Finder.smallest)
            case "dataless": return (.notDownloaded, Finder.smallest)
            case "small": return (.removable, Finder.smallest - 1)
            case "error": throw CocoaError(.fileReadNoPermission)
            default: return (.removable, Finder.smallest)
            }
        })
        #expect(result.partial)
        #expect(result.files.map(\.name) == ["inbox"])
        #expect(result.bytes == Finder.smallest)
    }

    @Test func rechecksIdentityAndICloudStateEvenAtAnUnchangedPath() throws {
        let root = try samples(["clip"])
        defer { try? FileManager.default.removeItem(at: root) }
        let result = Finder.find(in: root, limit: 1, deadline: .distantFuture, read: Self.available)
        let file = try #require(result.files.first)
        #expect(Finder.stillRemovable(file, read: Self.available))
        #expect(!Finder.stillRemovable(.init(url: file.url, bytes: file.bytes), read: Self.available))
        let rejected: [Finder.Reader] = [
            { _ in (.pinned, file.bytes) }, { _ in (.uploading, file.bytes) }, { _ in (.notDownloaded, file.bytes) },
            { _ in nil }, { _ in throw CocoaError(.fileReadNoPermission) }, { _ in (.removable, file.bytes / 2) }
        ]
        for read in rejected { #expect(!Finder.stillRemovable(file, read: read)) }
        try Data([4, 5, 6]).write(to: file.url, options: .atomic)
        #expect(!Finder.stillRemovable(file, read: Self.available))
        let next = try #require(Finder.inspect(file.url, read: Self.available)?.download)
        try FileManager.default.removeItem(at: file.url)
        #expect(!Finder.stillRemovable(next, read: Self.available))
    }

    @Test func changingDuringTheCheckNeverProducesAFinderAction() throws {
        let root = try samples(["source"])
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("source")
        let inspection = Finder.inspect(file) { url in
            try Data([1, 2, 3]).write(to: url, options: .atomic)
            return (.removable, Finder.smallest)
        }
        #expect(inspection == nil)
        let link = root.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        #expect(Finder.inspect(link, read: Self.available) == nil)
        #expect(Finder.inspect(root, read: Self.available) == nil)
        try FileManager.default.linkItem(at: file, to: root.appendingPathComponent("hardlink"))
        #expect(Finder.inspect(file, read: Self.available) == nil)
        #expect(Finder.find(in: root, limit: 1, deadline: .distantFuture, read: Self.available).files.isEmpty)
    }

    @Test func cancelledScanDoesNotReturnAFinalCandidate() async throws {
        let root = try samples(["example"])
        defer { try? FileManager.default.removeItem(at: root) }
        let task = Task {
            Finder.find(in: root, limit: 1, deadline: .distantFuture, read: { _ in
                withUnsafeCurrentTask { $0?.cancel() }
                return (.removable, Finder.smallest)
            })
        }
        let result = await task.value
        #expect(result.partial)
        #expect(result.files.isEmpty)
    }
}
