import Foundation
import Observation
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

    /// The project folder's device, or nil when it is gone.
    static func projectDevice(_ path: String) -> UInt64? {
        var info = stat()
        guard stat(path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { return nil }
        return UInt64(UInt32(bitPattern: info.st_dev))
    }

    static func margin(_ need: Int64) -> Int64 { max(need / 4, 1_000_000_000) }

    /// The largest learned need that free space no longer covers with a margin.
    /// Only projects that still exist on the disk whose free space is known. A project on another disk,
    /// or one since deleted, says nothing about this one, and an unknown disk says nothing at all.
    static func warning(_ needs: [RoomBuildNeed], free: Int64, device: UInt64?,
                        deviceOf: (String) -> UInt64? = projectDevice) -> RoomBuildNeed? {
        guard let device else { return nil }
        return needs.filter { need in
            free < need.bytes + margin(need.bytes) && deviceOf(need.project) == device
        }
            .max { $0.bytes == $1.bytes ? $0.project > $1.project : $0.bytes < $1.bytes }
    }

    /// Free space that covers the build with its margin, rounded up to a whole GB.
    static func wanted(_ need: RoomBuildNeed) -> Int64 {
        let bytes = need.bytes + margin(need.bytes)
        return (bytes + 999_999_999) / 1_000_000_000 * 1_000_000_000
    }

    static let quietHours: Double = 24

    /// One notice a day per project, and only while it still does not fit.
    static func shouldAlert(lastAlerted: Date?, now: Date) -> Bool {
        lastAlerted.map { now.timeIntervalSince($0) >= quietHours * 3600 } ?? true
    }

    static func alert(_ need: RoomBuildNeed, free: Int64, hidden: Bool) -> (title: String, body: String) {
        if hidden { return ("A build may not fit", "Open Room to make room before the next build.") }
        return ("The next \(need.name) build may not fit",
                "It took \(RoomFormat.gb(need.bytes)) last time. \(RoomFormat.gb(free)) free. Open Room to make room.")
    }

    static func line(_ need: RoomBuildNeed, free: Int64, hidden: Bool) -> String {
        if hidden { return "A build may need more room than is free." }
        return "Building \(need.name) last took \(RoomFormat.gb(need.bytes)). \(RoomFormat.gb(free)) free."
    }
}

@Observable @MainActor
final class RoomBuildNeedStore {
    static let shared = RoomBuildNeedStore()
    static let key = "RoomBuildNeeds"

    @ObservationIgnored private let defaults: UserDefaults
    /// Moves on with every change so views that read `needs()` draw again.
    private(set) var revision = 0

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func needs(now: Date = Date()) -> [RoomBuildNeed] {
        _ = revision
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
        revision += 1
    }

    func forget() {
        defaults.removeObject(forKey: Self.key)
        revision += 1
    }
}
