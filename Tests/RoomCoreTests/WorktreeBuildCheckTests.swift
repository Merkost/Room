#if !ROOM_APP_STORE
import Foundation
import Testing
@testable import RoomCore

@Suite("Worktree build folders")
struct WorktreeBuildCheckTests {
    private static let tag = Data("Signature: 8a477f597d28d172789f06886806bc55\n".utf8)

    private func proved(_ tree: URL, _ ignored: [String], searchLimit: Int = 20_000) -> [String] {
        WorktreeBuildCheck.proved(in: tree, ignored: ignored, searchLimit: searchLimit).map { found in
            switch found.proof {
            case .rule(let kind): "\(found.name) by \(kind.rawValue)"
            case .marker: "\(found.name) by marker"
            }
        }
    }

    @Test func aRuleOrAMarkerProvesAFolder() async throws {
        let fixture = WorktreeFixture()
        defer { fixture.remove() }
        try await fixture.start()
        try fixture.write("package.json", in: fixture.project)
        try await fixture.ignore(["node_modules/", ".swiftpm-locks/", "notes/", "data/"])
        let tree = try await fixture.addWorktree("trees/one", branch: "one")
        try fixture.write("node_modules/pkg/index.js", in: tree)
        try fixture.write(".swiftpm-locks/default/x/CACHEDIR.TAG", in: tree, Self.tag)
        try fixture.write("notes/todo.txt", in: tree)
        try fixture.write("data/rows.csv", in: tree)
        let worktree = try #require(LinkedWorktree(tree, home: fixture.home))
        let ignored = try #require(await WorktreeGit.ignoredFolders(in: worktree))

        let found = WorktreeBuildCheck.proved(in: tree, ignored: ignored)

        #expect(found.map(\.name) == [".swiftpm-locks/default/x", "node_modules"])
        #expect(found.map(\.proof) == [.marker, .rule(.node)])
    }

    @Test func theOutermostProvedFolderWins() throws {
        let fixture = WorktreeFixture()
        defer { fixture.remove() }
        let tree = fixture.project
        try fixture.write("nested/package.json", in: tree)
        try fixture.write("nested/node_modules/.cache/x/CACHEDIR.TAG", in: tree, Self.tag)
        // The rule wins over the marker inside it, and an outer folder nothing proves doesn't hide it.
        #expect(proved(tree, ["nested/node_modules/.cache", "nested", "nested/node_modules"])
                == ["nested/node_modules by node"])

