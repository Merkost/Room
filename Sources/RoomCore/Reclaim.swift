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
        guard url.isFileURL else { return nil }
        return privateBytes { attributes, buffer in
            getattrlist(url.path, &attributes, buffer.baseAddress, buffer.count, options)
        }
    }

    private static let options = UInt32(FSOPT_ATTR_CMN_EXTENDED | FSOPT_NOFOLLOW)

    private static func privateBytes(_ read: (inout attrlist, UnsafeMutableRawBufferPointer) -> Int32) -> Int64? {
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
            guard read(&attributes, result) == 0,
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
        estimate(url, limit: limit, privateBytes: privateBytes(of:))
    }

    static func estimate(_ url: URL, limit: Int, privateBytes: (URL) -> Int64?) -> ReclaimEstimate? {
        guard limit > 0, !Task.isCancelled, url.isFileURL else { return nil }
        var root = stat()
        guard lstat(url.path, &root) == 0, root.st_flags & UInt32(SF_DATALESS) == 0,
              let privateSize = privateBytes(url), !Task.isCancelled else { return nil }
        switch root.st_mode & S_IFMT {
        case S_IFREG:
            let allocated = allocation(root)
            let returning = root.st_nlink == 1 ? min(allocated, privateSize) : 0
            return ReclaimEstimate(allocated: allocated, comesBackNow: returning, complete: true)
        case S_IFDIR:
            return folder(url, root: root, limit: limit)
        default:
            return nil
        }
    }

    private static func folder(_ url: URL, root: stat, limit: Int) -> ReclaimEstimate? {
        guard let first = url.path.withCString({ directory(AT_FDCWD, name: $0, matching: root) }) else { return nil }
        // Stream entries so the bound applies even when one directory has many children.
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
            let more = withUnsafePointer(to: &entry.pointee.d_name) { pointer in
                pointer.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { name in
                    if strcmp(name, ".") == 0 || strcmp(name, "..") == 0 { return true }
                    guard visited < limit else { return false }
                    visited += 1
                    if let child = walk.visit(name, in: dirfd(current)) { directories.append(child) }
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
        if fstat(descriptor, &opened) == 0, opened.st_dev == expected.st_dev, opened.st_ino == expected.st_ino,
           opened.st_flags & UInt32(SF_DATALESS) == 0, let directory = fdopendir(descriptor) {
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

        mutating func visit(_ name: UnsafePointer<CChar>, in parent: Int32) -> UnsafeMutablePointer<DIR>? {
            var info = stat()
            guard fstatat(parent, name, &info, AT_SYMLINK_NOFOLLOW) == 0,
                  info.st_dev == device, info.st_flags & UInt32(SF_DATALESS) == 0 else {
                complete = false
                return nil
            }
            switch info.st_mode & S_IFMT {
            case S_IFDIR:
                let child = Reclaim.directory(parent, name: name, matching: info)
                if child == nil { complete = false }
                return child
            case S_IFREG:
                count(info, name: name, parent: parent)
            default:
                break
            }
            return nil
        }

        private mutating func count(_ info: stat, name: UnsafePointer<CChar>, parent: Int32) {
            if var known = links[info.st_ino] {
                known.inside += 1
                if known.total != Int(info.st_nlink) { complete = false }
                links[info.st_ino] = known
                return
            }
            let bytes = allocation(info)
            allocated += bytes
            let size = privateBytes { attributes, buffer in
                getattrlistat(parent, name, &attributes, buffer.baseAddress, buffer.count, UInt(options))
            }
            if size == nil { complete = false }
            let counted = min(bytes, size ?? 0)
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
