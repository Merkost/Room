import Foundation
import RoomCore

nonisolated struct RoomSpacePlanScan: Equatable, Sendable {
    let caches: UUID
    let projects: Date?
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
    let shortfall: Int64
    let freeNow: Int64?
    let freeAfter: Int64?
    let managedIDs: Set<String>
    let scan: RoomSpacePlanScan?
    private let available: Int64

    var pickedIDs: Set<String> { Set(groups.flatMap(\.items).map(\.id)) }

    func replacingTicks(_ ticks: Set<String>) -> Set<String> {
        ticks.subtracting(managedIDs).union(pickedIDs)
    }

    static func plan(from items: [Candidate], target: Int64, freeNow: Int64? = nil, scan: RoomSpacePlanScan? = nil) -> Self {
        let target = max(0, target)
        let eligible = items.compactMap { item in item.tier.map { (tier: $0, item: item) } }
        let tiers = Dictionary(grouping: eligible, by: \.tier)
        let ordered = Tier.allCases.flatMap { tier in
            (tiers[tier] ?? []).sorted {
                $0.item.bytes == $1.item.bytes ? $0.item.id < $1.item.id : $0.item.bytes > $1.item.bytes
            }
        }

        var remaining = target
        var surplus: Int64 = 0
        var picked: [(tier: Tier, item: Candidate)] = []
        var paths: Set<String> = []
        var parents: Set<String> = []
        var seen: Set<String> = []
        for entry in ordered {
            guard remaining > 0 else { break }
            let item = entry.item
            guard seen.insert(item.id).inserted else { continue }
            let ancestors = item.paths.flatMap(Self.ancestors)
            guard paths.isDisjoint(with: ancestors), parents.isDisjoint(with: item.paths),
                  paths.isDisjoint(with: item.paths) else { continue }
            picked.append(entry)
            paths.formUnion(item.paths)
            parents.formUnion(ancestors)
            surplus = max(0, item.bytes - remaining)
            remaining = max(0, remaining - item.bytes)
        }
        // Walk back from the most costly tier, smallest first. Surplus fits even when target + surplus does not.
        if surplus > 0 {
            picked = picked.reversed().filter {
                guard $0.item.bytes <= surplus else { return true }
                surplus -= $0.item.bytes
                return false
            }.reversed()
        }
        let total = RoomDeveloperBuildFolders.sum([target - remaining, surplus])
        let freeNow = freeNow.map { max(0, $0) }
        let otherDisk = picked.contains { $0.item.paths.contains { $0.hasPrefix("/Volumes/") } }
        return Self(groups: Tier.allCases.map { tier in
            Group(tier: tier, items: picked.filter { $0.tier == tier }.map(\.item))
        }, target: target, total: total, shortfall: remaining, freeNow: freeNow,
        freeAfter: otherDisk ? nil : freeNow.map { RoomDeveloperBuildFolders.sum([$0, total]) },
        managedIDs: Set(ordered.map(\.item.id)), scan: scan, available: RoomDeveloperBuildFolders.sum(ordered.map(\.item.bytes)))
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
        let lit: Int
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
        return DotBar(unit: unit, count: count, lit: min(count, Int(total / unit)),
                      goal: min(Double(count), Double(target) / Double(unit)))
    }

    var shortLine: String? { shortfall > 0 ? "\(RoomFormat.gb(shortfall)) short" : nil }
    var spaceLine: String? {
        guard let freeNow, freeAfter != nil, total > 0 else { return nil }
        // The same words as the review that follows: a forecast is never more than "up to".
        return RoomCleanUpList.beforeMove(going: total, freeBytes: freeNow, capacityBytes: nil)
    }

    func spokenBreakdown(hide: RoomHideState) -> String {
        guard !hide.masksNow else { return "Sizes hidden" }
        let picked = total > 0 ? "\(RoomFormat.gb(total)) in the plan" : nil
        return [picked, shortLine, spaceLine].compactMap { $0 }.joined(separator: ". ")
    }
}
