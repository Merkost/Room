#if !ROOM_APP_STORE
import Foundation
import Testing
@testable import RoomCore

@Suite("Linked worktrees")
struct LinkedWorktreeTests {
    private let home = URL(fileURLWithPath: "/Users/someone", isDirectory: true)

    /// A project with one commit and one worktree on the branch "one".
    private func linked(ignoring rules: [String] = []) async throws -> (WorktreeFixture, URL) {
        let fixture = WorktreeFixture()
        try await fixture.start()
        try await fixture.ignore(rules)
        return (fixture, try await fixture.addWorktree(".t3/worktrees/Project/one", branch: "one"))
    }

    private func ignored(_ tree: URL, _ fixture: WorktreeFixture) async throws -> [String]? {
        let worktree = try #require(LinkedWorktree(tree, home: fixture.home))
        return await WorktreeGit.ignoredFolders(in: worktree)?.sorted()
    }

    @Test func knownPlacesAreHomePlacesThenProjectPlaces() {
        let places = WorktreePlaces.known(home: home, environment: ["CODEX_HOME": "/Users/someone/agents/codex"],
            projects: [URL(fileURLWithPath: "/Users/someone/Code/app", isDirectory: true)])
        #expect(places.map(\.url.path) == [
            "/Users/someone/.codex/worktrees", "/Users/someone/.claude/worktrees", "/Users/someone/.t3/worktrees",
            "/Users/someone/agents/codex/worktrees", "/Users/someone/.grok/worktrees", "/Users/someone/.worktrees",
            "/Users/someone/Code/app/.claude/worktrees", "/Users/someone/Code/app/.worktrees"
        ])
        #expect(places.map(\.tool) == ["Codex", "Claude Code", "T3 Code", "Codex", "Grok", nil, "Claude Code", nil])
    }

    @Test func aPlaceOutsideHomeIsIgnored() {
        let usual = WorktreePlaces.known(home: home, environment: [:], projects: [])
        let outside = WorktreePlaces.known(home: home, environment: ["CODEX_HOME": "/tmp/x"],
            projects: [URL(fileURLWithPath: "/tmp/app", isDirectory: true), home])
        #expect(outside == usual)
    }

    @Test func aPlaceHoldsOnlyWhatIsBelowItForThisRepository() {
        let repository = home.appendingPathComponent("Code/app", isDirectory: true)
        func holds(_ path: String) -> Bool {
            WorktreePlaces.holds(URL(fileURLWithPath: path, isDirectory: true), repository: repository,
                                 home: home, environment: [:])
        }
        for path in ["/Users/someone/.codex/worktrees/a1/app", "/Users/someone/.worktrees/fix",
                     "/Users/someone/Code/app/.claude/worktrees/fix", "/Users/someone/Code/app/.worktrees/fix"] {
            #expect(holds(path), "\(path)")
        }
        for path in ["/Users/someone/.t3/worktrees", "/Users/someone/.t3/worktrees-old/a",
                     "/Users/someone/.t3/worktrees/../../Documents", "/Users/someone/Code/other/.worktrees/fix",
                     "/Users/someone/Code/app/fix"] {
            #expect(!holds(path), "\(path)")
        }
    }

    @Test func aLinkedWorktreeNamesItsRepositoryAndBranch() async throws {
        let (fixture, tree) = try await linked()
        defer { fixture.remove() }
        let worktree = try #require(LinkedWorktree(tree, home: fixture.home))
        #expect(worktree.tree.path == tree.path)
        #expect(worktree.repository.path == fixture.project.path)
        #expect(worktree.branch == "one")
        #expect(worktree.identity == FileIdentity.scanRoot(tree))
        try await fixture.git(["checkout", "--detach"], in: tree)
        let detached = try #require(LinkedWorktree(tree, home: fixture.home))
        #expect(detached.branch == nil)
    }

    @Test func aLockedWorktreeStillCounts() async throws {
        let (fixture, tree) = try await linked()
        defer { fixture.remove() }
        try await fixture.git(["worktree", "lock", tree.path], in: fixture.project)
        #expect(LinkedWorktree(tree, home: fixture.home) != nil)
    }

    @Test func aPlainCloneAFolderAndALinkAreNotWorktrees() async throws {
        let (fixture, tree) = try await linked()
        defer { fixture.remove() }
        let files = FileManager.default
        let folder = fixture.home.appendingPathComponent("Folder", isDirectory: true)
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        let link = fixture.home.appendingPathComponent("Link")
        try files.createSymbolicLink(at: link, withDestinationURL: tree)
        for url in [fixture.project, folder, link] {
            #expect(LinkedWorktree(url, home: fixture.home) == nil, "\(url.lastPathComponent)")
        }
        #expect(LinkedWorktree(tree, home: folder) == nil)
        let pointer = tree.appendingPathComponent(".git")
        let moved = fixture.home.appendingPathComponent("pointer")
        try files.moveItem(at: pointer, to: moved)
        try files.createSymbolicLink(at: pointer, withDestinationURL: moved)
        #expect(LinkedWorktree(tree, home: fixture.home) == nil)
    }

    @Test(arguments: ["gitdir", "commondir"])
    func aWorktreeThatIsNotPointedBackAtIsRefused(file: String) async throws {
        let (fixture, tree) = try await linked()
        defer { fixture.remove() }
        #expect(LinkedWorktree(tree, home: fixture.home) != nil)
        try Data("\(fixture.home.path)/elsewhere/.git\n".utf8)
            .write(to: fixture.project.appendingPathComponent(".git/worktrees/one/\(file)"))
        #expect(LinkedWorktree(tree, home: fixture.home) == nil)
    }

    @Test func gitListsWholeIgnoredFoldersOnly() async throws {
        let fixture = WorktreeFixture()
        defer { fixture.remove() }
        try await fixture.start()
        try fixture.write("app/main.txt", in: fixture.project)
        try fixture.write("build2/keep.txt", in: fixture.project)
        try await fixture.ignore(["node_modules", "build", ".env", "app/odd*"])
        let tree = try await fixture.addWorktree(".worktrees/one", branch: "one")
        // out/ holds a person's own file, so only the ignored file in it is Git's to report.
        for path in ["node_modules/a", "build/b", "app/odd ö x\n/c", ".env", "out/mine.txt", "out/.env"] {
            try fixture.write(path, in: tree)
        }
        try FileManager.default.createSymbolicLink(at: tree.appendingPathComponent("app/node_modules"),
                                                   withDestinationURL: tree.appendingPathComponent("node_modules"))
        #expect(try await ignored(tree, fixture) == ["app/odd ö x\n", "build", "node_modules"])
    }

    @Test func aCommittedFileInsideKeepsTheFolderOut() async throws {
        let fixture = WorktreeFixture()
        defer { fixture.remove() }
        try await fixture.start()
        try await fixture.ignore(["build", "node_modules"])
        try fixture.write("build/keep", in: fixture.project)
        try await fixture.git(["add", "-f", "build/keep"], in: fixture.project)
        try await fixture.commit("A kept file")
        let tree = try await fixture.addWorktree(".worktrees/one", branch: "one")
        try fixture.write("build/other", in: tree)
        try fixture.write("node_modules/a", in: tree)
        #expect(try await ignored(tree, fixture) == ["node_modules"])
    }

    @Test func aRuleForWhatAFolderHoldsListsTheFolder() async throws {
        let (fixture, tree) = try await linked(ignoring: ["build/*"])
        defer { fixture.remove() }
        try fixture.write("build/a", in: tree)
        #expect(try await ignored(tree, fixture) == ["build"])
    }

    @Test func aFolderNoRuleNamesIsListedOnlyWhileAllItsFilesAreIgnored() async throws {
        let (fixture, tree) = try await linked(ignoring: ["*.log"])
        defer { fixture.remove() }
        try fixture.write("p/a/x.log", in: tree)
        #expect(try await ignored(tree, fixture) == ["p", "p/a"])
        try fixture.write("p/b/mine.txt", in: tree)
        #expect(try await ignored(tree, fixture) == ["p/a"])
    }

    @Test func aFolderHoldingAnotherRepositoryWithItsOwnFileIsNotListed() async throws {
        let (fixture, tree) = try await linked(ignoring: ["*.log"])
        defer { fixture.remove() }
        try fixture.write("p/x.log", in: tree)
        #expect(try await ignored(tree, fixture) == ["p"])
        try fixture.write("p/inner/mine.txt", in: tree)
        try await fixture.git(["init"], in: tree.appendingPathComponent("p/inner"))
        #expect(try await ignored(tree, fixture) == [])
    }

    /// A folder Git can't open may hold anything, so a partial list is no answer.
    @Test func aGitWarningGivesNoAnswer() async throws {
        let (fixture, tree) = try await linked(ignoring: ["build"])
        defer { fixture.remove() }
        try fixture.write("build/a", in: tree)
        try fixture.write("closed/a", in: tree)
        #expect(try await ignored(tree, fixture) == ["build"])
        let closed = tree.appendingPathComponent("closed").path
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: closed)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: closed) }
        #expect(try await ignored(tree, fixture) == nil)
    }

    @Test func settingsThatPointElsewhereGiveNoAnswer() async throws {
        let (fixture, tree) = try await linked(ignoring: ["build"])
        defer { fixture.remove() }
        try fixture.write("build/a", in: tree)
        // This question never runs a filter.
        try await fixture.git(["config", "filter.fixture.clean", "/usr/bin/false"], in: fixture.project)
        #expect(try await ignored(tree, fixture) == ["build"])
        for (name, value) in [("include.path", "/dev/null"), ("includeIf.onbranch:one.path", "/dev/null"),
                              ("core.worktree", fixture.home.path)] {
            try await fixture.git(["config", name, value], in: fixture.project)
            #expect(try await ignored(tree, fixture) == nil, "\(name)")
            try await fixture.git(["config", "--unset", name], in: fixture.project)
        }
        try await fixture.git(["config", "extensions.worktreeConfig", "true"], in: fixture.project)
        try await fixture.git(["config", "--worktree", "user.name", "Fixture"], in: tree)
        #expect(try await ignored(tree, fixture) == ["build"])
        try await fixture.git(["config", "--worktree", "include.path", "/dev/null"], in: tree)
        #expect(try await ignored(tree, fixture) == nil)
    }

    @Test func aSlowGitGivesNoAnswer() async throws {
        let (fixture, tree) = try await linked()
        defer { fixture.remove() }
        let worktree = try #require(LinkedWorktree(tree, home: fixture.home))
        #expect(await WorktreeGit.ignoredFolders(in: worktree, timeout: 0) == nil)
    }

    @Test func onlyFoldersWithReadableNamesAreTaken() {
        var output = Data("file\0./\0build/\0".utf8)
        output.append(contentsOf: [0xff, 0x2f, 0])
        #expect(WorktreeGit.folders(in: output) == ["build"])
        let many = { (count: Int) in Data((0..<count).map { "\($0)/\0" }.joined().utf8) }
        #expect(WorktreeGit.folders(in: many(2_000))?.count == 2_000)
        #expect(WorktreeGit.folders(in: many(2_001)) == nil)
    }
}
#endif
