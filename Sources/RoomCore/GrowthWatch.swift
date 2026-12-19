import CryptoKit
import Darwin
import Foundation

/// Allocated size of a folder. Follows no links, stays on one disk, counts a hard-linked file once and reads no file.
public enum FolderSizer {
    /// `complete` is false when anything was left unread; `bytes` is then at least this much. `finished` is false only
    /// when the walk was cut short: something that can never be opened reads the same way next time.
    public static func allocated(_ url: URL, deadline: Date, isCancelled: @Sendable () -> Bool = { false })
        -> (bytes: Int64, complete: Bool, finished: Bool) {
        (try? withoutDatalessMaterialization {
            var linked: Set<AppFileIdentity> = []
            return allocated(url, deadline: deadline, linked: &linked, isCancelled: isCancelled)
        }) ?? (0, false, false)
    }

    /// Sibling folders for the same owner share this set for one measurement.
    static func allocated(_ url: URL, deadline: Date, linked: inout Set<AppFileIdentity>,
                          isCancelled: @Sendable () -> Bool) -> (bytes: Int64, complete: Bool, finished: Bool) {
        guard Date() < deadline, !isCancelled(), let path = strdup(url.path) else { return (0, false, false) }
        defer { free(path) }
        var paths: [UnsafeMutablePointer<CChar>?] = [path, nil]
        guard let tree = fts_open(&paths, FTS_PHYSICAL | FTS_XDEV | FTS_NOCHDIR, nil) else { return (0, false, false) }
        defer { fts_close(tree) }
        var bytes: Int64 = 0
        var complete = true
        var looked = 0
        while let entry = fts_read(tree) {
            looked += 1
            if looked % 256 == 1, Date() >= deadline || isCancelled() { return (bytes, false, false) }
            switch Int32(entry.pointee.fts_info) {
            case FTS_DNR, FTS_ERR, FTS_NS: complete = false
            case FTS_DP: continue
            default:
                guard let info = entry.pointee.fts_statp?.pointee else { complete = false; continue }
                if info.st_nlink > 1, info.st_mode & S_IFMT != S_IFDIR,
                   !linked.insert(AppFileIdentity(info)).inserted { continue }
                bytes += max(0, Int64(info.st_blocks) * 512)
            }
        }
        return (bytes, complete, true)
    }
}

/// An incomplete reading is a lower bound. Older histories have no owner key.
public struct SizedPlace: Codable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let bytes: Int64
    public let complete: Bool
    let ownerKey: String?

    public init(id: String, name: String, bytes: Int64, complete: Bool, ownerKey: String? = nil) {
        self.id = id
        self.name = name
        self.bytes = bytes
        self.complete = complete
        self.ownerKey = ownerKey
    }

    /// A 128-bit prefix keeps the on-disk comparison compact. Folder and app
    /// keys are compared separately and neither contains the original string.
    package static func key(_ value: String) -> String {
        Data(SHA256.hash(data: Data(value.utf8)).prefix(16)).base64EncodedString()
            .replacingOccurrences(of: "/", with: "_")
    }

    // Older snapshots used absolute paths. Normalize them once for comparison.
    var pathKey: String { id.hasPrefix("/") ? Self.key(id) : id }

    package var baseline: SizedPlace {
        SizedPlace(id: pathKey, name: "", bytes: bytes, complete: complete, ownerKey: ownerKey)
    }

    static let swapID = "system.swap"

    /// A home folder on a separate drive does not share the startup disk's swap allocation.
    package static func swap(on home: URL) -> SizedPlace? {
        guard let user = AppFiles.metadata(home.roomWithoutSystemAliases),
              let data = AppFiles.metadata(URL(fileURLWithPath: "/System/Volumes/Data", isDirectory: true)),
              user.st_dev == data.st_dev, let usage = try? MemoryEngine.readSwapUsage() else { return nil }
        return SizedPlace(id: swapID, name: "macOS swap", bytes: usage.allocated, complete: true)
    }
}

public struct GrowthCause: Codable, Equatable, Sendable {
    public let name: String
    public let grew: Int64

    public init(name: String, grew: Int64) {
        self.name = name
        self.grew = grew
    }
}

public enum GrowthReason: Equatable, Sendable {
    case dropped(Int64)
    case belowFloor
}

/// Notices a disk filling up and which of the places that usually fill it grew. Reads sizes only.
public enum GrowthWatch {
    public static let drop: Int64 = 10_000_000_000
    public static let smallestCause: Int64 = 1_000_000_000
    package static let criticalFree: Int64 = 1_000_000_000

    public static func reason(before: Int64, now: Int64, floor: Int64) -> GrowthReason? {
        guard before >= 0, now >= 0 else { return nil }
        if now < floor && before >= floor || now < criticalFree && before >= criticalFree { return .belowFloor }
        return before - now >= drop ? .dropped(before - now) : nil
    }

