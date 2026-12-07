import Darwin
import Foundation
import RoomCore

nonisolated enum RoomPreviewEligibility {
    struct FileVersion: Hashable, Sendable {
        let device: dev_t
        let inode: ino_t
        let seconds: Int
        let nanoseconds: Int
    }

    enum Item {
        case folder
        case file(FileVersion)
        case unavailable
    }

    static func canRead(_ url: URL) -> Bool {
        canRead(url, readStat: readStat)
    }

    static func canRead(_ url: URL, readStat: (URL) -> stat?) -> Bool {
        if case .file = item(at: url, readStat: readStat) { return true }
        return false
    }

    /// Looking is never a reason for macOS to fetch a cloud file or folder.
    static func item(at url: URL, readStat: (URL) -> stat? = readStat) -> Item {
        (try? withoutDatalessMaterialization { localItem(at: url, readStat: readStat) }) ?? .unavailable
    }

    private static func localItem(at url: URL, readStat: (URL) -> stat?) -> Item {
        guard url.isFileURL, let info = readStat(url) else { return .unavailable }
        let kind = info.st_mode & mode_t(S_IFMT)
        if kind == mode_t(S_IFDIR) { return .folder }
        guard kind == mode_t(S_IFREG), info.st_flags & UInt32(SF_DATALESS) == 0 else { return .unavailable }

        // Use a fresh URL so eligibility never depends on previously cached cloud metadata.
        let file = URL(filePath: url.path, directoryHint: .notDirectory)
        guard let values = try? file.resourceValues(forKeys: [.isReadableKey, .isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey]),
              values.isReadable == true else { return .unavailable }
        // A stale local iCloud copy can be refreshed on access. Preview only a current one.
        if values.isUbiquitousItem == true, values.ubiquitousItemDownloadingStatus != .current { return .unavailable }

        return .file(FileVersion(device: info.st_dev, inode: info.st_ino,
                                 seconds: info.st_mtimespec.tv_sec, nanoseconds: info.st_mtimespec.tv_nsec))
    }

    private static func readStat(_ url: URL) -> stat? {
        url.withUnsafeFileSystemRepresentation { path in
            guard let path else { return nil }
            var info = stat()
            return lstat(path, &info) == 0 ? info : nil
        }
    }
}

nonisolated struct RoomPreviewTarget: Hashable, Sendable {
    struct File: Sendable {
        let access: RoomPreviewAccess
        let version: RoomPreviewEligibility.FileVersion
        var url: URL { access.url }
    }

    let url: URL
    let scope: URL?

    @MainActor init?(url: URL?, hide: RoomHideState) {
        guard !hide.isOn, let url, url.isFileURL else { return nil }
        let scope = RoomFileAccess.shared.scope(for: url)
        #if ROOM_APP_STORE
        guard scope != nil else { return nil }
        #endif
        self.url = url
        self.scope = scope
    }

    @concurrent func openIfEligible() async -> File? {
        guard !Task.isCancelled, let access = RoomPreviewAccess(url: url, scope: scope),
              case .file(let version) = RoomPreviewEligibility.item(at: url), !Task.isCancelled else { return nil }
        return File(access: access, version: version)
    }
}

/// Keeps the existing read-only folder approval open for the lifetime of a preview operation.
nonisolated final class RoomPreviewAccess: Sendable {
    let url: URL
    private let heldScope: URL?

    init?(url: URL, scope: URL?) {
        self.url = url
        if let scope, scope.startAccessingSecurityScopedResource() {
            heldScope = scope
        } else {
            #if ROOM_APP_STORE
            if scope != nil { return nil }
            #endif
            heldScope = nil
        }
    }

    deinit { heldScope?.stopAccessingSecurityScopedResource() }
}
