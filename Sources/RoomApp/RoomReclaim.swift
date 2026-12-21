import Darwin
import RoomCore
import SwiftUI

#if DEBUG
extension EnvironmentValues {
    @Entry var roomReviewFixtureMeasurement: RoomReviewReclaim?
}
#endif

nonisolated struct RoomReclaimTarget: Sendable {
    struct Identity: Hashable, Sendable {
        let device: UInt64
        let inode: UInt64

        init(device: UInt64, inode: UInt64) {
            self.device = device
            self.inode = inode
        }

        init(_ status: stat) {
            self.init(device: UInt64(UInt32(bitPattern: status.st_dev)), inode: status.st_ino)
        }
    }

    let url: URL
    let expected: Identity?
    let scanned: FileIdentity?
    let fingerprint: String?
    var expectedStamp: FolderTrashStamp?
    let bytes: Int64

    init(url: URL, expected: Identity? = nil, scanned: FileIdentity? = nil, fingerprint: String? = nil,
         expectedStamp: FolderTrashStamp? = nil, bytes: Int64 = 0) {
        self.url = url
        self.expected = scanned.map { .init(device: $0.device, inode: $0.inode) } ?? expected
        self.scanned = scanned
        self.fingerprint = fingerprint
        self.expectedStamp = expectedStamp
        self.bytes = bytes
    }
}

/// Index the approved folders once so a target can find its nearest enclosing scope.
nonisolated struct RoomReclaimScopes {
    private let roots: [String: URL]

    init(_ urls: [URL]) {
        roots = Dictionary(urls.filter(\.isFileURL).map { (RoomFileAccess.lexicalPath($0), $0) },
                           uniquingKeysWith: { first, _ in first })
    }

    func scope(for url: URL) -> URL? {
        guard !roots.isEmpty, url.isFileURL else { return nil }
        var path = RoomFileAccess.lexicalPath(url)
        while path != "/" {
            if let root = roots[path] { return root }
            path = (path as NSString).deletingLastPathComponent
        }
        return roots[path]
    }
}

/// Caches one read, including an unavailable count. Each review gets a fresh reader.
actor RoomLocalSnapshots {
    static let session = RoomLocalSnapshots()
    private let read: @Sendable () -> Int?
    private var count: Int??

    init(read: @escaping @Sendable () -> Int? = { RoomSpaceReader.snapshots() }) {
        self.read = read
    }

    func value() -> Int? {
        if let count { return count }
        let value = read()
        count = .some(value)
        return value
    }
}

