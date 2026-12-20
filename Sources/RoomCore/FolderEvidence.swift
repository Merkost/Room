import Darwin
import Foundation

/// The bounded, read-only look inside a folder that a description is built from. It reads names, sizes and dates,
/// follows no links, stays with the current user's files, and reads the bytes of exactly one kind of file: the first
/// 43 of `CACHEDIR.TAG`, which only answer yes or no.
public enum FolderEvidence {
    public struct Request: Equatable, Sendable {
        public let url: URL
        public let place: FolderPlace
        public let bytes: Int64
        public let files: Int
        /// Nil for a saved map, which keeps no dates.
        public let modifiedAt: Date?
        /// What the screen that found the folder knows about the project around it.
        public let tools: [String]

        public init(url: URL, place: FolderPlace, bytes: Int64, files: Int, modifiedAt: Date?, tools: [String] = []) {
            self.url = url
            self.place = place
            self.bytes = bytes
            self.files = files
            self.modifiedAt = modifiedAt
            self.tools = tools
        }
    }

    public static let smallestSubject: Int64 = 50_000_000
    public static let maximumSubjects = 24
    static let cacheTagSignature = "Signature: 8a477f597d28d172789f06886806bc55"

    /// The place a root's items sit in, or nil for roots Room already explains itself.
    public static func place(forRootID id: String) -> FolderPlace? {
        if id.hasPrefix("store-selected-") { return .approvedFolder }
        switch id {
        case "discovered-app-caches": return .appCaches
        case "discovered-hidden-caches": return .hiddenCaches
        case "discovered-logs": return .logs
        case "discovered-temporary": return .temporary
        case "discovered-user-cache": return .userCache
        default: return id.hasPrefix(CacheRoot.appCachePrefix) ? .appCaches : nil
        }
    }

    /// Installed apps' names by bundle identifier, read from the Applications folders.
    public static func installedOwners(home: URL) -> [String: String] {
        installedOwners(in: applicationFolders(home: home))
    }

    public static func installedIndex(home: URL) -> InstalledFolderOwners {
        let apps = InstalledApp.all(in: applicationFolders(home: home))
        return InstalledFolderOwners(bundles: Dictionary(grouping: apps, by: \.bundleID))
    }

    private static func applicationFolders(home: URL) -> [URL] {
        InstalledApp.standardFolders(home: home) + [URL(fileURLWithPath: "/System/Applications", isDirectory: true)]
    }

    static func installedOwners(in folders: [URL]) -> [String: String] {
        InstalledApp.titles(in: Dictionary(grouping: InstalledApp.all(in: folders), by: \.bundleID))
    }

    public static func subjects(for requests: [Request], home: URL, owners: [String: String], now: Date = Date(),
                                nodesPerFolder: Int = 2_000, secondsPerFolder: TimeInterval = 1,
                                secondsInAll: TimeInterval = 10,
                                isCancelled: @Sendable @escaping () -> Bool = { false }) -> [URL: FolderSubject] {
        subjects(for: requests, home: home, index: InstalledFolderOwners(owners), now: now, nodesPerFolder: nodesPerFolder,
                 secondsPerFolder: secondsPerFolder, secondsInAll: secondsInAll, isCancelled: isCancelled)
    }

    public static func subjects(for requests: [Request], home: URL, index: InstalledFolderOwners, now: Date = Date(),
                                nodesPerFolder: Int = 2_000, secondsPerFolder: TimeInterval = 1,
                                secondsInAll: TimeInterval = 10,
                                isCancelled: @Sendable @escaping () -> Bool = { false }) -> [URL: FolderSubject] {
        let end = Date().addingTimeInterval(secondsInAll)
        var result: [URL: FolderSubject] = [:]
        for request in requests.sorted(by: { $0.bytes > $1.bytes }) {
            if Task.isCancelled || isCancelled() { break }
            let deadline = min(end, Date().addingTimeInterval(secondsPerFolder))
            result[request.url] = subject(for: request, home: home, index: index, now: now,
                                          nodes: nodesPerFolder, deadline: deadline, isCancelled: isCancelled)
        }
        return result
    }

