import Darwin
import Foundation

final class DiskOpenDirectory: Sendable {
    let descriptor: Int32

    init(_ descriptor: Int32) { self.descriptor = descriptor }

    deinit { close(descriptor) }

    func metadata() -> DiskMetadata? {
        var info = stat()
        return fstat(descriptor, &info) == 0 ? DiskMetadata(info) : nil
    }

    func volumeUUID() -> String? {
        var request = attrlist()
        request.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        request.volattr = ATTR_VOL_INFO | UInt32(ATTR_VOL_UUID)
        // A length word and a 16-byte UUID, from the already verified directory descriptor.
        return withUnsafeTemporaryAllocation(byteCount: 20, alignment: 4) { buffer in
            guard fgetattrlist(descriptor, &request, buffer.baseAddress, buffer.count, 0) == 0,
                  buffer.loadUnaligned(as: UInt32.self) == buffer.count else { return nil }
            let uuid = buffer.loadUnaligned(fromByteOffset: 4, as: uuid_t.self)
            guard withUnsafeBytes(of: uuid, { $0.contains { $0 != 0 } }) else { return nil }
            return UUID(uuid: uuid).uuidString
        }
    }

    func openChild(_ name: String, expected: DiskMetadata) throws -> DiskOpenDirectory {
        let child = openat(descriptor, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard child >= 0 else {
            throw DiskMapFailure("This folder could not be opened without following links: \(systemMessage(errno)).")
        }
        let opened = DiskOpenDirectory(child)
        guard opened.metadata()?.directoryIdentity == expected.directoryIdentity else {
            throw DiskMapFailure("This folder was replaced or changed before it could be inspected.")
        }
        return opened
    }
}

struct DiskDirectoryEntry: Sendable {
    enum State: Sendable {
        case measured(DiskMetadata)
        case skipped(String)
        case unreadable(Int32)
    }

    let name: String
    let state: State

    var directory: DiskMetadata? {
        if case let .measured(metadata) = state, metadata.isDirectory { return metadata }
        return nil
    }

    var needsPathOrder: Bool {
        if case let .measured(metadata) = state {
            return metadata.isDirectory || (metadata.isRegular && metadata.linkCount > 1)
        }
        return false
    }

    static func order(_ lhs: String, _ rhs: String, lhsDirectory: Bool, rhsDirectory: Bool) -> Bool {
        // A subtree occupies the lexical interval beginning with its name and slash.
        let left = lhsDirectory ? lhs + "/" : lhs
        let right = rhsDirectory ? rhs + "/" : rhs
        return left == right ? left.utf8.lexicographicallyPrecedes(right.utf8) : left < right
    }
}

struct DiskDirectoryListing: Sendable {
    var entries: [DiskDirectoryEntry] = []
    private(set) var orderedCount = 0
    var invalidNames = 0
    var readIssue: String?

    mutating func orderForHardLinks() {
        // Ordinary files cannot affect hard-link ownership and need no sorting.
        orderedCount = entries.partition { !$0.needsPathOrder }
        entries[..<orderedCount].sort {
            DiskDirectoryEntry.order($0.name, $1.name, lhsDirectory: $0.directory != nil, rhsDirectory: $1.directory != nil)
        }
    }
}

struct DiskDirectoryReader: Sendable {
    let policy: DiskScanPolicy.DirectoryFilter?

    func read(_ directory: DiskOpenDirectory) -> DiskDirectoryListing {
        // Bulk reads can look up every child by name in the kernel. Policies can exclude arbitrary
        // children, so those scans check the name from readdir before making any child lookup.
        var listing = (policy == nil ? Self.bulk(from: directory.descriptor) : nil)
            ?? posix(from: directory.descriptor)
        listing.orderForHardLinks()
        return listing
    }

    private func posix(from parent: Int32) -> DiskDirectoryListing {
        // Reopen "." for a fresh enumeration even if a bulk batch advanced its descriptor.
        let descriptor = openat(parent, ".", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else {
            return DiskDirectoryListing(readIssue: Self.cannotRead(errno))
        }
        guard let directory = fdopendir(descriptor) else {
            let code = errno
            close(descriptor)
            return DiskDirectoryListing(readIssue: Self.cannotRead(code))
        }
        defer { closedir(directory) }
        var listing = DiskDirectoryListing()
        let error = Self.forEachName(in: directory) { name, _ in
            guard let name else { listing.invalidNames += 1; return }
            let state: DiskDirectoryEntry.State
            if let reason = policy?.skipReason(for: name) {
                state = .skipped(reason)
            } else {
                state = Self.statEntry(parent, name: name)
            }
            listing.entries.append(.init(name: name, state: state))
        }
        if error != 0 { listing.readIssue = Self.incompleteRead(error) }
        return listing
    }

    // The reference walk and the fallback share the same descriptor-relative POSIX primitives.
    static func forEachName(in directory: UnsafeMutablePointer<DIR>, _ visit: (String?, UInt8) -> Void) -> Int32 {
        while !Task.isCancelled {
            errno = 0
            guard let entry = readdir(directory) else { return errno }
            let capacity = Int(entry.pointee.d_namlen) + 1
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: capacity) {
                    String(validatingCString: $0)
                }
            }
            if name != ".", name != ".." { visit(name, entry.pointee.d_type) }
        }
        return 0
    }