    private enum Group: Hashable {
        case app(String)
        case folder(String)

        init(_ place: SizedPlace) {
            self = place.ownerKey.map(Group.app) ?? .folder(place.pathKey)
        }
    }

    /// A large developer machine can have thousands of tiny directories.
    /// Fit the saved comparison budget by retaining complete groups, largest first.
    package static func baseline(_ places: [SizedPlace], limit: Int) -> [SizedPlace] {
        guard places.count > limit else { return places.map(\.baseline) }
        var groups = Dictionary(grouping: places, by: Group.init)
        var kept: [SizedPlace] = []
        for place in places.sorted(by: { $0.bytes == $1.bytes ? $0.id < $1.id : $0.bytes > $1.bytes }) {
            guard let group = groups.removeValue(forKey: Group(place)), kept.count + group.count <= limit else { continue }
            kept.append(contentsOf: group.map(\.baseline))
            if kept.count == limit { break }
        }
        return kept
    }

    /// Sum both snapshots independently, so a cache that shrank or disappeared
    /// offsets a growing support folder before we apply the alert threshold.
    private struct Snapshot {
        var ownerByPath: [String: Group] = [:]
        var totals: [Group: Int64] = [:]
        var names: [Group: String] = [:]
        var invalid: Set<Group> = []

        init(_ places: [SizedPlace], baseline: Bool) {
            for place in places {
                let path = place.pathKey
                let key = Group(place)
                if let duplicate = ownerByPath.updateValue(key, forKey: path) {
                    invalid.insert(duplicate)
                    invalid.insert(key)
                }
                let (total, overflow) = totals[key, default: 0].addingReportingOverflow(place.bytes)
                guard !path.isEmpty, place.ownerKey != "", place.bytes >= 0, !overflow,
                      !baseline || place.complete else {
                    invalid.insert(key)
                    continue
                }
                totals[key] = total
                if !baseline { names[key] = place.name }
            }
        }
    }

    public static func causes(from before: [SizedPlace], to now: [SizedPlace],
                              baselineLimited: Bool = false) -> [GrowthCause] {
        guard !before.isEmpty else { return [] }
        let earlier = Snapshot(before, baseline: true)
        let current = Snapshot(now, baseline: false)
        let hasFolderBaseline = before.contains { $0.id != SizedPlace.swapID }
        var unreliable = earlier.invalid.union(current.invalid)
        // Installing, renaming or removing an app can change the owner of a
        // path. Neither group can safely attribute that transfer to growth.
        for (path, key) in current.ownerByPath {
            if let old = earlier.ownerByPath[path], old != key {
                unreliable.insert(old)
                unreliable.insert(key)
            } else if baselineLimited, earlier.ownerByPath[path] == nil {
                unreliable.insert(key)
            }
        }
        return current.totals.compactMap { key, bytes -> GrowthCause? in
            guard !unreliable.contains(key), let raw = current.names[key],
                  let name = FolderDescriber.safeOwner(raw) else { return nil }
            // Swap and the folder walk can succeed independently. Neither
            // supplies a zero baseline when the other reading is unavailable.
            if key == .folder(SizedPlace.swapID) {
                guard earlier.totals[key] != nil else { return nil }
            } else if !hasFolderBaseline { return nil }
            let grew = bytes - earlier.totals[key, default: 0]
            return grew >= smallestCause ? GrowthCause(name: name, grew: grew) : nil
        }
        .sorted { $0.grew == $1.grew ? $0.name < $1.name : $0.grew > $1.grew }
        .prefix(3).map { $0 }
    }

    /// Folders measured one child at a time, so the cause has a name of its own.
    private static let parents = ["Library/Developer/Xcode", "Library/Developer/CoreSimulator", "Library/Caches",
                                  "Library/Application Support", ".cache"]
    private static let whole = [".gradle": "Gradle", ".npm": "npm", ".cargo": "Rust packages", ".rustup": "Rust toolchains",
                                ".ollama": "Ollama", ".lmstudio": "LM Studio", ".codex": "Codex CLI", ".claude": "Claude Code", ".t3": "T3 Code",
                                ".docker": "Docker", ".android": "Android emulators and tools", ".pub-cache": "Dart packages",
                                ".m2": "Maven", ".konan": "Kotlin Native", ".bun": "Bun", ".nvm": "Node versions",
                                "Library/pnpm": "pnpm", "Library/Android": "Android SDK", "go": "Go"]
    private static let known = ["Library/Developer/Xcode/DerivedData": "Xcode build data",
                                "Library/Developer/Xcode/iOS DeviceSupport": "iOS device support",
                                "Library/Developer/Xcode/Archives": "Xcode archives",
                                "Library/Developer/CoreSimulator/Devices": "Simulator devices",
                                "Library/Developer/CoreSimulator/Caches": "Simulator caches"]

