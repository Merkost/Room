import Foundation
import RoomCore

nonisolated struct RoomSpacePlanScan: Equatable, Sendable {
    let caches: UUID
    let projects: Date?
    var volumeID: String?
    var device: UInt64?
    var protectedProjects: RoomProjectKeeps = []
}

extension RoomSpacePlanScan {
    /// The finished scans a choice may be made from. Nil while either is running or after a stopped check.
    @MainActor static func current(cache: RoomViewModel, developer: RoomDeveloperModel,
                                   folderTrash: RoomFolderTrashModel?, disk: RoomVolumeCapacity?) -> Self? {
        let folders = folderTrash != nil && RoomFolderTrashModel.isAvailable
        guard let caches = cache.spacePlanReportID, !folders || !developer.isScanning else { return nil }
        return Self(caches: caches, projects: folders ? developer.projectScan?.scannedAt : nil,
                    volumeID: disk?.volumeID, device: disk?.device,
                    protectedProjects: folders ? developer.keptDependencyProjects : [])
    }
}

/// What Pick for me chooses from completed scan results. It only names things to tick and never moves anything.
nonisolated struct RoomMakeRoomPlan: Equatable, Sendable {
    enum Tier: CaseIterable, Sendable {
        /// Last is what a scan saw come back within days of Room moving it: tried only when nothing else is enough.
        case rebuilds, downloadsAgain, oldInstallers, oldBuilds, growsBack
    }

    struct Candidate: Equatable, Sendable {
        enum Kind: Equatable, Sendable {
            case cache(RoomLossLabel), oldInstaller, oldBuild, other
        }
        enum Readiness: Equatable, Sendable { case ready, held, recent, openApp }

        let id: String
        let bytes: Int64
        let kind: Kind
        var readiness: Readiness = .ready
        var tickable = true
        var paths: [String] = []
        var scannedDevice: UInt64?
        var buildFolders: [DeveloperBuildFolder]?
        /// Days a later scan took to find it back after Room last moved it. Nil without that evidence.
        var returnsWithin: Int?

        static func project(id: String, folders: [DeveloperBuildFolder]) -> Self {
            let safe = !folders.isEmpty && folders.allSatisfy(RoomDeveloperBuildFolders.canSuggest)
            return Self(id: id, bytes: RoomDeveloperBuildFolders.sum(folders.map(\.bytes)), kind: .oldBuild,
                        readiness: safe ? .ready : .held, paths: folders.map { $0.url.standardizedFileURL.path },
                        scannedDevice: RoomCleanUpList.commonDevice(folders.lazy.map(\.scannedDevice)), buildFolders: folders)
        }

        var preservingDependencies: Self? {
            guard let tier, tier != .downloadsAgain else { return nil }
            if case .cache(let label) = kind, label.loss == .downloadsAgain { return nil }
            guard kind == .oldBuild else { return self }
            guard let builds = buildFolders?.filter({ $0.content.canRebuildOffline }), !builds.isEmpty else { return nil }
            return .project(id: id, folders: builds)
        }

        var tier: Tier? {
            guard readiness == .ready, tickable, bytes > 0 else { return nil }
            if case .cache(let label) = kind, label.proof != .guess, label.loss == .rebuilds || label.loss == .downloadsAgain,
               let days = returnsWithin, days <= RoomRegrowth.fastDays {
                return .growsBack
            }
            switch kind {
            case .cache(let label) where label.proof != .guess:
                switch label.loss {
                case .rebuilds: return .rebuilds
                case .downloadsAgain: return .downloadsAgain
                case .goneForGood, .unknown: return nil
                }
            case .oldInstaller: return .oldInstallers
            case .oldBuild: return .oldBuilds
            case .cache, .other: return nil
            }
        }
    }

    struct Group: Equatable, Sendable {
        let tier: Tier
        let items: [Candidate]
        let bytes: Int64

        init(tier: Tier, items: [Candidate]) {
            self.tier = tier
            self.items = items
            bytes = RoomDeveloperBuildFolders.sum(items.map(\.bytes))
        }
    }

    let groups: [Group]
    let target: Int64
    let total: Int64
    let freeNow: Int64?
    let freeAfter: Int64?

    var pickedIDs: Set<String> { Set(groups.flatMap(\.items).map(\.id)) }
    /// Stops at the same physical limit as `freeAfter`.
    var shortfall: Int64 { max(0, target - max(0, (freeAfter ?? 0) - (freeNow ?? 0))) }

    static func plan(from items: [Candidate], target: Int64, disk: RoomVolumeCapacity? = nil,
                     keepDependencies: Bool = false) -> Self {
        Prepared(items, disk: disk).plan(target: target, disk: disk, keepDependencies: keepDependencies)
    }

    /// What to tick on top of what is ticked already. `taken` are the paths of those ticks.
    static func additions(from items: [Candidate], missing: Int64, disk: RoomVolumeCapacity,
                          keepDependencies: Bool, taken: [String]) -> Set<String> {
        Prepared(items, disk: disk, taken: taken).plan(target: missing, disk: disk, keepDependencies: keepDependencies).pickedIDs
    }

    /// Everything that may be picked on this disk, sorted, with nothing inside anything else.
    struct Prepared: Sendable {
        private let standard: [Tier: Group]
        private let offline: [Tier: Group]
        let hasDependencies: Bool

        /// Nothing that contains a `taken` path, or lies inside one, is picked.
        init(_ items: [Candidate], disk: RoomVolumeCapacity?, taken: [String] = []) {
            let here = items.filter { item in
                item.tier != nil && (disk?.includes(device: item.scannedDevice) ?? true)
            }
            hasDependencies = here.contains { item in
                item.tier == .downloadsAgain || item.preservingDependencies == nil || (item.kind == .oldBuild &&
                    (item.buildFolders?.contains { !$0.content.canRebuildOffline } ?? true))
            }
            // A folder written with a trailing slash still holds what's inside it.
            let taken = taken.map { RoomProtectionPath($0.count > 1 && $0.hasSuffix("/") ? String($0.dropLast()) : $0).comparisonKey }
            standard = Self.grouped(here, taken: taken)
            // Dropping a dependency can also make an overlapping path eligible.
            offline = hasDependencies ? Self.grouped(here.compactMap(\.preservingDependencies), taken: taken) : standard
        }

        private static func grouped(_ candidates: [Candidate], taken: [String]) -> [Tier: Group] {
            let tiers = Dictionary(grouping: candidates, by: \.tier)
            var paths = Set(taken)
            var parents = Set(taken.flatMap(RoomMakeRoomPlan.ancestors))
            var seen: Set<String> = []
            var groups: [Tier: Group] = [:]
            for tier in Tier.allCases {
                let ordered = (tiers[tier] ?? []).sorted {
                    $0.bytes == $1.bytes ? $0.id < $1.id : $0.bytes > $1.bytes
                }
                var items: [Candidate] = []
                for item in ordered {
                    if Task.isCancelled { return [:] }
                    guard seen.insert(item.id).inserted else { continue }
                    let keys = item.paths.map { RoomProtectionPath($0).comparisonKey }
                    let ancestors = keys.flatMap(RoomMakeRoomPlan.ancestors)
                    guard paths.isDisjoint(with: ancestors), parents.isDisjoint(with: keys),
                          paths.isDisjoint(with: keys) else { continue }
                    if keys.count > 1 {
                        let unique = Set(keys)
                        guard unique.count == keys.count, unique.isDisjoint(with: ancestors) else { continue }
                    }
                    paths.formUnion(keys)
                    parents.formUnion(ancestors)
                    items.append(item)
                }
                groups[tier] = Group(tier: tier, items: items)
            }
            return groups
        }

        fileprivate func plan(target: Int64, disk: RoomVolumeCapacity?, keepDependencies: Bool) -> RoomMakeRoomPlan {
            RoomMakeRoomPlan.pick(from: keepDependencies ? offline : standard, target: max(0, target), disk: disk)
        }
    }

    private static func pick(from available: [Tier: Group], target: Int64, disk: RoomVolumeCapacity?) -> Self {
        var selected: [Tier: [Candidate]] = [:]
        var remaining = target
        var surplus: Int64 = 0
        for tier in Tier.allCases where remaining > 0 {
            guard let group = available[tier] else { continue }
            if group.bytes < remaining {
                selected[tier] = group.items
                remaining -= group.bytes
                continue
            }
            for item in group.items {
                selected[tier, default: []].append(item)
                surplus = max(0, item.bytes - remaining)
                remaining = max(0, remaining - item.bytes)
                if remaining == 0 { break }
            }
        }
        // First remove any redundant items, starting with the most expensive tier. Keep the same
        // cost and item count when improving the fit. Track only the surplus to avoid target + size overflow.
        for tier in Tier.allCases.reversed() where surplus > 0 {
            guard let picked = selected[tier] else { continue }
            selected[tier] = picked.reversed().filter {
                guard $0.bytes <= surplus else { return true }
                surplus -= $0.bytes
                return false
            }.reversed()
        }
        for tier in Tier.allCases.reversed() where surplus > 0 {
            guard let choices = available[tier]?.items, let picks = selected[tier], !picks.isEmpty,
                  picks.count < choices.count else { continue }
            selected[tier] = closest(picks, in: choices, surplus: &surplus)
        }
        let groups = Tier.allCases.map { tier in
            let picks = selected[tier] ?? []
            if let group = available[tier], group.items.count == picks.count { return group }
            return Group(tier: tier, items: picks)
        }
        let total = RoomDeveloperBuildFolders.sum(groups.map(\.bytes))
        let device = RoomCleanUpList.commonDevice(groups.flatMap(\.items).lazy.map(\.scannedDevice))
        let freeAfter = total == 0 ? disk?.freeBytes : disk?.projectedFree(gaining: total, from: device)
        return Self(groups: groups, target: target, total: total, freeNow: disk?.freeBytes, freeAfter: freeAfter)
    }

    /// Both lists are in descending order, with ID breaking ties. This runs on the main thread,
    /// so there is a fixed bound on the combinatorial search. Large sets use a linear best swap.
    private static func closest(_ picks: [Candidate], in choices: [Candidate], surplus: inout Int64) -> [Candidate] {
        let current = picks.reduce(Int128.zero) { $0 + Int128($1.bytes) }
        let minimum = current - Int128(surplus)
        var best = current
        var result = picks
        if choices.count <= 16 {
            var trial: [Candidate] = []
            func search(from start: Int, sum: Int128) {
                guard sum < best, best > minimum else { return }
                let left = picks.count - trial.count
                if left == 0 {
                    if sum >= minimum { best = sum; result = trial }
                    return
                }
                guard choices.count - start >= left else { return }
                for i in start...(choices.count - left) {
                    trial.append(choices[i])
                    search(from: i + 1, sum: sum + Int128(choices[i].bytes))
                    trial.removeLast()
                    if best == minimum { return }
                }
            }
            search(from: 0, sum: 0)
        } else {
            // The greedy pass takes a prefix. Trimming smallest first only removes a suffix.
            var index = picks.count
            var swap: (Int, Candidate)?
            for (i, item) in picks.enumerated() {
                let floor = item.bytes - surplus
                while index < choices.count && choices[index].bytes >= floor { index += 1 }
                guard index > picks.count else { continue }
                let choice = choices[index - 1]
                let total = current - Int128(item.bytes) + Int128(choice.bytes)
                if total < best { best = total; swap = (i, choice) }
            }
            if let (i, choice) = swap {
                result[i] = choice
                result.sort { $0.bytes == $1.bytes ? $0.id < $1.id : $0.bytes > $1.bytes }
            }
        }
        surplus = Int64(best - minimum)
        return result
    }

    private static func ancestors(_ path: String) -> [String] {
        path.indices.dropFirst().compactMap { path[$0] == "/" ? String(path[..<$0]) : nil }
    }
}
