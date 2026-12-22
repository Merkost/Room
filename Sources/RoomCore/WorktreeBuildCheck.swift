#if !ROOM_APP_STORE
import Darwin
import Foundation

/// What shows that a folder Git ignores is build output.
public enum WorktreeBuildProof: Equatable, Sendable {
    case rule(DeveloperProjectKind)
    case marker
}

/// Why a proved folder has to wait.
public enum WorktreeBuildHold: Equatable, Sendable {
    case inUse
    case written(Date)
    case checkout
    case archive
    case unread
}

enum WorktreeBuildCheck {
    static let quiet: TimeInterval = 3_600

    /// The folders to offer, from what Git ignores: no overlaps, sorted by name.
    /// `searchLimit` is how many entries one call reads looking for markers; rules count past it.
    static func proved(in tree: URL, ignored: [String],
                       searchLimit: Int = 20_000) -> [(name: String, proof: WorktreeBuildProof)] {
        let listed = ignored.sorted()
        var proofs: [String: WorktreeBuildProof] = [:]
        // Rules first, so that a marker inside a folder a rule proves is never offered in its place.
        for name in listed {
            let folder = tree.appendingPathComponent(name, isDirectory: true)
            if let kind = DeveloperProjectScanner.buildKind(folder, project: tree) { proofs[name] = .rule(kind) }
        }
        var search = MarkerSearch(remaining: searchLimit, proved: Set(proofs.keys))
        for name in listed { search.look(in: tree, at: name) }
        for name in search.marked { proofs[name] = .marker }
        return proofs.keys.filter { !isInside($0, of: proofs) }.sorted().compactMap { name in
            proofs[name].map { (name, $0) }
        }
    }

    static func hold(_ size: DeveloperProjectScanner.Size, inUse: Bool, now: Date) -> WorktreeBuildHold? {
        if inUse { return .inUse }
        if size.partial { return .unread }
        if size.containsArchive { return .archive }
        if size.containsCheckout { return .checkout }
        // A date in the future waits too: it can't show that the writing has stopped.
        let newest = Date(timeIntervalSince1970: TimeInterval(size.newest))
        return newest > now.addingTimeInterval(-quiet) ? .written(newest) : nil
    }

    private static func isInside<Value>(_ name: String, of folders: [String: Value]) -> Bool {
        var path = name
        while let slash = path.lastIndex(of: "/") {
            path.removeSubrange(slash...)
            if folders[path] != nil { return true }
        }
        return false
    }

    /// Looks for `CACHEDIR.TAG` through open folders, so no link is followed on the way.
    private struct MarkerSearch {
        var remaining: Int
        let proved: Set<String>
        var marked: Set<String> = []

        mutating func look(in tree: URL, at name: String) {
            guard remaining > 0 else { return }
            var descriptor = open(tree.roomWithoutSystemAliases.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
            guard descriptor >= 0 else { return }
            defer { close(descriptor) }
            var info = stat()
            guard fstat(descriptor, &info) == 0 else { return }
            let device = info.st_dev
            var path = ""
            for part in name.split(separator: "/") {
                path += path.isEmpty ? String(part) : "/" + part
                guard part != "..", !proved.contains(path),
                      let next = Self.child(String(part), of: descriptor, device: device) else { return }
                close(descriptor)
                descriptor = next
            }
            visit(descriptor, path: path, device: device, depth: 0)
        }

        /// A folder of this person's own on the same volume that is not a checkout, or nil.
        private static func child(_ name: String, of parent: Int32, device: dev_t) -> Int32? {
            let descriptor = openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard descriptor >= 0 else { return nil }
            var info = stat()
            var git = stat()
            guard fstat(descriptor, &info) == 0, info.st_dev == device, info.st_uid == getuid(),
                  fstatat(descriptor, ".git", &git, AT_SYMLINK_NOFOLLOW) != 0, errno == ENOENT else {
                close(descriptor)
                return nil
            }
            return descriptor
        }

        private mutating func visit(_ descriptor: Int32, path: String, device: dev_t, depth: Int) {
            if FolderEvidence.hasCacheTag(in: descriptor) {
                marked.insert(path)
                return
            }
            guard depth < 3 else { return }
            for name in folders(in: descriptor) {
                let inner = path + "/" + name
                guard !proved.contains(inner),
                      let next = Self.child(name, of: descriptor, device: device) else { continue }
                visit(next, path: inner, device: device, depth: depth + 1)
                close(next)
            }
        }

        /// The names that may be folders, sorted so that the limit always cuts at the same place.
        private mutating func folders(in descriptor: Int32) -> [String] {
            let copy = openat(descriptor, ".", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
            guard copy >= 0 else { return [] }
            guard let directory = fdopendir(copy) else { close(copy); return [] }
            defer { closedir(directory) }
            var names: [String] = []
            while remaining > 0, let entry = readdir(directory) {
                let name = withUnsafeBytes(of: entry.pointee.d_name) {
                    String(decoding: $0.prefix(Int(entry.pointee.d_namlen)), as: UTF8.self)
                }
                if name == "." || name == ".." { continue }
                remaining -= 1
                if entry.pointee.d_type == DT_DIR || entry.pointee.d_type == DT_UNKNOWN { names.append(name) }
            }
            return names.sorted()
        }
    }
}
#endif
