import Darwin
import Foundation

public struct DiskMapItem: Identifiable, Equatable, Sendable {
    public let id: String
    public let url: URL
    public let name: String
    public let isDirectory: Bool
    public let allocatedBytes: Int64
    public let logicalBytes: Int64
    public let fileCount: Int
    public let category: StorageCategory
    public let isHidden: Bool
    public let modifiedAt: Date?
    public let categoryAllocatedBytes: [StorageCategory: Int64]
    public let kindAllocatedBytes: [StorageKind: Int64]
    public let hiddenAllocatedBytes: Int64

    public init(url: URL, name: String, isDirectory: Bool, allocatedBytes: Int64,
                logicalBytes: Int64, fileCount: Int, category: StorageCategory? = nil,
                isHidden: Bool? = nil, modifiedAt: Date? = nil,
                categoryAllocatedBytes: [StorageCategory: Int64] = [:], hiddenAllocatedBytes: Int64 = 0,
                kindAllocatedBytes: [StorageKind: Int64] = [:]) {
        self.id = url.path
        self.url = url
        self.name = name
        self.isDirectory = isDirectory
        self.allocatedBytes = allocatedBytes
        self.logicalBytes = logicalBytes
        self.fileCount = fileCount
        self.category = category ?? StorageClassification.category(for: url)
        self.isHidden = isHidden ?? StorageClassification.isHiddenPath(url)
        self.modifiedAt = modifiedAt
        self.categoryAllocatedBytes = categoryAllocatedBytes
        self.kindAllocatedBytes = kindAllocatedBytes
        self.hiddenAllocatedBytes = hiddenAllocatedBytes
    }
}

public struct DiskScanProgress: Equatable, Sendable {
    public let visitedFiles: Int
    public let allocatedBytes: Int64
    public let currentName: String
    public let topLevelTotal: Int?
    public let currentTopLevel: String?
    public let completedTopLevel: [DiskTopLevelRoom]

    public init(visitedFiles: Int, allocatedBytes: Int64, currentName: String, topLevelTotal: Int? = nil,
                currentTopLevel: String? = nil, completedTopLevel: [DiskTopLevelRoom] = []) {
        self.visitedFiles = visitedFiles
        self.allocatedBytes = allocatedBytes
        self.currentName = currentName
        self.topLevelTotal = topLevelTotal
        self.currentTopLevel = currentTopLevel
        self.completedTopLevel = completedTopLevel
    }
}

public struct DiskTopLevelRoom: Equatable, Sendable {
    public let name: String
    public let bytes: Int64
    public let files: Int
    public let kindBytes: [String: Int64]
    public let isPartial: Bool
}

public struct DiskScanPolicy: Sendable {
    public let skipApplicationContainers: Bool
    private let separatelyMappedNames: [String: Set<String>]
    public static let standard = Self(skipApplicationContainers: true)

    public init(skipApplicationContainers: Bool, separatelyMappedFolders: [URL] = []) {
        self.skipApplicationContainers = skipApplicationContainers
        var names: [String: Set<String>] = [:]
        for folder in separatelyMappedFolders {
            let normalized = folder.roomLexicallyNormalized
            names[normalized.deletingLastPathComponent().path, default: []].insert(normalized.lastPathComponent)
        }
        separatelyMappedNames = names
    }

    package static func isMediaLibrary(_ url: URL) -> Bool {
        DirectoryFilter.isMediaExtension(url.pathExtension.lowercased())
    }

    struct DirectoryFilter: Sendable {
        let separateNames: Set<String>
        let skipContainers: Bool

        func skipReason(for name: String) -> String? {
            if separateNames.contains(name) {
                return "This folder was left out. Choose it separately to map its contents."
            }
            if Self.isMediaExtension((name as NSString).pathExtension.lowercased()) {
                return "This media library was left out. Choose it separately to map its contents."
            }
            if skipContainers, name == "Containers" || name == "Group Containers" {
                return "Other apps keep their data here. macOS asks before Room reads it."
            }
            return nil
        }

        fileprivate static func isMediaExtension(_ extensionName: String) -> Bool {
            switch extensionName {
            case "photoslibrary", "photolibrary", "musiclibrary": true
            default: false
            }
        }
    }

    func filter(in path: String, name: String) -> DirectoryFilter {
        DirectoryFilter(separateNames: separatelyMappedNames[path] ?? [],
            skipContainers: skipApplicationContainers && name == "Library")
    }
}