    /// Nil when the folder can't be opened as this person's own: a name alone is not enough to describe it.
    static func subject(for request: Request, home: URL, index: InstalledFolderOwners, now: Date, nodes: Int, deadline: Date,
                        isCancelled: @Sendable @escaping () -> Bool = { false }) -> FolderSubject? {
        let url = request.url.roomLexicallyNormalized
        let name = url.lastPathComponent
        let path = relativePath(url, home: home)
        var subject = FolderSubject(name: String(name.prefix(80)), path: String(path.prefix(160)), place: request.place,
                                    bytes: request.bytes, files: request.files,
                                    daysUnchanged: request.modifiedAt.map { max(0, Int(now.timeIntervalSince($0) / 86_400)) },
                                    projectTools: request.tools)
        var walk = Walk(nodes: nodes, deadline: deadline, isCancelled: isCancelled)
        let descriptor = open(url.roomWithoutSystemAliases.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        defer { close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_uid == getuid() else { return nil }

        if hasCacheTag(in: descriptor) { subject.marks.insert(.cacheTag) }
        if (try? url.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup) == true {
            subject.marks.insert(.noBackup)
        }
        var sizes: [(name: String, bytes: Int64)] = []
        subject.identity = "\(info.st_dev):\(info.st_ino)"
        subject.observedIdentity = FileIdentity(info)
        let listed = names(of: descriptor, limit: 64)
        subject.listing = listed.names
        walk.isPartial = listed.truncated
        for child in subject.listing {
            let before = walk.bytes
            walk.visit(child, in: descriptor, depth: 1)
            sizes.append((child, walk.bytes - before))
        }
        subject.children = sizes.sorted { $0.bytes == $1.bytes ? $0.name < $1.name : $0.bytes > $1.bytes }
            .prefix(8).map { String($0.name.prefix(40)) }
        // A single migration or patch may be missing from the six most frequent file types.
        if subject.hasProjectWork(at: path, types: walk.types) { subject.marks.insert(.hasProjectFiles) }
        let ranked = walk.types.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }
        var types = Dictionary(uniqueKeysWithValues: ranked.prefix(6).map { ($0.key, $0.value) })
        let rest = ranked.dropFirst(6).reduce(0) { $0 + $1.value }
        if rest > 0 { types["other", default: 0] += rest }
        subject.types = types
        subject.marks.formUnion(walk.marks)
        if walk.files > 0, walk.documents * 10 >= walk.files * 3 { subject.marks.insert(.mostlyDocuments) }
        subject.isPartial = walk.isPartial
        index.identify(&subject, folder: name, storagePath: path)
        return subject
    }

    /// For callers matching a single folder. A full pass builds the index once.
    static func owner(of name: String, in owners: [String: String]) -> (exact: String?, candidates: [String]) {
        let match = InstalledFolderOwners(owners).match(name)
        return (match.exact, match.candidates)
    }

    static func relative(_ url: URL, home: URL) -> String {
        String(relativePath(url, home: home).prefix(160))
    }

    private static func relativePath(_ url: URL, home: URL) -> String {
        let prefix = home.roomLexicallyNormalized.path + "/"
        // A folder outside home is named by itself: an absolute path can carry an account or a volume's name.
        return url.path.hasPrefix(prefix) ? "~/" + url.path.dropFirst(prefix.count) : "…/" + url.lastPathComponent
    }

    private static func hasCacheTag(in descriptor: Int32) -> Bool {
        let file = openat(descriptor, "CACHEDIR.TAG", O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard file >= 0 else { return false }
        defer { close(file) }
        var info = stat()
        let signature = Array(cacheTagSignature.utf8)
        guard fstat(file, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == getuid() else { return false }
        var buffer = [UInt8](repeating: 0, count: signature.count)
        let count = buffer.withUnsafeMutableBytes { read(file, $0.baseAddress, signature.count) }
        return count == signature.count && buffer == signature
    }

    private static func names(of descriptor: Int32, limit: Int) -> (names: [String], truncated: Bool) {
        let copy = openat(descriptor, ".", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard copy >= 0 else { return ([], true) }
        guard let directory = fdopendir(copy) else { close(copy); return ([], true) }
        defer { closedir(directory) }
        var names: [String] = []
        while let entry = readdir(directory) {
            let name = withUnsafePointer(to: entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN) + 1) { String(cString: $0) }
            }
            if name == "." || name == ".." { continue }
            if names.count >= limit { return (names.sorted(), true) }
            names.append(name)
        }
        return (names.sorted(), false)
    }

    private struct Walk {
        var nodes: Int
        let deadline: Date
        let isCancelled: @Sendable () -> Bool
        var isPartial = false
        var bytes: Int64 = 0
        var files = 0
        var documents = 0
        var types: [String: Int] = [:]
        var marks: Set<FolderMark> = []

        static let documentTypes: Set<String> = PersonalFile.extensions.union([
            "pdf", "txt", "rtf", "md", "jpg", "jpeg", "png", "heic", "raw", "cr2", "dng", "tif", "tiff",
            "mov", "mp4", "m4v", "mp3", "m4a", "wav", "flac",
        ])

        mutating func visit(_ name: String, in parent: Int32, depth: Int) {
            guard nodes > 0, depth <= 8, Date() < deadline, !Task.isCancelled, !isCancelled() else {
                isPartial = true
                return
            }
            nodes -= 1
            var info = stat()
            guard fstatat(parent, name, &info, AT_SYMLINK_NOFOLLOW) == 0, info.st_uid == getuid() else {
                isPartial = true
                return
            }
            let type = info.st_mode & S_IFMT
            let lower = name.lowercased()
            if let mark = PersonalFile.mark(lowercased: lower, isDirectory: type == S_IFDIR) {
                marks.insert(mark)
                if mark == .hasPersonalFiles {
                    let ext = (lower as NSString).pathExtension
                    if PersonalFile.isCredential(lowercased: lower, suffix: ext) { marks.insert(.hasCredentials) }
                    if PersonalFile.savedProgress.contains(ext) { marks.insert(.hasSavedProgress) }
                    if PersonalFile.isBackup(lowercased: lower, suffix: ext) { marks.insert(.hasBackups) }
                }
            }
            if type == S_IFDIR {
                if lower == ".git" { marks.insert(.hasGit) }
                if lower.hasSuffix(".app") { marks.insert(.hasApps) }
                let child = openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                guard child >= 0 else { isPartial = true; return }
                defer { close(child) }
                let inside = FolderEvidence.names(of: child, limit: min(512, max(0, nodes)))
                if inside.truncated { isPartial = true }
                for next in inside.names { visit(next, in: child, depth: depth + 1) }
                return
            }
            // Active IPC endpoints are not ordinary files, even if their parent carries a cache tag.
            if type == S_IFSOCK || type == S_IFIFO { isPartial = true; return }
            guard type == S_IFREG else { return }
            files += 1
            bytes += max(0, Int64(info.st_blocks) * 512)
            let ext = lower.split(separator: ".").count > 1 ? String(lower.split(separator: ".").last ?? "") : ""
            if let database = FolderMark.database(in: lower) {
                marks.insert(.hasDatabase)
                marks.insert(database)
            }
            if Self.documentTypes.contains(ext) { documents += 1 }
            types[ext.isEmpty || ext.count > 8 ? "other" : ext, default: 0] += 1
        }
    }
}
