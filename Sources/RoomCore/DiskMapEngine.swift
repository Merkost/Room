import Darwin
import Dispatch
import Foundation
import Synchronization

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

public struct DiskScanPolicy: Equatable, Sendable {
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
        isMediaExtension(url.pathExtension.lowercased())
    }

    fileprivate static func isMediaExtension(_ name: String) -> Bool {
        switch name {
        case "photoslibrary", "photolibrary", "musiclibrary": true
        default: false
        }
    }

    fileprivate func separatelyMappedNames(in path: String) -> Set<String> {
        separatelyMappedNames[path] ?? []
    }

    func skipDescending(into url: URL) -> Bool {
        guard skipApplicationContainers else { return false }
        let tail = url.pathComponents.suffix(2)
        return tail.elementsEqual(["Library", "Containers"]) || tail.elementsEqual(["Library", "Group Containers"])
    }
}

public struct DiskTreeReport: Equatable, Sendable {
    public let report: DiskMapReport
    public let tree: RoomTreeNode
    public let volumeID: String?
    package var rootIdentity: DiskRootIdentity?
    package var isLocal = false
}

/// Runtime identity of the opened root. Its contents may change between measurements.
package struct DiskRootIdentity: Sendable, Equatable {
    fileprivate let inode: DiskInode
    private let born: Int
    private let nanoseconds: Int

    init(_ info: stat) {
        inode = DiskMetadata(info).inode
        born = info.st_birthtimespec.tv_sec
        nanoseconds = info.st_birthtimespec.tv_nsec
    }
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
    /// The scanned folder itself couldn't be opened, inspected or listed to the end, or was moved or replaced during the
    /// scan.
    public let lostRoot: Bool
    public let categories: [StorageCategorySummary]
    public let hiddenAllocatedBytes: Int64
    public let hiddenLogicalBytes: Int64
    public let hiddenFileCount: Int
    public let kindAllocatedBytes: [StorageKind: Int64]

    public init(id: UUID, url: URL, scannedAt: Date, children: [DiskMapItem], largestFiles: [DiskMapItem],
                allocatedBytes: Int64, logicalBytes: Int64, fileCount: Int, issues: [ScanIssue],
                cancelled: Bool, isPartial: Bool, unreadableItemCount: Int = 0, categories: [StorageCategorySummary] = [],
                hiddenAllocatedBytes: Int64 = 0, hiddenLogicalBytes: Int64 = 0, hiddenFileCount: Int = 0,
                kindAllocatedBytes: [StorageKind: Int64] = [:], lostRoot: Bool = false) {
        self.id = id; self.url = url; self.scannedAt = scannedAt; self.children = children
        self.largestFiles = largestFiles; self.allocatedBytes = allocatedBytes; self.logicalBytes = logicalBytes
        self.fileCount = fileCount; self.issues = issues; self.cancelled = cancelled; self.isPartial = isPartial
        self.unreadableItemCount = unreadableItemCount
        self.categories = categories; self.hiddenAllocatedBytes = hiddenAllocatedBytes
        self.hiddenLogicalBytes = hiddenLogicalBytes; self.hiddenFileCount = hiddenFileCount
        self.kindAllocatedBytes = kindAllocatedBytes; self.lostRoot = lostRoot
    }
}

/// Scoped to one in-memory map. No bookmarks, open descriptors or background notifications.
package struct DiskRefreshSeed: Sendable {
    fileprivate let root: URL
    fileprivate let policy: DiskScanPolicy
    fileprivate let volumeID: String
    fileprivate let identity: DiskRootIdentity
    fileprivate var leaves: [String: DiskRefreshLeaf] = [:]
    package var reusableFiles: Int { leaves.values.reduce(0) { $0 + $1.totals.fileCount } }
}

package enum DiskRefreshMode: Sendable {
    case full, automatic, manual
}

package struct DiskRefreshResult: Sendable {
    package let map: DiskTreeReport
    package let seed: DiskRefreshSeed?
    package let reusedFolders: Int
}

private struct DiskRefreshLeaf: Sendable {
    let identity: DiskDirectoryIdentity
    let hidden: Bool
    let signature: DiskRefreshSignature
    let totals: DiskTotals
    let node: RoomTreeNode
    let largest: [DiskMapItem]
}

/// Owned by a single synchronous walk. Restrict collection to the retained levels and bound the largest-file
/// lists. An unsupported leaf takes the regular path. Parent directories are always traversed again.
private final class DiskRefreshWalk {
    let previous: DiskRefreshSeed?
    var next: DiskRefreshSeed
    var reused = 0
    let onlyReuse: Bool

    init(previous: DiskRefreshSeed?, next: DiskRefreshSeed, mode: DiskRefreshMode) {
        self.previous = previous
        self.next = next
        onlyReuse = previous != nil && mode == .automatic
    }

