import RoomCore
// Compiled reference (DISK-MAP-SPEC.md §3.5, §8). Proposed paths: Sources/RoomCore/RoomTreeCatalog.swift
// (pure retention rules used by the RoomTreeStore actor) and Sources/RoomApp/RoomHomeMap.swift (Overview adapter).
import CryptoKit
import Foundation

/// One persisted map of one root. Paths inside `tree` are relative; the absolute root is resolved from
/// RoomFileAccess (Store) or the standardized path (Direct) and is never written next to the tree in Store.
nonisolated struct RoomStoredTree: Codable, Equatable, Sendable {
    var rootID: String
    var displayPath: String          // "~/Projects" style, for subtitles; never used to open files
    var scannedAt: Date
    var cancelled: Bool
    var volumeUUID: String?          // URLResourceValues.volumeUUIDString of the root at scan time
    var issueCount: Int
    var tree: RoomTreeNode
    /// The scanned folder itself couldn't be opened or listed to the end, was replaced or disappeared. nil in maps
    /// saved before 1.5.0.
    var lostRoot: Bool? = nil
    var isPartial: Bool { cancelled || issueCount > 0 || tree.isPartial }
    /// Neither stopped nor lost. A finished map can still hold folders Room couldn't read: see `readInFull`.
    var isFinished: Bool { !cancelled && lostRoot != true }

    /// A subtree rescan must still describe this device and the same volume as its parent.
    /// Older maps without a device ID need a full scan before accepting replacements.
    func replacingFolder(at path: String, with result: DiskTreeReport) -> Self? {
        guard isFinished, !result.report.cancelled, !result.report.lostRoot,
              let volumeUUID, !volumeUUID.isEmpty, result.volumeID == volumeUUID,
              let device = tree.scannedDevice, result.tree.scannedDevice == device,
              let old = tree.descendant(at: path), old.isDirectory, old.scannedDevice == device,
              result.tree.isDirectory, result.report.scannedAt >= scannedAt,
              let updated = RoomTreeSplice.replace(in: tree, at: path, with: result.tree) else { return nil }
        var next = self
        next.tree = RoomTreeBudget.trim(updated)
        return next
    }

    /// The saved map already bounds the retained nodes. This projection never opens the folders or files.
    func metadataReport(for root: URL) -> DiskMapReport {
        func item(_ node: RoomTreeNode) -> DiskMapItem? {
            let path = RoomTreeLocation(approvalID: rootID, relativePath: node.relativePath)
            guard !node.relativePath.isEmpty, let resolved = path.resolve(under: root) else { return nil }
            let url = URL(fileURLWithPath: resolved.path, isDirectory: node.isDirectory)
            return DiskMapItem(url: url, name: node.name, isDirectory: node.isDirectory, allocatedBytes: node.allocatedBytes,
                logicalBytes: 0, fileCount: node.fileCount)
        }

        var pending = tree.children
        var files: [DiskMapItem] = []
        while let node = pending.popLast() {
            if node.isDirectory { pending.append(contentsOf: node.children) }
            else if let file = item(node) { files.append(file) }
        }
        let largest = files.sorted {
            $0.allocatedBytes == $1.allocatedBytes ? $0.id < $1.id : $0.allocatedBytes > $1.allocatedBytes
        }.prefix(100)
        return DiskMapReport(id: UUID(), url: root, scannedAt: scannedAt,
            children: tree.children.compactMap(item), largestFiles: Array(largest),
            allocatedBytes: tree.allocatedBytes, logicalBytes: 0, fileCount: tree.fileCount,
            issues: [], cancelled: cancelled, isPartial: isPartial, unreadableItemCount: issueCount,
            lostRoot: lostRoot == true)
    }
}

