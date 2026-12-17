#if !ROOM_APP_STORE
import Darwin

/// A one-shot, local check. The caller supplies the running apps and the individual files on a single
/// receipt. Never request file paths, process arguments or contents. Anything inaccessible stays unknown.
package nonisolated enum RoomOpenFiles {
    package struct Match: Equatable, Sendable {
        package let inode: UInt64
        package let logicalBytes: Int64
        package var holders: Set<Int32>
    }

    private struct Stamp: Hashable {
        let inode: UInt64
        let size: Int64
        let seconds: Int64
        let nanos: Int64
    }

    @concurrent package static func check(pids: [Int32], receipts: [FileIdentity], device: UInt64) async -> [Match] {
        let wanted = Set(receipts.compactMap { item -> Stamp? in
            guard item.device == device, item.inode != 0, item.mode & S_IFMT == S_IFREG, item.byteCount > 0 else { return nil }
            return Stamp(inode: item.inode, size: item.byteCount, seconds: item.modifiedSeconds, nanos: item.modifiedNanoseconds)
        })
        guard !wanted.isEmpty else { return [] }
        var matches: [UInt64: Match] = [:]
        let owner = getuid()
        for pid in Set(pids) where pid > 0 {
            guard !Task.isCancelled else { return [] }
            let bytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
            guard bytes > 0, bytes <= 4_194_304 else { continue }
            let stride = MemoryLayout<proc_fdinfo>.stride
            var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(bytes) / stride + 16)
            let used = fds.withUnsafeMutableBytes { proc_pidinfo(pid, PROC_PIDLISTFDS, 0, $0.baseAddress, Int32($0.count)) }
            guard used > 0 else { continue }
            for file in fds.prefix(Int(used) / stride) where file.proc_fdtype == PROX_FDTYPE_VNODE {
                guard !Task.isCancelled else { return [] }
                var vnode = vnode_fdinfo()
                let size = Int32(MemoryLayout<vnode_fdinfo>.stride)
                guard proc_pidfdinfo(pid, file.proc_fd, PROC_PIDFDVNODEINFO, &vnode, size) == size else { continue }
                let info = vnode.pvi.vi_stat
                guard info.vst_nlink == 0, info.vst_uid == owner, UInt64(info.vst_dev) == device,
                      info.vst_mode & S_IFMT == S_IFREG,
                      wanted.contains(Stamp(inode: info.vst_ino, size: info.vst_size,
                                            seconds: info.vst_mtime, nanos: info.vst_mtimensec)) else { continue }
                let match = Match(inode: info.vst_ino, logicalBytes: info.vst_size, holders: [])
                matches[info.vst_ino, default: match].holders.insert(pid)
            }
        }
        return matches.values.sorted { $0.inode < $1.inode }
    }
}
#endif
