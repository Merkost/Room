import Foundation
import Testing
@testable import RoomApp
@testable import RoomCore

@MainActor
struct RoomAgentWorktreeHintTests {
    @Test func aScanWinsOverTheCachesMeasurement() {
        #expect(RoomAgentWorktreeHint.total(scanned: nil, measured: 7) == 7)
        #expect(RoomAgentWorktreeHint.total(scanned: 1_000, measured: 12_000_000_000) == 1_000)
    }

    @Test func knownBuildsSpeakFromFiveGigabytes() {
        #expect(RoomAgentWorktreeHint.heavyBytes == 5_000_000_000)
        #expect(line(builds: 12_000_000_000, total: 22_000_000_000) == "12 GB of builds in agent worktrees")
        #expect(line(builds: 5_000_000_000, total: nil) == "5 GB of builds in agent worktrees")
        // The list would have little to give, however much the worktrees hold.
        #expect(line(builds: 4_999_999_999, total: 22_000_000_000) == nil)
        #expect(line(builds: 0, total: 22_000_000_000) == nil)
    }

    @Test func untilTheBuildsAreKnownTheWholeSizeSpeaks() {
        #expect(line(builds: nil, total: 22_000_000_000) == "Agent worktrees take 22 GB")
        #expect(line(builds: nil, total: 5_000_000_000) == "Agent worktrees take 5 GB")
        #expect(line(builds: nil, total: 4_999_999_999) == nil)
        #expect(line(builds: nil, total: nil) == nil)
    }

    @Test func cachesMeasurementCountsOnlyAgentWorktreeFolders() {
        let bytes = RoomAgentWorktreeHint.measuredBytes([("codex-worktrees", 3_000_000_000), ("claude-worktrees", 4_000_000_000),
            ("claude-projects", 9_000_000_000)])
        #expect(bytes == 7_000_000_000)
    }

    @Test func scanCountsAgentWorktreesOnly() {
        func item(_ owner: AgentWorkOwner, _ bytes: Int64) -> AgentWorkItem {
            AgentWorkItem(id: UUID().uuidString, url: URL(fileURLWithPath: "/tmp/\(UUID().uuidString)"), title: "w", owner: owner,
                repositoryURL: nil, gitAdminURL: nil, gitCommonURL: nil, branch: nil, head: nil, lastActivityAt: nil,
                allocatedBytes: bytes, isPartial: false, changedCount: 0, untrackedCount: 0, ignoredCount: 0, processIDs: [],
                isLinkedWorktree: true, isLocked: false, isPrunable: false, heldReasons: [], pushVerification: .notChecked)
        }
        let report = AgentWorkReport(id: UUID(), scannedAt: .now, items: [item(.codex, 2), item(.claude, 3), item(.project, 100)],
            processAssociations: [], issues: [], cancelled: false, isPartial: false)
        #expect(RoomAgentWorktreeHint.scannedBytes(report) == 5)
        #expect(RoomAgentWorktreeHint.scannedBytes(nil) == nil)
    }

    @Test func hideMasksTheFigureInBothSentences() throws {
        let builds = try #require(RoomAgentWorktreeHint.line(builds: 12_000_000_000, total: nil, hidden: true))
        let total = try #require(RoomAgentWorktreeHint.line(builds: nil, total: 22_000_000_000, hidden: true))
        #expect(builds.hasSuffix("of builds in agent worktrees") && total.hasPrefix("Agent worktrees take"))
        #expect(!(builds + total).contains { $0.isNumber })
        #expect(RoomAgentWorktreeHint.actionTitle == "Review in Developer")
    }

    private func line(builds: Int64?, total: Int64?) -> String? {
        RoomAgentWorktreeHint.line(builds: builds, total: total, hidden: false)
    }
}
