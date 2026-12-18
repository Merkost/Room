#if !ROOM_APP_STORE
import Darwin
import Foundation

/// Read the allocation and clone identity from one open file. A missing attribute is
/// unknown. Logical size, sparse holes and blocks held by other clones aren't savings.
struct CopyShareStorage: Equatable, Sendable {
    let privateBytes: Int64
    let cloneID: UInt64
    let references: UInt32

    init?(_ fd: Int32) {
        var volume = statfs()
        guard fstatfs(fd, &volume) == 0, volume.f_flags & UInt32(MNT_LOCAL) != 0,
              volume.f_flags & UInt32(MNT_RDONLY) == 0,
              withUnsafeBytes(of: volume.f_fstypename, { $0.prefix(5).elementsEqual("apfs\0".utf8) }) else { return nil }

        var request = attrlist()
        request.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        request.commonattr = UInt32(ATTR_CMN_RETURNED_ATTRS)
        let wanted = UInt32(ATTR_CMNEXT_PRIVATESIZE | ATTR_CMNEXT_CLONEID | ATTR_CMNEXT_CLONE_REFCNT)
        request.forkattr = wanted
        // getattrlist packs the results in bit order, on four-byte boundaries.
        let offset = MemoryLayout<UInt32>.size + MemoryLayout<attribute_set_t>.size
        let count = offset + 20
        var buffer = [UInt8](repeating: 0, count: count)
        guard fgetattrlist(fd, &request, &buffer, count, UInt32(FSOPT_ATTR_CMN_EXTENDED)) == 0 else { return nil }
        let fields = buffer.withUnsafeBytes { data -> (Int64, UInt64, UInt32)? in
            guard data.loadUnaligned(as: UInt32.self) == count,
                  data.loadUnaligned(fromByteOffset: 4, as: attribute_set_t.self).forkattr == wanted else { return nil }
            return (data.loadUnaligned(fromByteOffset: offset, as: Int64.self),
                    data.loadUnaligned(fromByteOffset: offset + 8, as: UInt64.self),
                    data.loadUnaligned(fromByteOffset: offset + 16, as: UInt32.self))
        }
        guard let (bytes, id, refs) = fields, bytes >= 0, id != 0, refs > 0 else { return nil }
        privateBytes = bytes
        cloneID = id
        references = refs
    }

    func canReplace(_ file: ExactCopyFile) -> Bool {
        references == 1 && privateBytes > 0 && privateBytes == file.allocatedBytes && privateBytes == file.privateBytes
    }
}

struct CopyShareCandidate {
    let file: ExactCopyFile
    let storage: CopyShareStorage
    let metadata: CopyShareMetadata
}

extension ExactCopyFile {
    func sharingMatch(_ info: stat) -> Bool {
        matches(info) && info.st_flags == 0 && info.st_mode & 0o7000 == 0 && info.st_mode & S_IWUSR != 0
    }

    func sharingCandidate() -> CopyShareCandidate? {
        let fd = open(url.roomWithoutSystemAliases.path, O_RDONLY | O_NOFOLLOW_ANY | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var now = stat()
        guard fstat(fd, &now) == 0, sharingMatch(now),
              let storage = CopyShareStorage(fd), storage.privateBytes == privateBytes,
              let metadata = CopyShareMetadata(fd),
              fstat(fd, &now) == 0, sharingMatch(now) else { return nil }
        return CopyShareCandidate(file: self, storage: storage, metadata: metadata)
    }
}
#endif
