import Darwin
import Foundation

/// Why Room will not move something. Protected rooms have no tick.
public enum FolderProtection: Equatable, Sendable {
    case outsideHome, home, library, standardFolder, cloud, hidden, package, containsLibrary, notAFolder, unverified
    case inTrash, roomRecords

    /// One plain sentence for the note under the map.
    public func sentence(name: String) -> String {
        switch self {
        case .outsideHome: "Room only moves folders inside your home folder"
        case .home: "Room will not move your home folder"
        case .library: "Room will not move \(name)"
        case .standardFolder: "macOS keeps your \(name) folder"
        case .inTrash: "It is already in Trash"
        case .roomRecords: "Room keeps its own records here"
        case .cloud: "Room will not move a synced folder"
        case .containsLibrary: "Room will not move a folder that holds a library"
        case .hidden: "Room will not move hidden folders"
        case .package: "Room will not move app or library packages"
        case .notAFolder: "Room moves folders only"
        case .unverified: "Room could not check \(name), so it stays"
        }
    }
}

/// Something a person should hear before a file or folder moves. Disk Map moves it only once each one is accepted.
public enum FolderCaution: String, Codable, Sendable, CaseIterable {
    // The order they are read in, the costliest mistake first.
    case secrets, savedWork, synced, holdsLibrary, package, library, hidden, unread

    public var sentence: String {
        switch self {
        case .secrets: "Holds keys or passwords. Losing them can lock you out"
        case .savedWork: "May contain your only copy of a backup or saved work"
        case .synced: "Synced, so it also leaves your other devices"
        case .holdsLibrary: "Holds a photo, music or project library"
        case .package: "Part of an app or a library, which may stop working"
        case .library: "In your Library, where apps keep settings, sign-ins and data"
        case .hidden: "Hidden. Tools keep their settings and downloads in places like this"
        case .unread: "Room could not read all of it, so it may hold more than shown"
        }
    }
}

/// Why a folder could be ticked without the person picking it out on the map, so it can be asked again at the move.
public enum FolderOffer: Equatable, Sendable {
    /// A folder Caches sorted into a group, found in this kind of place.
    case folder(FolderPlace)
    /// An installer that had sat unchanged.
    case installer
    /// One of the person's own files or folders that nothing had changed in for months.
    case untouched
}

/// The identity and metadata of a file or folder when it was offered.
public nonisolated struct FolderTrashStamp: Codable, Equatable, Sendable {
    public struct Time: Codable, Comparable, Sendable {
        public let seconds: Int
        public let nanoseconds: Int

        public init(seconds: Int, nanoseconds: Int = 0) {
            self.seconds = seconds
            self.nanoseconds = nanoseconds
        }

        public static func < (a: Self, b: Self) -> Bool {
            (a.seconds, a.nanoseconds) < (b.seconds, b.nanoseconds)
        }
    }

    public let device: UInt64
    public let inode: UInt64
    public let modifiedAt: Time
    /// The latest filesystem change, including inside a folder. Reading a file does not change it.
    public let changedAt: Time
    public let isDirectory: Bool

    /// The same file or folder, not modified since. Its name, attributes or what is inside a folder may differ.
    package func isSameFile(as live: Self) -> Bool {
        device == live.device && inode == live.inode && isDirectory == live.isDirectory && modifiedAt == live.modifiedAt
    }

    /// A quick check before Review. A directory stamp can be newer than its
    /// root because it includes descendants. The full tree is checked at move.
    package func matchesRoot(_ root: FileIdentity) -> Bool {
        let live = Self(root)
        return isSameFile(as: live) && (isDirectory ? live.changedAt <= changedAt : live.changedAt == changedAt)
    }

    /// Of the item alone, without what is inside a folder.
    package init(_ root: FileIdentity) {
        self.init(device: root.device, inode: root.inode,
                  modifiedAt: Time(seconds: Int(root.modifiedSeconds), nanoseconds: Int(root.modifiedNanoseconds)),
                  changedAt: Time(seconds: Int(root.changedSeconds), nanoseconds: Int(root.changedNanoseconds)),
                  isDirectory: root.mode & S_IFMT == S_IFDIR)
    }

    public init(device: UInt64, inode: UInt64, modifiedAt: Time, changedAt: Time, isDirectory: Bool) {
        self.device = device
        self.inode = inode
        self.modifiedAt = modifiedAt
        self.changedAt = changedAt
        self.isDirectory = isDirectory
    }
}

/// The worktree a build folder is in, as the scan saw it. The move asks everything about it again.
package struct WorktreeOrigin: Equatable, Sendable {
    package let tree: URL
    package let repository: URL

    package init(tree: URL, repository: URL) {
        self.tree = tree
        self.repository = repository
    }
}

/// One item chosen on the Disk Map, with the identity Room saw when the review opened.
public struct FolderTrashRequest: Equatable, Sendable {
    public let url: URL
    public let bytes: Int64
    public let device: UInt64
    public let inode: UInt64
    /// Set for a project's build folder (node_modules, .venv): the project it must still be the build output of.
    public let project: URL?
    /// The cautions the person accepted in the review. Anything new since then keeps the item where it is.
    public var accepted: Set<FolderCaution>
    /// Set when Room offered the tick. Accepting a caution never accepts that the offer no longer holds.
    public let offer: FolderOffer?
    public let expectedStamp: FolderTrashStamp?
    /// A measured Clean Up entry must still be the one seen at scan time.
    package var scannedIdentity: FileIdentity?
    package var chosenCategory: FolderCategory?
    package var copyKeeper: ExactCopyFile?
    /// Set for a build folder in a linked worktree. Such a request has checks of its own and passes no others.
    package var worktree: WorktreeOrigin?

    public init(url: URL, bytes: Int64, device: UInt64, inode: UInt64, project: URL? = nil,
                accepted: Set<FolderCaution> = [], offer: FolderOffer? = nil, expectedStamp: FolderTrashStamp? = nil) {
        self.url = url; self.bytes = bytes; self.device = device; self.inode = inode; self.project = project
        self.accepted = accepted; self.offer = offer; self.expectedStamp = expectedStamp
    }
}

