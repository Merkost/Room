import Darwin
import Foundation

public struct ReclaimEstimate: Equatable, Sendable {
    public let allocated: Int64
    public let comesBackNow: Int64
    public let complete: Bool

    public init(allocated: Int64, comesBackNow: Int64, complete: Bool) {
        self.allocated = allocated
        self.comesBackNow = comesBackNow
        self.complete = complete
    }

    public var holdsBack: Bool {
        comesBackNow < allocated / 2 && allocated - comesBackNow >= 100_000_000
    }
}

/// The space a file keeps to itself, measured from filesystem metadata.
public enum Reclaim {
    public static func privateBytes(of url: URL) -> Int64? {
        withParent(of: url) { parent, name in
            var directory = stat()
            guard !Task.isCancelled, fstat(parent, &directory) == 0,
                  let entry = status(parent, name), entry.st_dev == directory.st_dev,
                  let bytes = readPrivateBytes(parent, name),
                  let current = status(parent, name), sameEntry(entry, current) else { return nil }
            return bytes
        }
    }

    private static let options = UInt32(FSOPT_ATTR_CMN_EXTENDED | FSOPT_NOFOLLOW)
    package static let maximumOpenDirectories = 32

    private static func readPrivateBytes(_ parent: Int32, _ name: UnsafePointer<CChar>) -> Int64? {
        var attributes = attrlist()
        attributes.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        attributes.commonattr = UInt32(ATTR_CMN_RETURNED_ATTRS)
        attributes.forkattr = UInt32(ATTR_CMNEXT_PRIVATESIZE)

        // getattrlist packs the length and returned bitmaps immediately before the off_t.
        let bitmapOffset = MemoryLayout<UInt32>.size
        let sizeOffset = bitmapOffset + MemoryLayout<attribute_set_t>.size
        let length = sizeOffset + MemoryLayout<Int64>.size
        var buffer = [UInt8](repeating: 0, count: length)
        return buffer.withUnsafeMutableBytes { result in
            guard getattrlistat(parent, name, &attributes, result.baseAddress, result.count, UInt(options)) == 0,
                  result.loadUnaligned(as: UInt32.self) >= length,
                  result.loadUnaligned(fromByteOffset: bitmapOffset, as: attribute_set_t.self)
                    .forkattr & UInt32(ATTR_CMNEXT_PRIVATESIZE) != 0 else { return nil }
            let bytes = result.loadUnaligned(fromByteOffset: sizeOffset, as: Int64.self)
            return bytes >= 0 ? bytes : nil
        }
    }

    /// For a folder, visits at most `limit` entries beneath it on the same volume.
    /// Shared blocks can come back when every clone moves together, which this estimate cannot see.
    public static func estimate(_ url: URL, limit: Int) -> ReclaimEstimate? {
        estimate(url, limit: limit, privateBytes: readPrivateBytes)
    }

    package static func rootStatus(_ url: URL) -> stat? {
        withParent(of: url, status)
    }

    package static func estimate(_ url: URL, limit: Int, matching expected: stat) -> ReclaimEstimate? {
        estimate(url, limit: limit, matching: expected, privateBytes: readPrivateBytes)
    }

    static func estimate(_ url: URL, limit: Int, matching expected: stat? = nil,
                         privateBytes: (Int32, UnsafePointer<CChar>) -> Int64?) -> ReclaimEstimate? {
        guard limit > 0, !Task.isCancelled else { return nil }
        return withParent(of: url) { parent, name in
            guard let root = status(parent, name), expected.map({ sameEntry($0, root) }) != false,
                  let privateSize = privateBytes(parent, name), !Task.isCancelled else { return nil }
            let estimate: ReclaimEstimate?
            if root.st_mode & S_IFMT == S_IFDIR {
                estimate = folder(parent, name: name, root: root, limit: limit, privateBytes: privateBytes)
            } else {
                let allocated = allocation(root)
                let returning = root.st_nlink == 1 ? min(allocated, privateSize) : 0
                estimate = ReclaimEstimate(allocated: allocated, comesBackNow: returning, complete: true)
            }
            guard !Task.isCancelled, let current = status(parent, name), sameEntry(root, current) else { return nil }
            return estimate
        }
    }

    /// The directory descriptor and leaf name are borrowed for this call only.
    /// Both measurements and restores must reject links in any parent.
    static func withParent<T>(of url: URL, _ read: (Int32, UnsafePointer<CChar>) -> T?) -> T? {
        let path = url.path
        guard url.isFileURL, path.hasPrefix("/"), !path.utf8.contains(0) else { return nil }
        let components = path.split(separator: "/")
        guard !components.contains(where: { $0 == "." || $0 == ".." }) else { return nil }
        let flags = O_SEARCH | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
        var parent = open("/", flags)
        guard parent >= 0 else { return nil }
        defer { close(parent) }
        for component in components.dropLast() {
            if Task.isCancelled { return nil }
            let next = openat(parent, String(component), flags)
            guard next >= 0 else { return nil }
            close(parent)
            parent = next
            var opened = stat()
            guard fstat(parent, &opened) == 0, opened.st_flags & UInt32(SF_DATALESS) == 0 else { return nil }
        }
        return String(components.last ?? ".").withCString { read(parent, $0) }
    }

