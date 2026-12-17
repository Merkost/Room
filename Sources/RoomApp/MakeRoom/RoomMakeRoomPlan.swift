import Foundation
import RoomCore

nonisolated struct RoomSpacePlanScan: Equatable, Sendable {
    let caches: UUID
    let projects: Date?
    var volumeID: String?
    var device: UInt64?

    func isOnCurrentDisk() async -> Bool {
        // Reviews created outside Make Room have no disk binding.
        if volumeID == nil && device == nil { return true }
        guard let volumeID, let device else { return false }
        return await RoomVolumeCapacity.homeDevice(for: volumeID) == device
    }
}

/// A proposal made from completed scan results. It can change ticks and open a review, never move anything.
nonisolated struct RoomMakeRoomPlan: Equatable, Sendable {
    static let preferenceKey = "RoomLastSpacePlanBytes"
    private static let startingAmount = 20 * RoomGoalRulerBridge.bytesPerGB

    enum Tier: CaseIterable, Sendable {
        case rebuilds, downloadsAgain, oldInstallers, oldBuilds

        var title: String {
            switch self {
            case .rebuilds: RoomLoss.rebuilds.title
            case .downloadsAgain: RoomLoss.downloadsAgain.title
            case .oldInstallers: "Old installers"
            case .oldBuilds: "Old build folders"
            }
        }

        var meaning: String {
            switch self {
            case .rebuilds: "Apps and tools make these again."
            case .downloadsAgain: "Apps and tools fetch these again."
            case .oldInstallers: "Installers with a recorded download source."
            case .oldBuilds: "Your tools rebuild these when needed."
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

        static func project(id: String, folders: [DeveloperBuildFolder]) -> Self {
            let safe = !folders.isEmpty && folders.allSatisfy(RoomDeveloperBuildFolders.canSuggest)
            return Self(id: id, bytes: RoomDeveloperBuildFolders.sum(folders.map(\.bytes)), kind: .oldBuild,
                        readiness: safe ? .ready : .held, paths: folders.map { $0.url.standardizedFileURL.path },
                        scannedDevice: RoomCleanUpList.commonDevice(folders.lazy.map(\.scannedDevice)), buildFolders: folders)
        }

        var preservingDependencies: Self? {
            guard let tier, tier != .downloadsAgain else { return nil }
            guard kind == .oldBuild else { return self }
            guard let builds = buildFolders?.filter({ $0.content.canRebuildOffline }), !builds.isEmpty else { return nil }
            return .project(id: id, folders: builds)
        }

        var tier: Tier? {
            guard readiness == .ready, tickable, bytes > 0 else { return nil }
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
        var bytes: Int64 { RoomDeveloperBuildFolders.sum(items.map(\.bytes)) }
    }

    let groups: [Group]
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
    var shortfall: Int64 { max(0, target - RoomDeveloperBuildFolders.sum(groups.map(goalBytes))) }

    private func goalBytes(in group: Group) -> Int64 {
        guard let disk else { return 0 }
        return RoomDeveloperBuildFolders.sum(group.items.filter { disk.includes(device: $0.scannedDevice) }.map(\.bytes))
    }

    func replacingTicks(_ ticks: Set<String>) -> Set<String> {
        ticks.subtracting(managedIDs).union(pickedIDs)
    }

    static func plan(from items: [Candidate], target: Int64, disk: RoomVolumeCapacity? = nil,
                     scan: RoomSpacePlanScan? = nil, keepDependencies: Bool = false) -> Self {
        let target = max(0, target)
        // Moving something on another disk makes no room on this one.
        let here = items.filter { item in
            guard let disk else { return true }
            return disk.includes(device: item.scannedDevice)
        }
        let candidates = keepDependencies ? here.compactMap(\.preservingDependencies) : here
        let eligible = candidates.compactMap { item in item.tier.map { (tier: $0, item: item) } }
        let tiers = Dictionary(grouping: eligible, by: \.tier)
        let ordered = Tier.allCases.flatMap { tier in
            (tiers[tier] ?? []).sorted {
                $0.item.bytes == $1.item.bytes ? $0.item.id < $1.item.id : $0.item.bytes > $1.item.bytes
            }
        }

        // Establish disjoint candidates once before considering swaps. A cache and a parent project
        // cannot both contribute their bytes, even with different spellings of the same path.
        var paths: Set<String> = []
        var parents: Set<String> = []
        var seen: Set<String> = []
        var available: [Tier: [Candidate]] = [:]
        var selected: [Tier: [Candidate]] = [:]
        var remaining = target
        var surplus: Int64 = 0
        for (tier, item) in ordered {
            guard seen.insert(item.id).inserted else { continue }
            let keys = item.paths.map { RoomProtectionPath($0).comparisonKey }
            let ancestors = keys.flatMap(Self.ancestors)
            guard paths.isDisjoint(with: ancestors), parents.isDisjoint(with: keys), paths.isDisjoint(with: keys) else { continue }
            paths.formUnion(keys)
            parents.formUnion(ancestors)
            available[tier, default: []].append(item)
            guard remaining > 0 else { continue }
            selected[tier, default: []].append(item)
            surplus = max(0, item.bytes - remaining)
            remaining = max(0, remaining - item.bytes)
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
            guard let choices = available[tier], let picks = selected[tier], !picks.isEmpty,
                  picks.count < choices.count else { continue }
            selected[tier] = closest(picks, in: choices, surplus: &surplus)
        }
        let groups = Tier.allCases.map { Group(tier: $0, items: selected[$0] ?? []) }
        let total = RoomDeveloperBuildFolders.sum(groups.map(\.bytes))
        let device = RoomCleanUpList.commonDevice(groups.flatMap(\.items).lazy.map(\.scannedDevice))
        let freeAfter = total == 0 ? disk?.freeBytes : disk?.projectedFree(gaining: total, from: device)
        return Self(groups: groups, target: target, total: total, freeAfter: freeAfter,
                    managedIDs: Set(here.filter { $0.tier != nil }.map(\.id)), scan: scan,
                    keepDependencies: keepDependencies, disk: disk,
                    available: RoomDeveloperBuildFolders.sum(available.values.flatMap { $0.map(\.bytes) }))
    }

    /// A new reading of free space is expected. A different volume, device or list requires another review.
    func revalidated(from candidates: [Candidate], disk current: RoomVolumeCapacity?) -> Self? {
        guard let disk, let current, let device = disk.device, current.device == device,
              let volume = disk.volumeID, volume == current.volumeID else { return nil }
        let checked = Self.plan(from: candidates, target: target, disk: current, scan: scan, keepDependencies: keepDependencies)
        return checked.groups == groups ? checked : nil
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
            let ids = Set(picks.map(\.id))
            let alternatives = choices.filter { !ids.contains($0.id) }
            var index = 0
            var swap: (Int, Candidate)?
            for (i, item) in picks.enumerated() {
                let floor = item.bytes - surplus
                while index < alternatives.count && alternatives[index].bytes >= floor { index += 1 }
                guard index > 0 else { continue }
                let choice = alternatives[index - 1]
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
        if remembered >= 0 { return min(remembered, RoomGoalRulerBridge.maximumGoalBytes) }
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
            bytes = RoomDeveloperBuildFolders.sum([bytes, goalBytes(in: group)])
            filledTiers += Array(repeating: group.tier, count: min(count, Int(bytes / unit)) - filledTiers.count)
        }
        return DotBar(unit: unit, count: count, filledTiers: filledTiers,
                      goal: min(Double(count), Double(target) / Double(unit)))
    }

    var resultLine: String { shortfall > 0 ? "\(RoomFormat.gb(shortfall)) short" : "\(RoomFormat.gb(total)) planned" }
    var spaceLine: String? {
        guard let freeNow, let freeAfter, total > 0 else { return nil }
        return RoomCleanUpList.beforeMove(freeBytes: freeNow, freeAfter: freeAfter)
    }

    func spokenBreakdown(hide: RoomHideState) -> String {
        guard !hide.masksNow else { return "Sizes hidden" }
        let picked = total > 0 && shortfall > 0 ? "\(RoomFormat.gb(total)) in the plan" : nil
        return [resultLine, picked, spaceLine].compactMap { $0 }.joined(separator: ". ")
    }
}
