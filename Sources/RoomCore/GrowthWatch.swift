import Darwin
import Foundation

/// Allocated size of a folder. Follows no links, stays on one disk, counts a hard-linked file once and reads no file.
public enum FolderSizer {
    /// `complete` is false when anything was left unread; `bytes` is then at least this much. `finished` is false only
    /// when the walk was cut short: something that can never be opened reads the same way next time.
    public static func allocated(_ url: URL, deadline: Date, isCancelled: @Sendable () -> Bool = { false })
        -> (bytes: Int64, complete: Bool, finished: Bool) {
        let path = strdup(url.path)
        defer { free(path) }
        var paths: [UnsafeMutablePointer<CChar>?] = [path, nil]
        guard let tree = fts_open(&paths, FTS_PHYSICAL | FTS_XDEV | FTS_NOCHDIR, nil) else { return (0, false, false) }
        defer { fts_close(tree) }
        var bytes: Int64 = 0
        var complete = true
        var seen: Set<[UInt64]> = []
        var looked = 0
        while let entry = fts_read(tree) {
            looked += 1
            if looked % 256 == 1, Date() >= deadline || isCancelled() { return (bytes, false, false) }
            switch Int32(entry.pointee.fts_info) {
            case FTS_DNR, FTS_ERR, FTS_NS: complete = false
            case FTS_DP: continue
            default:
                guard let info = entry.pointee.fts_statp?.pointee else { continue }
                if info.st_nlink > 1, info.st_mode & S_IFMT != S_IFDIR,
                   !seen.insert([UInt64(info.st_dev), UInt64(info.st_ino)]).inserted { continue }
                bytes += max(0, Int64(info.st_blocks) * 512)
            }
        }
        return (bytes, complete, true)
    }
}

/// One watched folder and what it took when Room looked. `complete` is false when the look was cut short.
public struct SizedPlace: Codable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let bytes: Int64
    public let complete: Bool

    public init(id: String, name: String, bytes: Int64, complete: Bool) {
        self.id = id
        self.name = name
        self.bytes = bytes
        self.complete = complete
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

    public static func reason(before: Int64, now: Int64, floor: Int64) -> GrowthReason? {
        if now < floor, before >= floor { return .belowFloor }
        return before - now >= drop ? .dropped(before - now) : nil
    }

    public static func causes(from before: [SizedPlace], to now: [SizedPlace]) -> [GrowthCause] {
        guard !before.isEmpty else { return [] }
        let earlier = Dictionary(before.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return now.compactMap { place -> GrowthCause? in
            let was = earlier[place.id]
            guard was?.complete != false else { return nil }
            let grew = place.bytes - (was?.bytes ?? 0)
            return grew >= smallestCause ? GrowthCause(name: place.name, grew: grew) : nil
        }
        .sorted { $0.grew == $1.grew ? $0.name < $1.name : $0.grew > $1.grew }
        .prefix(3).map { $0 }
    }

    /// Folders measured one child at a time, so the cause has a name of its own.
    private static let parents = ["Library/Developer/Xcode", "Library/Developer/CoreSimulator", "Library/Caches",
                                  "Library/Application Support", ".cache"]
    private static let whole = [".gradle": "Gradle", ".npm": "npm", ".cargo": "Rust packages", ".rustup": "Rust toolchains",
                                ".ollama": "Ollama", ".lmstudio": "LM Studio", ".codex": "Codex CLI", ".claude": "Claude Code",
                                ".docker": "Docker", ".android": "Android emulators and tools", ".pub-cache": "Dart packages",
                                ".m2": "Maven", ".konan": "Kotlin Native", ".bun": "Bun", ".nvm": "Node versions",
                                "Library/pnpm": "pnpm", "Library/Android": "Android SDK", "go": "Go"]
    private static let known = ["Library/Developer/Xcode/DerivedData": "Xcode build data",
                                "Library/Developer/Xcode/iOS DeviceSupport": "iOS device support",
                                "Library/Developer/Xcode/Archives": "Xcode archives",
                                "Library/Developer/CoreSimulator/Devices": "Simulator devices",
                                "Library/Developer/CoreSimulator/Caches": "Simulator caches"]

    /// Places to watch. Documents, Desktop, Downloads and other apps' containers are left out on purpose: reading them
    /// from the background would put a macOS permission question on screen.
    public static func places(home: URL, owners: [String: String]) -> [(url: URL, name: String)] {
        let files = FileManager.default
        func isFolder(_ url: URL) -> Bool {
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            return values?.isDirectory == true && values?.isSymbolicLink != true
        }
        // A link on the way could lead to another disk or a folder macOS asks about.
        func isPlain(_ path: String) -> Bool {
            var url = home
            return path.split(separator: "/").allSatisfy {
                url.appendPathComponent(String($0))
                return isFolder(url)
            }
        }
        var found: [(URL, String)] = []
        for parent in parents where isPlain(parent) {
            let folder = home.appendingPathComponent(parent)
            for child in (try? files.contentsOfDirectory(atPath: folder.path))?.sorted() ?? [] {
                // Apple's own support folders include contacts, call history and the permission records.
                if parent == "Library/Application Support",
                   child.hasPrefix("com.apple.") || ["AddressBook", "CallHistoryDB", "CallHistoryTransactions",
                                                     "Knowledge", "MobileSync", "CloudDocs"].contains(child) { continue }
                let url = folder.appendingPathComponent(child)
                guard isFolder(url) else { continue }
                found.append((url, known["\(parent)/\(child)"] ?? owners[child] ?? child))
            }
        }
        for (path, name) in whole.sorted(by: { $0.key < $1.key }) {
            if isPlain(path) { found.append((home.appendingPathComponent(path), name)) }
        }
        // A cache and an app's data often share a name; the folder it sits in tells them apart.
        let repeated = Set(Dictionary(grouping: found, by: \.1).filter { $0.value.count > 1 }.keys)
        return found.map { url, name in
            repeated.contains(name) ? (url, "\(name) (\(url.deletingLastPathComponent().lastPathComponent))") : (url, name)
        }
    }
}
