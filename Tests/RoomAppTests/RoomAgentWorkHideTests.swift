#if !ROOM_APP_STORE
import Foundation
import Testing
@testable import RoomApp
@testable import RoomCore

/// What Hide takes out of the agent worktree review.
struct RoomAgentWorkHideTests {
    private let secretPath = "/Users/someone/clients/acme/tree"

    @Test func namesPathsBranchesCommitsAndProcessesAreReplaced() {
        #expect(RoomAgentWorkWords.name("acme", hidden: true) == "Name hidden")
        #expect(RoomAgentWorkWords.path(secretPath, hidden: true) == "Location hidden")
        #expect(RoomAgentWorkWords.branch("feat/acme", head: "abc", hidden: true) == "Branch hidden")
        #expect(RoomAgentWorkWords.head("abc123", hidden: true) == "HEAD hidden")
        #expect(RoomAgentWorkWords.process(name: "acme-server", pid: 4242, hidden: true) == "Process · PID hidden")
    }

    @Test func everythingIsSaidWhenShown() {
        #expect(RoomAgentWorkWords.name("acme", hidden: false) == "acme")
        #expect(RoomAgentWorkWords.path(secretPath, hidden: false) == secretPath)
        #expect(RoomAgentWorkWords.branch("feat/acme", head: "abc", hidden: false) == "feat/acme")
        #expect(RoomAgentWorkWords.head("abc123", hidden: false) == "HEAD abc123")
        #expect(RoomAgentWorkWords.process(name: "node", pid: 4242, hidden: false) == "node · PID 4242")
        #expect(RoomAgentWorkWords.process(name: nil, pid: 7, hidden: false) == "Process · PID 7")
    }

    @Test func aMissingBranchIsStillSaid() {
        #expect(RoomAgentWorkWords.branch(nil, head: "abc", hidden: true) == "Detached HEAD")
        #expect(RoomAgentWorkWords.branch(nil, head: nil, hidden: true) == "Branch unavailable")
    }

    @Test func spokenLabelsNameNothingAndSayNoSize() {
        let row = RoomAgentWorkWords.rowLabel(title: "acme", size: "3 GB", processes: 2, hidden: true)
        #expect(row == "Inspect worktree, name hidden, size hidden, 2 linked processes")
        #expect(RoomAgentWorkWords.rowLabel(title: "acme", size: "3 GB", processes: 1, hidden: false)
            == "Inspect worktree acme, 3 GB, 1 linked process")
        #expect(!RoomAgentWorkWords.restoreLabel("acme", hidden: true).contains("acme"))
        #expect(RoomAgentWorkWords.restoreLabel("acme", hidden: false) == "Restore acme")
    }

    @Test func freeFormMessagesQuoteNothing() {
        let message = "“acme” couldn’t be moved to the Trash."
        #expect(!RoomAgentWorkWords.issue(message, hidden: true).contains("acme"))
        #expect(!RoomAgentWorkWords.statusMessage(message, hidden: true).contains("acme"))
        #expect(!RoomAgentWorkWords.errorMessage(message, hidden: true).contains("acme"))
        for status in [AgentWorkReceiptStatus.pending, .trashed, .restored, .failed, .needsAttention] {
            #expect(!RoomAgentWorkWords.receiptDetail(message, status: status, hidden: true).contains("acme"))
            #expect(RoomAgentWorkWords.receiptDetail(message, status: status, hidden: false) == message)
        }
        #expect(RoomAgentWorkWords.errorMessage(message, hidden: false) == message)
    }

    @Test func recoveryRisksAreStillStated() {
        #expect(RoomAgentWorkWords.receiptDetail("x", status: .needsAttention, hidden: true).contains("Keep the Git lock"))
        #expect(RoomAgentWorkWords.receiptDetail("x", status: .trashed, hidden: true).contains("In Trash"))
        #expect(RoomAgentWorkWords.errorMessage("x", hidden: true).contains("Keep the worktree"))
    }

    @Test func theFolderPanelNamesNoPathAndStillSaysNothingMoves() {
        let hidden = RoomAgentWorkWords.grantMessage(path: secretPath, hidden: true)
        #expect(!hidden.contains("acme"))
        #expect(hidden.contains("temporary write access") && hidden.contains("does not move files"))
        #expect(RoomAgentWorkWords.grantMessage(path: secretPath, hidden: false).contains(secretPath))
    }
}
#endif