public struct FolderTrashItem: Codable, Equatable, Sendable {
    public let originalPath: String
    public var trashPath: String?
    public let bytes: Int64
    public internal(set) var device: UInt64
    public internal(set) var inode: UInt64
    public var status: ActivityStatus
    public var message: String?
    /// Optional on receipts saved by earlier versions.
    package var parentInode: UInt64?
    package var trashModified: FolderTrashStamp.Time?
    package var trashParentInode: UInt64?
    /// The item's mode as it reached Trash. The App Store edition needs it to ask macOS for that exact item.
    package var trashMode: UInt16?
    /// App Store edition: access to this exact item in Trash, so History can check it and Put Back can reach it.
    package var trashAccessBookmark: Data?
}

/// A receipt for folders moved from the Disk Map. Saved before anything moves; Restore reads it back.
public enum FolderTrashError: Error, Equatable, Sendable {
    /// The receipt could not be written before the first move, so nothing moved.
    case receiptNotSaved
}

public struct FolderTrashReceipt: Codable, Identifiable, Equatable, Sendable {
    public let id: UUID
    public let date: Date
    public var items: [FolderTrashItem]
    /// Where the folders were chosen: nil for the Disk Map, "developer" for project build folders.
    public var origin: String?
    /// A later write of this receipt failed: what moved is known now, but may not survive a relaunch.
    public internal(set) var receiptWriteFailed = false

    private enum CodingKeys: String, CodingKey { case id, date, items, origin }

    /// Bytes that actually left their place (in Trash now or put back since); failed items never count.
    public var movedBytes: Int64 { items.filter { $0.status == .trashed || $0.status == .restored }.reduce(0) { $0 + $1.bytes } }
    public var movedCount: Int { items.filter { $0.status == .trashed || $0.status == .restored }.count }
    public var trashedBytes: Int64 { items.filter { $0.status == .trashed }.reduce(0) { $0 + $1.bytes } }
    public var canRestore: Bool { items.contains { $0.status == .trashed && $0.trashPath != nil } }
    public var restoredCount: Int { items.filter { $0.status == .restored }.count }
    public var failedCount: Int { items.filter { $0.status == .failed }.count }
}