public struct DiskTreeReport: Equatable, Sendable {
    public let report: DiskMapReport
    public let tree: RoomTreeNode
    public let volumeID: String?
}

public struct DiskMapReport: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let url: URL
    public let scannedAt: Date
    public let children: [DiskMapItem]
    public let largestFiles: [DiskMapItem]
    public let allocatedBytes: Int64
    public let logicalBytes: Int64
    public let fileCount: Int
    public let issues: [ScanIssue]
    public let cancelled: Bool
    public let isPartial: Bool
    /// Items that could not be read or changed while being read. Skipped symbolic links, special items and
    /// shared hardlink notes are in `issues` but are not counted here: they are excluded by design.
    public let unreadableItemCount: Int
    public let categories: [StorageCategorySummary]
    public let hiddenAllocatedBytes: Int64
    public let hiddenLogicalBytes: Int64
    public let hiddenFileCount: Int
    public let kindAllocatedBytes: [StorageKind: Int64]

    public init(id: UUID, url: URL, scannedAt: Date, children: [DiskMapItem], largestFiles: [DiskMapItem],
                allocatedBytes: Int64, logicalBytes: Int64, fileCount: Int, issues: [ScanIssue],
                cancelled: Bool, isPartial: Bool, unreadableItemCount: Int = 0, categories: [StorageCategorySummary] = [],
                hiddenAllocatedBytes: Int64 = 0, hiddenLogicalBytes: Int64 = 0, hiddenFileCount: Int = 0,
                kindAllocatedBytes: [StorageKind: Int64] = [:]) {
        self.id = id; self.url = url; self.scannedAt = scannedAt; self.children = children
        self.largestFiles = largestFiles; self.allocatedBytes = allocatedBytes; self.logicalBytes = logicalBytes
        self.fileCount = fileCount; self.issues = issues; self.cancelled = cancelled; self.isPartial = isPartial
        self.unreadableItemCount = unreadableItemCount
        self.categories = categories; self.hiddenAllocatedBytes = hiddenAllocatedBytes
        self.hiddenLogicalBytes = hiddenLogicalBytes; self.hiddenFileCount = hiddenFileCount
        self.kindAllocatedBytes = kindAllocatedBytes
    }
}

/// Reads metadata only. The legacy report keeps immediate children and the largest 100 files.
/// A tree scan also retains a bounded, browsable view of the same walk.
public actor DiskMapEngine {
    private let progressInterval: TimeInterval

    public init() { progressInterval = 0.25 }

    init(progressInterval: TimeInterval) { self.progressInterval = max(0, progressInterval) }

    public func scan(url: URL, progress: (@Sendable (DiskScanProgress) -> Void)? = nil) async -> DiskMapReport {
        let scoped = url.isFileURL && url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        var traversal = DiskMapTraversal(url: url, policy: nil, progressInterval: progressInterval, progress: progress)
        return await traversal.run()
    }

    public func scanTree(url: URL, policy: DiskScanPolicy = .standard,
                         progress: (@Sendable (DiskScanProgress) -> Void)? = nil) async -> DiskTreeReport {
        let scoped = url.isFileURL && url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        var traversal = DiskMapTraversal(url: url, policy: policy, progressInterval: progressInterval, progress: progress)
        let report = await traversal.run()
        return DiskTreeReport(report: report, tree: traversal.finishTree(partial: report.isPartial),
                              volumeID: traversal.volumeID)
    }

    package func referenceScan(url: URL) async -> DiskMapReport {
        let scoped = url.isFileURL && url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        var walker = DiskMapReferenceWalker(url: url, progressInterval: progressInterval, progress: nil)
        return walker.run()
    }

    package func referenceScanTree(url: URL, policy: DiskScanPolicy) async -> DiskTreeReport {
        let scoped = url.isFileURL && url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        var walker = DiskMapReferenceWalker(url: url, progressInterval: progressInterval, progress: nil, treePolicy: policy)
        let report = walker.run()
        return DiskTreeReport(report: report, tree: walker.finishTree(partial: report.isPartial),
                              volumeID: walker.volumeID)
    }
}

struct DiskCategoryTotals {
    var allocatedBytes: Int64 = 0
    var logicalBytes: Int64 = 0
    var fileCount: Int = 0
}

