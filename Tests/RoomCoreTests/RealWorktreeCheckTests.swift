#if !ROOM_APP_STORE
import Foundation
import Testing
@testable import RoomCore

/// A look at the worktrees of the Mac the tests run on. It only reads, and prints what the scan would offer.
/// `ROOM_REAL_PROJECTS` names project folders, separated by colons. The home is not searched for them, since that
/// could raise privacy prompts.
struct RealWorktreeCheckTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["ROOM_REAL_WORKTREES"] == "1"))
    func offersOnlyWhatGitIgnores() async throws {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let projects = (ProcessInfo.processInfo.environment["ROOM_REAL_PROJECTS"] ?? "")
            .split(separator: ":").map { URL(fileURLWithPath: String($0), isDirectory: true) }
        let clock = ContinuousClock()
        let start = clock.now
        let scan = await WorktreeBuildScanner.scan(home: home, projects: projects)
        print("scan seconds: \(Self.seconds(start.duration(to: clock.now)))")
        print("worktrees: \(scan.worktrees.count), unchecked: \(scan.unchecked)")

        for worktree in scan.worktrees {
            let free = worktree.builds.filter { $0.hold == nil }
            let held = worktree.builds.filter { $0.hold != nil }
            print("\n== \(worktree.tree.path)")
            print("tool: \(worktree.tool ?? "-"), branch: \(worktree.branch ?? "-"), in use: \(worktree.inUse)")
            print("offered \(free.reduce(0) { $0 + $1.bytes }), held \(held.reduce(0) { $0 + $1.bytes }), "
                  + "rest \(worktree.otherBytes)\(worktree.partial ? " (partial)" : "")")
            for build in worktree.builds {
                print("  \(build.hold.map { "held \($0)" } ?? "offered"): \(build.name) \(build.bytes) \(build.proof)")
                try await expectIgnoredAndUntracked(build, in: worktree.tree)
            }

            let linked = try #require(LinkedWorktree(worktree.tree, home: home.roomLexicallyNormalized))
            let asked = clock.now
            let ignored = await WorktreeGit.ignoredFolders(in: linked)
            print("git seconds: \(Self.seconds(asked.duration(to: clock.now)))")
            guard let ignored else {
                print("  Git gave no answer this time")
                continue
            }
            let listed = Set(worktree.builds.map(\.name))
            let proved = Set(WorktreeBuildCheck.proved(in: worktree.tree, ignored: ignored).map(\.name))
            // A folder inside another one listed here is already counted with it.
            let outer = ignored.sorted().filter { name in
                !listed.contains(name) && !(Array(listed) + ignored).contains { name.hasPrefix($0 + "/") }
            }
            for name in outer {
                let folder = worktree.tree.appendingPathComponent(name, isDirectory: true)
                let inside = worktree.builds.filter { $0.name.hasPrefix(name + "/") }.map(\.url.path)
                let size = DeveloperProjectScanner.measure(folder, maximumEntries: 1_500_000,
                    deadline: Date().addingTimeInterval(20), skipping: Set(inside))
                print("  not offered: \(name) \(size.bytes)\(size.partial ? " (partial)" : "")"
                      + (proved.contains(name) ? " (proved)" : "")
                      + (inside.isEmpty ? "" : " (besides the listed builds in it)"))
            }
        }
    }

    /// Git's own answer, asked about the folder itself: nothing in it is committed or waiting to be.
    private func expectIgnoredAndUntracked(_ build: WorktreeBuild, in tree: URL) async throws {
        #expect(build.url.path.hasPrefix(tree.path + "/"), "\(build.url.path) is outside its worktree")
        for question in [["ls-files", "-z"], ["ls-files", "--others", "--exclude-standard", "-z"]] {
            let answer = try await AgentCommand.run(URL(fileURLWithPath: "/usr/bin/git"),
                AgentGit.options + ["--no-lazy-fetch", "--literal-pathspecs"] + question + ["--", build.name], tree, 30)
            #expect(answer.status == 0)
            #expect(answer.data.isEmpty, "\(build.url.path) holds files Git doesn't ignore")
        }
    }

    private static func seconds(_ duration: Duration) -> String {
        String(format: "%.2f", duration / .seconds(1))
    }
}
#endif
