import CryptoKit
import Darwin
import Foundation

/// A batch of *metadata*, never file contents. A short-lived, in-memory proof can only cover a folder
/// made entirely of ordinary, unlinked local files. Any unsupported field makes the walker read it normally.
nonisolated struct DiskRefreshSignature: Equatable, Sendable {
    let files: Int
    private let digest: SHA256.Digest

    static func read(directory: Int32, device: UInt64) -> Self? {
        // An independent descriptor keeps the full walk's directory offset intact.
        let fd = openat(directory, ".", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var request = attrlist()
        request.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        func bits(_ fields: [Int64]) -> attrgroup_t { fields.reduce(0) { $0 | attrgroup_t(truncatingIfNeeded: $1) } }
        request.commonattr = bits([Int64(ATTR_CMN_RETURNED_ATTRS), Int64(ATTR_CMN_NAME), Int64(ATTR_CMN_DEVID),
            Int64(ATTR_CMN_OBJTYPE), Int64(ATTR_CMN_MODTIME), Int64(ATTR_CMN_CHGTIME), Int64(ATTR_CMN_ACCESSMASK),
            Int64(ATTR_CMN_FLAGS), Int64(ATTR_CMN_FILEID)])
        request.fileattr = bits([Int64(ATTR_FILE_LINKCOUNT), Int64(ATTR_FILE_TOTALSIZE), Int64(ATTR_FILE_ALLOCSIZE),
                                 Int64(ATTR_FILE_DATALENGTH)])
        let capacity = 128 * 1024
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: capacity, alignment: 16)
        defer { buffer.deallocate() }
        var hash = SHA256()
        var files = 0
        while !Task.isCancelled {
            // Zero record padding too. FSOPT_PACK_INVAL_ATTRS gives fixed field offsets even on an unsupported volume.
            memset(buffer, 0, capacity)
            let count = getattrlistbulk(fd, &request, buffer, capacity, UInt64(FSOPT_PACK_INVAL_ATTRS))
            guard count >= 0 else { return nil }
            if count == 0 { return files > 0 ? Self(files: files, digest: hash.finalize()) : nil }
            var offset = 0
            for _ in 0..<count {
                // Length, returned field masks, name reference, device, type, two timespecs, mode, flags,
                // file ID, link count, total bytes, allocated bytes, data length and variable name bytes.
                let fixed = 116
                guard offset <= capacity - fixed else { return nil }
                let record = buffer.advanced(by: offset)
                func word(_ i: Int) -> UInt32 { record.loadUnaligned(fromByteOffset: i, as: UInt32.self) }
                let size = Int(word(0)), name = 24 + Int(word(24)), length = Int(word(28))
                guard size > fixed, size <= capacity - offset, name >= fixed, name <= size, length > 1, length <= size - name,
                      word(4) & request.commonattr == request.commonattr, word(16) & request.fileattr == request.fileattr,
                      UInt64(word(32)) == device, word(36) == 1, word(76) & UInt32(SF_DATALESS) == 0,
                      word(88) == 1 else { return nil }
                offset += size
            }
            hash.update(bufferPointer: UnsafeRawBufferPointer(start: buffer, count: offset))
            files += Int(count)
        }
        return nil
    }
}