struct DiskTotals {
    var allocatedBytes: Int64 = 0
    var logicalBytes: Int64 = 0
    var fileCount: Int = 0
    var categories: [StorageCategory: DiskCategoryTotals] = [:]
    var hiddenAllocatedBytes: Int64 = 0
    var hiddenLogicalBytes: Int64 = 0
    var hiddenFileCount: Int = 0
    var kinds: [StorageKind: Int64] = [:]

    var stringKinds: [String: Int64] { Dictionary(uniqueKeysWithValues: kinds.map { ($0.key.rawValue, $0.value) }) }

    static func file(allocatedBytes: Int64, logicalBytes: Int64, category: StorageCategory, isHidden: Bool) -> DiskTotals {
        let kind = StorageKind.kind(category: category, isHidden: isHidden)
        let kinds = allocatedBytes > 0 ? kind.map { [$0: allocatedBytes] } ?? [:] : [:]
        return DiskTotals(allocatedBytes: allocatedBytes, logicalBytes: logicalBytes, fileCount: 1,
            categories: [category: DiskCategoryTotals(allocatedBytes: allocatedBytes, logicalBytes: logicalBytes, fileCount: 1)],
            hiddenAllocatedBytes: isHidden ? allocatedBytes : 0, hiddenLogicalBytes: isHidden ? logicalBytes : 0,
            hiddenFileCount: isHidden ? 1 : 0, kinds: kinds)
    }

    mutating func addFile(allocated: Int64, logical: Int64, category: StorageCategory, kind: StorageKind?, hidden: Bool) {
        allocatedBytes += allocated
        logicalBytes += logical
        fileCount += 1
        var counts = categories[category] ?? DiskCategoryTotals()
        counts.allocatedBytes += allocated
        counts.logicalBytes += logical
        counts.fileCount += 1
        categories[category] = counts
        if let kind, allocated > 0 { kinds[kind, default: 0] += allocated }
        if hidden {
            hiddenAllocatedBytes += allocated
            hiddenLogicalBytes += logical
            hiddenFileCount += 1
        }
    }

    mutating func add(_ other: DiskTotals) {
        allocatedBytes += other.allocatedBytes; logicalBytes += other.logicalBytes; fileCount += other.fileCount
        hiddenAllocatedBytes += other.hiddenAllocatedBytes; hiddenLogicalBytes += other.hiddenLogicalBytes
        hiddenFileCount += other.hiddenFileCount
        for (kind, bytes) in other.kinds { kinds[kind, default: 0] += bytes }
        for (category, counts) in other.categories {
            var current = categories[category] ?? DiskCategoryTotals()
            current.allocatedBytes += counts.allocatedBytes; current.logicalBytes += counts.logicalBytes
            current.fileCount += counts.fileCount; categories[category] = current
        }
    }
}

struct DiskInode: Hashable, Sendable {
    let device: Int32
    let inode: UInt64
}

struct DiskDirectoryIdentity: Equatable, Sendable {
    let inode: DiskInode
    let mode: UInt16
    let modifiedSeconds: Int64
    let modifiedNanoseconds: Int64
    let changedSeconds: Int64
    let changedNanoseconds: Int64
}

struct DiskMetadata: Sendable {
    let inode: DiskInode
    let directoryIdentity: DiskDirectoryIdentity
    let mode: UInt16
    let allocatedBytes: Int64
    let logicalBytes: Int64
    let linkCount: UInt16
    let isHidden: Bool
    var modifiedAt: Date {
        Date(timeIntervalSince1970: TimeInterval(directoryIdentity.modifiedSeconds)
             + TimeInterval(directoryIdentity.modifiedNanoseconds) / 1_000_000_000)
    }
    var type: UInt16 { mode & UInt16(S_IFMT) }
    var isDirectory: Bool { type == UInt16(S_IFDIR) }
    var isRegular: Bool { type == UInt16(S_IFREG) }
    var isSymbolicLink: Bool { type == UInt16(S_IFLNK) }

    init(_ info: stat) {
        self.init(device: info.st_dev, fileID: info.st_ino, mode: info.st_mode, flags: info.st_flags,
            modifiedSeconds: Int64(info.st_mtimespec.tv_sec), modifiedNanoseconds: Int64(info.st_mtimespec.tv_nsec),
            changedSeconds: Int64(info.st_ctimespec.tv_sec), changedNanoseconds: Int64(info.st_ctimespec.tv_nsec),
            linkCount: info.st_nlink, allocatedBytes: max(0, Int64(info.st_blocks) * 512),
            logicalBytes: max(0, Int64(info.st_size)))
    }

