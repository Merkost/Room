import Darwin
import Foundation

/// A read-only, time-limited look for downloaded files. Desktop and Documents are
/// excluded so that opening a plan never asks for access to either folder.
public enum CloudDownloadFinder {
    public struct File: Equatable, Sendable, Identifiable {
        public let url: URL
        public let bytes: Int64
        let identity: FileIdentity?
        public var id: String { url.path }
        public var name: String { url.lastPathComponent }

        public init(url: URL, bytes: Int64) {
            self.init(url: url, bytes: bytes, identity: nil)
        }

        init(url: URL, bytes: Int64, identity: FileIdentity?) {
            self.url = url
            self.bytes = bytes
            self.identity = identity
        }
    }

    public struct Inspection: Equatable, Sendable {
        public let status: CloudDownloadStatus
        /// Present only for a current, uploaded, unpinned copy on this Mac.
        public let download: File?
    }

    public struct Result: Equatable, Sendable {
        public var files: [File] = []
        /// Includes downloads beyond the display limit.
        public var bytes: Int64 = 0
        public var partial = false

        public init() {}

        mutating func include(_ file: File, limit: Int) {
            let (sum, overflow) = bytes.addingReportingOverflow(file.bytes)
            bytes = overflow ? .max : sum
            partial = partial || overflow
            guard limit > 0 else { return }
            // Keep only the largest rows, breaking ties by path for a stable list.
            let index = files.firstIndex { $0.bytes < file.bytes || ($0.bytes == file.bytes && $0.id > file.id) }
                ?? files.endIndex
            guard index < limit else { return }
            if files.count == limit { files.removeLast() }
            files.insert(file, at: index)
        }
    }

    public static let smallest: Int64 = 20_000_000
    static let skipped: Set<RoomProtectionPath> = [RoomProtectionPath("Desktop"), RoomProtectionPath("Documents")]

    public static func drive(home: URL) -> URL {
        home.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs", isDirectory: true)
    }

    /// Read the current state independently of any resource values cached by the enumerator.
    @concurrent public static func inspect(_ url: URL) async -> Inspection? {
        inspect(url, read: metadata)
    }

    @concurrent public static func stillRemovable(_ file: File) async -> Bool {
        stillRemovable(file, read: metadata)
    }

    typealias Metadata = (status: CloudDownloadStatus, bytes: Int64)
    typealias Reader = @Sendable (URL) throws -> Metadata?

    static func stillRemovable(_ file: File, read: Reader) -> Bool {
        guard file.identity != nil, !Task.isCancelled else { return false }
        return inspect(file.url, read: read)?.download == file && !Task.isCancelled
    }

    static func inspect(_ url: URL, read: Reader) -> Inspection? {
        try? withoutDatalessMaterialization {
            guard !Task.isCancelled, valid(url), let info = AppFiles.metadata(url),
                  info.st_mode & S_IFMT == S_IFREG else { return nil }
            let fresh = URL(fileURLWithPath: url.path, isDirectory: false)
            return try inspect(fresh, info: info, read: read)
        }
    }

    private static func inspect(_ url: URL, info: stat, read: Reader) throws -> Inspection? {
        guard let data = try read(url), !Task.isCancelled else { return nil }
        guard data.status == .removable else { return Inspection(status: data.status, download: nil) }
        guard data.bytes > 0, info.st_nlink == 1, info.st_flags & UInt32(SF_DATALESS) == 0,
              let current = AppFiles.metadata(url), current.st_flags & UInt32(SF_DATALESS) == 0,
              FileIdentity(current) == FileIdentity(info) else { return nil }
        let file = File(url: url, bytes: data.bytes, identity: FileIdentity(info))
        return Inspection(status: .removable, download: file)
    }

    private static func valid(_ url: URL) -> Bool {
        url.isFileURL && url.host?.isEmpty != false && !url.path.utf8.contains(0)
            && url.path == url.roomLexicallyNormalized.path
    }

    private static func metadata(_ url: URL) throws -> Metadata? {
        try metadata(url, minimum: 0, pinned: CloudDownloadStatus.pinned)
    }

    private static func metadata(_ url: URL, minimum: Int64, pinned: (URL) -> Bool?) throws -> Metadata? {
        let size = try url.resourceValues(forKeys: [.totalFileAllocatedSizeKey]).totalFileAllocatedSize
        let bytes = Int64(size ?? 0)
        guard bytes >= minimum, !Task.isCancelled else { return nil }
        let values = try url.resourceValues(forKeys: [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey,
            .ubiquitousItemIsUploadedKey, .ubiquitousItemIsUploadingKey, .ubiquitousItemHasUnresolvedConflictsKey,
            .isAliasFileKey])
        guard values.isUbiquitousItem == true, values.isAliasFile != true,
              values.ubiquitousItemHasUnresolvedConflicts != true, !Task.isCancelled,
              let status = CloudDownloadStatus.classify(ubiquitous: values.isUbiquitousItem,
                  downloading: values.ubiquitousItemDownloadingStatus, uploaded: values.ubiquitousItemIsUploaded,
                  uploading: values.ubiquitousItemIsUploading,
                  pinned: values.ubiquitousItemDownloadingStatus == .current ? pinned(url) : nil) else { return nil }
        return (status, bytes)
    }

    @concurrent public static func find(in root: URL, limit: Int = 20, deadline: Date = Date().addingTimeInterval(8),
                                        pinned: @Sendable (URL) -> Bool? = CloudDownloadStatus.pinned) async -> Result {
        find(in: root, limit: limit, deadline: deadline) { try metadata($0, minimum: smallest, pinned: pinned) }
    }

    static func find(in root: URL, limit: Int, deadline: Date, read: Reader) -> Result {
        var result = Result()
        let failed = LockedFlag()
        do {
            try withoutDatalessMaterialization {
                guard !Task.isCancelled, Date() < deadline, valid(root), let top = AppFiles.metadata(root),
                      top.st_mode & S_IFMT == S_IFDIR, top.st_flags & UInt32(SF_DATALESS) == 0,
                      let walk = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.totalFileAllocatedSizeKey],
                          options: [.skipsHiddenFiles, .skipsPackageDescendants],
                          errorHandler: { _, _ in failed.set(); return !Task.isCancelled && Date() < deadline }) else {
                    result.partial = true
                    return
                }
                while !Task.isCancelled, Date() < deadline, let url = walk.nextObject() as? URL {
                    if walk.level == 1, skipped.contains(RoomProtectionPath(url.lastPathComponent)) {
                        walk.skipDescendants()
                        continue
                    }
                    guard let info = AppFiles.metadata(url) else { result.partial = true; walk.skipDescendants(); continue }
                    guard AppFiles.isLocal(info, on: top.st_dev) else { walk.skipDescendants(); continue }
                    guard info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1 else { continue }
                    do {
                        if let file = try inspect(url, info: info, read: read)?.download, file.bytes >= smallest {
                            result.include(file, limit: limit)
                        }
                    } catch { result.partial = true }
                }
            }
        } catch { result.partial = true }
        result.partial = result.partial || failed.value || Task.isCancelled || Date() >= deadline
        return result
    }
}

private final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var raised = false
    func set() { lock.withLock { raised = true } }
    var value: Bool { lock.withLock { raised } }
}