    /// A display label can coincide with another app or a developer tool.
    /// Only an unambiguous installation in an app storage root can join sizes.
    private struct Location {
        let url: URL
        var name: String
        let app: InstalledFolderOwners.App?
    }

    /// Keep individual locations distinct for callers listing folders.
    public static func places(home: URL, owners: [String: String]) -> [(url: URL, name: String)] {
        (try? withoutDatalessMaterialization {
            locations(home: home, index: InstalledFolderOwners(owners)).map { ($0.url, $0.name) }
        }) ?? []
    }

    /// Always retain small readings. Even a small sibling can offset an increase
    /// elsewhere, and an unread folder must not be mistaken for a new one later.
    package static func measure(home: URL, index: InstalledFolderOwners, deadline: Date,
                                isCancelled: @Sendable () -> Bool = { false }) -> [SizedPlace] {
        (try? withoutDatalessMaterialization {
            measureLocal(home: home, index: index, deadline: deadline, isCancelled: isCancelled)
        }) ?? []
    }

    private static func measureLocal(home: URL, index: InstalledFolderOwners, deadline: Date,
                                     isCancelled: @Sendable () -> Bool) -> [SizedPlace] {
        guard !isCancelled() else { return [] }
        let watched = locations(home: home, index: index)
        var groups = Dictionary(grouping: watched) { $0.app?.id.lowercased() ?? $0.url.path }
        var sizes: [SizedPlace] = []
        for location in watched {
            guard let group = groups.removeValue(forKey: location.app?.id.lowercased() ?? location.url.path) else { continue }
            let ownerKey = location.app.map { SizedPlace.key($0.id.lowercased()) }
            var linked: Set<AppFileIdentity> = []
            for place in group {
                guard !isCancelled() else { return [] }
                let size = FolderSizer.allocated(place.url, deadline: min(deadline, Date().addingTimeInterval(20)),
                                                 linked: &linked, isCancelled: isCancelled)
                sizes.append(SizedPlace(id: SizedPlace.key(place.url.path), name: place.app?.title ?? place.name,
                                        bytes: size.bytes, complete: size.complete && size.finished, ownerKey: ownerKey))
            }
        }
        return sizes
    }

    private static let privateSupport: Set<String> = [
        "addressbook", "callhistorydb", "callhistorytransactions", "knowledge", "mobilesync", "clouddocs",
    ]

    /// Stay within the existing watch roots. Documents, Desktop, Downloads and
    /// other apps' containers are never background measurement targets.
    private static func locations(home: URL, index: InstalledFolderOwners) -> [Location] {
        guard let root = AppFiles.metadata(home.roomWithoutSystemAliases), root.st_mode & S_IFMT == S_IFDIR else { return [] }
        func isFolder(_ url: URL) -> Bool {
            guard let info = AppFiles.metadata(url.roomWithoutSystemAliases) else { return false }
            return info.st_mode & S_IFMT == S_IFDIR && AppFiles.isLocal(info, on: root.st_dev)
        }
        func isPlain(_ path: String) -> Bool {
            var url = home
            return path.split(separator: "/").allSatisfy {
                url.appendPathComponent(String($0), isDirectory: true)
                return isFolder(url)
            }
        }
        var found: [Location] = []
        for parent in parents where isPlain(parent) {
            let folder = home.appendingPathComponent(parent, isDirectory: true)
            for child in (try? FileManager.default.contentsOfDirectory(atPath: folder.path))?.sorted() ?? [] {
                let lower = child.lowercased()
                if parent == "Library/Application Support", lower.hasPrefix("com.apple.") || privateSupport.contains(lower) {
                    continue
                }
                let url = folder.appendingPathComponent(child, isDirectory: true)
                guard isFolder(url) else { continue }
                let app: InstalledFolderOwners.App? = switch parent {
                case "Library/Caches": index.updateMatch(child).app
                case "Library/Application Support", ".cache": index.match(child).app
                default: nil
                }
                found.append(Location(url: url, name: known["\(parent)/\(child)"] ?? app?.title ?? child, app: app))
            }
        }
        for (path, name) in whole.sorted(by: { $0.key < $1.key }) where isPlain(path) {
            found.append(Location(url: home.appendingPathComponent(path, isDirectory: true), name: name, app: nil))
        }
        let duplicates = Dictionary(grouping: found, by: \.name)
        for i in found.indices {
            let item = found[i]
            guard let matches = duplicates[item.name], matches.count > 1 else { continue }
            let parent = item.url.deletingLastPathComponent()
            let sibling = matches.contains { $0.url != item.url && $0.url.deletingLastPathComponent() == parent }
            let container = parent.path == home.path ? "Home" : parent.lastPathComponent
            let detail = sibling ? item.url.lastPathComponent : container
            found[i].name += " (\(detail))"
        }
        return found
    }
}