    init(device: Int32, fileID: UInt64, mode: UInt16, flags: UInt32, modifiedSeconds: Int64,
         modifiedNanoseconds: Int64, changedSeconds: Int64 = 0, changedNanoseconds: Int64 = 0,
         linkCount: UInt16, allocatedBytes: Int64, logicalBytes: Int64) {
        inode = DiskInode(device: device, inode: fileID)
        directoryIdentity = DiskDirectoryIdentity(inode: inode, mode: mode, modifiedSeconds: modifiedSeconds,
            modifiedNanoseconds: modifiedNanoseconds, changedSeconds: changedSeconds, changedNanoseconds: changedNanoseconds)
        self.mode = mode
        self.allocatedBytes = allocatedBytes
        self.logicalBytes = logicalBytes
        self.linkCount = linkCount
        isHidden = flags & UInt32(UF_HIDDEN) != 0
    }
}

struct DiskMapFailure: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

func systemMessage(_ code: Int32) -> String { String(cString: strerror(code)) }

func largestFirst(_ lhs: DiskMapItem, _ rhs: DiskMapItem) -> Bool {
    if lhs.allocatedBytes != rhs.allocatedBytes { return lhs.allocatedBytes > rhs.allocatedBytes }
    if lhs.logicalBytes != rhs.logicalBytes { return lhs.logicalBytes > rhs.logicalBytes }
    return lhs.id < rhs.id
}

/// A fixed-size min heap keeps only the largest allocations during streaming traversal.
struct LargestDiskFiles {
    private var heap: [DiskMapItem] = []

    func couldKeep(allocated: Int64, logical: Int64, path: @autoclosure () -> String) -> Bool {
        guard heap.count == 100, let minimum = heap.first else { return true }
        if allocated != minimum.allocatedBytes { return allocated > minimum.allocatedBytes }
        if logical != minimum.logicalBytes { return logical > minimum.logicalBytes }
        return path() < minimum.id
    }

    mutating func offer(_ item: DiskMapItem) {
        if heap.count < 100 {
            heap.append(item)
            var index = heap.count - 1
            while index > 0 {
                let parent = (index - 1) / 2
                guard largestFirst(heap[parent], heap[index]) else { break }
                heap.swapAt(parent, index)
                index = parent
            }
        } else if let minimum = heap.first, largestFirst(item, minimum) {
            heap[0] = item
            var index = 0
            while true {
                let left = index * 2 + 1
                guard left < heap.count else { break }
                let right = left + 1
                let smaller = right < heap.count && largestFirst(heap[left], heap[right]) ? right : left
                guard largestFirst(heap[index], heap[smaller]) else { break }
                heap.swapAt(index, smaller)
                index = smaller
            }
        }
    }

    func sorted() -> [DiskMapItem] { heap.sorted(by: largestFirst) }
}

