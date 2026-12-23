import Foundation

public enum Eligibility: Codable, Equatable, Sendable {
    case eligible
    /// Used within the cache's own age rule. Never chosen for the person; moves only when ticked by hand.
    case recent(String)
    /// Room offers it and never ticks it: an installed app's cache folder that has sat unchanged. The person decides each time.
    case offered(String)
    /// Its app is running, or Room cannot tell. Stays until a check finds the app closed.
    case inUse(String)
    case blocked(String)

    public var isEligible: Bool {
        if case .eligible = self { return true }
        return false
    }

    public var isRecent: Bool {
        if case .recent = self { return true }
        return false
    }

    public var isOffered: Bool {
        if case .offered = self { return true }
        return false
    }

    public var isInUse: Bool {
        if case .inUse = self { return true }
        return false
    }

    /// May be ticked: `eligible` is ticked for the person; `recent` and `offered` are theirs to tick.
    public var isSelectable: Bool { isEligible || isRecent || isOffered }

    public var reason: String? {
        switch self {
        case .eligible: nil
        case .recent(let reason), .offered(let reason), .inUse(let reason), .blocked(let reason): reason
        }
    }
}

public struct CacheEntry: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public let url: URL
    public let name: String
    public let byteCount: Int64
    public let modifiedAt: Date
    public let eligibility: Eligibility
    public let fileCount: Int
    /// Whether the item is a folder; nil where it was not recorded.
    public var isDirectory: Bool? = nil
    /// Whether a place Room lists on its own sits inside this item. Its size may leave that place out, so the item is
    /// never offered as a whole.
    public var holdsOtherPlaces: Bool? = nil
    /// Identity recorded by the scan, when available.
    package var scannedIdentity: FileIdentity? = nil
    package var scannedFingerprint: String? = nil
    /// Known only when the measured subtree stayed on one device.
    package var scannedDevice: UInt64? = nil
}

public struct CacheGroup: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let subtitle: String
    public let symbol: String
    public let category: String
    public let rootURL: URL
    public let consequence: String
    public let entries: [CacheEntry]
    public let issues: [ScanIssue]
    public var isPartial: Bool = false
    public var isInspectionOnly: Bool? = nil
    public var totalBytes: Int64 { entries.reduce(0) { $0 + $1.byteCount } }
    public var eligibleBytes: Int64 { entries.filter(\.eligibility.isEligible).reduce(0) { $0 + $1.byteCount } }
    public var eligibleEntries: [CacheEntry] { entries.filter(\.eligibility.isEligible) }
    public var recentEntries: [CacheEntry] { entries.filter(\.eligibility.isRecent) }
}

public struct ProtectedData: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let url: URL
    public let byteCount: Int64
    public let reason: String
    public let isPartial: Bool
}

public struct ScanIssue: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public let url: URL
    public let message: String

    public init(url: URL, message: String) {
        id = UUID()
        self.url = url
        self.message = message
    }
}

public struct VolumeInfo: Codable, Equatable, Sendable {
    public let totalBytes: Int64
    public let availableBytes: Int64
    public var usedBytes: Int64 { max(0, totalBytes - availableBytes) }
}

public struct NPMDiscoveryCoverage: Codable, Equatable, Sendable {
    public let inspectedBuckets: Int
    public let hasMore: Bool
    /// An opaque continuation for the same physical read grants only.
    public let nextCursor: String?
    public let scopeID: String
    public let isContinuation: Bool
    public var isBatch: Bool { hasMore || isContinuation }
}

public struct ScanReport: Codable, Equatable, Sendable {
    public let id: UUID
    public let scannedAt: Date
    public let groups: [CacheGroup]
    public let protectedData: [ProtectedData]
    public let issues: [ScanIssue]
    public let volume: VolumeInfo
    public let cancelled: Bool
    public let npmDiscovery: NPMDiscoveryCoverage?
    public var isPartial: Bool {
        cancelled || npmDiscovery?.isBatch == true || !issues.isEmpty
            || groups.contains(where: \.isPartial) || protectedData.contains(where: \.isPartial)
    }
    public var totalBytes: Int64 { groups.reduce(0) { $0 + $1.totalBytes } }
    public var eligibleBytes: Int64 { groups.reduce(0) { $0 + $1.eligibleBytes } }
    public var eligibleEntries: [CacheEntry] { groups.flatMap(\.eligibleEntries) }

