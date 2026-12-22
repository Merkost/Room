#if !ROOM_APP_STORE
import Darwin
import Foundation
import Synchronization
import Testing
@testable import RoomCore

@Suite("Worktree build scan")
struct WorktreeBuildScannerTests {
    private static let tag = Data("Signature: 8a477f597d28d172789f06886806bc55\n".utf8)
    /// Late enough that what a test has just written is free to go.
    private var later: Date { Date().addingTimeInterval(7_200) }

    /// A committed Node project whose worktrees ignore the folders these tests fill.
    private func project() async throws -> WorktreeFixture {
        let fixture = WorktreeFixture()
        try await fixture.start()
        try fixture.write("package.json", in: fixture.project)
        try fixture.write("src/main.js", in: fixture.project, Data(repeating: 2, count: 20_000))
        try await fixture.ignore(["node_modules/", ".cache/", "notes/", "data/", ".env"])
        return fixture
    }

    private func fill(_ path: String, in tree: URL, _ fixture: WorktreeFixture, bytes: Int = 1_200_000) throws {
        try fixture.write(path, in: tree, Data(repeating: 1, count: bytes))
    }

    private func scan(_ fixture: WorktreeFixture, skipping: [URL] = [], environment: [String: String] = [:],
                      now: Date? = nil) async -> WorktreeBuildScan {
        await WorktreeBuildScanner.scan(home: fixture.home, projects: [fixture.project],
                                        skipping: skipping.map(\.path), environment: environment, now: now ?? later)
    }

    private func setDate(_ date: Date, _ url: URL) throws {
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
    }

    @Test func aHomeOfWorktreesListsProvedIdleBuilds() async throws {
        let fixture = try await project()
        defer { fixture.remove() }
        let alpha = try await fixture.addWorktree(".t3/worktrees/shop/alpha", branch: "alpha")
        let beta = try await fixture.addWorktree(".t3/worktrees/shop/beta", branch: "beta")
        let dark = try await fixture.addWorktree("Project/.claude/worktrees/dark-mode", branch: "dark")
        for tree in [alpha, beta, dark] { try fill("node_modules/pkg/index.js", in: tree, fixture) }
        try fixture.write(".cache/x/CACHEDIR.TAG", in: alpha, Self.tag)
        try fill(".cache/x/blob", in: alpha, fixture)
        let now = later

        let found = await scan(fixture, now: now)

        #expect(found.unchecked == 0)
        #expect(found.scannedAt == now)
        // In the order of their paths.
        #expect(found.worktrees.map(\.tree.path) == [alpha, beta, dark].map(\.path).sorted())
        #expect(found.worktrees.map(\.name) == ["alpha", "beta", "dark-mode"])
        #expect(found.worktrees.map(\.project) == ["Project", "Project", "Project"])
        #expect(found.worktrees.map(\.branch) == ["alpha", "beta", "dark"])
        #expect(found.worktrees.map(\.tool) == ["T3 Code", "T3 Code", "Claude Code"])
        #expect(found.worktrees.allSatisfy { !$0.inUse && !$0.partial && $0.repository.path == fixture.project.path })
        let first = try #require(found.worktrees.first)
        #expect(first.builds.map(\.name) == [".cache/x", "node_modules"])
        #expect(first.builds.map(\.proof) == [.marker, .rule(.node)])
        #expect(first.builds.map(\.content) == [.mixed, .dependencies])
        #expect(first.builds.allSatisfy { $0.bytes >= 1_200_000 && $0.hold == nil })
        for build in found.worktrees.flatMap(\.builds) {
            let identity = try #require(FolderTrashEngine.identity(of: build.url))
            #expect(build.device == identity.device && build.inode == identity.inode)
        }

        // Read straight after they were written, the same folders wait.
        let fresh = await scan(fixture, now: Date())
        let holds = fresh.worktrees.flatMap(\.builds).map(\.hold)
        #expect(holds.count == 4)
        #expect(holds.allSatisfy { if case .written = $0 { true } else { false } })
    }

    @Test func whatNothingProvesIsNotListed() async throws {
        let fixture = try await project()
        defer { fixture.remove() }
        let tree = try await fixture.addWorktree(".t3/worktrees/shop/alpha", branch: "alpha")
        try fill("notes/todo.txt", in: tree, fixture)
        try fill("data/rows.csv", in: tree, fixture)
        try fill(".env", in: tree, fixture)

        let found = await scan(fixture)

        let worktree = try #require(found.worktrees.first)
        #expect(worktree.builds.isEmpty)
        #expect(worktree.otherBytes >= 3_600_000)
    }