func openDiskRoot(_ url: URL) throws -> Int32 {
    let components = url.pathComponents.filter { $0 != "/" }
    // Approved child access needs search permission through its ancestors,
    // not permission to enumerate those broader folders.
    var descriptor = open("/", (components.isEmpty ? O_RDONLY : O_SEARCH) | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    guard descriptor >= 0 else { throw DiskMapFailure("The filesystem root could not be opened.") }
    for (index, component) in components.enumerated() {
        let accessMode = index == components.count - 1 ? O_RDONLY : O_SEARCH
        let next = openat(descriptor, component, accessMode | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        let code = errno
        close(descriptor)
        guard next >= 0 else {
            throw DiskMapFailure("The selected path is unavailable, is not a folder, or contains a symbolic link: \(systemMessage(code)).")
        }
        descriptor = next
    }
    return descriptor
}

struct DiskScanIssues {
    private var details: [(path: String, issue: ScanIssue)] = []
    private(set) var errorCount = 0
    var symbolicLinks = 0
    var specialItems = 0
    var repeatedDirectories = 0
    var sawSharedAllocation = false

    var partialEventCount: Int { errorCount + symbolicLinks + specialItems + repeatedDirectories }

    mutating func record(_ url: URL, _ message: String) {
        errorCount += 1
        let path = url.path
        let index = details.firstIndex { detail in
            if detail.path != path { return detail.path > path }
            if detail.path.utf8.elementsEqual(path.utf8) { return detail.issue.message > message }
            return path.utf8.lexicographicallyPrecedes(detail.path.utf8)
        } ?? details.endIndex
        guard index < 100 else { return }
        if details.count == 100 { details.removeLast() }
        details.insert((path, ScanIssue(url: url, message: message)), at: index)
    }

    func reportDetails(root: URL) -> [ScanIssue] {
        var result = details.map(\.issue)
        let omitted = errorCount - details.count
        if omitted > 0 {
            result.append(ScanIssue(url: root, message: "\(omitted) additional unreadable or changing items were omitted from this list."))
        }
        if symbolicLinks > 0 {
            result.append(ScanIssue(url: root, message: "\(symbolicLinks) symbolic links were skipped. Their linked targets were not scanned."))
        }
        if specialItems > 0 {
            result.append(ScanIssue(url: root, message: "\(specialItems) special filesystem items were skipped; only regular file allocations are measured."))
        }
        if repeatedDirectories > 0 {
            result.append(ScanIssue(url: root, message: "\(repeatedDirectories) repeated directory identities were skipped to prevent recursive cycles."))
        }
        if sawSharedAllocation {
            result.append(ScanIssue(url: root, message: "Shared hardlinked file allocations are attributed once, to the lowest path inspected. Logical sizes and file counts include each file path; storage may also be shared outside this folder."))
        }
        return result
    }
}

func diskReport(root: URL, children: [DiskMapItem], largest: LargestDiskFiles, measured: DiskTotals,
                issues: DiskScanIssues, cancelled: Bool) -> DiskMapReport {
    DiskMapReport(id: UUID(), url: root, scannedAt: Date(), children: children.sorted(by: largestFirst),
        largestFiles: largest.sorted(), allocatedBytes: measured.allocatedBytes, logicalBytes: measured.logicalBytes,
        fileCount: measured.fileCount, issues: issues.reportDetails(root: root), cancelled: cancelled,
        isPartial: cancelled || issues.partialEventCount > 0, unreadableItemCount: issues.errorCount,
        categories: StorageCategory.allCases.map { category in
            let counts = measured.categories[category] ?? DiskCategoryTotals()
            return StorageCategorySummary(category: category, allocatedBytes: counts.allocatedBytes,
                logicalBytes: counts.logicalBytes, fileCount: counts.fileCount)
        }, hiddenAllocatedBytes: measured.hiddenAllocatedBytes, hiddenLogicalBytes: measured.hiddenLogicalBytes,
        hiddenFileCount: measured.hiddenFileCount, kindAllocatedBytes: measured.kinds)
}

func withoutDatalessMaterialization<T>(_ body: () throws -> T) throws -> T {
    let type = IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES
    let scope = IOPOL_SCOPE_THREAD
    let previous = getiopolicy_np(type, scope)
    guard previous >= 0, setiopolicy_np(type, scope, IOPOL_MATERIALIZE_DATALESS_FILES_OFF) == 0 else {
        throw DiskMapFailure("The folder could not be read without downloading its contents.")
    }
    defer { _ = setiopolicy_np(type, scope, previous) }
    return try body()
}

let diskDirectoryChanged = "This folder changed during the scan. Its displayed size is based on the entries that were inspected."
let diskDepthLimitIssue = "The folder nesting is unusually deep. Scan this folder separately to inspect its contents."

func checkRootAfterScan(_ root: URL, expected: DiskMetadata, issues: inout DiskScanIssues) {
    do {
        let directory = DiskOpenDirectory(try openDiskRoot(root))
        if directory.metadata()?.directoryIdentity != expected.directoryIdentity {
            issues.record(root, "The selected folder changed during the scan. Scan it again before relying on these paths.")
        }
    } catch {
        issues.record(root, "The selected folder was moved, replaced, or became unavailable during the scan.")
    }
}

func diskItem(url: URL, isDirectory: Bool, totals: DiskTotals, category: StorageCategory? = nil,
              hidden: Bool? = nil, modifiedAt: Date? = nil) -> DiskMapItem {
    DiskMapItem(url: url, name: url.lastPathComponent, isDirectory: isDirectory, allocatedBytes: totals.allocatedBytes,
        logicalBytes: totals.logicalBytes, fileCount: totals.fileCount, category: category, isHidden: hidden, modifiedAt: modifiedAt,
        categoryAllocatedBytes: totals.categories.mapValues(\.allocatedBytes), hiddenAllocatedBytes: totals.hiddenAllocatedBytes,
        kindAllocatedBytes: totals.kinds)
}
