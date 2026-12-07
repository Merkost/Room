#if !ROOM_APP_STORE
import Darwin
import Foundation

struct AppFileIdentity: Codable, Equatable, Sendable {
    let device: UInt64
    let inode: UInt64

    init(_ info: stat) {
        device = UInt64(info.st_dev)
        inode = UInt64(info.st_ino)
    }
}

struct InstalledAppLocation: Codable, Equatable, Sendable {
    let root: AppFileIdentity
    let parent: AppFileIdentity
}

enum AppFiles {
    static func isSystemPath(_ url: URL) -> Bool {
        url.roomLexicallyNormalized.pathComponents.dropFirst().first?.lowercased() == "system"
    }

    static func isRealPath(_ url: URL) -> Bool {
        guard url.isFileURL, url.host?.isEmpty != false, url.path == url.roomLexicallyNormalized.path,
              let real = realpath(url.path, nil) else { return false }
        defer { free(real) }
        return String(cString: real) == url.path
    }

    static func metadata(_ url: URL) -> stat? {
        var info = stat()
        return lstat(url.path, &info) == 0 ? info : nil
    }

    static func isLocal(_ info: stat, on device: dev_t) -> Bool {
        info.st_dev == device && info.st_flags & UInt32(SF_DATALESS) == 0
    }

    static func localDirectory(_ url: URL, on device: dev_t) -> stat? {
        guard let info = metadata(url), info.st_mode & S_IFMT == S_IFDIR,
              isLocal(info, on: device), isRealPath(url) else { return nil }
        return info
    }

    static func plainDirectory(_ url: URL, on device: dev_t) -> Bool? {
        guard localDirectory(url, on: device) != nil,
              let values = try? url.resourceValues(forKeys: [.isAliasFileKey, .isPackageKey]),
              let alias = values.isAliasFile, let package = values.isPackage else { return nil }
        return !alias && !package
    }

    /// A standard bundle's Info.plist is its metadata. Read only a bounded, local, regular file.
    static func bundleInfo(_ url: URL, matching bundle: stat) -> [String: Any]? {
        let directoryFlags = O_SEARCH | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
        let bundleFD = open(url.path, directoryFlags)
        guard bundleFD >= 0 else { return nil }
        defer { close(bundleFD) }
        var opened = stat()
        guard fstat(bundleFD, &opened) == 0, AppFileIdentity(opened) == AppFileIdentity(bundle),
              isLocal(opened, on: bundle.st_dev) else { return nil }
        let contentsFD = openat(bundleFD, "Contents", directoryFlags)
        guard contentsFD >= 0 else { return nil }
        defer { close(contentsFD) }
        var contents = stat()
        var info = stat()
        guard fstat(contentsFD, &contents) == 0, isLocal(contents, on: bundle.st_dev),
              fstatat(contentsFD, "Info.plist", &info, AT_SYMLINK_NOFOLLOW) == 0,
              isLocal(info, on: bundle.st_dev), info.st_mode & S_IFMT == S_IFREG,
              (1...1_000_000).contains(info.st_size) else { return nil }
        let descriptor = openat(contentsFD, "Info.plist", O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? file.close() }
        guard fstat(descriptor, &opened) == 0, AppFileIdentity(opened) == AppFileIdentity(info),
              opened.st_mode & S_IFMT == S_IFREG, isLocal(opened, on: bundle.st_dev),
              let data = try? file.read(upToCount: 1_000_001), data.count == info.st_size,
              fstatat(contentsFD, "Info.plist", &opened, AT_SYMLINK_NOFOLLOW) == 0,
              AppFileIdentity(opened) == AppFileIdentity(info),
              opened.st_ctimespec.tv_sec == info.st_ctimespec.tv_sec,
              opened.st_ctimespec.tv_nsec == info.st_ctimespec.tv_nsec,
              fstatat(bundleFD, "Contents", &opened, AT_SYMLINK_NOFOLLOW) == 0,
              AppFileIdentity(opened) == AppFileIdentity(contents) else { return nil }
        return (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
    }

    /// Count allocated local file blocks. Hard-linked files can keep those blocks after a move.
    /// Unknown subtrees, mounts and placeholders make the measurement unusable.
    static func allocatedBytes(_ url: URL, identity: AppFileIdentity) -> Int64? {
        guard !Task.isCancelled, let root = metadata(url), AppFileIdentity(root) == identity,
              isRealPath(url), isLocal(root, on: root.st_dev) else { return nil }
        if root.st_mode & S_IFMT == S_IFREG { return allocation(root) }
        guard root.st_mode & S_IFMT == S_IFDIR else { return nil }
        var unread = false
        guard let walker = FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil,
            errorHandler: { _, _ in unread = true; return false }) else { return nil }
        var bytes: Int64 = 0
        for (index, entry) in walker.enumerated() {
            guard index < FolderTrashEngine.walkLimit, !Task.isCancelled,
                  let child = entry as? URL, let info = metadata(child), isLocal(info, on: root.st_dev) else { return nil }
            switch info.st_mode & S_IFMT {
            case S_IFREG: bytes += allocation(info)
            case S_IFDIR, S_IFLNK: break
            default: return nil
            }
        }
        guard !unread, !Task.isCancelled, let end = metadata(url), AppFileIdentity(end) == identity,
              end.st_ctimespec.tv_sec == root.st_ctimespec.tv_sec,
              end.st_ctimespec.tv_nsec == root.st_ctimespec.tv_nsec else { return nil }
        return bytes
    }

    private static func allocation(_ info: stat) -> Int64 {
        info.st_nlink == 1 ? max(0, Int64(info.st_blocks)) * 512 : 0
    }
}
#endif
