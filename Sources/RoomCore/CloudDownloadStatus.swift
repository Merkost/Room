import Darwin
import Foundation

/// Whether a file's local copy can go while iCloud keeps it. Read-only: Room never
/// evicts anything itself, it only points to Finder's Remove Download.
public enum CloudDownloadStatus: Equatable, Sendable {
    /// Downloaded, current and fully uploaded. Finder's Remove Download keeps it in iCloud.
    case removable
    /// The person chose Keep Downloaded.
    case pinned
    /// Changes have not reached iCloud yet.
    case uploading
    /// Already only in iCloud.
    case notDownloaded

    public var words: String {
        switch self {
        case .removable: "In iCloud · downloaded"
        case .pinned: "In iCloud · kept downloaded"
        case .uploading: "In iCloud · still uploading"
        case .notDownloaded: "In iCloud · not downloaded"
        }
    }

    /// nil is unknown, and unknown is never offered.
    public static func classify(ubiquitous: Bool?, downloading: URLUbiquitousItemDownloadingStatus?,
                                uploaded: Bool?, uploading: Bool?, pinned: Bool?) -> Self? {
        guard ubiquitous == true, let downloading else { return nil }
        if downloading == .notDownloaded { return .notDownloaded }
        guard downloading == .current, let pinned else { return nil }
        if pinned { return .pinned }
        if uploading == true || uploaded == false { return .uploading }
        guard uploaded == true, uploading == false else { return nil }
        return .removable
    }

    @concurrent public static func read(_ url: URL) async -> Self? {
        guard url.isFileURL else { return nil }
        let keys: Set<URLResourceKey> = [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey,
                                         .ubiquitousItemIsUploadedKey, .ubiquitousItemIsUploadingKey]
        guard let values = try? url.resourceValues(forKeys: keys), values.isUbiquitousItem == true else { return nil }
        return classify(ubiquitous: values.isUbiquitousItem, downloading: values.ubiquitousItemDownloadingStatus,
                        uploaded: values.ubiquitousItemIsUploaded, uploading: values.ubiquitousItemIsUploading,
                        pinned: pinned(url))
    }

    /// Keep Downloaded is recorded as a File Provider extended attribute.
    /// A list that cannot be read is unknown, not "not pinned".
    public static func pinned(_ url: URL) -> Bool? {
        url.withUnsafeFileSystemRepresentation { path -> Bool? in
            guard let path else { return nil }
            let size = listxattr(path, nil, 0, XATTR_NOFOLLOW)
            guard size >= 0 else { return nil }
            guard size > 0 else { return false }
            var buffer = [CChar](repeating: 0, count: size)
            guard listxattr(path, &buffer, size, XATTR_NOFOLLOW) == size else { return nil }
            let names = buffer.split(separator: 0).map { String(decoding: $0.map(UInt8.init(bitPattern:)), as: UTF8.self) }
            return names.contains { $0.hasPrefix("com.apple.fileprovider.pinned") }
        }
    }
}
