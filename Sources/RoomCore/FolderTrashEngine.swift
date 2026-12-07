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
    case secrets, synced, holdsLibrary, package, library, hidden, unread
    #if !ROOM_APP_STORE
    case onlyAppDataCopy
    #endif

    public var sentence: String {
        switch self {
        case .secrets: "Holds keys or passwords. Losing them can lock you out"
        case .synced: "Synced, so it also leaves your other devices"
        case .holdsLibrary: "Holds a photo, music or project library"
        case .package: "Part of an app or a library, which may stop working"
        case .library: "In your Library, where apps keep settings, sign-ins and data"
        case .hidden: "Hidden. Tools keep their settings and downloads in places like this"
        case .unread: "Room could not read all of it, so it may hold more than shown"
        #if !ROOM_APP_STORE
        case .onlyAppDataCopy: "This may be your only copy of this app’s data"
        #endif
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
    #if !ROOM_APP_STORE
    case app(InstalledAppOffer)
    case appData(InstalledAppDataOffer)
    #endif
}

/// The identity and metadata of a Sort through item when it was offered.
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

    public init(device: UInt64, inode: UInt64, modifiedAt: Time, changedAt: Time, isDirectory: Bool) {
        self.device = device
        self.inode = inode
        self.modifiedAt = modifiedAt
        self.changedAt = changedAt
        self.isDirectory = isDirectory
    }
}

/// One item chosen for review, with the identity Room saw when it was offered.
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
    public let device: UInt64
    public let inode: UInt64
    public var status: ActivityStatus
    public var message: String?
    #if !ROOM_APP_STORE
    var appRestore: InstalledAppReceipt? = nil
    #endif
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

