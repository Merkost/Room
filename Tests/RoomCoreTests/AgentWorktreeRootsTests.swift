import Foundation
import Testing
@testable import RoomCore

@Suite("Agent worktree roots and owners")
struct AgentWorktreeRootsTests {
    private let home = URL(fileURLWithPath: "/Users/someone", isDirectory: true)

    @Test("Default roots are the Codex, Claude and T3 Code worktree folders in home")
    func defaults() {
        let roots = AgentWorkEngine.agentWorktreeRoots(home: home, environment: [:])
        #expect(roots.map(\.0.path) == ["/Users/someone/.codex/worktrees", "/Users/someone/.claude/worktrees", "/Users/someone/.t3/worktrees"])
        #expect(roots.map(\.1) == [.codex, .claude, .t3])
    }

    @Test("A worktree counts as in use while its owning agent runs; T3 Code hosts Claude and Codex")
    func owningProcesses() {
        #expect(AgentWorkEngine.ownerProcess("codex", owner: .codex))
        #expect(!AgentWorkEngine.ownerProcess("claude", owner: .codex))
        #expect(AgentWorkEngine.ownerProcess("node", owner: .claude))
        for name in ["T3 Code (Beta)", "claude", "codex", "node"] {
            #expect(AgentWorkEngine.ownerProcess(name, owner: .t3), "\(name)")
        }
        #expect(!AgentWorkEngine.ownerProcess("Xcode", owner: .t3))
        #expect(!AgentWorkEngine.ownerProcess("claude", owner: .project))
    }

    @Test("Claude Code's native binary is named after its version; its path identifies it")
    func nativeClaudeBinary() {
        let native = AgentProcessPath(pid: 42, name: "2.1.346",
                                      url: URL(fileURLWithPath: "/Users/someone/.local/share/claude/versions/2.1.346"))
        #expect(AgentWorkEngine.ownerRunning([native], owner: .claude))
        #expect(AgentWorkEngine.ownerRunning([native], owner: .t3))
        #expect(!AgentWorkEngine.ownerRunning([native], owner: .codex))
        #expect(!AgentWorkEngine.ownerRunning([native], owner: .project))
        let other = AgentProcessPath(pid: 43, name: "2.1.346", url: URL(fileURLWithPath: "/Users/someone/tools/2.1.346"))
        #expect(!AgentWorkEngine.ownerRunning([other], owner: .claude))
    }

    @Test("CODEX_HOME and CLAUDE_CONFIG_DIR add worktree roots only strictly inside home")
    func overrides() {
        let roots = AgentWorkEngine.agentWorktreeRoots(home: home, environment: [
            "CODEX_HOME": "/Users/someone/agents/codex", "CLAUDE_CONFIG_DIR": "/Users/someone/agents/claude"])
        #expect(roots.contains { $0.0.path == "/Users/someone/agents/codex/worktrees" && $0.1 == .codex })
        #expect(roots.contains { $0.0.path == "/Users/someone/agents/claude/worktrees" && $0.1 == .claude })
        for value in ["/private/tmp/codex", "/Users/someone", "/Users/someone/../other", "relative/codex", "/Users/someone/./codex"] {
            #expect(AgentWorkEngine.agentWorktreeRoots(home: home, environment: ["CODEX_HOME": value]).count == 3, "\(value)")
        }
        // The documented default spelled out does not duplicate a root.
        #expect(AgentWorkEngine.agentWorktreeRoots(home: home, environment: ["CODEX_HOME": "/Users/someone/.codex"]).count == 3)
    }

    @Test("Approved-repository worktrees are attributed by folder, never guessed from names")
    func owners() {
        let roots = AgentWorkEngine.agentWorktreeRoots(home: home, environment: ["CODEX_HOME": "/Users/someone/agents/codex"])
        #expect(AgentWorkEngine.owner(of: "/Users/someone/.codex/worktrees/a1/repo", roots: roots) == .codex)
        #expect(AgentWorkEngine.owner(of: "/Users/someone/agents/codex/worktrees/a1/repo", roots: roots) == .codex)
        #expect(AgentWorkEngine.owner(of: "/Users/someone/Code/app/.claude/worktrees/fix", roots: roots) == .claude)
        #expect(AgentWorkEngine.owner(of: "/Users/someone/.t3/worktrees/app/fix-onboarding", roots: roots) == .t3)
        #expect(AgentWorkEngine.owner(of: "/Users/someone/Code/app-feature", roots: roots) == .project)
        #expect(AgentWorkEngine.owner(of: "/Users/someone/.codex/worktrees-old/repo", roots: roots) == .project)
    }
}
