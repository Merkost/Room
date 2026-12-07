import Darwin
import RoomCore
import SwiftUI

nonisolated struct RoomReclaimTarget: Equatable, Sendable {
    struct Identity: Hashable, Sendable {
        let device: UInt64
        let inode: UInt64
    }

    let url: URL
    let scope: URL?
    let expected: Identity?
    let sortHome: URL?

    @MainActor init?(url: URL?, expected: Identity? = nil, sortHome: URL? = nil) {
        guard let url, url.isFileURL else { return nil }
        let scope = RoomFileAccess.shared.scope(for: url)
        #if ROOM_APP_STORE
        guard scope != nil else { return nil }
        #endif
        self.url = url
        self.scope = scope
        self.expected = expected
        self.sortHome = sortHome
    }
}

/// A session's measurements, shared by the rooms and reviews. The actor serializes filesystem work.
actor RoomReclaimCache {
    static let shared = RoomReclaimCache()

    private struct Version: Equatable {
        let identity: RoomReclaimTarget.Identity
        let seconds: Int
        let nanoseconds: Int

        init?(_ url: URL) {
            var info = stat()
            guard lstat(url.path, &info) == 0, [S_IFREG, S_IFDIR].contains(info.st_mode & S_IFMT) else { return nil }
            identity = .init(device: UInt64(info.st_dev), inode: UInt64(info.st_ino))
            seconds = info.st_ctimespec.tv_sec
            nanoseconds = info.st_ctimespec.tv_nsec
        }
    }

    private var estimates: [RoomReclaimTarget.Identity: (Version, ReclaimEstimate)] = [:]

    func estimate(_ target: RoomReclaimTarget, refresh: Bool = false) -> ReclaimEstimate? {
        guard !Task.isCancelled else { return nil }
        let hasScope = target.scope?.startAccessingSecurityScopedResource() == true
        defer { if hasScope { target.scope?.stopAccessingSecurityScopedResource() } }
        #if ROOM_APP_STORE
        guard hasScope else { return nil }
        #endif
        if let home = target.sortHome {
            return try? withoutDatalessMaterialization {
                guard localSortMetadata(target.url, under: home) != nil else { return nil }
                return estimateLocal(target, refresh: refresh)
            }
        }
        return estimateLocal(target, refresh: refresh)
    }

    private func estimateLocal(_ target: RoomReclaimTarget, refresh: Bool) -> ReclaimEstimate? {
        guard let version = Version(target.url),
              target.expected == nil || target.expected == version.identity else { return nil }
        if !refresh, let (cachedVersion, cached) = estimates[version.identity], cachedVersion == version {
            return cached
        }
        guard let estimate = Reclaim.estimate(target.url, limit: 20_000),
              !Task.isCancelled, Version(target.url) == version else { return nil }
        estimates[version.identity] = (version, estimate)
        return estimate
    }
}

nonisolated struct RoomReviewReclaim {
    let bytes: Int64?
    private let upTo: Bool

    init(_ estimates: [ReclaimEstimate?]) {
        let known = estimates.compactMap { $0 }
        bytes = !known.isEmpty && known.count == estimates.count && known.allSatisfy(\.complete)
            ? known.reduce(0) { $0 + $1.comesBackNow } : nil
        upTo = known.contains { $0.comesBackNow < $0.allocated }
    }

    func afterTrash(freeBytes: Int64, capacityBytes: Int64 = .max) -> String? {
        guard let bytes else { return nil }
        let free = freeBytes + min(bytes, capacityBytes - freeBytes)
        let amount = RoomFormat.gb(free, hero: false, rounding: .down)
        return upTo ? "Up to \(amount) once you empty Trash" : "\(amount) once you empty Trash"
    }

    /// A review can name both a folder and something inside it.
    static func distinctRoots(_ paths: [String]) -> Set<String> {
        let all = Set(paths)
        return all.filter { path in
            var parent = (path as NSString).deletingLastPathComponent
            while !parent.isEmpty, parent != path {
                if all.contains(parent) { return false }
                if parent == "/" { break }
                parent = (parent as NSString).deletingLastPathComponent
            }
            return true
        }
    }
}

nonisolated enum RoomReclaimWords {
    static func note(_ estimate: ReclaimEstimate?, hidden: Bool) -> String? {
        guard !hidden, let estimate, estimate.complete, estimate.holdsBack else { return nil }
        let lead = estimate.comesBackNow > 0
            ? "Only about \(RoomFormat.gb(estimate.comesBackNow, hero: true)) may come back right away."
            : "Little or no space may come back right away."
        return lead + " The rest may be shared with another item or kept by a snapshot."
    }
}

struct RoomReclaimNote: View {
    let url: URL?
    @Environment(\.roomHide) private var hide
    @State private var measured: (RoomReclaimTarget, ReclaimEstimate)?

    var body: some View {
        let target = hide.masksNow ? nil : RoomReclaimTarget(url: url)
        Group {
            if let (source, estimate) = measured, source == target,
               let note = RoomReclaimWords.note(estimate, hidden: hide.masksNow) {
                Text(note)
                    .font(RoomTokens.Typography.caption)
                    .foregroundStyle(RoomTokens.Ink.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .task(id: target, priority: .utility) {
            guard let target else { measured = nil; return }
            let estimate = await RoomReclaimCache.shared.estimate(target)
            guard !Task.isCancelled else { return }
            measured = estimate.map { (target, $0) }
        }
    }
}