        try fixture.write("nested/CACHEDIR.TAG", in: tree, Self.tag)
        #expect(proved(tree, ["nested", "nested/node_modules"]) == ["nested by marker"])
    }

    @Test func aMarkerFourLevelsInOrWithAWrongSignatureProvesNothing() throws {
        let fixture = WorktreeFixture()
        defer { fixture.remove() }
        let tree = fixture.project
        try fixture.write("deep/a/b/c/d/CACHEDIR.TAG", in: tree, Self.tag)
        try fixture.write("wrong/CACHEDIR.TAG", in: tree, Data("Signature: not a cache".utf8))
        try fixture.write("edge/a/b/c/CACHEDIR.TAG", in: tree, Self.tag)

        #expect(proved(tree, ["deep", "wrong", "edge"]) == ["edge/a/b/c by marker"])
    }

    @Test func nothingIsLookedForInsideAProvedFolderOrACheckout() throws {
        let fixture = WorktreeFixture()
        defer { fixture.remove() }
        let tree = fixture.project
        try fixture.write("cache/CACHEDIR.TAG", in: tree, Self.tag)
        try fixture.write("cache/inner/CACHEDIR.TAG", in: tree, Self.tag)
        try fixture.write("own/.git", in: tree)
        try fixture.write("own/CACHEDIR.TAG", in: tree, Self.tag)
        try fixture.write("own/sub/CACHEDIR.TAG", in: tree, Self.tag)
        try fixture.write("holds/repo/.git/HEAD", in: tree)
        try fixture.write("holds/repo/out/CACHEDIR.TAG", in: tree, Self.tag)

        #expect(proved(tree, ["cache", "cache/inner", "own", "own/sub", "holds", "holds/repo/out"])
                == ["cache by marker"])
    }

    @Test func theMarkerSearchFollowsNoLink() throws {
        let fixture = WorktreeFixture()
        defer { fixture.remove() }
        let tree = fixture.project
        try fixture.write("outside/CACHEDIR.TAG", in: fixture.home, Self.tag)
        try fixture.write("linked/keep.txt", in: tree)
        try FileManager.default.createSymbolicLink(at: tree.appendingPathComponent("linked/away"),
                                                   withDestinationURL: fixture.home.appendingPathComponent("outside"))
        try FileManager.default.createSymbolicLink(at: tree.appendingPathComponent("alias"),
                                                   withDestinationURL: fixture.home.appendingPathComponent("outside"))
        try fixture.write("tagged/keep.txt", in: tree)
        try FileManager.default.createSymbolicLink(
            at: tree.appendingPathComponent("tagged/CACHEDIR.TAG"),
            withDestinationURL: fixture.home.appendingPathComponent("outside/CACHEDIR.TAG"))

        #expect(proved(tree, ["linked", "alias", "tagged"]).isEmpty)
    }

    @Test func pastItsLimitTheSearchStopsButRulesStillCount() throws {
        let fixture = WorktreeFixture()
        defer { fixture.remove() }
        let tree = fixture.project
        try fixture.write("package.json", in: tree)
        try fixture.write("node_modules/x.js", in: tree)
        try fixture.write("a/one", in: tree)
        try fixture.write("a/two", in: tree)
        try fixture.write("b/c/CACHEDIR.TAG", in: tree, Self.tag)

        #expect(proved(tree, ["a", "b", "node_modules"], searchLimit: 2)
                == ["node_modules by node"])
        #expect(proved(tree, ["a", "b", "node_modules"]).first == "b/c by marker")
    }

    @Test func aFolderWaitsAnHourAfterItsLastWrite() {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        func hold(_ offset: Int, inUse: Bool = false) -> WorktreeBuildHold? {
            var size = DeveloperProjectScanner.Size()
            size.newest = time_t(2_000_000_000 + offset)
            return WorktreeBuildCheck.hold(size, inUse: inUse, now: now)
        }
        #expect(hold(-3_601) == nil)
        #expect(hold(-3_600) == nil)
        #expect(hold(-3_599) == .written(now.addingTimeInterval(-3_599)))
        #expect(hold(60) == .written(now.addingTimeInterval(60)))
        for offset in [-3_601, -3_599, 60] { #expect(hold(offset, inUse: true) == .inUse) }
    }

    @Test func whatCouldNotBeReadComesBeforeArchivesAndCheckouts() {
        var size = DeveloperProjectScanner.Size()
        let now = Date()
        size.newest = time_t(now.timeIntervalSince1970)
        size.containsCheckout = true
        #expect(WorktreeBuildCheck.hold(size, inUse: false, now: now) == .checkout)
        size.containsArchive = true
        #expect(WorktreeBuildCheck.hold(size, inUse: false, now: now) == .archive)
        size.partial = true
        #expect(WorktreeBuildCheck.hold(size, inUse: false, now: now) == .unread)
        #expect(WorktreeBuildCheck.hold(size, inUse: true, now: now) == .inUse)
    }

    private func busy(_ tree: URL) throws -> Bool {
        let activity = try #require(CopyShareActivity(stop: .init(), tracking: [tree], scope: .otherApps))
        return activity.isUsed(tree)
    }

    /// Whether the worktree is busy while the child runs. The child is ended whatever happens.
    private func busy(_ tree: URL, while program: URL, _ arguments: [String], runsIn folder: URL) throws -> Bool {
        let process = Process()
        process.executableURL = program
        process.arguments = arguments
        process.currentDirectoryURL = folder
        let printed = Pipe()
        process.standardOutput = printed
        try process.run()
        defer {
            process.terminate()
            process.waitUntilExit()
        }
        // A child has its folder and program once it has started; tail prints a file only once it has it open.
        if arguments.first == "-f" { _ = printed.fileHandleForReading.availableData }
        return try busy(tree)
    }

    @Test func anOpenFileAWorkingFolderOrARunningProgramMakesTheWorktreeBusy() async throws {
        let fixture = WorktreeFixture()
        defer { fixture.remove() }
        let tree = fixture.project
        try fixture.write("src/main.txt", in: tree)
        #expect(try !busy(tree))

        let tail = URL(fileURLWithPath: "/usr/bin/tail")
        let file = tree.appendingPathComponent("src/main.txt").path
        #expect(try busy(tree, while: tail, ["-f", file], runsIn: fixture.home))
        #expect(try !busy(tree))

        let sleep = URL(fileURLWithPath: "/bin/sleep")
        #expect(try busy(tree, while: sleep, ["60"], runsIn: tree.appendingPathComponent("src")))
        #expect(try !busy(tree))

        let bin = tree.appendingPathComponent("node_modules/.bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let copy = bin.appendingPathComponent("sleep")
        try FileManager.default.copyItem(at: sleep, to: copy)
        // macOS stops a copy of one of its own programs unless it is signed anew.
        let signed = try await AgentCommand.run(URL(fileURLWithPath: "/usr/bin/codesign"),
                                                ["--force", "--sign", "-", copy.path], fixture.home, 15)
        try #require(signed.status == 0)
        #expect(try busy(tree, while: copy, ["60"], runsIn: fixture.home))
        #expect(try !busy(tree))
    }

    @Test func aTreeThatWasNotTrackedCountsAsUsed() throws {
        let fixture = WorktreeFixture()
        defer { fixture.remove() }
        let activity = try #require(CopyShareActivity(stop: .init(), tracking: [fixture.project], scope: .otherApps))
        #expect(!activity.isUsed(fixture.project))
        #expect(activity.isUsed(fixture.home.appendingPathComponent("Other", isDirectory: true)))
    }
}
#endif
