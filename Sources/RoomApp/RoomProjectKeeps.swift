import Darwin
import Foundation
import RoomCore

/// Keep the original spelling for display and disk access. Use the same conservative
/// comparison as cleanup and recovery, including Finder's /var and /tmp aliases.
nonisolated struct RoomProjectKeeps: Equatable, Sendable, ExpressibleByArrayLiteral {
    private(set) var paths = Set<String>()
    private var byLocation: [RoomProtectionPath: Set<String>] = [:]
    var count: Int { paths.count }
    var isEmpty: Bool { paths.isEmpty }

    init(arrayLiteral elements: String...) { self.init(elements) }

    init(_ saved: [String]) {
        for path in saved where path.hasPrefix("/") {
            // Older lists can contain a trailing slash. Preserve those protections.
            let normalized = "/" + path.split(separator: "/").joined(separator: "/")
            if Self.isProjectPath(normalized) { insert(normalized) }
        }
    }

    static func isProjectPath(_ path: String) -> Bool {
        path.hasPrefix("/") && !path.hasSuffix("/") && !path.contains("//") && !path.utf8.contains(0)
            && !path.split(separator: "/", omittingEmptySubsequences: true).contains { $0 == "." || $0 == ".." }
    }

    func contains(_ id: String) -> Bool {
        !isEmpty && (paths.contains(id) || byLocation[RoomProtectionPath(id)] != nil)
    }

    mutating func insert(_ id: String) {
        if paths.insert(id).inserted { byLocation[RoomProtectionPath(id), default: []].insert(id) }
    }

    mutating func remove(_ id: String) {
        let key = RoomProtectionPath(id)
        guard let matches = byLocation[key], let original = matches.contains(id) ? id : matches.min() else { return }
        paths.remove(original)
        byLocation[key]?.remove(original)
        if byLocation[key]?.isEmpty == true { byLocation[key] = nil }
    }

    /// A scan is a list of projects, not proof of absence. At capacity we can reclaim
    /// one slot for a missing sibling in a directory we actually searched. Never probe
    /// arbitrary saved paths, unavailable parents, links or another volume.
    @concurrent
    func missingSibling(in scan: DeveloperProjectScan, home: URL, skipping: [String]) async -> String? {
        guard !scan.partial, home.isFileURL, home.path != "/", !Task.isCancelled else { return nil }
        let local = home.path + "/"
        let skipped = skipping.map(RoomProtectionPath.init)
        let present = Set(scan.projects.map { RoomProtectionPath($0.id) })
        let parents = Set(scan.projects.filter { $0.fullyRead && !$0.partial }.map { $0.url.deletingLastPathComponent().path })
        return try? withoutDatalessMaterialization {
            let root = open(home.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
            guard root >= 0 else { return nil }
            defer { close(root) }
            var volume = statfs()
            var info = stat()
            guard fstatfs(root, &volume) == 0, volume.f_flags & UInt32(MNT_LOCAL) != 0,
                  fstat(root, &info) == 0, info.st_flags & UInt32(SF_DATALESS) == 0 else { return nil }
            for path in paths.sorted() {
                guard !Task.isCancelled else { return nil }
                guard path.utf8.starts(with: local.utf8), !path.hasSuffix("/"),
                      parents.contains((path as NSString).deletingLastPathComponent) else { continue }
                let location = RoomProtectionPath(path)
                guard !present.contains(location), !skipped.contains(where: { $0.overlaps(location) }) else { continue }
                let components = path.dropFirst(local.count).split(separator: "/").map(String.init)
                if Self.isAbsent(components, under: root, device: info.st_dev) { return path }
            }
            return nil
        }
    }

    private static func isAbsent(_ components: [String], under root: Int32, device: dev_t) -> Bool {
        guard let name = components.last else { return false }
        var parent = root
        defer { if parent != root { close(parent) } }
        var info = stat()
        for part in components.dropLast() {
            let child = openat(parent, part, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
            guard child >= 0 else { return false }
            if parent != root { close(parent) }
            parent = child
            guard fstat(parent, &info) == 0, info.st_dev == device, info.st_flags & UInt32(SF_DATALESS) == 0 else {
                return false
            }
        }
        return fstatat(parent, name, &info, AT_SYMLINK_NOFOLLOW) == -1 && errno == ENOENT
    }
}