    var canCollect: Bool { next.leaves.count < 128 }
}

/// Reads metadata only. The legacy report keeps immediate children and the largest 100 files.
/// A tree scan also retains a bounded, browsable view of the same walk.
public actor DiskMapEngine {
    private let executor = DiskScanExecutor()

    public nonisolated var unownedExecutor: UnownedSerialExecutor {
        executor.asUnownedSerialExecutor()
    }

    private let progressInterval: TimeInterval

    public init() { progressInterval = 0.25 }

    init(progressInterval: TimeInterval) { self.progressInterval = max(0, progressInterval) }

    public func scan(url: URL, progress: (@Sendable (DiskScanProgress) -> Void)? = nil) async -> DiskMapReport {
        let scoped = url.isFileURL && url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        var walker = DiskMapWalker(url: url, progressInterval: progressInterval, progress: progress)
        return walker.run()
    }

    /// Run a full preparation on first use, then recheck every entry in batches before reusing a leaf.
    /// A caller must reacquire the original grant. nil keeps the old map in place and asks for a full scan.
    package func refreshTree(url: URL, policy: DiskScanPolicy = .standard, volumeID: String, device: UInt64,
                             using seed: DiskRefreshSeed?,
                             mode: DiskRefreshMode = .manual, expecting expected: DiskRootIdentity? = nil,
                             progress: (@Sendable (DiskScanProgress) -> Void)? = nil) async -> DiskRefreshResult? {
        guard !Task.isCancelled, url.isFileURL, url.host?.isEmpty != false || url.host == "localhost",
              !volumeID.isEmpty else { return nil }
        let root = url.roomLexicallyNormalized
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        var local = false
        func identity() -> DiskRootIdentity? {
            try? withoutDatalessMaterialization {
                let fd = open(root.roomWithoutSystemAliases.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
                guard fd >= 0 else { return nil }
                defer { close(fd) }
                var info = stat()
                let fresh = URL(fileURLWithPath: root.path, isDirectory: true)
                guard fstat(fd, &info) == 0, UInt64(UInt32(bitPattern: info.st_dev)) == device,
                      info.st_flags & UInt32(SF_DATALESS) == 0,
                      let volume = try? fresh.resourceValues(forKeys: [.volumeUUIDStringKey, .volumeIsLocalKey]),
                      volume.volumeUUIDString == volumeID else { return nil }
                local = volume.volumeIsLocal == true
                return local || mode == .full ? DiskRootIdentity(info) : nil
            }
        }
        guard let before = identity(), expected == nil || before == expected else { return nil }
        if let seed {
            guard seed.root == root, seed.policy == policy, seed.volumeID == volumeID,
                  seed.identity == before else { return nil }
        }
        let next = DiskRefreshSeed(root: root, policy: policy, volumeID: volumeID, identity: before)
        let refresh = mode == .full ? nil : DiskRefreshWalk(previous: seed, next: next, mode: mode)
        var walker = DiskMapWalker(url: url, progressInterval: progressInterval, progress: progress,
                                   treePolicy: policy, refresh: refresh)
        let report = walker.run()
        guard walker.rootIdentity == before, identity() == before, !Task.isCancelled else { return nil }
        let tree = walker.finishTree(partial: report.isPartial)
        let map = DiskTreeReport(report: report, tree: tree, volumeID: volumeID, rootIdentity: before, isLocal: local)
        let verified = !report.isPartial && report.issues.isEmpty && tree.scannedDevice == device && refresh?.next.leaves.isEmpty == false
        return DiskRefreshResult(map: map, seed: verified ? refresh?.next : nil, reusedFolders: refresh?.reused ?? 0)
    }

    public func scanTree(url: URL, policy: DiskScanPolicy = .standard,
                         progress: (@Sendable (DiskScanProgress) -> Void)? = nil) async -> DiskTreeReport {
        let scoped = url.isFileURL && url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        var walker = DiskMapWalker(url: url, progressInterval: progressInterval, progress: progress, treePolicy: policy)
        let report = walker.run()
        let volume = url.isFileURL && (url.host?.isEmpty != false || url.host == "localhost")
            ? try? withoutDatalessMaterialization {
                try report.url.resourceValues(forKeys: [.volumeUUIDStringKey, .volumeIsLocalKey])
            } : nil
        return DiskTreeReport(report: report, tree: walker.finishTree(partial: report.isPartial),
            volumeID: volume?.volumeUUIDString, rootIdentity: walker.rootIdentity, isLocal: volume?.volumeIsLocal == true)
    }
}

/// Runs one engine's scans, one at a time, on a thread with room for the walker's recursion and off Swift's shared
/// pool, because a walk blocks. Each engine has its own, so a long scan never holds up another engine's scan or its Stop.
/// Running the original task keeps cancellation and progress callbacks in the caller's task context.
private final class DiskScanExecutor: SerialExecutor {
    private let queue = DispatchQueue(label: "Room disk scan", qos: .userInitiated)

    func enqueue(_ job: consuming ExecutorJob) {
        let job = UnownedJob(job)
        queue.async { [self] in
            let finished = DispatchSemaphore(value: 0)
            let thread = Thread { [self] in
                autoreleasepool { job.runSynchronously(on: asUnownedSerialExecutor()) }
                finished.signal()
            }
            thread.name = "Room disk scan"
            thread.qualityOfService = .userInitiated
            // Unoptimized recursive frames need more stack to reach the 128-level limit.
            thread.stackSize = 4 * 1024 * 1024
            thread.start()
            finished.wait()
        }
    }
}

private struct DiskMapWalker {
    let inputURL: URL
    let root: URL
    let progressInterval: TimeInterval
    let progress: (@Sendable (DiskScanProgress) -> Void)?
    private var children: [DiskMapItem] = []
    private var largest = LargestDiskFiles()
    private var measured = DiskTotals()
    private var visitedFiles = 0
    private var visitedBytes: Int64 = 0
    private var details: [ScanIssue] = []
    private var omittedIssueCount = 0
    private var errorCount = 0
    /// Events that leave something without a size. A folder is unread when this rose while it was open.
    private var unreadCount = 0
    private var lostRoot = false
    private var symbolicLinks = 0
    private var specialItems = 0
    private var repeatedDirectories = 0
    private var sawSharedAllocation = false
    private var linkedFiles: [DiskInode: DiskLinkedFile] = [:]
    /// Linked files that still have names this walk hasn't met.
    private var openLinks = 0
    /// The earliest first meeting among the linked files met in the open folder.
    private var oldestLink = Int.max
    private var rootSharesLinks = false
    private var seenDirectories: Set<DiskInode> = []
    private(set) var rootIdentity: DiskRootIdentity?
    private var cancelled = false
    private var lastProgress: UInt64 = 0
    private var currentName: String
    private let treePolicy: DiskScanPolicy?
    private let refresh: DiskRefreshWalk?
    private var treeBuilder: RoomTreeBuilder?
    private var topLevelTotal: Int?
    private var currentTopLevel: String?
    private var completedTopLevel: [DiskTopLevelRoom] = []

    private var partialEventCount: Int { errorCount + symbolicLinks + specialItems + repeatedDirectories }

    init(url: URL, progressInterval: TimeInterval, progress: (@Sendable (DiskScanProgress) -> Void)?,
         treePolicy: DiskScanPolicy? = nil, refresh: DiskRefreshWalk? = nil) {
        inputURL = url
        root = url.isFileURL ? url.roomLexicallyNormalized : url
        currentName = url.lastPathComponent
        self.progressInterval = progressInterval
        self.progress = progress
        self.treePolicy = treePolicy
        self.refresh = refresh
        if treePolicy != nil { treeBuilder = RoomTreeBuilder(rootName: url.lastPathComponent) }
    }

    mutating func finishTree(partial: Bool) -> RoomTreeNode {
        guard var builder = treeBuilder else { preconditionFailure("A retained scan must supply a tree builder.") }
        return builder.finish(partial: partial, unread: cancelled || unreadCount > 0, sharesLinks: rootSharesLinks)
    }

    mutating func run() -> DiskMapReport {
        publishProgress(force: true)
        if Task.isCancelled {
            cancelled = true
        } else if !inputURL.isFileURL || inputURL.path.isEmpty ||
                    (inputURL.host != nil && inputURL.host != "" && inputURL.host != "localhost") {
            lostRoot = true
            recordIssue(root, "Choose a local folder to inspect.", unread: true)
        } else {
            do {
                try withoutDatalessMaterialization {
                    let descriptor = try openRoot(root)
                    var info = stat()
                    guard fstat(descriptor, &info) == 0 else {
                        let code = errno
                        close(descriptor)
                        throw DiskMapFailure("The selected folder could not be inspected: \(systemMessage(code)).")
                    }
                    let metadata = DiskMetadata(info)
                    rootIdentity = DiskRootIdentity(info)
                    treeBuilder?.setRootDevice(metadata.device, inode: metadata.inode.inode)
                    seenDirectories.insert(metadata.inode)
                    if treePolicy != nil, progress != nil { topLevelTotal = Self.countTopLevel(from: descriptor) }
                    // scanDirectory takes ownership of the descriptor on every path.
                    measured = scanDirectory(descriptor, url: root, expected: metadata, depth: 0,
                        inheritedHidden: StorageClassification.isHiddenPath(root) || metadata.isHidden,
                        classification: StorageClassification.PathContext(path: root.path))
                    if !Task.isCancelled {
                        do {
                            let currentDescriptor = try openRoot(root)
                            defer { close(currentDescriptor) }
                            var current = stat()
                            let inspected = fstat(currentDescriptor, &current) == 0
                            // A folder's contents and change time move while it is read; only another folder is lost.
                            let lost = !inspected || DiskRootIdentity(current) != rootIdentity
                            if lost || DiskMetadata(current).directoryIdentity != metadata.directoryIdentity {
                                lostRoot = lostRoot || lost
                                recordIssue(root, "The selected folder changed during the scan. Scan it again before relying on these paths.",
                                            unread: lost)
                            }
                        } catch {
                            lostRoot = true
                            recordIssue(root, "The selected folder was moved, replaced, or became unavailable during the scan.",
                                        unread: true)
                        }
                    }
                }
            } catch {
                lostRoot = true
                recordIssue(root, error.localizedDescription, unread: true)
            }
        }
        cancelled = cancelled || Task.isCancelled
        publishProgress(force: true)
        cancelled = cancelled || Task.isCancelled
        var issues = details
        if omittedIssueCount > 0 {
            issues.append(ScanIssue(url: root, message: "\(omittedIssueCount) additional unreadable or changing items were omitted from this list."))
        }
        if symbolicLinks > 0 {
            issues.append(ScanIssue(url: root, message: "\(symbolicLinks) symbolic links were skipped. Their linked targets were not scanned."))
        }
        if specialItems > 0 {
            issues.append(ScanIssue(url: root, message: "\(specialItems) special filesystem items were skipped; only regular file allocations are measured."))
        }
        if repeatedDirectories > 0 {
            issues.append(ScanIssue(url: root, message: "\(repeatedDirectories) repeated directory identities were skipped to prevent recursive cycles."))
        }
        if sawSharedAllocation {
            issues.append(ScanIssue(url: root, message: "Shared hardlinked file allocations are attributed once, to the first path inspected. Logical sizes and file counts include each file path; storage may also be shared outside this folder."))
        }
        return DiskMapReport(id: UUID(), url: root, scannedAt: Date(),
            children: children.sorted(by: largestFirst), largestFiles: largest.sorted(),
            allocatedBytes: measured.allocatedBytes, logicalBytes: measured.logicalBytes,
            fileCount: measured.fileCount, issues: issues, cancelled: cancelled,
            isPartial: cancelled || errorCount > 0 || symbolicLinks > 0 || specialItems > 0 || repeatedDirectories > 0,
            unreadableItemCount: errorCount,
            categories: StorageCategory.allCases.map { category in
                let counts = measured.categories[category] ?? DiskCategoryTotals()
                return StorageCategorySummary(category: category, allocatedBytes: counts.allocatedBytes,
                    logicalBytes: counts.logicalBytes, fileCount: counts.fileCount)
            }, hiddenAllocatedBytes: measured.hiddenAllocatedBytes, hiddenLogicalBytes: measured.hiddenLogicalBytes,
            hiddenFileCount: measured.hiddenFileCount, kindAllocatedBytes: measured.kinds, lostRoot: lostRoot)
    }

    private static func countTopLevel(from parent: Int32) -> Int? {
        let descriptor = openat(parent, ".", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        guard let directory = fdopendir(descriptor) else {
            close(descriptor)
            return nil
        }
        defer { closedir(directory) }
        var count = 0
        while !Task.isCancelled {
            errno = 0
            guard let entry = readdir(directory) else { return errno == 0 ? count : nil }
            let isDot = withUnsafePointer(to: entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: 3) { name in
                    name[0] == 46 && (name[1] == 0 || (name[1] == 46 && name[2] == 0))
                }
            }
            if !isDot { count += 1 }
        }
        return nil
    }

    private mutating func scanDirectory(_ descriptor: Int32, url: URL, expected: DiskMetadata,
                                        depth: Int, inheritedHidden: Bool,
                                        classification: StorageClassification.PathContext) -> DiskTotals {
        let partialBefore = partialEventCount
        let unreadBefore = unreadCount
        let directoryName = url.lastPathComponent
        var proof: DiskRefreshSignature?
        if let refresh, depth > 0, depth <= RoomTreeRetention.maxDepth, refresh.canCollect,
           expected.inode.device == refresh.next.identity.inode.device,
           !refresh.onlyReuse || refresh.previous?.leaves[url.path]?.identity == expected.directoryIdentity,
           let signature = DiskRefreshSignature.read(directory: descriptor, device: expected.device) {
            if let old = refresh.previous?.leaves[url.path], old.identity == expected.directoryIdentity,
               old.hidden == inheritedHidden, old.signature == signature {
                var end = stat()
                if fstat(descriptor, &end) == 0, DiskMetadata(end).directoryIdentity == expected.directoryIdentity {
                    close(descriptor)
                    refresh.next.leaves[url.path] = old
                    refresh.reused += 1
                    treeBuilder?.reuse(old.node)
                    for file in old.largest { largest.offer(file) }
                    visitedFiles += old.totals.fileCount
                    visitedBytes += old.totals.allocatedBytes
                    return old.totals
                }
            }
            // A changed folder already needs a full walk. On an automatic pass don't
            // pay to sign it a second time just to prepare the next refresh.
            if !refresh.onlyReuse { proof = signature }
        }
        var totals = DiskTotals()
        var leafLargest = proof == nil ? nil : LargestDiskFiles()
        var verified = false
        let firstNewLink = linkedFiles.count
        let openLinksBefore = openLinks
        let oldestLinkBefore = oldestLink
        oldestLink = .max
        if depth > 0 { treeBuilder?.enterDirectory(directoryName, device: expected.device, inode: expected.inode.inode) }
        defer {
            // A linked file met here was met before this folder was opened, or still has names that weren't met.
            let sharesLinks = oldestLink < firstNewLink || openLinks != openLinksBefore
            oldestLink = min(oldestLinkBefore, oldestLink)
            if depth == 0 { rootSharesLinks = sharesLinks }
            if depth > 0 {
                let isPartial = cancelled || partialEventCount != partialBefore
                let node = treeBuilder?.leaveDirectory(partial: isPartial, capture: verified,
                    unread: cancelled || unreadCount != unreadBefore, sharesLinks: sharesLinks)
                if verified, !isPartial, let node, let proof, let leafLargest, let refresh, refresh.canCollect {
                    refresh.next.leaves[url.path] = DiskRefreshLeaf(identity: expected.directoryIdentity, hidden: inheritedHidden,
                        signature: proof, totals: totals, node: node, largest: leafLargest.sorted())
                }
            }
        }
        guard let directory = fdopendir(descriptor) else {
            let code = errno
            close(descriptor)
            if depth == 0 { lostRoot = true }
            recordIssue(url, "This folder could not be read: \(systemMessage(code)).", unread: true)
            return DiskTotals()
        }
        defer { closedir(directory) }
        let path = url.path
        let pathPrefix = path == "/" ? path : path + "/"
        let separatedNames = treePolicy?.separatelyMappedNames(in: path) ?? []
        while true {
            if Task.isCancelled {
                cancelled = true
                break
            }
            currentName = directoryName
            publishProgress()
            errno = 0
            guard let entry = readdir(directory) else {
                let code = errno
                if code != 0 {
                    // At the top, whole folders may be missing from the map: not a finished scan.
                    if depth == 0 { lostRoot = true }
                    recordIssue(url, "This folder could not be completely read: \(systemMessage(code)).", unread: true)
                }
                break
            }
            let name = withUnsafePointer(to: &entry.pointee.d_name) { pointer in
                pointer.withMemoryRebound(to: CChar.self, capacity: MemoryLayout.size(ofValue: pointer.pointee)) {
                    String(validatingCString: $0)
                }
            }
            guard let name else {
                recordIssue(url, "A filename could not be decoded safely and was skipped.", unread: true)
                continue
            }
            guard name != ".", name != ".." else { continue }
            if depth == 0 { currentTopLevel = name }
            let partialBeforeChild = partialEventCount
            let child = scanItem(parent: descriptor, name: name, directoryURL: url, pathPrefix: pathPrefix,
                depth: depth + 1, inheritedHidden: inheritedHidden, classification: classification,
                separatedNames: separatedNames, totals: &totals, leafLargest: &leafLargest)
            if let child { children.append(child) }
            if cancelled { break }
            if let child, treePolicy != nil, progress != nil {
                completedTopLevel.append(DiskTopLevelRoom(name: name, bytes: child.allocatedBytes,
                    files: child.fileCount, kindBytes: Dictionary(uniqueKeysWithValues: child.kindAllocatedBytes.map {
                        ($0.key.rawValue, $0.value)
                    }), isPartial: partialEventCount != partialBeforeChild))
            }
        }
        if depth == 0 { currentTopLevel = nil }
        if !cancelled {
            var finished = stat()
            let inspected = fstat(descriptor, &finished) == 0
            if !inspected || DiskMetadata(finished).directoryIdentity != expected.directoryIdentity {
                recordIssue(url, "This folder changed during the scan. Its displayed size is based on the entries that were inspected.",
                            unread: !inspected)
            } else if let proof, totals.fileCount == proof.files, partialEventCount == partialBefore {
                // A file may have changed in place without affecting its parent folder's mtime.
                verified = DiskRefreshSignature.read(directory: descriptor, device: expected.device) == proof
            }
        }
        return totals
    }

    private mutating func scanItem(parent: Int32, name: String, directoryURL: URL, pathPrefix: String,
                                   depth: Int, inheritedHidden: Bool, classification: StorageClassification.PathContext,
                                   separatedNames: Set<String>, totals: inout DiskTotals, leafLargest: inout LargestDiskFiles?) -> DiskMapItem? {
        let retain = depth == 1
        if Task.isCancelled {
            cancelled = true
            return retain ? item(directoryURL.appendingPathComponent(name, isDirectory: false), isDirectory: false, totals: DiskTotals()) : nil
        }
        // Even a metadata lookup can trigger a macOS privacy prompt.
        if separatedNames.contains(name) {
            let url = directoryURL.appendingPathComponent(name, isDirectory: false)
            recordIssue(url, "This folder was left out. Choose it separately to map its contents.", unread: false)
            treeBuilder?.skip(name, isDirectory: true)
            return retain ? item(url, isDirectory: true, totals: DiskTotals()) : nil
        }
        let ext = treePolicy == nil ? nil : (name as NSString).pathExtension.lowercased()
        if let ext, DiskScanPolicy.isMediaExtension(ext) {
            let url = directoryURL.appendingPathComponent(name, isDirectory: false)
            recordIssue(url, "This media library was left out. Choose it separately to map its contents.", unread: false)
            treeBuilder?.skip(name, isDirectory: true)
            return retain ? item(url, isDirectory: true, totals: DiskTotals()) : nil
        }

        var info = stat()
        guard fstatat(parent, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else {
            let code = errno
            let url = directoryURL.appendingPathComponent(name, isDirectory: false)
            recordIssue(url, "This item could not be inspected: \(systemMessage(code)).", unread: code != ENOENT)
            treeBuilder?.skip(name, isDirectory: false, unread: code != ENOENT)
            return retain ? item(url, isDirectory: false, totals: DiskTotals()) : nil
        }
        let metadata = DiskMetadata(info)
        let hidden = inheritedHidden || name.hasPrefix(".") || metadata.isHidden
        currentName = name
        if metadata.isRegular {
            let category = classification.category(for: name, path: pathPrefix + name, pathExtension: ext)
            let kind = StorageKind.kind(category: category, isHidden: hidden)
            var attributedBytes = metadata.allocatedBytes
            var isFirstAllocation = true
            if metadata.linkCount > 1 {
                sawSharedAllocation = true
                isFirstAllocation = meetLinkedFile(metadata)
                if !isFirstAllocation { attributedBytes = 0 }
            }
            totals.addFile(allocated: attributedBytes, logical: metadata.logicalBytes, category: category, kind: kind, hidden: hidden)
            visitedFiles += 1
            visitedBytes += attributedBytes
            treeBuilder?.measureFile(name, bytes: attributedBytes, kind: kind?.rawValue, device: metadata.device,
                                     inode: metadata.inode.inode, linked: metadata.linkCount > 1)
            let keepLargest = isFirstAllocation && largest.couldKeep(allocated: attributedBytes, logical: metadata.logicalBytes,
                path: pathPrefix + name)
            var result: DiskMapItem?
            let keepInLeaf = leafLargest?.couldKeep(allocated: attributedBytes, logical: metadata.logicalBytes,
                                                     path: pathPrefix + name) == true
            if retain || keepLargest || keepInLeaf {
                let url = directoryURL.appendingPathComponent(name, isDirectory: false)
                let kindBytes = attributedBytes > 0 ? kind.map { [$0: attributedBytes] } ?? [:] : [:]
                let retained = DiskMapItem(url: url, name: url.lastPathComponent, isDirectory: false,
                    allocatedBytes: attributedBytes, logicalBytes: metadata.logicalBytes, fileCount: 1,
                    category: category, isHidden: hidden, modifiedAt: metadata.modifiedAt,
                    categoryAllocatedBytes: [category: attributedBytes],
                    hiddenAllocatedBytes: hidden ? attributedBytes : 0, kindAllocatedBytes: kindBytes)
                if keepLargest { largest.offer(retained) }
                if keepInLeaf { leafLargest?.offer(retained) }
                if retain { result = retained }
            }
            publishProgress()
            return result
        }
        if metadata.isSymbolicLink {
            symbolicLinks += 1
            treeBuilder?.skip(name, isDirectory: false)
            return retain ? item(directoryURL.appendingPathComponent(name, isDirectory: false), isDirectory: false, totals: DiskTotals()) : nil
        }
        guard metadata.isDirectory else {
            specialItems += 1
            treeBuilder?.skip(name, isDirectory: false)
            return retain ? item(directoryURL.appendingPathComponent(name, isDirectory: false), isDirectory: false, totals: DiskTotals()) : nil
        }

        let url = directoryURL.appendingPathComponent(name, isDirectory: false)
        if treePolicy?.skipDescending(into: url) == true {
            recordIssue(url, "Other apps keep their data here. macOS asks before Room reads it.", unread: false)
            treeBuilder?.skip(name, isDirectory: true)
            return retain ? item(url, isDirectory: true, totals: DiskTotals()) : nil
        }
        guard depth < 128 else {
            recordIssue(url, "The folder nesting is unusually deep. Scan this folder separately to inspect its contents.",
                        unread: true)
            treeBuilder?.skip(name, isDirectory: true, unread: true)
            return retain ? item(url, isDirectory: true, totals: DiskTotals()) : nil
        }
        guard seenDirectories.insert(metadata.inode).inserted else {
            repeatedDirectories += 1
            unreadCount += 1
            treeBuilder?.skip(name, isDirectory: true, unread: true)
            return retain ? item(url, isDirectory: true, totals: DiskTotals()) : nil
        }
        let descriptor = openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else {
            let code = errno
            recordIssue(url, "This folder could not be opened without following links: \(systemMessage(code)).",
                        unread: code != ENOENT)
            treeBuilder?.skip(name, isDirectory: true, unread: code != ENOENT)
            return retain ? item(url, isDirectory: true, totals: DiskTotals()) : nil
        }
        var opened = stat()
        guard fstat(descriptor, &opened) == 0, DiskMetadata(opened).directoryIdentity == metadata.directoryIdentity else {
            close(descriptor)
            recordIssue(url, "This folder was replaced or changed before it could be inspected.", unread: true)
            treeBuilder?.skip(name, isDirectory: true, unread: true)
            return retain ? item(url, isDirectory: true, totals: DiskTotals()) : nil
        }
        let child = scanDirectory(descriptor, url: url, expected: metadata, depth: depth, inheritedHidden: hidden,
            classification: classification.appending(name.lowercased()))
        totals.add(child)
        return retain ? item(url, isDirectory: true, totals: child, isHidden: hidden, modifiedAt: metadata.modifiedAt) : nil
    }

    /// Counts one name of a linked file and says whether it is the first one met. The link count can change
    /// during a walk, so each meeting decides again whether all names have been met.
    private mutating func meetLinkedFile(_ metadata: DiskMetadata) -> Bool {
        let known = linkedFiles[metadata.inode]
        var file = known ?? DiskLinkedFile(order: linkedFiles.count)
        file.namesMet += 1
        let isOpen = file.namesMet != Int(metadata.linkCount)
        if isOpen != file.isOpen { openLinks += isOpen ? 1 : -1 }
        file.isOpen = isOpen
        linkedFiles[metadata.inode] = file
        oldestLink = min(oldestLink, file.order)
        return known == nil
    }

    private func item(_ url: URL, isDirectory: Bool, totals: DiskTotals, isHidden: Bool? = nil, modifiedAt: Date? = nil) -> DiskMapItem {
        DiskMapItem(url: url, name: url.lastPathComponent, isDirectory: isDirectory,
            allocatedBytes: totals.allocatedBytes, logicalBytes: totals.logicalBytes, fileCount: totals.fileCount,
            isHidden: isHidden, modifiedAt: modifiedAt,
            categoryAllocatedBytes: totals.categories.mapValues(\.allocatedBytes), hiddenAllocatedBytes: totals.hiddenAllocatedBytes,
            kindAllocatedBytes: totals.kinds)
    }

    private mutating func recordIssue(_ url: URL, _ message: String, unread: Bool) {
        errorCount += 1
        if unread { unreadCount += 1 }
        if details.count < 100 { details.append(ScanIssue(url: url, message: message)) }
        else { omittedIssueCount += 1 }
    }

    private mutating func publishProgress(force: Bool = false) {
        guard let progress else { return }
        let now = DispatchTime.now().uptimeNanoseconds
        guard force || Double(now - lastProgress) >= progressInterval * 1_000_000_000 else { return }
        lastProgress = now
        progress(DiskScanProgress(visitedFiles: visitedFiles, allocatedBytes: visitedBytes,
            currentName: currentName, topLevelTotal: topLevelTotal, currentTopLevel: currentTopLevel,
            completedTopLevel: completedTopLevel))
        completedTopLevel.removeAll(keepingCapacity: true)
    }

    private func openRoot(_ url: URL) throws -> Int32 {
        let components = url.roomWithoutSystemAliases.pathComponents.filter { $0 != "/" }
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
}

private struct DiskCategoryTotals {
    var allocatedBytes: Int64 = 0
    var logicalBytes: Int64 = 0
    var fileCount: Int = 0

    mutating func addFile(allocated: Int64, logical: Int64) {
        allocatedBytes += allocated
        logicalBytes += logical
        fileCount += 1
    }
}

private struct DiskTotals {
    var allocatedBytes: Int64 = 0
    var logicalBytes: Int64 = 0
    var fileCount: Int = 0
    var categories: [StorageCategory: DiskCategoryTotals] = [:]
    var hiddenAllocatedBytes: Int64 = 0
    var hiddenLogicalBytes: Int64 = 0
    var hiddenFileCount: Int = 0
    var kinds: [StorageKind: Int64] = [:]

    mutating func addFile(allocated: Int64, logical: Int64, category: StorageCategory, kind: StorageKind?, hidden: Bool) {
        allocatedBytes += allocated
        logicalBytes += logical
        fileCount += 1
        categories[category, default: DiskCategoryTotals()].addFile(allocated: allocated, logical: logical)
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

private struct DiskInode: Hashable {
    let device: Int32
    let inode: UInt64
}

private struct DiskLinkedFile {
    /// Its place among the linked files in the order they were first met.
    let order: Int
    var namesMet = 0
    var isOpen = false
}

private struct DiskDirectoryIdentity: Equatable {
    let inode: DiskInode
    let mode: UInt16
    let modifiedSeconds: Int64
    let modifiedNanoseconds: Int64
    let changedSeconds: Int64
    let changedNanoseconds: Int64
}

private struct DiskMetadata {
    let inode: DiskInode
    var device: UInt64 { UInt64(UInt32(bitPattern: inode.device)) }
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
        inode = DiskInode(device: info.st_dev, inode: info.st_ino)
        mode = info.st_mode
        directoryIdentity = DiskDirectoryIdentity(inode: inode, mode: mode,
            modifiedSeconds: Int64(info.st_mtimespec.tv_sec), modifiedNanoseconds: Int64(info.st_mtimespec.tv_nsec),
            changedSeconds: Int64(info.st_ctimespec.tv_sec), changedNanoseconds: Int64(info.st_ctimespec.tv_nsec))
        allocatedBytes = max(0, Int64(info.st_blocks) * 512)
        logicalBytes = max(0, Int64(info.st_size))
        linkCount = info.st_nlink
        isHidden = info.st_flags & UInt32(UF_HIDDEN) != 0
    }
}

/// Inspect a path from home downwards with materialisation already disabled.
package func localSortMetadata(_ url: URL, under home: URL, readStat: (String) -> stat? = readSortStat) -> stat? {
    var cursor = home.standardizedFileURL
    let root = cursor.pathComponents
    let path = url.standardizedFileURL.pathComponents
    guard path.count > root.count, path.starts(with: root), !Task.isCancelled,
          var info = readStat(cursor.path) else { return nil }
    for component in path.dropFirst(root.count) {
        guard !Task.isCancelled, info.st_mode & S_IFMT == S_IFDIR,
              info.st_flags & UInt32(SF_DATALESS) == 0 else { return nil }
        cursor.appendPathComponent(component, isDirectory: false)
        guard let child = readStat(cursor.path), child.st_dev == info.st_dev else { return nil }
        info = child
    }
    guard [S_IFDIR, S_IFREG].contains(info.st_mode & S_IFMT),
          info.st_flags & UInt32(SF_DATALESS) == 0 else { return nil }
    return info
}

package func readSortStat(_ path: String) -> stat? {
    var info = stat()
    return lstat(path, &info) == 0 ? info : nil
}

package func withoutDatalessMaterialization<T>(_ body: () throws -> T) throws -> T {
    let type = IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES
    let scope = IOPOL_SCOPE_THREAD
    let previous = getiopolicy_np(type, scope)
    if previous == IOPOL_MATERIALIZE_DATALESS_FILES_OFF { return try body() }
    guard previous >= 0, setiopolicy_np(type, scope, IOPOL_MATERIALIZE_DATALESS_FILES_OFF) == 0 else {
        throw DiskMapFailure("The folder could not be read without downloading its contents.")
    }
    defer { _ = setiopolicy_np(type, scope, previous) }
    return try body()
}

private struct DiskMapFailure: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

private func systemMessage(_ code: Int32) -> String { String(cString: strerror(code)) }

private func largestFirst(_ lhs: DiskMapItem, _ rhs: DiskMapItem) -> Bool {
    if lhs.allocatedBytes != rhs.allocatedBytes { return lhs.allocatedBytes > rhs.allocatedBytes }
    if lhs.logicalBytes != rhs.logicalBytes { return lhs.logicalBytes > rhs.logicalBytes }
    return lhs.id < rhs.id
}

/// A fixed-size min heap keeps only the largest allocations during streaming traversal.
private struct LargestDiskFiles {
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