    private static func status(_ parent: Int32, _ name: UnsafePointer<CChar>) -> stat? {
        var info = stat()
        guard fstatat(parent, name, &info, AT_SYMLINK_NOFOLLOW) == 0,
              info.st_flags & UInt32(SF_DATALESS) == 0,
              info.st_mode & S_IFMT == S_IFREG || info.st_mode & S_IFMT == S_IFDIR else { return nil }
        return info
    }

    private static func sameEntry(_ before: stat, _ after: stat) -> Bool {
        before.st_dev == after.st_dev && before.st_ino == after.st_ino
            && before.st_nlink == after.st_nlink && before.st_blocks == after.st_blocks
            && before.st_mode == after.st_mode && before.st_flags == after.st_flags
            && before.st_ctimespec.tv_sec == after.st_ctimespec.tv_sec
            && before.st_ctimespec.tv_nsec == after.st_ctimespec.tv_nsec
    }

    private static func folder(_ parent: Int32, name: UnsafePointer<CChar>, root: stat, limit: Int,
                               privateBytes: (Int32, UnsafePointer<CChar>) -> Int64?) -> ReclaimEstimate? {
        guard let first = directory(parent, name: name, matching: root) else { return nil }
        var directories = [first]
        defer { for directory in directories { closedir(directory) } }
        var walk = FolderWalk(device: root.st_dev)
        var visited = 0
        while let current = directories.last, !Task.isCancelled {
            errno = 0
            guard let entry = readdir(current) else {
                if errno != 0 { walk.complete = false }
                closedir(directories.removeLast())
                continue
            }
            let canDescend = directories.count < maximumOpenDirectories
            let more = withUnsafePointer(to: &entry.pointee.d_name) { pointer in
                pointer.withMemoryRebound(to: CChar.self, capacity: MemoryLayout.size(ofValue: entry.pointee.d_name)) { name in
                    if strcmp(name, ".") == 0 || strcmp(name, "..") == 0 { return true }
                    guard visited < limit else { return false }
                    visited += 1
                    if let child = walk.visit(name, in: dirfd(current), canDescend: canDescend, privateBytes: privateBytes) {
                        directories.append(child)
                    }
                    return true
                }
            }
            if !more { walk.complete = false; break }
        }
        return Task.isCancelled ? nil : walk.estimate
    }

    private static func directory(_ parent: Int32, name: UnsafePointer<CChar>, matching expected: stat) -> UnsafeMutablePointer<DIR>? {
        let descriptor = openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        var opened = stat()
        if fstat(descriptor, &opened) == 0, sameEntry(expected, opened), let directory = fdopendir(descriptor) {
            return directory
        }
        close(descriptor)
        return nil
    }

    private struct FolderWalk {
        struct HardLinks {
            let total: Int
            var inside = 1
            let privateBytes: Int64
        }

        let device: dev_t
        var links: [ino_t: HardLinks] = [:]
        var allocated: Int64 = 0
        var returning: Int64 = 0
        var complete = true

        var estimate: ReclaimEstimate {
            let linked = links.values.filter { $0.inside == $0.total }.reduce(0) { $0 + $1.privateBytes }
            return ReclaimEstimate(allocated: allocated, comesBackNow: returning + linked, complete: complete)
        }

        mutating func visit(_ name: UnsafePointer<CChar>, in parent: Int32, canDescend: Bool,
                            privateBytes: (Int32, UnsafePointer<CChar>) -> Int64?) -> UnsafeMutablePointer<DIR>? {
            var info = stat()
            guard fstatat(parent, name, &info, AT_SYMLINK_NOFOLLOW) == 0,
                  info.st_dev == device, info.st_flags & UInt32(SF_DATALESS) == 0 else {
                complete = false
                return nil
            }
            switch info.st_mode & S_IFMT {
            case S_IFDIR:
                let child = canDescend ? Reclaim.directory(parent, name: name, matching: info) : nil
                if child == nil { complete = false }
                return child
            case S_IFREG:
                guard let size = privateBytes(parent, name),
                      let current = status(parent, name), sameEntry(info, current) else {
                    complete = false
                    return nil
                }
                count(info, privateSize: size)
            default:
                break
            }
            return nil
        }

        private mutating func count(_ info: stat, privateSize: Int64) {
            if var known = links[info.st_ino] {
                known.inside += 1
                if known.total != Int(info.st_nlink) { complete = false }
                links[info.st_ino] = known
                return
            }
            let bytes = allocation(info)
            allocated += bytes
            let counted = min(bytes, privateSize)
            if info.st_nlink == 1 {
                returning += counted
            } else {
                links[info.st_ino] = HardLinks(total: Int(info.st_nlink), privateBytes: counted)
            }
        }
    }

    private static func allocation(_ info: stat) -> Int64 {
        max(0, Int64(info.st_blocks)) * 512
    }
}