/// A session's measurements, shared by the rooms and reviews. The actor serializes filesystem work.
actor RoomReclaimCache {
    static let shared = RoomReclaimCache()
    static let hoverDelay: Duration = .milliseconds(180)
    private static let walkLimit = 20_000

    private struct Version: Equatable {
        let identity: RoomReclaimTarget.Identity
        let seconds: Int
        let nanoseconds: Int

        init(_ info: stat) {
            identity = .init(info)
            seconds = info.st_ctimespec.tv_sec
            nanoseconds = info.st_ctimespec.tv_nsec
        }
    }

    private struct Reading {
        let device: UInt64
        let estimate: ReclaimEstimate?
    }

    private var estimates: [RoomReclaimTarget.Identity: (Version, ReclaimEstimate)] = [:]
    private var failures: [URL: ContinuousClock.Instant] = [:]

    /// Cloning can change the source's private allocation without changing its timestamps.
    func clear() {
        estimates.removeAll()
        failures.removeAll()
    }

    private let failureLifetime: Duration
    private let diskDevice: @Sendable () -> UInt64?
    private let measure: @Sendable (URL, stat) -> ReclaimEstimate?

    init(failureLifetime: Duration = .seconds(3),
         diskDevice: @escaping @Sendable () -> UInt64? = RoomVolumeCapacity.homeDevice,
         measure: @escaping @Sendable (URL, stat) -> ReclaimEstimate? = {
             Reclaim.estimate($0, limit: RoomReclaimCache.walkLimit, matching: $1)
         }) {
        self.failureLifetime = failureLifetime
        self.diskDevice = diskDevice
        self.measure = measure
    }

    func estimate(_ target: RoomReclaimTarget, scope: URL? = nil, debounce: Duration = .zero) async -> ReclaimEstimate? {
        if debounce > .zero { try? await Task.sleep(for: debounce) }
        guard !Task.isCancelled else { return nil }
        let held = scope?.startAccessingSecurityScopedResource() == true
        defer { if held { scope?.stopAccessingSecurityScopedResource() } }
        #if ROOM_APP_STORE
        guard held else { return nil }
        #endif
        return reading(target, refresh: false)?.estimate
    }

    /// Measuring is only ever a look, so it never makes macOS fetch a cloud file or folder.
    private func reading(_ target: RoomReclaimTarget, refresh: Bool) -> Reading? {
        (try? withoutDatalessMaterialization { localReading(target, refresh: refresh) }) ?? nil
    }

    private func localReading(_ target: RoomReclaimTarget, refresh: Bool) -> Reading? {
        guard !Task.isCancelled else { return nil }
        if !refresh, let retry = failures[target.url], retry > .now { return nil }
        func rememberFailure() {
            guard !refresh, !Task.isCancelled else { return }
            let now = ContinuousClock.now
            failures = failures.filter { $0.value > now }
            failures[target.url] = now + failureLifetime
        }

        guard let status = Reclaim.rootStatus(target.url) else {
            rememberFailure()
            return nil
        }
        let version = Version(status)
        guard target.expected == nil || target.expected == version.identity,
              target.scanned == nil || target.scanned == FileIdentity(status) else { return nil }
        let device = version.identity.device
        if !refresh, let (cachedVersion, cached) = estimates[version.identity], cachedVersion == version {
            return Reading(device: device, estimate: cached)
        }
        let estimate = measure(target.url, status)
        guard !Task.isCancelled, Reclaim.rootStatus(target.url).map(Version.init) == version else { return nil }
        if let expectedStamp = target.expectedStamp, FolderTrashEngine.stamp(of: target.url) != expectedStamp { return nil }
        if let estimate, estimate.complete, let identity = target.scanned, let fingerprint = target.fingerprint,
           !CacheEngine.matchesScan(of: target.url, identity: identity, fingerprint: fingerprint, limit: Self.walkLimit) {
            return nil
        }
        if let estimate, estimate.complete {
            estimates[version.identity] = (version, estimate)
            failures[target.url] = nil
        } else {
            estimates[version.identity] = nil
            rememberFailure()
        }
        return Reading(device: device, estimate: estimate)
    }

    func review(cacheRows: [RoomCleanupReview.Row], candidatesByID: [UUID: RoomCleanupCandidate],
                scopes: [URL], snapshots: Int?) -> RoomReviewReclaim {
        var rows: [RoomReviewReclaim.Row] = []
        for row in cacheRows {
            var targets: [RoomReclaimTarget] = []
            for id in row.entryIDs {
                guard !Task.isCancelled, let candidate = candidatesByID[id] else { return .empty }
                targets.append(candidate.reclaimTarget)
            }
            rows.append(.init(id: .cache(row.id), targets: targets))
        }
        return review(rows, scopes: scopes, snapshots: snapshots)
    }

    func review(folders: [FolderTrashRequest], caches: [RoomReviewedCaches.Row],
                scopes: [URL], snapshots: Int?, omitting excluded: Set<RoomReviewReclaim.RowID> = []) -> RoomReviewReclaim {
        let folders = folders.enumerated().compactMap { index, request -> RoomReviewReclaim.Row? in
            guard !excluded.contains(.folder(index)) else { return nil }
            let target = RoomReclaimTarget(url: request.url, expected: .init(device: request.device, inode: request.inode),
                                           expectedStamp: request.expectedStamp, bytes: request.bytes)
            return RoomReviewReclaim.Row(id: .folder(index), targets: [target])
        }
        let checked = caches.filter { !excluded.contains(.cache($0.id)) }
        guard checked.allSatisfy(\.isCurrent) else { return .empty }
        let rows = checked.map { RoomReviewReclaim.Row(id: .cache($0.id), targets: $0.candidates.map(\.reclaimTarget)) }
        return review(folders + rows, scopes: scopes, snapshots: snapshots)
    }

    func review(_ rows: [RoomReviewReclaim.Row], scopes: [URL] = [], snapshots: Int?) -> RoomReviewReclaim {
        var targets: [String: RoomReclaimTarget] = [:]
        var rowPaths: [RoomReviewReclaim.RowID: Set<String>] = [:]
        for row in rows {
            guard !row.targets.isEmpty else { return .empty }
            for target in row.targets {
                guard !Task.isCancelled, target.expected != nil else { return .empty }
                let path = target.url.path
                if let other = targets[path] {
                    guard other.expected == target.expected,
                          other.scanned == nil || target.scanned == nil || other.scanned == target.scanned,
                          other.fingerprint == nil || target.fingerprint == nil || other.fingerprint == target.fingerprint,
                          other.expectedStamp == nil || target.expectedStamp == nil || other.expectedStamp == target.expectedStamp
                    else { return .empty }
                    var preferred = other.scanned == nil ? target : other
                    preferred.expectedStamp = other.expectedStamp ?? target.expectedStamp
                    targets[path] = preferred
                } else {
                    targets[path] = target
                }
                rowPaths[row.id, default: []].insert(path)
            }
        }
        guard !targets.isEmpty, !Task.isCancelled, let device = diskDevice(),
              targets.values.allSatisfy({ $0.expected?.device == device }) else { return .empty }

        let scopeIndex = RoomReclaimScopes(scopes)
        var activeScopes: [URL: Bool] = [:]
        defer { for (url, active) in activeScopes where active { url.stopAccessingSecurityScopedResource() } }
        var estimates: [String: ReclaimEstimate] = [:]
        for (path, target) in targets {
            guard !Task.isCancelled else { return .empty }
            let scope = scopeIndex.scope(for: target.url)
            if let scope, activeScopes[scope] == nil { activeScopes[scope] = scope.startAccessingSecurityScopedResource() }
            #if ROOM_APP_STORE
            guard let scope, activeScopes[scope] == true else { return .empty }
            #endif
            // Cloning or a new snapshot can change private size independently of a file's timestamps.
            guard let result = reading(target, refresh: true), result.device == device else { return .empty }
            estimates[path] = result.estimate
        }
        let roots = RoomReviewReclaim.distinctRoots(Set(targets.keys))
        let scanned = roots.reduce(0) { $0 + (targets[$1]?.bytes ?? 0) }
        let totals = roots.map { estimates[$0] }
        let notes = rowPaths.compactMapValues { paths in
            RoomReclaimWords.note(RoomReclaimWords.total(paths.map { estimates[$0] }), snapshots: snapshots, hidden: false)
        }
        return RoomReviewReclaim(totals, snapshots: snapshots, scannedBytes: scanned,
                                 onDisk: true, rowNotes: notes, measured: Array(estimates.values))
    }
}