/// Moves a person's own files and folders to Trash from the Disk Map, with a receipt and Restore (Direct edition).
/// Separate from `CacheEngine` on purpose: that engine only moves candidates minted by a completed cache scan, and
/// this one must never widen it. Everything is re-checked just before it moves: still inside home, not locked, a
/// real file or folder (no link, no mount point), the same one (device and inode) Room saw in the review, and with
/// no caution the person has not accepted.
public actor FolderTrashEngine {
    private let home: URL
    private let directory: URL
    /// Room's own folder: it, what is in it and what holds it never move.
    private let records: URL
    private let trash: @Sendable (URL) throws -> URL
    private let usesSystemTrash: Bool
    private let now: @Sendable () -> Date
    /// Says where tools keep their worktrees.
    private let environment: [String: String]
    private static let session = RoomReceiptSession<FolderTrashReceipt>()
    #if !ROOM_APP_STORE
    /// Runs after a worktree's build is measured, so that a test can change things at that very moment.
    private var walked: (@Sendable () async throws -> Void)?
    func afterWalk(_ run: @escaping @Sendable () async throws -> Void) { walked = run }
    #endif

    public init(home: URL = FileManager.default.homeDirectoryForCurrentUser, directory: URL, records: URL? = nil,
                trash: (@Sendable (URL) throws -> URL)? = nil, now: @escaping @Sendable () -> Date = Date.init,
                environment: [String: String] = ProcessInfo.processInfo.environment) {
        self.now = now
        self.environment = environment
        self.home = home.standardizedFileURL.resolvingSymlinksInPath()
        self.directory = directory
        self.records = (records ?? directory).standardizedFileURL.resolvingSymlinksInPath()
        self.usesSystemTrash = trash == nil
        self.trash = trash ?? { url in
            var result: NSURL?
            try FileManager.default.trashItem(at: url, resultingItemURL: &result)
            guard let result else { throw CocoaError(.fileWriteUnknown) }
            return result as URL
        }
    }

    // MARK: Protection (pure)

    /// The most items Room looks through before it says it could not read everything.
    public static let walkLimit = 400_000
    private static let secretFolders: Set<String> = [".ssh", ".gnupg", ".aws", ".kube"]
    /// How bundle identifiers start.
    private static let identifierRoots: Set<String> = ["com", "org", "net", "io", "co", "me", "dev", "app", "ai", "de",
                                                       "uk", "eu", "us", "jp", "cn", "fr", "ru", "ch", "nl", "se", "au"]

    // `protection` is the strict rule for what Room finds on its own (Developer). `mapProtection` and the cautions
    // are for what a person picks on the Disk Map, where only a few places stay locked.

    private static let libraryNames: Set<String> = ["library", "applications", "system", ".trash"]
    /// The standard folders at the home root: their contents stay selectable, the folders themselves never move.
    private static let standardNames: Set<String> = ["desktop", "documents", "downloads", "movies", "music", "pictures", "public"]
    /// Top-level synced folders (iCloud Desktop & Documents are the standard folders above; Library/CloudStorage and
    /// Mobile Documents sit under Library).
    private static let cloudPrefixes = ["icloud", "dropbox", "onedrive", "google drive", "googledrive", "box", "pcloud", "mega",
                                        "sync", "nextcloud", "creative cloud files", "tresorit"]
    private static let packageExtensions: Set<String> = ["app", "photoslibrary", "musiclibrary", "tvlibrary", "bundle",
                                                         "framework", "plugin", "kext", "pkg", "sparsebundle", "xcarchive"]
    /// Libraries holding a person's media or work: a folder that contains one never moves as a whole.
    public static let libraryExtensions: Set<String> = ["photoslibrary", "photolibrary", "musiclibrary", "tvlibrary",
                                                        "imovielibrary", "fcpbundle", "logicx", "band", "sparsebundle",
                                                        "aplibrary", "migratedphotolibrary"]

    /// Whether a folder is protected, from its path alone (the Disk Map hides ticks with this). `home` is the real,
    /// symlink-resolved home folder.
    public nonisolated static func protection(for url: URL, home: URL) -> FolderProtection? {
        // APFS is case-insensitive by default: "library" is Library, "/USERS/x" is /Users/x.
        let homeParts = home.standardizedFileURL.pathComponents.map { $0.lowercased() }
        let parts = url.standardizedFileURL.pathComponents.map { $0.lowercased() }
        guard parts.count >= homeParts.count, Array(parts.prefix(homeParts.count)) == homeParts else { return .outsideHome }
        let inside = Array(parts.dropFirst(homeParts.count))
        guard let first = inside.first else { return .home }
        if inside.contains("..") || inside.contains(".") { return .unverified }
        if libraryNames.contains(first) { return .library }
        if inside.count == 1, standardNames.contains(first) { return .standardFolder }
        if inside.count == 1, cloudPrefixes.contains(where: { first.hasPrefix($0) }) { return .cloud }
        if inside.contains(where: { $0.hasPrefix(".") }) { return .hidden }
        if inside.contains(where: { packageExtensions.contains(($0 as NSString).pathExtension.lowercased()) }) { return .package }
        return nil
    }

    /// What stays locked on the Disk Map: only what macOS keeps, home itself, Trash and Room's own records.
    public nonisolated static func mapProtection(for url: URL, home: URL, records: URL) -> FolderProtection? {
        guard let inside = parts(of: url, inside: home) else { return .outsideHome }
        guard let first = inside.first else { return .home }
        if inside.contains("..") || inside.contains(".") { return .unverified }
        if first == ".trash" { return .inTrash }
        // macOS puts a "deny delete" rule on these.
        if inside.count == 1, standardNames.contains(first) || first == "library" { return .standardFolder }
        let item = url.standardizedFileURL.pathComponents.map { $0.lowercased() }
        let kept = records.standardizedFileURL.pathComponents.map { $0.lowercased() }
        if item.starts(with: kept) || kept.starts(with: item) { return .roomRecords }
        return nil
    }

    /// The cautions a path alone shows. `cautions(for:)` adds what is inside.
    public nonisolated static func pathCautions(for url: URL, home: URL) -> Set<FolderCaution> {
        guard let inside = parts(of: url, inside: home), let first = inside.first else { return [] }
        let librarySection = first == "library" && inside.count > 1 ? inside[1] : nil
        var found: Set<FolderCaution> = []
        if librarySection != nil { found.insert(.library) }
        if secretFolders.contains(first) || librarySection == "keychains" { found.insert(.secrets) }
        for name in inside {
            if let caution = personalCaution(lowercased: name) { found.insert(caution) }
        }
        if inside.dropLast().contains(where: { libraryExtensions.contains(($0 as NSString).pathExtension) }) {
            found.insert(.holdsLibrary)
        }
        if cloudPrefixes.contains(where: { first == $0 || first.hasPrefix($0 + " ") })
            || librarySection == "mobile documents" || librarySection == "cloudstorage" { found.insert(.synced) }
        if inside.contains(where: { $0.hasPrefix(".") }) { found.insert(.hidden) }
        if inside.contains(where: isPackage) { found.insert(.package) }
        return found
    }

    /// Use the same whole-name and extension checks as the automatic suggestions.
    private nonisolated static func personalCaution(lowercased name: String) -> FolderCaution? {
        let ext = (name as NSString).pathExtension
        if PersonalFile.isCredential(lowercased: name, suffix: ext) { return .secrets }
        return PersonalFile.isSavedWork(lowercased: name, suffix: ext) ? .savedWork : nil
    }

    /// A picker can start below the package itself, outside an enumerator's descendant checks.
    nonisolated static func insidePackage(_ url: URL) -> Bool {
        url.pathComponents.contains { name in
            let ext = (name as NSString).pathExtension.lowercased()
            return packageExtensions.contains(ext) || libraryExtensions.contains(ext)
        }
    }

    /// "Tool.app" and "zoom.us.app" are packages. "com.example.app", a folder named by bundle identifier, is not.
    private nonisolated static func isPackage(_ name: String) -> Bool {
        let ext = (name as NSString).pathExtension
        guard packageExtensions.contains(ext) else { return false }
        let labels = name.split(separator: ".")
        return !(ext == "app" && labels.count > 2 && !name.contains(" ")
            && identifierRoots.contains(labels[0].lowercased()))
    }

    /// The lowercased path components below home, or nil when the path is not inside it. APFS ignores case.
    private nonisolated static func parts(of url: URL, inside home: URL) -> [String]? {
        let homeParts = home.standardizedFileURL.pathComponents.map { $0.lowercased() }
        let parts = url.standardizedFileURL.pathComponents.map { $0.lowercased() }
        guard parts.starts(with: homeParts) else { return nil }
        return Array(parts.dropFirst(homeParts.count))
    }

    /// Everything to say about an item before it moves: what its path shows, and what is inside it now.
    public func cautions(for url: URL) -> Set<FolderCaution> {
        guard !Task.isCancelled else { return [.unread] }
        var found = Self.pathCautions(for: url, home: home)
        var info = stat()
        let exists = lstat(url.path, &info) == 0
        // A downloaded "Setup.pkg" is a file of its own, not a piece of an app: only the folders above it count.
        if exists, (info.st_mode & S_IFMT) == S_IFREG,
           !Self.pathCautions(for: url.deletingLastPathComponent(), home: home).contains(.package) {
            found.remove(.package)
        }
        if (try? url.resourceValues(forKeys: [.isUbiquitousItemKey]))?.isUbiquitousItem == true { found.insert(.synced) }
        if Self.libraryExtensions.contains(url.pathExtension.lowercased()) { found.insert(.holdsLibrary) }
        guard exists, (info.st_mode & S_IFMT) == S_IFDIR else { return found }
        guard info.st_flags & UInt32(SF_DATALESS) == 0 else { return found.union([.unread]) }
        var unread = false
        guard let walker = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.isDirectoryKey],
                                                          options: [.skipsPackageDescendants],
                                                          errorHandler: { _, _ in unread = true; return !Task.isCancelled }) else {
            return found.union([.unread])
        }
        var seen = 0
        for case let item as URL in walker {
            seen += 1
            if seen > Self.walkLimit || Task.isCancelled { unread = true; break }
            var child = stat()
            if lstat(item.path, &child) != 0 {
                unread = true
                walker.skipDescendants()
            } else if child.st_mode & S_IFMT == S_IFDIR,
                      child.st_dev != info.st_dev || child.st_flags & UInt32(SF_DATALESS) != 0 {
                unread = true
                walker.skipDescendants()
            }
            if Self.libraryExtensions.contains(item.pathExtension.lowercased()) { found.insert(.holdsLibrary) }
            if let caution = Self.personalCaution(lowercased: item.lastPathComponent.lowercased()) { found.insert(caution) }
        }
        if unread { found.insert(.unread) }
        return found
    }

    package func cautions(for request: FolderTrashRequest) -> Set<FolderCaution> {
        guard request.expectedStamp != nil else { return cautions(for: request.url) }
        return (try? withoutDatalessMaterialization {
            guard localSortMetadata(request.url, under: home) != nil else { return [.unread] }
            return cautions(for: request.url)
        }) ?? [.unread]
    }

    /// The identity of a file or folder right now, or nil when it is a link, a mount point or something else.
    public nonisolated static func identity(of url: URL) -> (device: UInt64, inode: UInt64)? {
        var info = stat()
        guard lstat(url.path, &info) == 0, [S_IFDIR, S_IFREG].contains(info.st_mode & S_IFMT) else { return nil }
        var parent = stat()
        guard lstat(url.deletingLastPathComponent().path, &parent) == 0, parent.st_dev == info.st_dev else { return nil }
        return (UInt64(UInt32(bitPattern: info.st_dev)), UInt64(info.st_ino))
    }

    /// Metadata only. A bounded walk can spot edits inside a folder even when the folder's own date did not change.
    public nonisolated static func stamp(of url: URL) -> FolderTrashStamp? {
        var remaining = 50_001
        return observe(url, offering: nil, remaining: &remaining)?.stamp
    }

    package nonisolated enum SortOffer { case untouched, installer }

    package nonisolated struct Observation {
        package let stamp: FolderTrashStamp
        package let bytes: Int64
        package let files: Int
        package let newest: Date
        package let latestChildChange: FolderTrashStamp.Time?
    }

    /// The stamp and the card's facts come from the same stat calls. Pick a smaller shared budget for discovery.
    package nonisolated static func observe(_ url: URL, offering: SortOffer?, olderThan: Date? = nil,
                                           under home: URL? = nil, remaining: inout Int,
                                           readStat: (String) -> stat? = readSortStat,
                                           readDateAdded: (URL) throws -> Date? = dateAdded) -> Observation? {
        try? withoutDatalessMaterialization {
            observeLocal(url, offering: offering, olderThan: olderThan, under: home,
                         remaining: &remaining, readStat: readStat, readDateAdded: readDateAdded)
        }
    }

    private nonisolated static func observeLocal(_ url: URL, offering: SortOffer?, olderThan: Date?, under home: URL?,
                                                 remaining: inout Int, readStat: (String) -> stat?,
                                                 readDateAdded: (URL) throws -> Date?) -> Observation? {
        guard remaining > 0, !Task.isCancelled else { return nil }
        remaining -= 1
        let path = url.standardizedFileURL
        let info: stat
        if let home {
            guard let local = localSortMetadata(path, under: home, readStat: readStat) else { return nil }
            info = local
        } else {
            guard path.resolvingSymlinksInPath().path == path.path,
                  let local = readStat(path.path), [S_IFDIR, S_IFREG].contains(local.st_mode & S_IFMT),
                  let parent = readStat(path.deletingLastPathComponent().path),
                  local.st_dev == parent.st_dev, local.st_flags & UInt32(SF_DATALESS) == 0 else { return nil }
            info = local
        }
        let directory = info.st_mode & S_IFMT == S_IFDIR
        let modified = stampTime(info.st_mtimespec)
        let changed = stampTime(info.st_ctimespec)
        var latestChildChange: FolderTrashStamp.Time?
        var newest = fileDate(info.st_birthtimespec)
        var bytes: Int64 = 0
        var files = 0
        if let offering {
            switch offering {
            case .untouched where UntouchedFinder.isKept(path.lastPathComponent): return nil
            case .installer:
                guard OldInstallerFinder.extensions.contains(path.pathExtension.lowercased()),
                      !UntouchedFinder.isKept(path.deletingLastPathComponent().lastPathComponent) else { return nil }
            default: break
            }
            if !directory || offering == .installer { newest = max(newest, fileDate(info.st_mtimespec)) }
            do {
                if let added = try readDateAdded(path) { newest = max(newest, added) }
            } catch { return nil }
            if let olderThan, newest > olderThan { return nil }
            if !directory {
                files = 1
                bytes = allocatedBytes(info)
            }
        }
        if directory {
            var unread = false
            guard let walk = FileManager.default.enumerator(at: path, includingPropertiesForKeys: nil,
                                                             errorHandler: { _, _ in unread = true; return false })
            else { return nil }
            for (index, entry) in walk.enumerated() {
                guard index < 50_000, remaining > 0, !Task.isCancelled,
                      let url = entry as? URL, let child = readStat(url.path),
                      child.st_dev == info.st_dev, child.st_flags & UInt32(SF_DATALESS) == 0 else { return nil }
                remaining -= 1
                let type = child.st_mode & S_IFMT
                let change = stampTime(child.st_ctimespec)
                latestChildChange = max(latestChildChange ?? change, change)
                if let offering {
                    if offering == .untouched {
                        let name = url.lastPathComponent
                        guard !UntouchedFinder.isProjectSign(name), !UntouchedFinder.isKept(name) else { return nil }
                        if UntouchedFinder.ignoredNames.contains(name.lowercased()) { continue }
                    } else if PersonalFile.keepsFromAgeSuggestions(url.lastPathComponent) {
                        return nil
                    }
                    if type == S_IFREG {
                        files += 1
                        bytes += allocatedBytes(child)
                    }
                    if type != S_IFDIR || offering == .installer {
                        newest = max(newest, fileDate(child.st_mtimespec), fileDate(child.st_birthtimespec))
                        if let olderThan, newest > olderThan { return nil }
                    }
                }
            }
            guard !unread else { return nil }
        }
        if directory || offering != nil {
            guard let after = readStat(path.path), after.st_ino == info.st_ino, after.st_dev == info.st_dev,
                  after.st_flags & UInt32(SF_DATALESS) == 0,
                  stampTime(after.st_ctimespec) == stampTime(info.st_ctimespec) else { return nil }
        }
        let stamp = FolderTrashStamp(device: UInt64(UInt32(bitPattern: info.st_dev)), inode: UInt64(info.st_ino), modifiedAt: modified,
                                    changedAt: max(changed, latestChildChange ?? changed), isDirectory: directory)
        return Observation(stamp: stamp, bytes: bytes, files: files, newest: newest, latestChildChange: latestChildChange)
    }

    package nonisolated static func dateAdded(_ url: URL) throws -> Date? {
        try URL(fileURLWithPath: url.path, isDirectory: url.hasDirectoryPath)
            .resourceValues(forKeys: [.addedToDirectoryDateKey]).addedToDirectoryDate
    }

    private nonisolated static func allocatedBytes(_ info: stat) -> Int64 {
        // Another hard link can keep all these blocks on disk.
        guard info.st_nlink == 1 else { return 0 }
        return max(0, Int64(info.st_blocks) * 512)
    }

    private nonisolated static func fileDate(_ time: timespec) -> Date {
        Date(timeIntervalSince1970: Double(time.tv_sec) + Double(time.tv_nsec) / 1_000_000_000)
    }

    private nonisolated static func stampTime(_ time: timespec) -> FolderTrashStamp.Time {
        .init(seconds: time.tv_sec, nanoseconds: time.tv_nsec)
    }

    /// Whether a folder holds a library package anywhere inside (packages are not descended into). Nil when the walk
    /// is too large to finish, which counts as unverified.
    public nonisolated static func containsLibrary(_ url: URL, limit: Int = walkLimit) -> Bool? {
        guard !Task.isCancelled, let walker = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.isDirectoryKey],
                                                                            options: [.skipsPackageDescendants]) else { return nil }
        var seen = 0
        for case let item as URL in walker {
            seen += 1
            if seen > limit || Task.isCancelled { return nil }
            if libraryExtensions.contains(item.pathExtension.lowercased()) { return true }
        }
        return false
    }

    // MARK: Move and restore

    /// Suspends only while a worktree's build is checked, and the actor serves other calls meanwhile.
    public func move(_ requests: [FolderTrashRequest], origin: String? = nil) async throws -> FolderTrashReceipt {
        var receipt = FolderTrashReceipt(id: UUID(), date: Date(), items: requests.map {
            FolderTrashItem(originalPath: $0.url.standardizedFileURL.path, trashPath: nil, bytes: $0.bytes,
                            device: $0.device, inode: $0.inode, status: .pending, message: nil)
        }, origin: origin)
        let id = receipt.id
        guard Self.session.begin(id) else { throw FolderTrashError.receiptNotSaved }
        defer { Self.session.end(id) }
        // The receipt exists before anything moves, so an interrupted move can still be traced. No receipt, no move.
        do { try save(receipt) } catch { throw FolderTrashError.receiptNotSaved }
        let paths = Set(requests.map { $0.url.standardizedFileURL.path })
        let conflict = requests.compactMap(\.copyKeeper).contains { keeper in
            paths.contains(keeper.url.standardizedFileURL.path) || requests.contains { request in
                request.inode == keeper.stamp.inode && request.device == keeper.stamp.device
                    || keeper.url.path.hasPrefix(request.url.standardizedFileURL.path + "/")
            }
        }
        for index in receipt.items.indices {
            if conflict {
                receipt.items[index].status = .failed
                receipt.items[index].message = "A copy marked to keep is in the selection. Nothing moved."
                continue
            }
            if receipt.receiptWriteFailed {
                receipt.items[index].status = .failed
                receipt.items[index].message = "Room could not update its receipt, so it stopped before this folder."
                continue
            }
            let item = receipt.items[index]
            let request = requests[index]
            let url = if let stamp = request.expectedStamp {
                URL(fileURLWithPath: item.originalPath, isDirectory: stamp.isDirectory)
            } else {
                URL(fileURLWithPath: item.originalPath)
            }
            #if ROOM_APP_STORE
            let refusal: String? = nil
            #else
            let refusal: String? = if let worktree = request.worktree {
                await worktreeProblem(url, request, worktree)
            } else {
                nil
            }
            #endif
            // No await from here to the Trash call, so what was just checked is what moves.
            if let problem = refusal ?? check(url, request) {
                receipt.items[index].status = .failed
                receipt.items[index].message = problem
                continue
            }
            receipt.items[index].parentInode = Self.identity(of: url.deletingLastPathComponent())?.inode
            do {
                record(&receipt.items[index], at: try trash(url), from: url)
            } catch where Self.isStillThere(item) {
                receipt.items[index].status = .failed
                receipt.items[index].message = "macOS did not let this move. It is where it was."
            } catch {
                // macOS reported a failure, yet the item left its place. Only an item found in Trash counts as moved:
                // anything else would put space and a Put Back on the receipt that Room can't stand behind.
                if let found = foundInTrash(item) {
                    record(&receipt.items[index], at: found, from: url)
                    if receipt.items[index].status == .trashed, receipt.items[index].message == nil {
                        receipt.items[index].message = "macOS reported a problem, but this reached Trash. Put it back from History."
                    }
                } else {
                    receipt.items[index].status = .failed
                    receipt.items[index].message = "This is no longer where it was, and Room can’t tell where it went. Check Trash in Finder."
                }
            }
            do { try save(receipt) } catch { receipt.receiptWriteFailed = true }
        }
        return finish(receipt)
    }

    /// Fills in where an item reached in Trash, then checks it is the item that was reviewed.
    private func record(_ item: inout FolderTrashItem, at destination: URL, from original: URL) {
        item.trashParentInode = Reclaim.rootStatus(destination.deletingLastPathComponent().roomWithoutSystemAliases)?.st_ino
        let reached = readSortStat(destination.path)
        item.trashModified = reached.map { Self.stampTime($0.st_mtimespec) }
        item.trashMode = reached?.st_mode
        item.trashPath = destination.path
        item.status = .trashed
        landed(&item, at: destination, from: original)
        #if ROOM_APP_STORE
        if item.trashPath != nil {
            item.trashAccessBookmark = try? destination.bookmarkData(options: [.withSecurityScope],
                includingResourceValuesForKeys: nil, relativeTo: nil)
        }
        #endif
    }

    /// The most Trash entries Room looks through for an item macOS did not report.
    static let trashSearchLimit = 20_000

    /// Looks for exactly this item (device and inode) at the top of the person's own Trash, on the home disk only.
    /// Another volume's Trash is never read, as in the cache engine.
    private func foundInTrash(_ item: FolderTrashItem) -> URL? {
        guard let homeDisk = Self.identity(of: home), homeDisk.device == item.device else { return nil }
        let trash = home.appendingPathComponent(".Trash", isDirectory: true)
        guard let folder = opendir(trash.path) else { return nil }
        defer { closedir(folder) }
        let descriptor = dirfd(folder)
        var seen = 0
        while seen < Self.trashSearchLimit, let entry = readdir(folder) {
            seen += 1
            let name = withUnsafeBytes(of: entry.pointee.d_name) { raw in
                String(cString: raw.bindMemory(to: CChar.self).baseAddress!)
            }
            guard name != ".", name != ".." else { continue }
            var info = stat()
            guard fstatat(descriptor, name, &info, AT_SYMLINK_NOFOLLOW) == 0,
                  UInt64(info.st_ino) == item.inode, UInt64(UInt32(bitPattern: info.st_dev)) == item.device else { continue }
            return trash.appendingPathComponent(name)
        }
        return nil
    }

    /// Something can take an item's place between the last check and the move. What reached Trash is then not
    /// what was reviewed: it goes straight back when its place is still free; otherwise the receipt follows it.
    private func landed(_ item: inout FolderTrashItem, at destination: URL, from original: URL) {
        guard let info = readSortStat(destination.path) else { return }
        let device = UInt64(UInt32(bitPattern: info.st_dev))
        let inode = UInt64(info.st_ino)
        guard device != item.device || inode != item.inode else { return }
        if (try? FileManager.default.moveItem(at: destination, to: original)) != nil {
            item.status = .failed
            item.trashPath = nil
            item.trashParentInode = nil
            item.trashModified = nil
            item.trashMode = nil
            item.trashAccessBookmark = nil
            item.message = "Something took its place just before it moved. Room put that back and moved nothing."
        } else {
            item.device = device
            item.inode = inode
            item.message = "Something took its place just before it moved, and that went to Trash. Put it back from History."
        }
    }

    /// Puts trashed folders back when the Trash item is still the same folder and nothing has taken its place.
    package func recoveryOptions(_ receipt: FolderTrashReceipt) -> [String: RoomRestoreState] {
        var result: [String: RoomRestoreState] = [:]
        for item in receipt.items where item.status == .trashed {
            if Task.isCancelled { break }
            result[item.originalPath] = Self.withTrashAccess(item) {
                recoveryOption(item).observing(item.trashPath.map { Self.presence(item, trashPath: $0) } ?? .unobservable)
            }
        }
        return result
    }

    private func currentReceipt(_ id: UUID) -> FolderTrashReceipt? {
        Self.session.unsaved(in: directory)[id] ?? load(id).map(Self.interrupted)
    }

    /// Runs `body` with the saved access to the item's place in Trash. Only the App Store edition needs it.
    private nonisolated static func withTrashAccess<T>(_ item: FolderTrashItem, _ body: () -> T) -> T {
        #if ROOM_APP_STORE
        guard let url = savedTrashAccess(item)?.url, url.startAccessingSecurityScopedResource() else { return body() }
        defer { url.stopAccessingSecurityScopedResource() }
        #endif
        return body()
    }

    /// Whether the access saved with the item still reaches that very item, so Put Back needn't ask macOS for it.
    package nonisolated static func savedTrashAccessWorks(_ item: FolderTrashItem) -> Bool {
        guard let saved = savedTrashAccess(item), !saved.stale,
              saved.url.startAccessingSecurityScopedResource() else { return false }
        defer { saved.url.stopAccessingSecurityScopedResource() }
        guard let info = readSortStat(saved.url.path) else { return false }
        return UInt64(UInt32(bitPattern: info.st_dev)) == item.device && UInt64(info.st_ino) == item.inode
    }

    /// The saved access, resolved without a prompt. nil when it leads anywhere but the item's place in Trash.
    private nonisolated static func savedTrashAccess(_ item: FolderTrashItem) -> (url: URL, stale: Bool)? {
        guard let bookmark = item.trashAccessBookmark else { return nil }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: bookmark, options: [.withSecurityScope, .withoutUI],
                                 relativeTo: nil, bookmarkDataIsStale: &stale),
              url.roomLexicallyNormalized.path == item.trashPath.map({ URL(fileURLWithPath: $0).roomLexicallyNormalized.path })
        else { return nil }
        return (url, stale)
    }

    package func verifiedTrashURL(receiptID: UUID, item: FolderTrashItem) -> URL? {
        guard !Task.isCancelled, !Self.session.isWriting(receiptID), let receipt = currentReceipt(receiptID),
              RoomRestoreScope.only([item]).indices(in: receipt.items, key: \.originalPath, path: \.originalPath,
                                                     status: \.status) != nil else { return nil }
        return Self.withTrashAccess(item) { verifiedSource(item) }
    }

    private func verifiedSource(_ item: FolderTrashItem) -> URL? {
        guard let path = item.trashPath, path.hasPrefix("/"), !path.utf8.contains(0) else { return nil }
        let url = URL(fileURLWithPath: path, isDirectory: false)
        guard url.roomLexicallyNormalized.path == path else { return nil }
        if usesSystemTrash {
            let bin = home.appendingPathComponent(".Trash", isDirectory: true).roomWithoutSystemAliases
            guard url.deletingLastPathComponent().roomWithoutSystemAliases.path == bin.path else { return nil }
        }
        let source = RoomRestoreSource(url: url, device: item.device, inode: item.inode, parentInode: item.trashParentInode)
        return source.verified { Self.matchesModification(item, $0) } ? url : nil
    }

    private nonisolated static func matchesModification(_ item: FolderTrashItem, _ info: stat) -> Bool {
        item.trashModified.map { stampTime(info.st_mtimespec) == $0 } != false
    }

    private func recoveryOption(_ item: FolderTrashItem) -> RoomRestoreState {
        guard verifiedSource(item) != nil, item.originalPath.hasPrefix("/"), !item.originalPath.utf8.contains(0) else { return .unavailable }
        let destination = URL(fileURLWithPath: item.originalPath, isDirectory: false)
        guard destination.roomLexicallyNormalized.path == item.originalPath else { return .unavailable }
        let parent = destination.deletingLastPathComponent().standardizedFileURL
        guard parent.resolvingSymlinksInPath().path == parent.path, Self.protection(for: parent, home: home) != .outsideHome,
              let current = readSortStat(parent.path), current.st_mode & S_IFMT == S_IFDIR,
              UInt64(UInt32(bitPattern: current.st_dev)) == item.device,
              item.parentInode.map({ $0 == current.st_ino }) != false else { return .unavailable }
        var occupied = stat()
        if lstat(destination.path, &occupied) == 0 { return .occupied }
        return errno == ENOENT ? .ready : .unavailable
    }

    public func restore(receiptID: UUID, scope: RoomRestoreScope<FolderTrashItem> = .all) -> FolderTrashReceipt? {
        guard Self.session.begin(receiptID) else { return nil }
        defer { Self.session.end(receiptID) }
        guard var receipt = currentReceipt(receiptID),
              let indices = scope.indices(in: receipt.items, key: \.originalPath, path: \.originalPath, status: \.status)
        else { return nil }
        for index in indices {
            if Task.isCancelled { break }
            let item = receipt.items[index]
            guard let trashPath = item.trashPath else { continue }
            let source = URL(fileURLWithPath: trashPath, isDirectory: false)
            let destination = URL(fileURLWithPath: item.originalPath, isDirectory: false)
            let (option, outcome) = Self.withTrashAccess(item) { () -> (RoomRestoreState, RoomRestoreSource.Outcome?) in
                let option = recoveryOption(item)
                guard option == .ready else { return (option, nil) }
                let location = RoomRestoreSource(url: source, device: item.device, inode: item.inode, parentInode: item.trashParentInode)
                return (option, location.restore(to: destination, parentInode: item.parentInode) { Self.matchesModification(item, $0) })
            }
            guard let outcome else {
                receipt.items[index].message = option == .occupied
                    ? "Something else is at the original place now. It stays in Trash."
                    : "The item or its original folder changed or is unavailable. Check Trash in Finder."
                continue
            }
            if outcome == .moved {
                receipt.items[index].status = .restored
                receipt.items[index].message = nil
                // Saved per item, as the cache engine does: if Room quits now, History still knows this went back.
                do { try save(receipt) } catch { receipt.receiptWriteFailed = true }
            } else {
                receipt.items[index].message = "Room could not put it back. Check Trash in Finder."
            }
        }
        return finish(receipt)
    }

    private func finish(_ value: FolderTrashReceipt) -> FolderTrashReceipt {
        var receipt = value
        receipt.receiptWriteFailed = false
        do { try save(receipt) } catch { receipt.receiptWriteFailed = true }
        Self.session.finish(receipt, in: directory, saved: !receipt.receiptWriteFailed)
        return receipt
    }

    public func history() -> [FolderTrashReceipt] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        var records = Self.session.unsaved(in: directory)
        for file in files where file.pathExtension == "json" {
            guard let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent),
                  records[id] == nil, let saved = load(id) else { continue }
            records[id] = Self.interrupted(saved)
        }
        return records.values.filter { !Self.session.isWriting($0.id) }.sorted { $0.date > $1.date }
    }

    package nonisolated static func observation(_ receipt: FolderTrashReceipt) -> RoomTrashObservation? {
        RoomTrashPresence.observation(receipt.items.compactMap { item in
            switch item.status {
            case .restored: return (item.bytes, .putBack)
            case .trashed: return item.trashPath.map { (item.bytes, presence(item, trashPath: $0)) }
            case .pending, .failed: return nil
            }
        })
    }

    private nonisolated static func presence(_ item: FolderTrashItem, trashPath: String) -> RoomTrashItemState {
        guard trashPath.hasPrefix("/"), !trashPath.utf8.contains(0) else { return .unknown }
        let url = URL(fileURLWithPath: trashPath, isDirectory: false)
        guard url.roomLexicallyNormalized.path == trashPath else { return .unknown }
        let present: Bool? = Reclaim.withParent(of: url.roomWithoutSystemAliases) { parent, name in
            guard RoomRestoreSource.matchesDirectory(parent, device: item.device, inode: item.trashParentInode) else { return nil }
            var info = stat()
            if fstatat(parent, name, &info, AT_SYMLINK_NOFOLLOW) == 0 {
                return info.st_ino == item.inode && UInt64(UInt32(bitPattern: info.st_dev)) == item.device
            }
            return errno == ENOENT ? false : nil
        }
        guard let present else { return .unknown }
        if present { return .present }
        let original = URL(fileURLWithPath: item.originalPath, isDirectory: false)
        guard RoomTrashProbe.sameDisk(at: original, device: item.device) else { return .unknown }
        guard isStillThere(item) else { return .gone }
        return FileIdentity.scanRoot(original)?.inode == item.inode ? .putBack : .unknown
    }

    /// An item still pending here was never answered for: Room quit during the move. Say what the disk shows.
    private nonisolated static func interrupted(_ receipt: FolderTrashReceipt) -> FolderTrashReceipt {
        var receipt = receipt
        for index in receipt.items.indices where receipt.items[index].status == .pending {
            let stayed = isStillThere(receipt.items[index])
            receipt.items[index].status = stayed ? .failed : .trashed
            receipt.items[index].message = stayed ? "Room quit before this moved. It is where it was."
                : "Room quit while moving this. Look for it in Trash."
        }
        return receipt
    }

    private nonisolated static func isStillThere(_ item: FolderTrashItem) -> Bool {
        var info = stat()
        return lstat(item.originalPath, &info) == 0 && UInt64(info.st_ino) == item.inode
            && UInt64(UInt32(bitPattern: info.st_dev)) == item.device
    }

    private func check(_ url: URL, _ request: FolderTrashRequest) -> String? {
        guard request.expectedStamp != nil, request.worktree == nil else { return checkRequest(url, request) }
        do {
            return try withoutDatalessMaterialization {
                guard localSortMetadata(url, under: home) != nil else { return "Room could not check this, so it stays." }
                return checkRequest(url, request)
            }
        } catch { return "Room could not check this, so it stays." }
    }

    private func checkRequest(_ url: URL, _ request: FolderTrashRequest) -> String? {
        // The rules below are for projects and the Disk Map. A worktree's build never reaches them.
        if request.worktree != nil { return checkWorktreeFolder(url, request) }
        let resolved = url.standardizedFileURL
        if let keeper = request.copyKeeper {
            guard request.project == nil, Self.protection(for: resolved, home: home) == nil,
                  Self.protection(for: keeper.url, home: home) == nil,
                  localSortMetadata(keeper.url, under: home) != nil else { return "A copy is protected or unavailable." }
        }
        if let project = request.project {
            return checkBuildFolder(resolved, project: project.standardizedFileURL, device: request.device, inode: request.inode)
        }
        if let protection = Self.mapProtection(for: resolved, home: home, records: records) {
            return protection.sentence(name: resolved.lastPathComponent)
        }
        // A link anywhere above it could point outside home: the real path must still be inside.
        let real = resolved.resolvingSymlinksInPath()
        guard Self.mapProtection(for: real, home: home, records: records) == nil, real.path == resolved.path else {
            return "It moved or became a link. It stays."
        }
        switch request.offer {
        case .folder(let place) where !stillOfferable(resolved, place: place):
            return "Something changed inside it since the check, so it stays."
        // Stamped requests check the package's age and descendants with the stamp below.
        case .installer where request.expectedStamp == nil && !OldInstallerFinder.isStillOld(resolved, now: now()):
            return "It changed since the check, so it stays."
        case .untouched where !UntouchedFinder.isStillUntouched(resolved, now: now()):
            return "Something in it changed since the check, so it stays."
        default: break
        }
        // Looking inside can take a while, so it happens once and the identity is checked after it, nearest the move.
        let unaccepted = cautions(for: resolved).subtracting(request.accepted)
        if let new = FolderCaution.allCases.first(where: unaccepted.contains) {
            return "\(new.sentence). Review it again to move it."
        }
        guard !Task.isCancelled, let identity = Self.identity(of: resolved) else {
            return "Room could not check this, so it stays."
        }
        guard identity.device == request.device, identity.inode == request.inode else { return "It changed since the review. It stays." }
        if let scanned = request.scannedIdentity, FileIdentity.scanRoot(resolved) != scanned {
            return "It changed since the check, so it stays."
        }
        if let expected = request.expectedStamp {
            let offer: SortOffer?
            let minimumAge: TimeInterval
            switch request.offer {
            case .installer: (offer, minimumAge) = (.installer, OldInstallerFinder.minimumAge)
            case .untouched: (offer, minimumAge) = (.untouched, UntouchedFinder.minimumAge)
            default: (offer, minimumAge) = (nil, 0)
            }
            var remaining = 50_001
            let cutoff = offer == nil ? nil : now().addingTimeInterval(-minimumAge)
            guard let observation = Self.observe(resolved, offering: offer, olderThan: cutoff,
                                                 under: home, remaining: &remaining),
                  observation.stamp == expected
            else {
                return request.scannedIdentity != nil ? "It changed since the check, so it stays."
                    : "It changed since you chose it. It stays."
            }
        }
        if request.copyKeeper != nil, !ExactCopyScanner.stillMatches(request) {
            return "A copy changed or is missing. Scan again."
        }
        return nil
    }

    #if !ROOM_APP_STORE
    /// Everything that takes a while: the worktree, Git, the running processes and the folder's contents.
    private func worktreeProblem(_ url: URL, _ request: FolderTrashRequest, _ worktree: WorktreeOrigin) async -> String? {
        guard request.project == nil, request.offer == nil, request.expectedStamp == nil,
              request.scannedIdentity == nil, request.copyKeeper == nil else {
            return "Room could not check this folder, so it stays."
        }
        // The request's own path: `url` may have had a ".." resolved away.
        return await WorktreeBuildCheck.problem(request.url, worktree: worktree, home: home,
                                                environment: environment, now: now(), walked: walked)
    }
    #endif

    /// The last look at a worktree's build: still no link on the way, still the folder that was reviewed.
    private func checkWorktreeFolder(_ url: URL, _ request: FolderTrashRequest) -> String? {
        #if ROOM_APP_STORE
        return "Room could not check this folder, so it stays."
        #else
        let descriptor = open(url.roomWithoutSystemAliases.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard descriptor >= 0 else { return "Room could not check this folder, so it stays." }
        defer { close(descriptor) }
        // Everything about the folder that is open, not about whatever is at the path by now. Another device above
        // it means it is a mount point.
        var info = stat(), parent = stat()
        guard fstat(descriptor, &info) == 0, fstatat(descriptor, "..", &parent, 0) == 0, parent.st_dev == info.st_dev else {
            return "Room could not check this folder, so it stays."
        }
        guard UInt64(UInt32(bitPattern: info.st_dev)) == request.device, UInt64(info.st_ino) == request.inode else {
            return "The folder changed since the review. It stays."
        }
        guard !directory.standardizedFileURL.path.hasPrefix(url.path + "/") else { return "Room keeps its own records here." }
        return nil
        #endif
    }

    /// Looks inside again, the same way the check did: a repository or a document may have arrived since.
    private func stillOfferable(_ url: URL, place: FolderPlace) -> Bool {
        let request = FolderEvidence.Request(url: url, place: place, bytes: 0, files: 0, modifiedAt: nil)
        let found = FolderEvidence.subjects(for: [request], home: home, owners: [:], secondsPerFolder: 10, secondsInAll: 10)
        guard let subject = found[url] else { return false }
        return !FolderCategory.vetoes(subject)
    }

    /// A build folder may be hidden (.venv, .next) and may be too large to walk for libraries; instead it must still
    /// be, on disk now, the build output of a project that is itself an ordinary folder Room would move.
    private func checkBuildFolder(_ url: URL, project: URL, device: UInt64, inode: UInt64) -> String? {
        if let protection = Self.protection(for: project, home: home) {
            return protection.sentence(name: project.lastPathComponent)
        }
        guard url.path.hasPrefix(project.path + "/") else { return "It is not inside its project any more. It stays." }
        let between = url.path.dropFirst(project.path.count + 1).split(separator: "/").dropLast()
        guard !between.contains(where: { $0.hasPrefix(".") || $0 == ".." }) else { return "Room could not check this folder, so it stays." }
        let real = url.resolvingSymlinksInPath()
        guard real.path == url.path, project.resolvingSymlinksInPath().path == project.path else {
            return "The folder moved or became a link. It stays."
        }
        guard DeveloperProjectScanner.isBuildFolder(url, project: project) else {
            return "It no longer looks like this project’s build output, so it stays."
        }
        guard let now = Self.identity(of: url) else { return "Room could not check this folder, so it stays." }
        guard now.device == device, now.inode == inode else { return "The folder changed since the review. It stays." }
        guard !directory.standardizedFileURL.path.hasPrefix(url.path + "/") else { return "Room keeps its own records here." }
        return nil
    }

    private func save(_ receipt: FolderTrashReceipt) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(receipt)
        try data.write(to: directory.appendingPathComponent(receipt.id.uuidString + ".json"), options: .atomic)
    }

    private func load(_ id: UUID) -> FolderTrashReceipt? {
        let url = directory.appendingPathComponent(id.uuidString + ".json")
        guard let info = readSortStat(url.path), info.st_mode & S_IFMT == S_IFREG, info.st_uid == getuid(),
              let data = try? Data(contentsOf: url), let receipt = try? JSONDecoder().decode(FolderTrashReceipt.self, from: data),
              receipt.id == id else { return nil }
        return receipt
    }
}
