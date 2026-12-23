import Foundation
import RoomCore

/// One quiet line on Clean Up when agent worktrees are heavy. Clean Up never moves
/// or prunes a worktree; the line only points at Developer > Worktrees.
enum RoomAgentWorktreeHint {
    /// 5 GB, decimal like every size Room shows.
    static let heavyBytes: Int64 = 5_000_000_000

    /// Measurements from the Clean Up check that count as agent worktrees.
    static let cacheMeasurementIDs: Set<String> = ["codex-worktrees", "claude-worktrees", "t3-worktrees"]

    /// Agent-made worktrees from a Developer scan; worktrees the user made by hand are not counted.
    static func scannedBytes(_ report: AgentWorkReport?) -> Int64? {
        guard let report else { return nil }
        return report.items.filter { $0.owner != .project }.reduce(Int64(0)) { $0 + max(0, $1.allocatedBytes) }
    }

    /// Clean Up check measurements of the known agent worktree folders.
    static func measuredBytes(_ measurements: [(id: String, bytes: Int64)]) -> Int64 {
        measurements.filter { cacheMeasurementIDs.contains($0.id) }.reduce(Int64(0)) { $0 + max(0, $1.bytes) }
    }

    /// A Developer scan wins once it exists; until then the Clean Up check's measurement stands in.
    static func total(scanned: Int64?, measured: Int64) -> Int64 { scanned ?? measured }

    /// Clean Up's line, or nil below the limit. Once the builds are known they speak alone: heavy worktrees with
    /// little to take from them would open a list with nothing much in it.
    static func line(builds: Int64?, total: Int64?, hidden: Bool) -> String? {
        guard let bytes = builds ?? total, bytes >= heavyBytes else { return nil }
        let figure = RoomCachesVisibility.figure(RoomFormat.gb(bytes), hidden: hidden)
        return builds == nil ? "Agent worktrees take \(figure)" : "\(figure) of builds in agent worktrees"
    }

    static let actionTitle = "Review in Developer"
}
