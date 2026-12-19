import Foundation

/// Finds the largest iCloud Drive files whose local download Finder can remove.
/// Read-only and time-limited. Desktop and Documents are left out so a look here
/// never asks for folder access the person has not given.
public enum CloudDownloadFinder {
    public struct File: Equatable, Sendable, Identifiable {
        public let url: URL
        public let bytes: Int64
        public var id: String { url.path }

        public init(url: URL, bytes: Int64) {
            self.url = url
            self.bytes = bytes
        }
        public var name: String { url.lastPathComponent }
    }

    public struct Result: Equatable, Sendable {
        public var files: [File] = []
        /// Every removable download found, not only the files listed.
        public var bytes: Int64 = 0
        /// The time limit or an unreadable folder stopped the look early.
        public var partial = false

        public init() {}
    }

    public static let smallest: Int64 = 20_000_000
    static let skipped: Set<String> = ["Desktop", "Documents"]

    public static func drive(home: URL) -> URL {
        home.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs", isDirectory: true)
    }

    @concurrent public static func find(in root: URL, limit: Int = 20, deadline: Date = Date().addingTimeInterval(8),
                                        pinned: @Sendable (URL) -> Bool? = CloudDownloadStatus.pinned) async -> Result {
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .totalFileAllocatedSizeKey,
                                      .isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey,
                                      .ubiquitousItemIsUploadedKey, .ubiquitousItemIsUploadingKey]
        var result = Result()
        let failed = LockedFlag()
        guard let walk = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys,
                                                        options: [.skipsPackageDescendants],
                                                        errorHandler: { _, _ in failed.set(); return true }) else {
            result.partial = true
            return result
        }
        var found: [File] = []
        while let url = walk.nextObject() as? URL {
            if Task.isCancelled || Date() > deadline { result.partial = true; break }
            if walk.level == 1, skipped.contains(url.lastPathComponent) { walk.skipDescendants(); continue }
            guard let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true,
                  values.isSymbolicLink != true, let size = values.totalFileAllocatedSize, Int64(size) >= smallest,
                  values.ubiquitousItemDownloadingStatus == .current else { continue }
            let status = CloudDownloadStatus.classify(ubiquitous: values.isUbiquitousItem,
                                                      downloading: values.ubiquitousItemDownloadingStatus,
                                                      uploaded: values.ubiquitousItemIsUploaded,
                                                      uploading: values.ubiquitousItemIsUploading,
                                                      pinned: pinned(url))
            guard status == .removable else { continue }
            found.append(File(url: url, bytes: Int64(size)))
            result.bytes += Int64(size)
        }
        result.partial = result.partial || failed.value
        result.files = Array(found.sorted { $0.bytes == $1.bytes ? $0.id < $1.id : $0.bytes > $1.bytes }.prefix(limit))
        return result
    }
}

private final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var raised = false
    func set() { lock.withLock { raised = true } }
    var value: Bool { lock.withLock { raised } }
}
