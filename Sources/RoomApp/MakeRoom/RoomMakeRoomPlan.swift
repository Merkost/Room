import Foundation
import RoomCore

nonisolated struct RoomSpacePlanScan: Equatable, Sendable {
    let caches: UUID
    let projects: Date?
    var volumeID: String?
    var device: UInt64?
    var protectedProjects: RoomProjectKeeps = []

    func isOnCurrentDisk() async -> Bool {
        // Reviews created outside Make Room have no disk binding.
        if volumeID == nil && device == nil { return true }
        guard let volumeID, let device else { return false }
        return await RoomVolumeCapacity.homeDevice(for: volumeID) == device
    }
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

/// A proposal made from completed scan results. It can change ticks and open a review, never move anything.
nonisolated struct RoomMakeRoomPlan: Equatable, Sendable {
    static let preferenceKey = "RoomLastSpacePlanBytes"
    private static let startingAmount = 20 * RoomGoalRulerBridge.bytesPerGB

    enum Tier: CaseIterable, Sendable {
        /// Last is what a scan saw come back within days of Room moving it: tried only when nothing else is enough.
        case rebuilds, downloadsAgain, oldInstallers, oldBuilds, growsBack

        var title: String {
            switch self {
            case .rebuilds: RoomLoss.rebuilds.title
            case .downloadsAgain: RoomLoss.downloadsAgain.title
            case .oldInstallers: "Old installers"
            case .oldBuilds: "Old build folders"
            case .growsBack: "Comes back fast"
            }
        }

        var meaning: String {
            switch self {
            case .rebuilds: "Apps and tools make these again."
            case .downloadsAgain: "Apps and tools fetch these again."
            case .oldInstallers: "Installers with a recorded download source."
            case .oldBuilds: "Your tools rebuild these when needed."
            case .growsBack: "A scan found these back within days of the last cleanup."
            }
        }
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

    struct Group: Equatable, Identifiable, Sendable {
        let tier: Tier
        let items: [Candidate]
        var id: Tier { tier }
        let bytes: Int64

        init(tier: Tier, items: [Candidate]) {
            self.tier = tier
            self.items = items
            bytes = RoomDeveloperBuildFolders.sum(items.map(\.bytes))
        }
    }

    let groups: [Group]
    let mode: RoomSpacePlanMode
    let requestedBytes: Int64
    let target: Int64
    let total: Int64
    let freeAfter: Int64?
    let managedIDs: Set<String>
    let scan: RoomSpacePlanScan?
    let keepDependencies: Bool
    private let disk: RoomVolumeCapacity?
    private let available: Int64

    var pickedIDs: Set<String> { Set(groups.flatMap(\.items).map(\.id)) }
    var freeNow: Int64? { disk?.freeBytes }
    var reviewGoal: RoomSpacePlanGoal? {
        RoomSpacePlanGoal(disk: disk, mode: mode, requestedBytes: requestedBytes, keepDependencies: keepDependencies)
    }
    var exceedsCapacity: Bool {
        guard let disk else { return false }
        return mode == .freeSpace ? requestedBytes > disk.capacityBytes : requestedBytes > disk.capacityBytes - disk.freeBytes
    }
    var alreadyEnough: Bool { mode == .freeSpace && freeNow != nil && target == 0 }
    /// Both the forecast and the ruler must stop at the same physical limit.
    private var projectedGain: Int64 { max(0, (freeAfter ?? 0) - (freeNow ?? 0)) }
    var shortfall: Int64 { max(0, target - projectedGain) }

    func replacingTicks(_ ticks: Set<String>) -> Set<String> {
        ticks.subtracting(managedIDs).union(pickedIDs)
    }

    static func plan(from items: [Candidate], target requested: Int64, disk: RoomVolumeCapacity? = nil,
                     scan: RoomSpacePlanScan? = nil, keepDependencies: Bool = false,
                     mode: RoomSpacePlanMode = .additional) -> Self {
        Prepared(items, disk: disk).makePlan(target: requested, disk: disk, scan: scan,
                                              keepDependencies: keepDependencies, mode: mode)
    }

    /// What to tick on top of what is ticked already. `taken` are the paths of those ticks.
    static func additions(from items: [Candidate], missing: Int64, disk: RoomVolumeCapacity,
                          keepDependencies: Bool, taken: [String]) -> Set<String> {
        Prepared(items, disk: disk, taken: taken).makePlan(target: missing, disk: disk, scan: nil,
                                                           keepDependencies: keepDependencies, mode: .additional).pickedIDs
    }

    @concurrent static func prepare(from items: [Candidate], disk: RoomVolumeCapacity?) async -> Prepared {
        Prepared(items, disk: disk)
    }

    /// Sorting and comparing every path belongs to the scan, not to each drag of the ruler.
    /// Only a fresh reading of free space on the same disk may change without a new preparation.
    struct Prepared: Sendable {
        private let source: RoomVolumeCapacity?
        private let managed: Set<String>
        private let standard: [Tier: Group]
        private let offline: [Tier: Group]
        let hasDependencies: Bool

        /// Nothing that contains a `taken` path, or lies inside one, is picked.
        init(_ items: [Candidate], disk: RoomVolumeCapacity?, taken: [String] = []) {
            source = disk
            let here = items.filter { item in
                item.tier != nil && (disk?.includes(device: item.scannedDevice) ?? true)
            }
            managed = Set(here.map(\.id))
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

        func plan(target: Int64, disk: RoomVolumeCapacity?, scan: RoomSpacePlanScan?,
                  keepDependencies: Bool, mode: RoomSpacePlanMode) -> RoomMakeRoomPlan? {
            guard let disk, let source, let device = source.device, device == disk.device,
                  let volume = source.volumeID, !volume.isEmpty, volume == disk.volumeID,
                  scan?.device == nil || scan?.device == device,
                  scan?.volumeID == nil || scan?.volumeID == volume else { return nil }
            return makePlan(target: target, disk: disk, scan: scan, keepDependencies: keepDependencies, mode: mode)
        }

        fileprivate func makePlan(target: Int64, disk: RoomVolumeCapacity?, scan: RoomSpacePlanScan?,
                                  keepDependencies: Bool, mode: RoomSpacePlanMode) -> RoomMakeRoomPlan {
            RoomMakeRoomPlan.pick(from: keepDependencies ? offline : standard, managed: managed, requested: target,
                                  disk: disk, scan: scan, keepDependencies: keepDependencies, mode: mode)
        }
    }

    private static func pick(from available: [Tier: Group], managed: Set<String>, requested: Int64,
                             disk: RoomVolumeCapacity?, scan: RoomSpacePlanScan?, keepDependencies: Bool,
                             mode: RoomSpacePlanMode) -> Self {
        let requestedBytes = max(0, requested)
        let target = mode.needed(requestedBytes, free: disk?.freeBytes)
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
        return Self(groups: groups, mode: mode, requestedBytes: requestedBytes, target: target, total: total, freeAfter: freeAfter,
                    managedIDs: managed, scan: scan,
                    keepDependencies: keepDependencies, disk: disk,
                    available: RoomDeveloperBuildFolders.sum(available.values.map(\.bytes)))
    }

    /// A new reading of free space is expected. A different volume, device or list requires another review.
    func revalidated(from candidates: [Candidate], disk current: RoomVolumeCapacity?) -> Self? {
        revalidated(against: Prepared(candidates, disk: disk), disk: current)
    }

    func revalidated(against choices: Prepared, disk current: RoomVolumeCapacity?) -> Self? {
        guard reviewGoal?.matches(current) == true,
              let checked = choices.plan(target: requestedBytes, disk: current, scan: scan,
                                         keepDependencies: keepDependencies, mode: mode),
              checked.groups == groups else { return nil }
        return checked
    }

    /// Both lists are in descending order, with ID breaking ties. The ruler is live while dragging,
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

    static func initialTarget(remembered: Int64, goal: Int64?, freeNow: Int64?) -> Int64 {
        if remembered >= 0 { return min(remembered, RoomGoalRulerBridge.maximumAmountBytes) }
        if let goal, let freeNow, goal > max(0, freeNow) { return goal - max(0, freeNow) }
        return startingAmount
    }

    struct DotBar: Equatable, Sendable {
        let unit: Int64
        let count: Int
        let filledTiers: [Tier]
        /// The goal can fall between dots.
        let goal: Double
    }

    func dotBar(hidden: Bool) -> DotBar? {
        guard !hidden else { return nil }
        // Use the scan's scale as the ruler moves; extend it if the desired amount goes beyond what it found.
        let scale = max(Self.startingAmount, available, target)
        let unit = max(scale / 40 + (scale % 40 == 0 ? 0 : 1),
                       Int64(RoomKindStrip.dotUnit(totalGB: RoomGoalRulerBridge.gb(scale), targetDots: 40)
                             * Double(RoomGoalRulerBridge.bytesPerGB)))
        let count = Int(scale / unit) + (scale % unit == 0 ? 0 : 1)
        var bytes: Int64 = 0
        var filledTiers: [Tier] = []
        for group in groups {
            bytes = min(projectedGain, RoomDeveloperBuildFolders.sum([bytes, group.bytes]))
            filledTiers += Array(repeating: group.tier, count: min(count, Int(bytes / unit)) - filledTiers.count)
        }
        return DotBar(unit: unit, count: count, filledTiers: filledTiers,
                      goal: min(Double(count), Double(target) / Double(unit)))
    }

    var resultLine: String {
        if alreadyEnough { return "Already enough space" }
        return shortfall > 0 ? "\(RoomFormat.planAmount(shortfall)) short" : "\(RoomFormat.planAmount(total)) planned"
    }
    var spaceLine: String? {
        guard let freeNow, let freeAfter, total > 0 else { return nil }
        let future = RoomReviewReclaim.afterTrash(freeBytes: freeNow, gaining: freeAfter - freeNow,
                                                  capacityBytes: freeAfter, forPlan: true)
        return "\(RoomFormat.planFree(freeNow)) free now. \(future)"
    }

    func spokenBreakdown(hide: RoomHideState) -> String {
        guard !hide.masksNow else { return "Sizes hidden" }
        let picked = total > 0 && shortfall > 0 ? "\(RoomFormat.planAmount(total)) in the plan" : nil
        return [resultLine, picked, spaceLine].compactMap { $0 }.joined(separator: ". ")
    }
}
