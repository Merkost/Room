#if !ROOM_APP_STORE
import Foundation
import RoomCore

nonisolated struct RoomWeeklyCheckRecord: Codable, Equatable, Sendable {
    var at: Date
    var eligibleBytes: Int64
    var partial: Bool
    var scope: String
    /// Fixed categories only. Never store the scan's file, project or application names.
    var areaBytes: [String: Int64]? = nil
}

nonisolated struct RoomWeeklySpaceReading: Codable, Equatable, Sendable {
    let at: Date
    let bytes: Int64
    let volume: String

    init?(at: Date, disk: RoomVolumeCapacity?) {
        guard let disk, let key = RoomWeeklyCheck.volumeKey(disk.volumeID) else { return nil }
        self.at = at
        self.bytes = disk.freeBytes
        self.volume = key
    }
}

/// Cache and capacity measurements can succeed independently. An unreadable cache
/// or an unavailable volume cannot replace a good reading from the other check.
nonisolated struct RoomWeeklyHistory: Codable, Equatable, Sendable {
    var caches: RoomWeeklyCheckRecord?
    var space: RoomWeeklySpaceReading?
    var lastNotice: Date?

    static func migrate(_ version: Int, _ data: Data) throws -> Self {
        guard version == 1 else { throw CocoaError(.fileReadCorruptFile) }
        let old = try RoomStateCodec.decoder().decode(RoomStoredFile<RoomWeeklyCheckRecord>.self, from: data).payload
        // The old free-space reading had no disk identity or separate opt-in.
        return Self(caches: old.partial ? nil : old)
    }
}

nonisolated enum RoomWeeklyCheck {
    static let defaultThresholdBytes: Int64 = 5_000_000_000
    static let thresholdRangeGB = 1...50
    static let minimumGap: TimeInterval = 6 * 86_400
    static let maximumGap: TimeInterval = 14 * 86_400

    enum Area: String, CaseIterable, Sendable {
        case xcode, gradle, packages, developer, tools, apps, other

        var title: String {
            switch self {
            case .xcode: "Xcode"
            case .gradle: "Gradle"
            case .packages: "Package downloads"
            case .developer: "Developer caches"
            case .tools: "Tool caches"
            case .apps: "App caches"
            case .other: "Other caches"
            }
        }

        init(group: CacheGroup) {
            let id = group.id
            if id.hasPrefix("xcode-") || id == "xcode" { self = .xcode }
            else if id == "gradle" || id.hasPrefix("gradle-") { self = .gradle }
            else if ["npm", "yarn", "pnpm", "pip", "swiftpm", "cargo"].contains(where: { id == $0 || id.hasPrefix($0 + "-") }) {
                self = .packages
            } else {
                self = switch group.category {
                case "developer": .developer
                case "agents": .tools
                case "apps": .apps
                default: .other
                }
            }
        }
    }

    struct Increase: Equatable, Sendable {
        let area: Area
        let bytes: Int64
    }

    static func volumeKey(_ id: String?) -> String? {
        guard let id = id?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty else { return nil }
        return SizedPlace.key(id.lowercased())
    }

    /// Start with a silent baseline. After that, aim for Monday while leaving at least
    /// six days between checks. Relaunching Room doesn't restart a seven-day countdown.
    static func isDue(since last: Date?, now: Date, calendar: Calendar) -> Bool {
        guard let last, last <= now else { return true }
        return now.timeIntervalSince(last) >= minimumGap && last < RoomSizeLog.weekStart(containing: now, calendar: calendar)
    }

    @concurrent
    static func measure(report: ScanReport, rules: [RoomIgnoreRule], volumeID: String?) async -> RoomWeeklyCheckRecord? {
        guard !report.isPartial, let volume = volumeKey(volumeID), !Task.isCancelled else { return nil }
        let filters = rules.map(\.path).sorted().joined(separator: "\0")
        let scope = "quick-" + SizedPlace.key(volume + "\0" + filters)
        var byArea = [String: Int64]()
        var total: Int64 = 0
        for group in report.groups where !RoomIgnoreFilter.isIgnored(rootPath: group.rootURL.path, rules: rules) {
            let area = Area(group: group)
            for entry in group.entries where entry.eligibility.isEligible {
                guard !Task.isCancelled, entry.byteCount >= 0 else { return nil }
                if RoomIgnoreFilter.keeps(path: entry.url.path, rules: rules) { continue }
                let (next, overflow) = total.addingReportingOverflow(entry.byteCount)
                guard !overflow else { return nil }
                total = next
                byArea[area.rawValue, default: 0] += entry.byteCount
            }
        }
        return RoomWeeklyCheckRecord(at: report.scannedAt, eligibleBytes: total, partial: false, scope: scope, areaBytes: byArea)
    }

    private static func comparable(_ first: Date, _ second: Date) -> Bool {
        (minimumGap...maximumGap).contains(second.timeIntervalSince(first))
    }

    static func growthToReport(previous: RoomWeeklyCheckRecord?, current: RoomWeeklyCheckRecord,
                               thresholdBytes: Int64) -> Int64? {
        guard let previous, !previous.partial, !current.partial, previous.scope == current.scope,
              current.eligibleBytes >= 0, previous.eligibleBytes >= 0, comparable(previous.at, current.at) else { return nil }
        let growth = current.eligibleBytes - previous.eligibleBytes
        return growth >= max(1, thresholdBytes) ? growth : nil
    }

    static func biggestIncrease(previous: RoomWeeklyCheckRecord?, current: RoomWeeklyCheckRecord) -> Increase? {
        guard growthToReport(previous: previous, current: current, thresholdBytes: 1) != nil,
              let before = previous?.areaBytes, let now = current.areaBytes else { return nil }
        var best: Increase?
        for area in Area.allCases {
            let prior = before[area.rawValue, default: 0], latest = now[area.rawValue, default: 0]
            guard prior >= 0, latest > prior, latest - prior > (best?.bytes ?? 0) else { continue }
            best = Increase(area: area, bytes: latest - prior)
        }
        return best
    }

    static func freeSpaceLost(previous: RoomWeeklySpaceReading?, current: RoomWeeklySpaceReading?,
                              thresholdBytes: Int64) -> Int64? {
        guard let previous, let current, !current.volume.isEmpty, previous.volume == current.volume,
              previous.bytes >= 0, current.bytes >= 0, comparable(previous.at, current.at) else { return nil }
        let lost = previous.bytes - current.bytes
        return lost >= max(1, thresholdBytes) ? lost : nil
    }

    static func nextRecord(previous: RoomWeeklyCheckRecord?, current: RoomWeeklyCheckRecord) -> RoomWeeklyCheckRecord? {
        current.partial || current.eligibleBytes < 0 ? previous : current
    }
}
#endif
