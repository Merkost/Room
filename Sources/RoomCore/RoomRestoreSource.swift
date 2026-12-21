import Darwin
import Foundation

/// A same-volume move keeps the item's identity. New receipts also identify
/// the Trash directory. Older receipts still need the item and the right disk.
nonisolated struct RoomRestoreSource {
    let url: URL
    let device: UInt64
    let inode: UInt64
    let parentInode: UInt64?

    enum Outcome: Equatable {
        case moved
        case changed
        case failed(Int32)
    }

    static func matchesDirectory(_ fd: Int32, device: UInt64, inode: UInt64?) -> Bool {
        var info = stat()
        return fstat(fd, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR
            && UInt64(UInt32(bitPattern: info.st_dev)) == device
            && (inode == nil || info.st_ino == inode)
    }

    /// This also works when the item is gone. A replaced or inaccessible
    /// directory cannot tell us whether the user emptied Trash.
    var matchesRecordedParent: Bool {
        guard let parentInode else { return true }
        return Reclaim.withParent(of: url.roomWithoutSystemAliases) { parent, _ in
            Self.matchesDirectory(parent, device: device, inode: parentInode)
        } == true
    }

    func verified(ifUnchanged check: (stat) -> Bool) -> Bool {
        Reclaim.withParent(of: url.roomWithoutSystemAliases) { parent, name in
            matches(parent, name, check)
        } == true
    }

    /// Hold both checked directories through the rename. A file arriving
    /// after review wins the destination. Never copy across volumes.
    func restore(to destination: URL, parentInode originalParent: UInt64?,
                 ifUnchanged check: (stat) -> Bool) -> Outcome {
        Reclaim.withParent(of: url.roomWithoutSystemAliases) { from, name in
            Reclaim.withParent(of: destination.roomWithoutSystemAliases) { to, original in
                guard Self.matchesDirectory(to, device: device, inode: originalParent),
                      matches(from, name, check), !Task.isCancelled else { return .changed }
                if renameatx_np(from, name, to, original, UInt32(RENAME_EXCL)) == 0 { return .moved }
                return .failed(errno)
            }
        } ?? .changed
    }

    private func matches(_ parent: Int32, _ name: UnsafePointer<CChar>, _ check: (stat) -> Bool) -> Bool {
        var info = stat()
        return Self.matchesDirectory(parent, device: device, inode: parentInode)
            && fstatat(parent, name, &info, AT_SYMLINK_NOFOLLOW) == 0
            && (info.st_mode & S_IFMT == S_IFDIR || info.st_mode & S_IFMT == S_IFREG)
            && info.st_flags & UInt32(SF_DATALESS) == 0 && info.st_uid == getuid()
            && info.st_ino == inode && UInt64(UInt32(bitPattern: info.st_dev)) == device
            && check(info)
    }
}

extension ActivityItem {
    var restoreSource: RoomRestoreSource? {
        guard let trashURL else { return nil }
        return RoomRestoreSource(url: trashURL, device: originalIdentity.device, inode: originalIdentity.inode,
                                 parentInode: trashParentInode)
    }
}