/// Moves reviewed items to Trash with a receipt and Restore. Ordinary moves stay inside home.
/// The direct edition also accepts unused app offers for their exact bundle and Applications location.
/// Each move rechecks eligibility, identity and accepted cautions. Cache reviews use `CacheEngine`.
public actor FolderTrashEngine {
    private let home: URL
    private let directory: URL
    /// Room's own folder: it, what is in it and what holds it never move.
    private let records: URL
    private let trash: @Sendable (URL) throws -> URL
    private let now: @Sendable () -> Date
    #if !ROOM_APP_STORE
    private let appFinderOverride: InstalledAppFinder?
    private let appTrashDirectory: URL?
    private var appFinder: InstalledAppFinder { appFinderOverride ?? InstalledAppFinder(home: home) }
    #endif
    /// Receipts from this launch, so Restore works even when a write failed.
    private var recent: [UUID: FolderTrashReceipt] = [:]

    public init(home: URL = FileManager.default.homeDirectoryForCurrentUser, directory: URL, records: URL? = nil,
                trash: (@Sendable (URL) throws -> URL)? = nil, now: @escaping @Sendable () -> Date = Date.init) {
        self.now = now
        self.home = home.standardizedFileURL.resolvingSymlinksInPath()
        self.directory = directory
        self.records = (records ?? directory).standardizedFileURL.resolvingSymlinksInPath()
        #if !ROOM_APP_STORE
        self.appFinderOverride = nil
        self.appTrashDirectory = nil
        #endif
        self.trash = trash ?? { url in
            var result: NSURL?
            try FileManager.default.trashItem(at: url, resultingItemURL: &result)
            guard let result else { throw CocoaError(.fileWriteUnknown) }
            return result as URL
        }
    }

    #if !ROOM_APP_STORE
    init(home: URL, directory: URL, appFinder: InstalledAppFinder, trash: @escaping @Sendable (URL) throws -> URL,
         trashDirectory: URL, now: @escaping @Sendable () -> Date) {
        self.home = home.standardizedFileURL.resolvingSymlinksInPath()
        self.directory = directory
        self.records = directory.standardizedFileURL.resolvingSymlinksInPath()
        self.appFinderOverride = appFinder
        self.appTrashDirectory = trashDirectory
        self.trash = trash
        self.now = now
    }

    /// Use the request to include the cautions specific to apps and their data.
    public func cautions(for request: FolderTrashRequest) -> Set<FolderCaution> {
        let extra: FolderCaution
        switch request.offer {
        case .app: extra = .package
        case .appData: extra = .onlyAppDataCopy
        default: return cautions(for: request.url)
        }
        let ordinary = (try? withoutDatalessMaterialization { cautions(for: request.url) }) ?? [.unread]
        return ordinary.union([extra])
    }
    #endif

    // MARK: Protection (pure)

    /// The most items Room looks through before it says it could not read everything.
    public static let walkLimit = 400_000
    private static let secretFolders: Set<String> = [".ssh", ".gnupg", ".aws", ".kube"]
    private static let secretNames: Set<String> = [".ssh", ".gnupg", "id_rsa", "id_ed25519", "id_ecdsa"]
    private static let secretExtensions: Set<String> = ["kdbx", "keychain", "keychain-db", "p12", "agilekeychain", "opvault"]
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
        if secretFolders.contains(first) || librarySection == "keychains" || isSecret(inside.last ?? "") {
            found.insert(.secrets)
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

    /// A key or a password store by its name, wherever it sits.
    private nonisolated static func isSecret(_ name: String) -> Bool {
        let name = name.lowercased()
        return secretNames.contains(name) || secretExtensions.contains((name as NSString).pathExtension)
    }

    /// "Tool.app" and "zoom.us.app" are packages. "com.example.app", a folder named by bundle identifier, is not.
    private nonisolated static func isPackage(_ name: String) -> Bool {
        let ext = (name as NSString).pathExtension
        guard packageExtensions.contains(ext) else { return false }
        let labels = name.split(separator: ".")
        return !(ext == "app" && labels.count > 2 && !name.contains(" ")
            && identifierRoots.contains(labels[0].lowercased()))
    }

    #if ROOM_APP_STORE
    private nonisolated static func isAppBundle(_ url: URL, originalName: String) -> Bool {
        guard (originalName as NSString).pathExtension.lowercased() == "app" else { return false }
        var item = stat()
        guard lstat(url.path, &item) == 0, item.st_mode & S_IFMT == S_IFDIR else { return false }
        if isPackage(originalName.lowercased()) { return true }
        // A Library folder named by a bundle identifier can also end in ".app".
        return (try? withoutDatalessMaterialization {
            var info = stat()
            if lstat(url.appendingPathComponent("Contents/Info.plist").path, &info) == 0 { return true }
            return errno != ENOENT && errno != ENOTDIR
        }) ?? true
    }
    #endif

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
            if Self.isSecret(item.lastPathComponent) { found.insert(.secrets) }
        }
        if unread { found.insert(.unread) }
        return found
    }

    /// The identity of a file or folder right now, or nil when it is a link, a mount point or something else.
    public nonisolated static func identity(of url: URL) -> (device: UInt64, inode: UInt64)? {
        var info = stat()
        guard lstat(url.path, &info) == 0, [S_IFDIR, S_IFREG].contains(info.st_mode & S_IFMT) else { return nil }
        var parent = stat()
        guard lstat(url.deletingLastPathComponent().path, &parent) == 0, parent.st_dev == info.st_dev else { return nil }
        return (UInt64(info.st_dev), UInt64(info.st_ino))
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
    }

    /// The stamp and the card's facts come from the same stat calls. Pick a smaller shared budget for discovery.
    package nonisolated static func observe(_ url: URL, offering: SortOffer?, olderThan: Date? = nil,
                                           remaining: inout Int) -> Observation? {
        guard remaining > 0, !Task.isCancelled else { return nil }
        remaining -= 1
        let path = url.standardizedFileURL
        var info = stat()
        var parent = stat()
        guard path.resolvingSymlinksInPath().path == path.path,
              lstat(path.path, &info) == 0, [S_IFDIR, S_IFREG].contains(info.st_mode & S_IFMT),
              lstat(path.deletingLastPathComponent().path, &parent) == 0, info.st_dev == parent.st_dev else { return nil }
        let directory = info.st_mode & S_IFMT == S_IFDIR
        let modified = stampTime(info.st_mtimespec)
        var changed = stampTime(info.st_ctimespec)
        var newest = fileDate(info.st_birthtimespec)
        var bytes: Int64 = 0
        var files = 0
        if let offering {
            guard info.st_flags & UInt32(SF_DATALESS) == 0 else { return nil }
            switch offering {
            case .untouched where UntouchedFinder.isKept(path.lastPathComponent): return nil
            case .installer where !OldInstallerFinder.extensions.contains(path.pathExtension.lowercased()): return nil
            default: break
            }
            if !directory || offering == .installer { newest = max(newest, fileDate(info.st_mtimespec)) }
            if let added = (try? URL(fileURLWithPath: path.path).resourceValues(forKeys: [.addedToDirectoryDateKey]))?.addedToDirectoryDate {
                newest = max(newest, added)
            }
            if let olderThan, newest > olderThan { return nil }
            if !directory {
                files = 1
                bytes = allocatedBytes(info)
            }
        }
        if directory {
            guard info.st_flags & UInt32(SF_DATALESS) == 0 else { return nil }
            var unread = false
            guard let walk = FileManager.default.enumerator(at: path, includingPropertiesForKeys: nil,
                                                             errorHandler: { _, _ in unread = true; return false })
            else { return nil }
            for (index, entry) in walk.enumerated() {
                var child = stat()
                guard index < 50_000, remaining > 0, !Task.isCancelled,
                      let url = entry as? URL, lstat(url.path, &child) == 0,
                      child.st_dev == info.st_dev else { return nil }
                remaining -= 1
                let type = child.st_mode & S_IFMT
                if type == S_IFDIR, child.st_flags & UInt32(SF_DATALESS) != 0 { return nil }
                changed = max(changed, stampTime(child.st_ctimespec))
                if let offering {
                    if offering == .untouched {
                        let name = url.lastPathComponent
                        guard !UntouchedFinder.isProjectSign(name), !UntouchedFinder.isKept(name) else { return nil }
                        if UntouchedFinder.ignoredNames.contains(name.lowercased()) { continue }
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
            var after = stat()
            guard lstat(path.path, &after) == 0, after.st_ino == info.st_ino, after.st_dev == info.st_dev,
                  stampTime(after.st_ctimespec) == stampTime(info.st_ctimespec) else { return nil }
        }
        let stamp = FolderTrashStamp(device: UInt64(info.st_dev), inode: UInt64(info.st_ino), modifiedAt: modified,
                                    changedAt: changed, isDirectory: directory)
        return Observation(stamp: stamp, bytes: bytes, files: files, newest: newest)
    }

    private nonisolated static func allocatedBytes(_ info: stat) -> Int64 {
        // Another hard link can keep all these blocks on disk. Dataless files have no local payload to count.
        guard info.st_nlink == 1, info.st_flags & UInt32(SF_DATALESS) == 0 else { return 0 }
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

    public func move(_ requests: [FolderTrashRequest], origin: String? = nil) throws -> FolderTrashReceipt {
        try move(requests, origin: origin, checking: nil)
    }

    package typealias MoveCheck = @Sendable (FolderTrashRequest, [String: FolderTrashStamp.Time]) -> String?

    package func canStart(_ requests: [FolderTrashRequest], checking: MoveCheck) -> Bool {
        requests.allSatisfy { request in
            !Task.isCancelled && check(request.url, request, items: []) == nil && checking(request, [:]) == nil
        }
    }

    package func move(_ requests: [FolderTrashRequest], origin: String?, checking: MoveCheck?) throws -> FolderTrashReceipt {
        var receipt = FolderTrashReceipt(id: UUID(), date: Date(), items: requests.map {
            FolderTrashItem(originalPath: Self.originalPath(for: $0), trashPath: nil, bytes: $0.bytes,
                            device: $0.device, inode: $0.inode, status: .pending, message: nil)
        }, origin: origin)
        // The receipt exists before anything moves, so an interrupted move can still be traced. No receipt, no move.
        do { try save(receipt) } catch { throw FolderTrashError.receiptNotSaved }
        var movedParents: [String: FolderTrashStamp.Time] = [:]
        for index in receipt.items.indices {
            if receipt.receiptWriteFailed {
                receipt.items[index].status = .failed
                receipt.items[index].message = "Room could not update its receipt, so it stopped before this folder."
                continue
            }
            let item = receipt.items[index]
            let url = URL(fileURLWithPath: item.originalPath)
            let request = requests[index]
            if let problem = check(url, request, items: receipt.items) ?? checking?(request, movedParents) {
                receipt.items[index].status = .failed
                receipt.items[index].message = problem
                continue
            }
            if checking != nil {
                guard !Task.isCancelled, url.resolvingSymlinksInPath().path == url.path,
                      let identity = Self.identity(of: url), identity.device == item.device, identity.inode == item.inode else {
                    receipt.items[index].status = .failed
                    receipt.items[index].message = "It changed since the review. It stays."
                    continue
                }
            }
            do {
                let destination = try trash(url)
                receipt.items[index].trashPath = destination.path
                receipt.items[index].status = .trashed
                #if !ROOM_APP_STORE
                if case .app(let offer) = requests[index].offer { receipt.items[index].appRestore = InstalledAppReceipt(offer) }
                #endif
            } catch where Self.isStillThere(item) {
                receipt.items[index].status = .failed
                receipt.items[index].message = "macOS did not let this move. It is where it was."
                #if !ROOM_APP_STORE
                if case .app = requests[index].offer {
                    receipt.items[index].message = "macOS did not let this move. Drag it to Trash in Finder."
                }
                #endif
            } catch {
                receipt.items[index].status = .trashed
                receipt.items[index].message = "Moved, but macOS did not say where to. Put it back from Trash in Finder."
            }
            if checking != nil, request.project != nil {
                let parent = url.deletingLastPathComponent().path
                var info = stat()
                if lstat(parent, &info) == 0 { movedParents[parent] = Self.stampTime(info.st_ctimespec) }
            }
            do { try save(receipt) } catch { receipt.receiptWriteFailed = true }
        }
        do { try save(receipt) } catch { receipt.receiptWriteFailed = true }
        recent[receipt.id] = receipt
        return receipt
    }

    /// Puts trashed folders back when the Trash item is still the same folder and nothing has taken its place.
    public func restore(receiptID: UUID) -> FolderTrashReceipt? {
        guard var receipt = recent[receiptID] ?? load(receiptID).map(Self.interrupted) else { return nil }
        for index in receipt.items.indices where receipt.items[index].status == .trashed {
            let item = receipt.items[index]
            guard let trashPath = item.trashPath else { continue }
            let source = URL(fileURLWithPath: trashPath)
            let destination = URL(fileURLWithPath: item.originalPath)
            var info = stat()
            guard lstat(source.path, &info) == 0, UInt64(info.st_ino) == item.inode, UInt64(info.st_dev) == item.device else {
                receipt.items[index].message = "It is no longer in Trash."
                continue
            }
            #if ROOM_APP_STORE
            if Self.isAppBundle(source, originalName: destination.lastPathComponent) {
                receipt.items[index].message = "Room could not put it back. It is still in Trash."
                continue
            }
            #endif
            guard !FileManager.default.fileExists(atPath: destination.path) else {
                receipt.items[index].message = "Something else is at the original place now. It stays in Trash."
                continue
            }
            guard FileManager.default.fileExists(atPath: destination.deletingLastPathComponent().path) else {
                receipt.items[index].message = "Its original folder is gone. It stays in Trash."
                continue
            }
            #if !ROOM_APP_STORE
            if let app = item.appRestore {
                if appFinder.restoreApp(app.offer, item: item, from: source, to: destination, trashDirectory: appTrashDirectory) {
                    receipt.items[index].status = .restored
                    receipt.items[index].message = nil
                } else {
                    receipt.items[index].message = "Room could not put it back. It is still in Trash."
                }
                continue
            }
            #endif
            // The place it goes back to must still be a real folder inside home, not a link to somewhere else.
            let parent = destination.deletingLastPathComponent().standardizedFileURL
            let realParent = parent.resolvingSymlinksInPath()
            guard realParent.path == parent.path,
                  Self.protection(for: realParent, home: home) != .outsideHome else {
                receipt.items[index].message = "Its original folder is now a link or outside home. It stays in Trash."
                continue
            }
            do {
                try FileManager.default.moveItem(at: source, to: destination)
                receipt.items[index].status = .restored
                receipt.items[index].message = nil
            } catch {
                receipt.items[index].message = "Room could not put it back. It is still in Trash."
            }
        }
        do { try save(receipt) } catch { receipt.receiptWriteFailed = true }
        recent[receipt.id] = receipt
        return receipt
    }

    public func history() -> [FolderTrashReceipt] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        let saved = files.filter { $0.pathExtension == "json" }
            .compactMap { try? JSONDecoder().decode(FolderTrashReceipt.self, from: Data(contentsOf: $0)) }
            .map(Self.interrupted)
        let records = Dictionary(saved.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return records.merging(recent) { _, live in live }.values.sorted { $0.date > $1.date }
    }

    /// Where each receipt's things are now. A receipt Room cannot be sure about is left out.
    package func standings() -> [UUID: RoomTrashObservation] {
        Dictionary(history().compactMap { receipt in Self.observation(receipt).map { (receipt.id, $0) } },
                   uniquingKeysWith: { first, _ in first })
    }

    nonisolated static func observation(_ receipt: FolderTrashReceipt) -> RoomTrashObservation? {
        RoomTrashPresence.observation(receipt.items.compactMap { item in
            switch item.status {
            case .restored: return (item.bytes, .putBack)
            case .trashed: return item.trashPath.map { (item.bytes, presence(item, trashPath: $0)) }
            case .pending, .failed: return nil
            }
        })
    }

    private nonisolated static func presence(_ item: FolderTrashItem, trashPath: String) -> RoomTrashItemState {
        switch RoomTrashProbe.stat(URL(fileURLWithPath: trashPath)) {
        case .failed: return .unknown
        case .object(let device, let inode, _) where device == item.device && inode == item.inode: return .present
        case .object, .missing: return isStillThere(item) ? .putBack : .gone
        }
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
        return lstat(item.originalPath, &info) == 0 && UInt64(info.st_ino) == item.inode && UInt64(info.st_dev) == item.device
    }

    private nonisolated static func originalPath(for request: FolderTrashRequest) -> String {
        #if !ROOM_APP_STORE
        if case .app = request.offer { return request.url.path }
        #endif
        return request.url.standardizedFileURL.path
    }

    private func check(_ url: URL, _ request: FolderTrashRequest, items: [FolderTrashItem]) -> String? {
        #if !ROOM_APP_STORE
        if case .app(let offer) = request.offer {
            guard url.path == offer.url.path, appFinder.isAtOfferedLocation(offer) else {
                return "Room could not verify this unused app. It stays."
            }
            let path = url.pathComponents.map { $0.lowercased() }
            let kept = records.pathComponents.map { $0.lowercased() }
            guard !path.starts(with: kept), !kept.starts(with: path) else { return "Room keeps its own records here." }
            let unaccepted = cautions(for: request).subtracting(request.accepted)
            if let new = FolderCaution.allCases.first(where: unaccepted.contains) {
                return "\(new.sentence). Review it again to move it."
            }
            return appFinder.canMoveApp(request, offer: offer, now: now())
                ? nil : "Room could not verify this unused app. It stays."
        }
        if case .appData = request.offer, request.project != nil { return "Room could not verify this app’s data. It stays." }
        #endif
        let resolved = url.standardizedFileURL
        #if ROOM_APP_STORE
        if Self.isAppBundle(resolved, originalName: resolved.lastPathComponent) {
            return FolderProtection.package.sentence(name: resolved.lastPathComponent)
        }
        #endif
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
        case .installer where request.expectedStamp == nil && !OldInstallerFinder.isStillOld(resolved, now: now()):
            return "It changed since the check, so it stays."
        case .untouched where request.expectedStamp == nil && !UntouchedFinder.isStillUntouched(resolved, now: now()):
            return "Something in it changed since the check, so it stays."
        default: break
        }
        // Looking inside can take a while, so it happens once and the identity is checked after it, nearest the move.
        let currentCautions: Set<FolderCaution>
        #if !ROOM_APP_STORE
        if case .appData = request.offer {
            currentCautions = cautions(for: request)
        } else {
            currentCautions = cautions(for: resolved)
        }
        #else
        currentCautions = cautions(for: resolved)
        #endif
        let unaccepted = currentCautions.subtracting(request.accepted)
        if let new = FolderCaution.allCases.first(where: unaccepted.contains) {
            return "\(new.sentence). Review it again to move it."
        }
        guard !Task.isCancelled, let identity = Self.identity(of: resolved) else {
            return "Room could not check this, so it stays."
        }
        guard identity.device == request.device, identity.inode == request.inode else { return "It changed since the review. It stays." }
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
            guard let observation = Self.observe(resolved, offering: offer, olderThan: cutoff, remaining: &remaining),
                  observation.stamp == expected
            else { return "It changed since you sorted it. It stays." }
        }
        #if !ROOM_APP_STORE
        if case .appData(let offer) = request.offer, !appFinder.canMoveData(request, offer: offer, items: items, now: now()) {
            return "Room could not verify this app’s data. It stays."
        }
        #endif
        return nil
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
        return (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(FolderTrashReceipt.self, from: $0) }
    }
}
