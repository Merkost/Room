#if !ROOM_APP_STORE
import Darwin
import Foundation

/// Never merge, drop or invent attributes. Even equal data forks can carry different
/// Finder tags, quarantine state, security information or classic resource forks.
struct CopyShareMetadata: Hashable {
    let mode: mode_t
    let owner: uid_t
    let group: gid_t
    private let attributes: [Data: Data]

    init?(_ fd: Int32) {
        var info = stat()
        guard fstat(fd, &info) == 0, ExactCopyScanner.isLocalFile(info),
              info.st_flags == 0, info.st_mode & 0o7000 == 0, info.st_mode & S_IWUSR != 0,
              Self.noACL(fd), let values = Self.readAttributes(fd) else { return nil }
        mode = info.st_mode
        owner = info.st_uid
        group = info.st_gid
        attributes = values
    }

    private static func noACL(_ fd: Int32) -> Bool {
        errno = 0
        guard let acl = acl_get_fd_np(fd, ACL_TYPE_EXTENDED) else { return errno == ENOENT }
        acl_free(UnsafeMutableRawPointer(acl))
        return false
    }

    private static func readAttributes(_ fd: Int32) -> [Data: Data]? {
        let count = flistxattr(fd, nil, 0, 0)
        guard (0...16_384).contains(count) else { return nil }
        if count == 0 { return [:] }
        var names = [CChar](repeating: 0, count: count)
        guard flistxattr(fd, &names, count, 0) == count, names.last == 0 else { return nil }
        var values: [Data: Data] = [:]
        var budget = 128 * 1024
        for key in names.split(separator: 0) {
            let name = Array(key) + [0]
            let attribute = key.withUnsafeBytes { Data($0) }
            guard attribute != Data("com.apple.ResourceFork".utf8) else { return nil }
            let size = fgetxattr(fd, name, nil, 0, 0, 0)
            guard (0...budget).contains(size) else { return nil }
            var data = Data(count: size)
            guard data.withUnsafeMutableBytes({ fgetxattr(fd, name, $0.baseAddress, size, 0, 0) }) == size else { return nil }
            values[attribute] = data
            budget -= size
        }
        return values
    }
}

/// Preserve the destination's dates at full APFS precision. Reading can advance access
/// time. The filesystem change time and file ID necessarily change at replacement.
struct CopyShareDates {
    private static var request: attrlist {
        var request = attrlist()
        request.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        request.commonattr = UInt32(ATTR_CMN_CRTIME | ATTR_CMN_MODTIME | ATTR_CMN_ACCTIME | ATTR_CMN_BKUPTIME)
        return request
    }
    private let data: Data

    init?(_ fd: Int32) {
        var request = Self.request
        let count = 4 + 4 * MemoryLayout<timespec>.size
        var bytes = [UInt8](repeating: 0, count: count)
        guard fgetattrlist(fd, &request, &bytes, count, 0) == 0,
              bytes.withUnsafeBytes({ $0.loadUnaligned(as: UInt32.self) }) == count else { return nil }
        data = Data(bytes.dropFirst(4))
    }

    func apply(to fd: Int32) -> Bool {
        var request = Self.request
        var copy = data
        return copy.withUnsafeMutableBytes { fsetattrlist(fd, &request, $0.baseAddress, $0.count, 0) } == 0
            && Self(fd)?.data == data
    }

    func stillMatches(_ fd: Int32) -> Bool {
        guard let other = Self(fd) else { return false }
        let field = MemoryLayout<timespec>.size
        return other.data.prefix(2 * field) == data.prefix(2 * field) && other.data.suffix(field) == data.suffix(field)
    }
}
#endif