    init(id: UUID, scannedAt: Date, groups: [CacheGroup], protectedData: [ProtectedData],
         issues: [ScanIssue], volume: VolumeInfo, cancelled: Bool, npmDiscovery: NPMDiscoveryCoverage? = nil) {
        self.id = id
        self.scannedAt = scannedAt
        self.groups = groups
        self.protectedData = protectedData
        self.issues = issues
        self.volume = volume
        self.cancelled = cancelled
        self.npmDiscovery = npmDiscovery
    }
}

/// Incremental reports are informational; cleanup IDs are minted only at completion.
public struct CacheScanProgress: Sendable {
    public let completedRoots: Int
    public let totalRoots: Int
    public let currentPath: String
    public let partialReport: ScanReport
    /// The entries the finished scan will offer. The partial report itself offers nothing.
    public let found: Set<UUID>
}

/// Device and inode distinguish a replaced file from the item the user reviewed.
public struct FileIdentity: Codable, Equatable, Sendable {
    public let device: UInt64
    public let inode: UInt64
    public let modifiedSeconds: Int64
    public let modifiedNanoseconds: Int64
    public let changedSeconds: Int64
    public let changedNanoseconds: Int64
    public let byteCount: Int64
    public let mode: UInt16
}

extension FileIdentity {
    /// Compare a measured file or folder without following links through its parents.
    /// Foundation may give back /var even after resolving /private/var.
    package static func scanRoot(_ url: URL) -> Self? {
        Reclaim.rootStatus(url.roomWithoutSystemAliases).map(Self.init)
    }

    /// What a receipt kept of an item: enough to ask for that exact item again, nothing about its dates or size.
    package static func recorded(device: UInt64, inode: UInt64, mode: UInt16) -> Self {
        Self(device: device, inode: inode, modifiedSeconds: 0, modifiedNanoseconds: 0, changedSeconds: 0,
             changedNanoseconds: 0, byteCount: 0, mode: mode)
    }

    package init(_ info: stat) {
        self.init(device: UInt64(UInt32(bitPattern: info.st_dev)), inode: info.st_ino,
                  modifiedSeconds: Int64(info.st_mtimespec.tv_sec), modifiedNanoseconds: Int64(info.st_mtimespec.tv_nsec),
                  changedSeconds: Int64(info.st_ctimespec.tv_sec), changedNanoseconds: Int64(info.st_ctimespec.tv_nsec),
                  byteCount: Int64(info.st_size), mode: info.st_mode)
    }
}

public enum ActivityStatus: String, Codable, Sendable {
    case pending
    case trashed
    case restored
    case failed
}

public enum RoomMoveFailure: String, Codable, Sendable, CaseIterable {
    case changed, inUse, access, staleScan, receiptNotSaved, cancelled, other

    /// A value written by a newer Room decodes as `.other`, so an older Room keeps the whole receipt.
    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = Self(rawValue: raw) ?? .other
    }
}

/// A read-only check for History. The move still performs all recovery checks again.
package enum RoomRestoreState: Equatable, Sendable {
    case ready, needsAccess, occupied, unavailable, putBack, gone

    /// Only an observation of this item can distinguish a Finder restore or
    /// removal from an inaccessible item on a partly recovered receipt.
    func observing(_ presence: @autoclosure () -> RoomTrashItemState) -> Self {
        guard self != .ready else { return self }
        switch presence() {
        case .putBack: return .putBack
        case .gone: return .gone
        default: return self
        }
    }
}

/// A reviewed subset must match the saved items before any access request or move.
/// Empty, duplicated or stale choices never mean "everything left".
public enum RoomRestoreScope<Item: Equatable & Sendable>: Equatable, Sendable {
    case all
    case only([Item])