    @Test func sizesAddUpToTheWorktree() async throws {
        let fixture = try await project()
        defer { fixture.remove() }
        let tree = try await fixture.addWorktree(".t3/worktrees/shop/alpha", branch: "alpha")
        try fill("node_modules/pkg/index.js", in: tree, fixture)
        try #require(link(tree.appendingPathComponent("node_modules/pkg/index.js").path,
                          tree.appendingPathComponent("node_modules/pkg/again.js").path) == 0)
        try fill(".cache/small/blob", in: tree, fixture, bytes: 300_000)
        try fixture.write(".cache/small/CACHEDIR.TAG", in: tree, Self.tag)
        try fill("notes/todo.txt", in: tree, fixture, bytes: 50_000)
        // Git's own pointer is not the worktree's work, so its date doesn't count.
        try setDate(Date(timeIntervalSince1970: 2_100_000_000), tree.appendingPathComponent(".git"))
        let newest = Date(timeIntervalSince1970: 2_000_000_000)
        try setDate(newest, tree.appendingPathComponent(".cache/small/blob"))

        let found = await scan(fixture)

        let worktree = try #require(found.worktrees.first)
        #expect(worktree.builds.map(\.name) == ["node_modules"])
        let whole = DeveloperProjectScanner.measure(tree, maximumEntries: 10_000, deadline: .distantFuture,
                                                    skipping: [tree.appendingPathComponent(".git").path])
        #expect(!whole.partial && !whole.shared)
        #expect(worktree.builds.reduce(0) { $0 + $1.bytes } + worktree.otherBytes == whole.bytes)
        #expect(worktree.otherBytes >= 370_000)
        // The newest date is in a build too small to be listed.
        #expect(worktree.lastChanged == newest)
    }

    @Test func aBusyWorktreeHoldsEveryBuild() async throws {
        let fixture = try await project()
        defer { fixture.remove() }
        let busy = try await fixture.addWorktree(".t3/worktrees/shop/alpha", branch: "alpha")
        let idle = try await fixture.addWorktree(".t3/worktrees/shop/beta", branch: "beta")
        for tree in [busy, idle] { try fill("node_modules/pkg/index.js", in: tree, fixture) }
        try fixture.write(".cache/x/CACHEDIR.TAG", in: busy, Self.tag)
        try fill(".cache/x/blob", in: busy, fixture)

        let tail = Process()
        tail.executableURL = URL(fileURLWithPath: "/usr/bin/tail")
        tail.arguments = ["-f", busy.appendingPathComponent("src/main.js").path]
        tail.currentDirectoryURL = fixture.home
        let printed = Pipe()
        tail.standardOutput = printed
        try tail.run()
        defer {
            tail.terminate()
            tail.waitUntilExit()
        }
        // tail prints the file only once it has it open.
        _ = printed.fileHandleForReading.availableData

        let found = await scan(fixture)

        #expect(found.worktrees.map(\.inUse) == [true, false])
        #expect(found.worktrees.first?.builds.map(\.hold) == [.inUse, .inUse])
        #expect(found.worktrees.last?.builds.map(\.hold) == [nil])
    }

    @Test func aDeletedRepositoryIsNotListedAndABrokenOneIsUnchecked() async throws {
        let fixture = try await project()
        defer { fixture.remove() }
        let broken = try await fixture.addWorktree(".t3/worktrees/shop/broken", branch: "broken")
        try await fixture.addWorktree(".t3/worktrees/shop/whole", branch: "whole")
        let admin = try #require(LinkedWorktree(broken, home: fixture.home)).admin
        try Data("not an index".utf8).write(to: admin.appendingPathComponent("index"))

        let gone = fixture.home.appendingPathComponent("Gone", isDirectory: true)
        try FileManager.default.createDirectory(at: gone, withIntermediateDirectories: true)
        try await fixture.git(["init", "--initial-branch=main"], in: gone)
        try await fixture.git(["-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid",
                               "commit", "--allow-empty", "-m", "Start"], in: gone)
        try await fixture.git(["worktree", "add", "-b", "lost",
                               fixture.home.appendingPathComponent(".t3/worktrees/shop/lost").path], in: gone)
        try FileManager.default.removeItem(at: gone)

        // A repository of its own that only happens to be kept among worktrees.
        let clone = fixture.home.appendingPathComponent(".t3/worktrees/shop/clone", isDirectory: true)
        try FileManager.default.createDirectory(at: clone, withIntermediateDirectories: true)
        try await fixture.git(["init"], in: clone)

        let found = await scan(fixture)

        #expect(found.worktrees.map(\.name) == ["whole"])
        #expect(found.unchecked == 1)
    }

    @Test func aWorktreeTwoPlacesHoldIsListedOnce() async throws {
        let fixture = try await project()
        defer { fixture.remove() }
        try await fixture.addWorktree(".worktrees/worktrees/alpha", branch: "alpha")

        let found = await scan(fixture, environment: ["CODEX_HOME": fixture.home.appendingPathComponent(".worktrees").path])

        #expect(found.worktrees.map(\.name) == ["alpha"])
        #expect(found.worktrees.map(\.tool) == ["Codex"])
    }

    @Test func skippedPlacesAreNotRead() async throws {
        let fixture = try await project()
        defer { fixture.remove() }
        let kept = try await fixture.addWorktree(".t3/worktrees/shop/alpha", branch: "alpha")
        let worktree = try await fixture.addWorktree(".t3/worktrees/shop/beta", branch: "beta")
        try await fixture.addWorktree(".worktrees/gamma", branch: "gamma")
        let place = fixture.home.appendingPathComponent(".worktrees", isDirectory: true)
        try fill("node_modules/pkg/index.js", in: kept, fixture)
        try fill("notes/todo.txt", in: kept, fixture)
        try fixture.write(".cache/x/CACHEDIR.TAG", in: kept, Self.tag)
        try fill(".cache/x/blob", in: kept, fixture)
        try fill(".cache/x/inner/blob", in: kept, fixture)

        let all = await scan(fixture)
        let before = try #require(all.worktrees.first { $0.name == "alpha" })
        for url in [worktree, place] {
            try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: url.path)
        }
        defer {
            for url in [worktree, place] {
                try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
            }
        }
        // Without the rules Room tries to open them, and says it couldn't.
        #expect(await scan(fixture).unchecked > 0)

        let found = await scan(fixture, skipping: [
            worktree, place, kept.appendingPathComponent("node_modules"), kept.appendingPathComponent("notes"),
            kept.appendingPathComponent(".cache/x/inner"),
        ])

        #expect(found.unchecked == 0)
        #expect(found.worktrees.map(\.name) == ["alpha"])
        let after = try #require(found.worktrees.first)
        #expect(after.builds.map(\.name) == [".cache/x"])
        let cache = try #require(before.builds.first { $0.name == ".cache/x" })
        #expect((after.builds.first?.bytes ?? .max) <= cache.bytes - 1_200_000)
        #expect(after.otherBytes <= before.otherBytes - 1_200_000)
        #expect(!after.partial)
    }

    @Test func smallBuildsAreLeftOut() async throws {
        let fixture = try await project()
        defer { fixture.remove() }
        let tree = try await fixture.addWorktree(".t3/worktrees/shop/alpha", branch: "alpha")
        try fill("node_modules/pkg/index.js", in: tree, fixture, bytes: 1_100_000)
        try fixture.write(".cache/x/CACHEDIR.TAG", in: tree, Self.tag)
        try fill(".cache/x/blob", in: tree, fixture, bytes: 900_000)

        let found = await scan(fixture)

        let worktree = try #require(found.worktrees.first)
        #expect(worktree.builds.map(\.name) == ["node_modules"])
        #expect(worktree.otherBytes >= 900_000)
    }

    @Test func stoppingReturnsWhatWasRead() async throws {
        let fixture = try await project()
        defer { fixture.remove() }
        for index in 1...6 {
            let tree = try await fixture.addWorktree(".t3/worktrees/shop/tree\(index)", branch: "tree\(index)")
            try fill("node_modules/pkg/index.js", in: tree, fixture)
        }
        let complete = await scan(fixture)
        let now = complete.scannedAt
        let reported = Mutex<[Int]>([])

        let stopped = await Task {
            await WorktreeBuildScanner.scan(home: fixture.home, projects: [fixture.project], environment: [:],
                                            now: now) { done in
                reported.withLock { $0.append(done) }
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }.value

        #expect(!stopped.worktrees.isEmpty)
        #expect(stopped.worktrees.count < 6)
        #expect(stopped.worktrees.allSatisfy { complete.worktrees.contains($0) })
        #expect(reported.withLock { $0 } == Array(1...stopped.worktrees.count))
        #expect(stopped.unchecked == 0)
    }
}
#endif