nonisolated struct RoomReviewReclaim: Equatable {
    enum RowID: Hashable, Sendable {
        case folder(Int)
        case cache(String)
    }

    struct Row: Sendable {
        let id: RowID
        let targets: [RoomReclaimTarget]
    }

    static let empty = RoomReviewReclaim([], snapshots: nil, scannedBytes: 0)
    let bytes: Int64?
    /// A scan-size upper bound alone cannot say whether a plan will meet its target.
    let measuredGain: Int64?
    let onDisk: Bool
    let summary: String?
    let rowNotes: [RowID: String]

    init(_ estimates: [ReclaimEstimate?], snapshots: Int?, scannedBytes: Int64, onDisk: Bool = false,
         rowNotes: [RowID: String] = [:], measured: [ReclaimEstimate]? = nil) {
        self.onDisk = onDisk
        self.rowNotes = rowNotes
        let total = RoomReclaimWords.total(estimates)
        self.measuredGain = snapshots == 0 ? total?.comesBackNow : nil
        self.bytes = total.map { snapshots == 0 ? $0.comesBackNow : scannedBytes }
        self.summary = RoomReclaimWords.summary(measured ?? estimates.compactMap { $0 }, snapshots: snapshots, total: total)
    }

    func afterTrash(freeBytes: Int64, capacityBytes: Int64 = .max, forPlan: Bool = false) -> String? {
        bytes.map { Self.afterTrash(freeBytes: freeBytes, gaining: $0, capacityBytes: capacityBytes, forPlan: forPlan) }
    }

    static func freeFigure(_ bytes: Int64) -> String {
        RoomFormat.gb(bytes, hero: false, rounding: .down)
    }

    static func afterTrash(freeBytes: Int64, gaining: Int64, capacityBytes: Int64, forPlan: Bool = false) -> String {
        let gain = min(gaining, max(0, capacityBytes - freeBytes))
        guard gain > 0 else { return "No extra space right away" }
        let figure = forPlan ? RoomFormat.planFree : freeFigure
        let amount = figure(freeBytes + gain)
        guard amount != figure(freeBytes) else { return "Little extra space right away" }
        return "Up to \(amount) once you empty Trash"
    }

    /// A review can name both a folder and something inside it.
    static func distinctRoots(_ paths: Set<String>) -> Set<String> {
        paths.filter { path in
            var parent = (path as NSString).deletingLastPathComponent
            while !parent.isEmpty, parent != path {
                if paths.contains(parent) { return false }
                if parent == "/" { break }
                parent = (parent as NSString).deletingLastPathComponent
            }
            return true
        }
    }
}