    func indices<Key: Hashable>(in items: [Item], key: (Item) -> Key, path: (Item) -> String,
                                status: (Item) -> ActivityStatus) -> [Int]? {
        switch self {
        case .all:
            return items.indices.filter { status(items[$0]) == .trashed }
        case .only(let selected):
            guard !selected.isEmpty, selected.count <= items.count else { return nil }
            var expected: [Key: Item] = [:]
            var destinations: Set<String> = []
            for item in selected {
                guard status(item) == .trashed, destinations.insert(path(item)).inserted,
                      expected.updateValue(item, forKey: key(item)) == nil else { return nil }
            }
            var indices: [Int] = []
            var matched: Set<Key> = []
            for (index, item) in items.enumerated() {
                let id = key(item)
                guard expected[id] != nil || destinations.contains(path(item)) else { continue }
                guard expected[id] == item, matched.insert(id).inserted else { return nil }
                indices.append(index)
            }
            return indices.count == expected.count ? indices : nil
        }
    }
}

public enum RoomRestoreSkip: String, Codable, Sendable, CaseIterable {
    case occupied, missing, changed, access, other

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = Self(rawValue: raw) ?? .other
    }
}

public struct ActivityItem: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public let rootID: String
    public let originalURL: URL
    public var trashURL: URL?
    public let byteCount: Int64
    public let originalIdentity: FileIdentity
    public let rootIdentity: FileIdentity
    public var trashIdentity: FileIdentity?
    public var trashFingerprint: String?
    public var status: ActivityStatus
    public var message: String?
    /// Optional for backward-compatible recovery of receipts created before nested units.
    public var originalParentIdentity: FileIdentity? = nil
    package var trashParentInode: UInt64? = nil
    /// Store receipts retain OS-granted access to the exact moved item, never
    /// broad access to the user's Trash. Older/direct receipts decode as nil.
    public var trashAccessBookmark: Data? = nil
    public var failure: RoomMoveFailure? = nil
}

public struct ActivityReceipt: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public let date: Date
    public var items: [ActivityItem]
    public var issues: [ScanIssue]
    /// Only the just-completed operation can report a failed final write. A loaded receipt was already saved.
    public internal(set) var finalWriteFailed = false

    private enum CodingKeys: String, CodingKey { case id, date, items, issues }
    /// Original move totals stay constant as individual items return.
    package var movedBytes: Int64 {
        Int64(clamping: items.reduce(Int128(0)) { sum, item in
            item.status == .trashed || item.status == .restored ? sum + Int128(max(0, item.byteCount)) : sum
        })
    }
    package var movedCount: Int { items.count { $0.status == .trashed || $0.status == .restored } }
    public var trashedBytes: Int64 { items.filter { $0.status == .trashed }.reduce(0) { $0 + $1.byteCount } }
    public var trashedCount: Int { items.filter { $0.status == .trashed }.count }
    public var canRestore: Bool { items.contains { $0.status == .trashed } }
}

public struct RestoreReport: Codable, Equatable, Sendable {
    public let receipt: ActivityReceipt
    public let restoredCount: Int
    public let issues: [ScanIssue]
    public var skips: [RoomRestoreSkip: Int] = [:]

    init(receipt: ActivityReceipt, restoredCount: Int, issues: [ScanIssue], skips: [RoomRestoreSkip: Int] = [:]) {
        self.receipt = receipt
        self.restoredCount = restoredCount
        self.issues = issues
        self.skips = skips
    }

    private enum CodingKeys: String, CodingKey { case receipt, restoredCount, issues, skips }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        receipt = try values.decode(ActivityReceipt.self, forKey: .receipt)
        restoredCount = try values.decode(Int.self, forKey: .restoredCount)
        issues = try values.decode([ScanIssue].self, forKey: .issues)
        skips = try values.decodeIfPresent([RoomRestoreSkip: Int].self, forKey: .skips) ?? [:]
    }
}

public enum CacheScope: Sendable {
    case children
    case singleFile
    /// The folder is the cleanup unit itself, all of it or none of it.
    case folderItself
}

public enum CacheCleanupPolicy: Sendable {
    case allowed
    case inspectOnly(String)
}

public enum CacheChildNameRule: Sendable {
    case karmaWebpack

