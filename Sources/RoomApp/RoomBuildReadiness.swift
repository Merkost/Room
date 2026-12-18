import Foundation
import RoomCore

/// What one measured build took on this Mac. Kept on this Mac only.
nonisolated struct RoomBuildNeed: Codable, Equatable, Sendable {
    let project: String
    var bytes: Int64
    var at: Date

    var name: String { URL(fileURLWithPath: project).lastPathComponent }
}

/// Warns before a build runs out of room, using only builds the user measured.
nonisolated enum RoomBuildReadiness {
    static let keepDays: Double = 90
    /// A newer reading replaces an older one past this age instead of keeping the larger.
    static let freshDays: Double = 30

    /// Growth in the project and the shared caches. Unknown parts are left out,
    /// and a build that freed space teaches nothing.
    static func need(from comparison: DeveloperBuildSnapshot.Comparison) -> Int64? {
        need(project: comparison.project.delta, shared: comparison.shared.delta)
    }

    static func need(project: Int64?, shared: Int64?) -> Int64? {
        let parts = [project, shared].compactMap { $0 }
        guard !parts.isEmpty else { return nil }
        let grew = parts.reduce(Int64(0)) { $0 + max(0, $1) }
        return grew > 0 ? grew : nil
    }

    static func margin(_ need: Int64) -> Int64 { max(need / 4, 1_000_000_000) }

    /// The largest learned need that free space no longer covers with a margin.
    static func warning(_ needs: [RoomBuildNeed], free: Int64) -> RoomBuildNeed? {
        needs.filter { free < $0.bytes + margin($0.bytes) }
            .max { $0.bytes == $1.bytes ? $0.project > $1.project : $0.bytes < $1.bytes }
    }

    static func line(_ need: RoomBuildNeed, free: Int64, hidden: Bool) -> String {
        if hidden { return "A build may need more room than is free." }
        return "Building \(need.name) last took \(RoomFormat.gb(need.bytes)). \(RoomFormat.gb(free)) free."
    }
}

@MainActor
final class RoomBuildNeedStore {
    static let shared = RoomBuildNeedStore()
    static let key = "RoomBuildNeeds"

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func needs(now: Date = Date()) -> [RoomBuildNeed] {
        guard let data = defaults.data(forKey: Self.key),
              let saved = try? JSONDecoder().decode([RoomBuildNeed].self, from: data) else { return [] }
        return saved.filter { now.timeIntervalSince($0.at) < RoomBuildReadiness.keepDays * 86_400 }
    }

    /// Builds vary. Within a month the larger reading stands so a small incremental build
    /// does not hide what a clean one needs.
    func record(project: URL, bytes: Int64, now: Date = Date()) {
        guard bytes > 0 else { return }
        let path = project.standardizedFileURL.path
        var all = needs(now: now)
        if let index = all.firstIndex(where: { $0.project == path }) {
            let fresh = now.timeIntervalSince(all[index].at) < RoomBuildReadiness.freshDays * 86_400
            all[index].bytes = fresh ? max(all[index].bytes, bytes) : bytes
            all[index].at = now
        } else {
            all.append(RoomBuildNeed(project: path, bytes: bytes, at: now))
        }
        if let data = try? JSONEncoder().encode(all) { defaults.set(data, forKey: Self.key) }
    }

    func forget() { defaults.removeObject(forKey: Self.key) }
}
