#if !ROOM_APP_STORE
import Darwin
import Foundation

/// A short-lived inventory for a batch. Match the volume and inode, including files
/// Room has open for Quick Look. For Git, keep only which reviewed trees are busy.
struct CopyShareActivity {
    private struct Identity: Hashable {
        let device: UInt64
        let inode: UInt64
    }
    private let busy: Set<Identity>
    private let occupied: Set<URL>
    private let tracked: Set<URL>
    private let checked: ContinuousClock.Instant
    var expired: Bool { checked.duration(to: .now) >= .seconds(1) }

    func contains(_ file: ExactCopyFile) -> Bool {
        if let checkout = file.checkout, contains(checkout) { return true }
        return busy.contains(Identity(device: file.stamp.device, inode: file.stamp.inode))
    }

    func contains(_ checkout: CopyShareCheckout) -> Bool {
        occupied.contains(checkout.tree) || occupied.contains(checkout.admin)
    }

    /// A tree that wasn't tracked can't be answered for, so it counts as used.
    func isUsed(_ tree: URL) -> Bool { !tracked.contains(tree) || occupied.contains(tree) }

    enum Scope { case all, here, otherApps }

    private static func processes(_ uid: uid_t) -> [pid_t]? {
        let bytes = proc_listpids(UInt32(PROC_UID_ONLY), uid, nil, 0)
        guard bytes > 0, bytes <= 4_194_304 else { return nil }
        var pids = [pid_t](repeating: 0, count: Int(bytes) / MemoryLayout<pid_t>.stride + 128)
        let used = pids.withUnsafeMutableBytes {
            proc_listpids(UInt32(PROC_UID_ONLY), uid, $0.baseAddress, Int32($0.count))
        }
        guard used > 0, Int(used) < pids.count * MemoryLayout<pid_t>.stride,
              pids.contains(getpid()) else { return nil }
        return Array(pids.prefix(Int(used) / MemoryLayout<pid_t>.stride))
    }

    init?(stop: DeveloperProjectScanner.StopFlag, tracking: Set<URL> = [], scope: Scope = .all) {
        let uid = geteuid()
        guard let pids = scope == .here ? [getpid()] : Self.processes(uid) else { return nil }
        var result = Set<Identity>()
        var usedRoots = Set<URL>()
        var watched: [String: URL] = [:]
        for tree in tracking { watched[tree.path] = tree }
        let shortest = watched.keys.map(\.utf8.count).min() ?? 0
        func observe(_ path: String) {
            var path = path
            while path.utf8.count >= shortest {
                if let url = watched[path] { usedRoots.insert(url); break }
                guard let slash = path.lastIndex(of: "/") else { break }
                path.removeSubrange(slash...)
            }
        }
        func observe(_ node: inout vnode_info_path) {
            guard node.vip_vi.vi_stat.vst_uid == uid else { return }
            observe(withUnsafeBytes(of: &node.vip_path) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) })
        }
        // PROC_PIDPATHINFO_MAXSIZE, which Swift doesn't import.
        var program = [UInt8](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let stride = MemoryLayout<proc_fdinfo>.stride
        for pid in pids where pid > 0 {
            guard !stop.isStopped else { return nil }
            if !watched.isEmpty {
                var paths = proc_vnodepathinfo()
                let amount = Int32(MemoryLayout<proc_vnodepathinfo>.stride)
                if proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &paths, amount) == amount {
                    observe(&paths.pvi_cdir)
                }
                let written = proc_pidpath(pid, &program, UInt32(program.count))
                if written > 0 { observe(String(decoding: program.prefix(Int(written)), as: UTF8.self)) }
            }
            // Room's own open files are its scans and previews. The program it runs from and its folder count,
            // so that a build of Room kept in a worktree is never moved from under it.
            if scope == .otherApps && pid == getpid() { continue }
            let length = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
            // macOS hides protected processes. The per-file locks and final identity
            // and byte comparisons apply even to files absent from this snapshot.
            if length <= 0 { continue }
            guard length <= 8_388_608 else { return nil }
            var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(length) / stride + 64)
            let size = fds.withUnsafeMutableBytes {
                proc_pidinfo(pid, PROC_PIDLISTFDS, 0, $0.baseAddress, Int32($0.count))
            }
            if size <= 0 { continue }
            guard Int(size) < fds.count * stride else { return nil }
            for file in fds.prefix(Int(size) / stride) where file.proc_fdtype == PROX_FDTYPE_VNODE {
                let info: vinfo_stat
                if watched.isEmpty {
                    var vnode = vnode_fdinfo()
                    let amount = Int32(MemoryLayout<vnode_fdinfo>.stride)
                    guard proc_pidfdinfo(pid, file.proc_fd, PROC_PIDFDVNODEINFO, &vnode, amount) == amount else { continue }
                    info = vnode.pvi.vi_stat
                } else {
                    var vnode = vnode_fdinfowithpath()
                    let amount = Int32(MemoryLayout<vnode_fdinfowithpath>.stride)
                    guard proc_pidfdinfo(pid, file.proc_fd, PROC_PIDFDVNODEPATHINFO, &vnode, amount) == amount else { continue }
                    observe(&vnode.pvip)
                    info = vnode.pvip.vip_vi.vi_stat
                }
                if info.vst_uid == uid, info.vst_mode & S_IFMT == S_IFREG {
                    result.insert(Identity(device: UInt64(info.vst_dev),
                                           inode: info.vst_ino))
                }
            }
        }
        busy = result
        occupied = usedRoots
        tracked = tracking
        checked = .now
    }
}
#endif