    func matches(_ name: String) -> Bool {
        let prefix = "_karma_webpack_"
        guard name.hasPrefix(prefix) else { return false }
        let suffix = name.dropFirst(prefix.count)
        return (1...6).contains(suffix.count) && suffix.allSatisfy { $0 >= "0" && $0 <= "9" }
    }
}

public struct CacheRoot: Sendable {
    public let id: String
    public let title: String
    public let subtitle: String
    public let symbol: String
    public let category: String
    public let url: URL
    public let consequence: String
    public let minimumAge: TimeInterval
    /// Lowercase executable names. Matching occurs against `ps` executable names only.
    public let guardedProcesses: [String]
    public let scope: CacheScope
    public let cleanupPolicy: CacheCleanupPolicy
    /// Completed immutable content must pass this additional byte-level rule.
    public let contentValidation: CacheContentValidation?
    /// Maximum nested cleanup-unit depth, used only for known independent caches.
    public let candidateDepth: Int
    /// Inventory omits these known or protected subtrees to avoid counting them twice.
    public let excludedURLs: [URL]
    public let childNameRule: CacheChildNameRule?
    public let excludedChildNameRules: [CacheChildNameRule]
    public let inspectionNodeLimit: Int
    public let inspectionTimeLimit: TimeInterval
    /// Chromium's SingletonLock: while it points at a live process, the app that owns this cache is open.
    public let runningLock: URL?
    /// An installed app's own cache folder: never ticked for the person, never offered while anything in it is recent,
    /// and never offered when it holds personal files, a project or saved app state.
    public let isAppCache: Bool
    /// The folder keeps one subfolder per version of its tool, each held only by that version.
    public let toolVersions: CacheToolVersions?

    public init(id: String, title: String, subtitle: String, symbol: String, category: String,
                url: URL, consequence: String, minimumAge: TimeInterval = 7 * 86_400,
                guardedProcesses: [String] = [], scope: CacheScope = .children,
                cleanupPolicy: CacheCleanupPolicy = .allowed, candidateDepth: Int = 1,
                excludedURLs: [URL] = [], childNameRule: CacheChildNameRule? = nil, excludedChildNameRules: [CacheChildNameRule] = [], inspectionNodeLimit: Int = 25_000,
                inspectionTimeLimit: TimeInterval = 2, contentValidation: CacheContentValidation? = nil,
                runningLock: URL? = nil, isAppCache: Bool = false, toolVersions: CacheToolVersions? = nil) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.symbol = symbol
        self.category = category
        self.url = url.roomLexicallyNormalized
        self.consequence = consequence
        self.minimumAge = minimumAge
        self.guardedProcesses = guardedProcesses.map { $0.lowercased() }
        self.scope = scope
        self.cleanupPolicy = cleanupPolicy
        self.contentValidation = contentValidation
        self.candidateDepth = min(6, max(1, candidateDepth))
        self.excludedURLs = excludedURLs.map(\.roomLexicallyNormalized)
        self.childNameRule = childNameRule
        self.excludedChildNameRules = excludedChildNameRules
        self.inspectionNodeLimit = max(1, inspectionNodeLimit)
        self.inspectionTimeLimit = max(0, inspectionTimeLimit)
        self.runningLock = runningLock?.roomLexicallyNormalized
        self.isAppCache = isAppCache
        self.toolVersions = toolVersions
    }
}

extension CacheRoot {
    /// Classification is restricted to explicit rebuildable locations, never an
    /// inspect-only discovery parent or a sibling outside a named cache family.
    func allowsKnownLocation(_ url: URL) -> Bool {
        guard case .allowed = cleanupPolicy else { return false }
        if contentValidation == .npmSHA512 { return NPMContentPolicy.expectedDigest(originalURL: url, root: self) != nil }
        if scope != .children { return url.path == self.url.path }
        let prefix = self.url.path + "/"
        if let childNameRule {
            guard url.path.hasPrefix(prefix), let first = url.path.dropFirst(prefix.count).split(separator: "/").first else { return false }
            return childNameRule.matches(String(first))
        }
        return url.path == self.url.path || url.path.hasPrefix(prefix)
    }
}

public struct ProtectedLocation: Sendable {
    public let id: String
    public let title: String
    public let url: URL
    public let reason: String

