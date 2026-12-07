#if !ROOM_APP_STORE
import Darwin
import Foundation

struct AppFileIdentity: Hashable, Sendable {
    let device: dev_t
    let inode: ino_t

    init(_ info: stat) {
        device = info.st_dev
        inode = info.st_ino
    }
}

enum AppFiles {
    private static let directoryFlags = O_SEARCH | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC

    static func withoutDownloading<T>(_ body: () -> T) -> T? {
        let type = IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES
        let scope = IOPOL_SCOPE_THREAD
        let previous = getiopolicy_np(type, scope)
        guard previous >= 0, setiopolicy_np(type, scope, IOPOL_MATERIALIZE_DATALESS_FILES_OFF) == 0 else { return nil }
        defer { _ = setiopolicy_np(type, scope, previous) }
        return body()
    }

    static func isSystemPath(_ url: URL) -> Bool {
        url.roomLexicallyNormalized.pathComponents.dropFirst().first?.lowercased() == "system"
    }

    private static func isRealPath(_ url: URL) -> Bool {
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

    static func bundleInfo(_ url: URL, matching bundle: stat) -> [String: Any]? {
        withContents(of: url, matching: bundle) { contents in
            guard let data = fileData("Info.plist", in: contents, on: bundle.st_dev, limit: 1_000_000),
                  let plist = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any],
                  let executable = plist["CFBundleExecutable"] as? String, isComponent(executable) else { return nil }
            let macOS = openat(contents, "MacOS", directoryFlags)
            guard macOS >= 0 else { return nil }
            defer { close(macOS) }
            var info = stat()
            guard fstat(macOS, &info) == 0, isLocal(info, on: bundle.st_dev),
                  fstatat(macOS, executable, &info, AT_SYMLINK_NOFOLLOW) == 0,
                  isLocal(info, on: bundle.st_dev), info.st_mode & S_IFMT == S_IFREG,
                  info.st_mode & (S_IXUSR | S_IXGRP | S_IXOTH) != 0 else { return nil }
            return plist
        }
    }

    static func iconData(_ icon: String, in url: URL, matching bundle: stat) -> Data? {
        guard isComponent(icon) else { return nil }
        let name = (icon as NSString).pathExtension.isEmpty ? icon + ".icns" : icon
        guard name.lowercased().hasSuffix(".icns") else { return nil }
        return withContents(of: url, matching: bundle) { contents in
            let resources = openat(contents, "Resources", directoryFlags)
            guard resources >= 0 else { return nil }
            defer { close(resources) }
            var info = stat()
            guard fstat(resources, &info) == 0, isLocal(info, on: bundle.st_dev) else { return nil }
            return fileData(name, in: resources, on: bundle.st_dev, limit: 4_000_000)
        }
    }

    private static func isComponent(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/") && !name.contains("\0")
    }

    private static func withContents<T>(of url: URL, matching bundle: stat, _ body: (Int32) -> T?) -> T? {
        guard !Task.isCancelled else { return nil }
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
        guard fstat(contentsFD, &contents) == 0, isLocal(contents, on: bundle.st_dev),
              let result = body(contentsFD),
              fstatat(bundleFD, "Contents", &opened, AT_SYMLINK_NOFOLLOW) == 0,
              AppFileIdentity(opened) == AppFileIdentity(contents) else { return nil }
        return result
    }

    /// Plist and icon data come from bounded, local regular files inside the verified bundle.
    private static func fileData(_ name: String, in parent: Int32, on device: dev_t, limit: Int) -> Data? {
        var info = stat()
        guard fstatat(parent, name, &info, AT_SYMLINK_NOFOLLOW) == 0,
              isLocal(info, on: device), info.st_mode & S_IFMT == S_IFREG,
              (1...limit).contains(Int(info.st_size)) else { return nil }
        let descriptor = openat(parent, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? file.close() }
        var opened = stat()
        guard fstat(descriptor, &opened) == 0, AppFileIdentity(opened) == AppFileIdentity(info),
              isLocal(opened, on: device),
              let data = try? file.read(upToCount: limit + 1), data.count == info.st_size,
              fstatat(parent, name, &opened, AT_SYMLINK_NOFOLLOW) == 0,
              AppFileIdentity(opened) == AppFileIdentity(info), unchanged(opened, since: info) else { return nil }
        return data
    }

    /// Count local allocation once per inode. Leave the whole bundle out when its size is incomplete.
    static func allocatedBytes(_ url: URL, identity: AppFileIdentity) -> Int64? {
        guard !Task.isCancelled, let root = localDirectory(url, on: identity.device),
              AppFileIdentity(root) == identity else { return nil }
        var unread = false
        guard let walker = FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil,
            errorHandler: { _, _ in unread = true; return false }) else { return nil }
        var bytes: Int64 = 0
        var linked: Set<AppFileIdentity> = []
        for (index, entry) in walker.enumerated() {
            guard index < 100_000, !Task.isCancelled,
                  let child = entry as? URL, let info = metadata(child), isLocal(info, on: root.st_dev) else { return nil }
            switch info.st_mode & S_IFMT {
            case S_IFREG:
                if info.st_nlink == 1 || linked.insert(AppFileIdentity(info)).inserted {
                    bytes += max(0, Int64(info.st_blocks)) * 512
                }
            case S_IFDIR, S_IFLNK: break
            default: return nil
            }
        }
        guard !unread, !Task.isCancelled, let end = metadata(url), AppFileIdentity(end) == identity,
              unchanged(end, since: root) else { return nil }
        return bytes
    }

    private static func unchanged(_ info: stat, since previous: stat) -> Bool {
        info.st_ctimespec.tv_sec == previous.st_ctimespec.tv_sec && info.st_ctimespec.tv_nsec == previous.st_ctimespec.tv_nsec
    }
}
#endif