nonisolated enum RoomReclaimWords {
    static func total(_ estimates: [ReclaimEstimate?]) -> ReclaimEstimate? {
        let known = estimates.compactMap { $0 }
        guard !known.isEmpty, known.count == estimates.count, known.allSatisfy(\.complete) else { return nil }
        return .init(allocated: known.reduce(0) { $0 + $1.allocated },
                     comesBackNow: known.reduce(0) { $0 + $1.comesBackNow }, complete: true)
    }

    static func note(_ estimate: ReclaimEstimate?, snapshots: Int?, hidden: Bool) -> String? {
        guard !hidden, snapshots == 0, let estimate, estimate.complete, estimate.holdsBack else { return nil }
        return estimate.comesBackNow > 0
            ? "About \(RoomFormat.gb(estimate.comesBackNow, hero: true)) may come back right away"
            : "Little or nothing may come back right away"
    }

    static func summary(_ estimates: [ReclaimEstimate], snapshots: Int?, total: ReclaimEstimate? = nil) -> String? {
        let complete = estimates.filter(\.complete)
        if snapshots == 0 {
            guard complete.contains(where: { $0.comesBackNow < $0.allocated }) else { return nil }
            return "Copies that share space can give back more if they all move."
        }
        guard complete.contains(where: \.holdsBack) || total?.holdsBack == true else { return nil }
        return "Local snapshots may keep some of this until they expire, usually within a day."
    }
}

struct RoomReclaimNote: View {
    let url: URL?
    @Environment(\.roomHide) private var hide
    @State private var measured: (URL, String)?

    var body: some View {
        let requested = hide.masksNow ? nil : url
        Group {
            if let (source, note) = measured, source == requested {
                RoomReclaimCaption(note)
            }
        }
        .task(id: requested, priority: .utility) {
            measured = nil
            guard let requested else { return }
            let target = RoomReclaimTarget(url: requested)
            let scope = RoomFileAccess.shared.scope(for: requested)
            let estimate = await RoomReclaimCache.shared.estimate(target, scope: scope, debounce: RoomReclaimCache.hoverDelay)
            guard !Task.isCancelled, let estimate, estimate.complete, estimate.holdsBack else { return }
            let snapshots = await RoomLocalSnapshots.session.value()
            guard !Task.isCancelled else { return }
            let notes = [
                RoomReclaimWords.note(estimate, snapshots: snapshots, hidden: false),
                RoomReclaimWords.summary([estimate], snapshots: snapshots)
            ].compactMap { $0 }
            measured = notes.isEmpty ? nil : (requested, notes.joined(separator: ". "))
        }
    }
}

struct RoomReclaimCaption: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(RoomTokens.Typography.caption)
            .foregroundStyle(RoomTokens.Ink.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}