nonisolated enum RoomTreeRootID {
    /// Direct: SHA-256 of the standardized path (04 §3.6), first 16 bytes hex. Store: the RoomFileAccess record id.
    static func direct(standardizedPath: String) -> String {
        SHA256.hash(data: Data(standardizedPath.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
    }
}

/// Keep a dated reference through daily scans, plus the last successful scan if different.
/// The home root survives eviction. A missing or changed volume can never supply a comparison.
nonisolated struct RoomTreeCatalog: Codable, Equatable, Sendable {
    struct Entry: Codable, Equatable, Sendable {
        var current: RoomStoredTree
        var previous: RoomStoredTree?
        var lastUsed: Date
        var recent: RoomStoredTree?
    }

    static let maxRoots = 8
    private static let spacedScan: TimeInterval = 3 * 86_400
    private static let referenceWindow: TimeInterval = 7 * 86_400

    private(set) var entries: [String: Entry] = [:]
    var homeRootID: String?

    @discardableResult
    mutating func record(_ tree: RoomStoredTree, now: Date) -> Bool {
        guard let existing = entries[tree.rootID] else {
            restore(current: tree, previous: nil, lastUsed: now)
            return true
        }
        let last = existing.current
        guard tree.scannedAt > last.scannedAt else { return false }
        let identified = tree.volumeUUID?.isEmpty == false
        if last.isFinished {
            if !identified && last.volumeUUID?.isEmpty == false { return false }
            if !tree.isFinished { return false }
        }
        var reference = last
        if tree.scannedAt.timeIntervalSince(last.scannedAt) < Self.spacedScan {
            // Do not move the reference forward every morning. Once it expires, start the
            // next interval from the oldest retained scan still within the week.
            reference = [existing.previous, existing.recent].compactMap { $0 }.first {
                RoomCompare.isAvailable(current: tree, previous: $0) &&
                tree.scannedAt.timeIntervalSince($0.scannedAt) <= Self.referenceWindow
            } ?? last
        }
        restore(current: tree, previous: reference, recent: last, lastUsed: now)
        return true
    }

    mutating func restore(current: RoomStoredTree, previous: RoomStoredTree?, recent: RoomStoredTree? = nil, lastUsed: Date) {
        let prior = RoomCompare.isAvailable(current: current, previous: previous) ? previous : nil
        let last = RoomCompare.isAvailable(current: current, previous: recent) ? recent : nil
        entries[current.rootID] = Entry(current: current, previous: prior ?? last, lastUsed: lastUsed,
            recent: prior != nil && last?.scannedAt != prior?.scannedAt ? last : nil)
        evict()
    }

    mutating func touch(_ rootID: String, now: Date) { entries[rootID]?.lastUsed = now }
    mutating func forget(_ rootID: String) { entries[rootID] = nil }

    private mutating func evict() {
        while entries.count > Self.maxRoots {
            guard let victim = entries.filter({ $0.key != homeRootID })
                .min(by: { $0.value.lastUsed != $1.value.lastUsed ? $0.value.lastUsed < $1.value.lastUsed : $0.key < $1.key })
            else { return }
            entries[victim.key] = nil
        }
    }
}

// MARK: - What the Overview may draw from maps (05 §1 kinds, §4.1; 19 D-7)

nonisolated struct RoomHomeKinds: Equatable, Sendable {
    var kinds: [(String, Double)]    // StorageKind raw value, decimal GB; only kinds with bytes > 0
    var mappedBytes: Int64
    var notMappedBytes: Int64
    var mappedAt: Date               // the oldest contributing scan: the caption dates the plan by it
    static func == (a: Self, b: Self) -> Bool {
        a.mappedBytes == b.mappedBytes && a.notMappedBytes == b.notMappedBytes && a.mappedAt == b.mappedAt &&
            a.kinds.map(\.0) == b.kinds.map(\.0) && a.kinds.map(\.1) == b.kinds.map(\.1)
    }
}

nonisolated enum RoomHomeMap {
    enum Refusal: Error, Equatable, Sendable { case noHomeMap, stoppedMap, otherVolume, unknownVolume, exceedsUsedSpace, overlappingRoots }

    /// `roots` are maps the Overview may sum: the account home and, in Direct, /Applications. They must not nest.
    /// Kinds are what those walks measured; everything else in capacity − free stays Not scanned yet (no dots).
    static func kinds(roots: [(path: String, map: RoomStoredTree)], capacityBytes: Int64, freeBytes: Int64,
                      capacityVolumeUUID: String?) -> Result<RoomHomeKinds, Refusal> {
        guard !roots.isEmpty else { return .failure(.noHomeMap) }
        guard let volume = capacityVolumeUUID else { return .failure(.unknownVolume) }
        for (i, a) in roots.enumerated() {
            for b in roots[(i + 1)...] where nests(a.path, b.path) || nests(b.path, a.path) {
                return .failure(.overlappingRoots)
            }
            if a.map.cancelled { return .failure(.stoppedMap) }
            guard let v = a.map.volumeUUID else { return .failure(.unknownVolume) }
            if v != volume { return .failure(.otherVolume) }
        }
        var sums: [String: Int64] = [:]
        for root in roots { for (k, v) in root.map.tree.kindBytes where v > 0 { sums[k, default: 0] += v } }
        let mapped = sums.values.reduce(0, +)
        let used = capacityBytes - freeBytes
        // APFS clones and stale maps can make allocated sums exceed what the volume uses. Then the walls
        // cannot fit the house; draw no kinds rather than shrink or rescale measured numbers.
        guard mapped <= used else { return .failure(.exceedsUsedSpace) }
        let ordered = StorageKind.allCases.compactMap { kind -> (String, Double)? in
            guard let v = sums[kind.rawValue], v > 0 else { return nil }
            return (kind.rawValue, Double(v) / 1e9)
        }
        return .success(RoomHomeKinds(kinds: ordered, mappedBytes: mapped, notMappedBytes: used - mapped,
                                      mappedAt: roots.map(\.map.scannedAt).min()!))
    }

    static func nests(_ parent: String, _ child: String) -> Bool {
        child == parent || child.hasPrefix(parent == "/" ? "/" : parent + "/")
    }
}