    static func statEntry(_ parent: Int32, name: String) -> DiskDirectoryEntry.State {
        var info = stat()
        guard fstatat(parent, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else { return .unreadable(errno) }
        return .measured(DiskMetadata(info))
    }

    static func cannotRead(_ code: Int32) -> String { "This folder could not be read: \(systemMessage(code))." }
    static func incompleteRead(_ code: Int32) -> String { "This folder could not be completely read: \(systemMessage(code))." }

    private static func bulk(from descriptor: Int32) -> DiskDirectoryListing? {
        var request = BulkAttributes.request
        let capacity = 64 * 1024
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: capacity, alignment: 8)
        defer { buffer.deallocate() }
        var listing = DiskDirectoryListing()
        while !Task.isCancelled {
            let count = getattrlistbulk(descriptor, &request, buffer, capacity, UInt64(FSOPT_PACK_INVAL_ATTRS | FSOPT_NOFOLLOW))
            if count < 0 {
                let code = errno
                // An unsupported reader can be discarded here since nothing has been accounted for yet.
                if code == ENOTSUP || code == EINVAL || code == EACCES || code == EPERM { return nil }
                listing.readIssue = incompleteRead(code)
                break
            }
            if count == 0 { break }
            var offset = 0
            for _ in 0..<count {
                if Task.isCancelled { break }
                guard capacity - offset >= BulkAttributes.nameReference + 8 else { return nil }
                let start = UnsafeRawPointer(buffer.advanced(by: offset))
                let length = Int(start.loadUnaligned(as: UInt32.self))
                guard length >= BulkAttributes.nameReference + 8, length <= capacity - offset else { return nil }
                let record = BulkAttributes(data: start, length: length)
                offset += length
                guard let nameBytes = record.name else { return nil }
                guard let name = String(validating: nameBytes, as: UTF8.self), !name.utf8.contains(0), !name.utf8.contains(47) else {
                    listing.invalidNames += 1
                    continue
                }
                guard name != ".", name != ".." else { continue }
                let state = record.regularFile.map(DiskDirectoryEntry.State.measured)
                    ?? statEntry(descriptor, name: name)
                listing.entries.append(.init(name: name, state: state))
            }
        }
        return listing
    }

    private struct BulkAttributes {
        static let nameReference = 28
        static let requiredCommon = UInt32(ATTR_CMN_NAME | ATTR_CMN_DEVID | ATTR_CMN_OBJTYPE | ATTR_CMN_MODTIME |
            ATTR_CMN_ACCESSMASK | ATTR_CMN_FLAGS | ATTR_CMN_FILEID)
        static let requiredFile = UInt32(ATTR_FILE_LINKCOUNT | ATTR_FILE_ALLOCSIZE | ATTR_FILE_DATALENGTH)

        static var request: attrlist {
            var attributes = attrlist()
            attributes.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
            attributes.commonattr = requiredCommon | ATTR_CMN_RETURNED_ATTRS | UInt32(ATTR_CMN_ERROR)
            attributes.fileattr = requiredFile | UInt32(ATTR_FILE_DATAALLOCSIZE)
            return attributes
        }

        let data: UnsafeRawPointer
        let length: Int

        var name: UnsafeRawBufferPointer? {
            let start = Self.nameReference + Int(data.loadUnaligned(fromByteOffset: Self.nameReference, as: Int32.self))
            let count = Int(data.loadUnaligned(fromByteOffset: Self.nameReference + 4, as: UInt32.self))
            guard start >= Self.nameReference + 8, count > 1, start <= length, count <= length - start,
                  data.load(fromByteOffset: start + count - 1, as: UInt8.self) == 0 else { return nil }
            return UnsafeRawBufferPointer(start: data.advanced(by: start), count: count - 1)
        }

        var regularFile: DiskMetadata? {
            let common = data.loadUnaligned(fromByteOffset: 4, as: UInt32.self)
            let files = data.loadUnaligned(fromByteOffset: 16, as: UInt32.self)
            // Returned mask, error and name precede the remaining common attributes. File
            // attributes follow them. The data-fork allocation is packed after the data length.
            guard length >= 104, common & Self.requiredCommon == Self.requiredCommon,
                  files & Self.requiredFile == Self.requiredFile,
                  data.loadUnaligned(fromByteOffset: 24, as: UInt32.self) == 0,
                  data.loadUnaligned(fromByteOffset: 40, as: UInt32.self) == VREG.rawValue else { return nil }
            let flags = data.loadUnaligned(fromByteOffset: 64, as: UInt32.self)
            // Dataless files use the same POSIX measurement as the reference, with hydration disabled.
            guard flags & UInt32(SF_DATALESS) == 0 else { return nil }
            let allocated = max(0, data.loadUnaligned(fromByteOffset: 80, as: Int64.self))
            guard allocated <= Int64.max - 511 else { return nil }
            if files & UInt32(ATTR_FILE_DATAALLOCSIZE) != 0 {
                let dataAllocation = data.loadUnaligned(fromByteOffset: 96, as: Int64.self)
                guard dataAllocation >= 0, dataAllocation <= allocated else { return nil }
            }
            return DiskMetadata(device: data.loadUnaligned(fromByteOffset: 36, as: Int32.self),
                fileID: data.loadUnaligned(fromByteOffset: 68, as: UInt64.self),
                mode: UInt16(truncatingIfNeeded: data.loadUnaligned(fromByteOffset: 60, as: UInt32.self)) | UInt16(S_IFREG),
                flags: flags, modifiedSeconds: data.loadUnaligned(fromByteOffset: 44, as: Int64.self),
                modifiedNanoseconds: data.loadUnaligned(fromByteOffset: 52, as: Int64.self),
                linkCount: UInt16(clamping: data.loadUnaligned(fromByteOffset: 76, as: UInt32.self)),
                allocatedBytes: ((allocated + 511) / 512) * 512, // st_blocks rounds total allocation to 512-byte blocks.
                logicalBytes: max(0, data.loadUnaligned(fromByteOffset: 88, as: Int64.self)))
        }
    }
}