    public init(id: String, title: String, url: URL, reason: String) {
        self.id = id
        self.title = title
        self.url = url.roomLexicallyNormalized
        self.reason = reason
    }
}

public struct CacheConfiguration: Sendable {
    public let roots: [CacheRoot]
    public let protectedLocations: [ProtectedLocation]
    /// Retain these protection boundaries without probing or measuring them.
    /// This is independent of cleanup protection, including for roots added by
    /// subsequent catalogue composition.
    public let protectedMeasurementExclusions: [URL]
    public let homeDirectory: URL
    public let inspectionIssues: [ScanIssue]
    /// nil preserves the direct edition's implicit catalogue. Store catalogues
    /// use an explicit (possibly empty) list, including for volume metadata.
    public let readAccessRoots: [URL]?
    public let npmDiscovery: NPMDiscoveryCoverage?

    public init(roots: [CacheRoot], protectedLocations: [ProtectedLocation] = [],
                homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
                inspectionIssues: [ScanIssue] = [], readAccessRoots: [URL]? = nil,
                protectedMeasurementExclusions: [URL] = [], npmDiscovery: NPMDiscoveryCoverage? = nil) {
        self.roots = roots
        self.protectedLocations = protectedLocations
        self.protectedMeasurementExclusions = protectedMeasurementExclusions.map(\.roomLexicallyNormalized)
        self.homeDirectory = homeDirectory.roomLexicallyNormalized
        self.inspectionIssues = inspectionIssues
        self.readAccessRoots = readAccessRoots?.map(\.roomLexicallyNormalized)
        self.npmDiscovery = npmDiscovery
    }
}

extension URL {
    /// Foundation can shorten these OS-owned paths. Spell them out only for no-follow operations,
    /// so a subsequent user-created link still fails the descriptor walk.
    var roomWithoutSystemAliases: URL {
        let parts = pathComponents
        guard isFileURL, parts.count >= 2, parts[0] == "/", ["var", "tmp", "etc"].contains(parts[1]) else { return self }
        return URL(fileURLWithPath: "/private" + path, isDirectory: hasDirectoryPath)
    }

    /// Foundation's standardizedFileURL may rewrite /private/tmp to the /tmp
    /// symlink alias on macOS. Normalize dot components without resolving links.
    package var roomLexicallyNormalized: URL {
        var components: [String] = []
        for component in path.split(separator: "/", omittingEmptySubsequences: true) {
            switch component {
            case ".": continue
            case "..": if !components.isEmpty { components.removeLast() }
            default: components.append(String(component))
            }
        }
        return URL(fileURLWithPath: "/" + components.joined(separator: "/"), isDirectory: hasDirectoryPath)
    }
}

/// A comparison key for protection rules on case-insensitive, normalization-insensitive volumes.
/// Keep the original path for filesystem calls.
package struct RoomProtectionPath: Hashable, Sendable {
    private static let locale = Locale(identifier: "en_US_POSIX")
    private let folded: String

    package init(_ path: String) {
        // Decomposed first, so folding sees the same marks in the same order however the name was stored.
        let key = path.decomposedStringWithCanonicalMapping.folding(options: .caseInsensitive, locale: Self.locale)
            .precomposedStringWithCanonicalMapping
        folded = Self.expandingSystemAliases(key)
    }

    /// Finder and Foundation interchange these macOS paths. History needs the
    /// same aliases while retaining the original case on case-sensitive disks.
    package static func expandingSystemAliases(_ path: String) -> String {
        if path == "/tmp" || path.hasPrefix("/tmp/") || path == "/var" || path.hasPrefix("/var/")
            || path == "/etc" || path.hasPrefix("/etc/") {
            return "/private" + path
        }
        return path
    }

    /// Comparison only. Use the original URL for every filesystem operation.
    package var comparisonKey: String { folded }

    package func contains(_ other: Self) -> Bool {
        let prefix = folded.hasSuffix("/") ? folded : folded + "/"
        return self == other || other.folded.utf8.starts(with: prefix.utf8)
    }

    package func overlaps(_ other: Self) -> Bool { contains(other) || other.contains(self) }
}
