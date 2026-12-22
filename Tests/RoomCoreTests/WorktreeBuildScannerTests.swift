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
        defer { WorktreeFixture.end(tail) }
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

        // Relative links are refused.
        let relative = try await fixture.addWorktree(".t3/worktrees/shop/relative", branch: "relative")
        try Data("gitdir: ../../../../Project/.git/worktrees/relative\n".utf8)
            .write(to: relative.appendingPathComponent(".git"))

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

    /// Every tick the scan offers has to be one the move would take.
    private func expectMovable(_ scan: WorktreeBuildScan, _ fixture: WorktreeFixture, now: Date) async {
        for worktree in scan.worktrees {
            let origin = WorktreeOrigin(tree: worktree.tree, repository: worktree.repository)
            for build in worktree.builds where build.hold == nil {
                let problem = await WorktreeBuildCheck.problem(build.url, worktree: origin, home: fixture.home,
                                                               environment: [:], now: now)
                #expect(problem == nil, "\(build.url.path)")
            }
        }
    }

    @Test func placesInsideProjectsComeFromTheRepositorysRoot() async throws {
        let fixture = try await project()
        defer { fixture.remove() }
        let web = fixture.project.appendingPathComponent("web", isDirectory: true)
        let api = fixture.project.appendingPathComponent("api", isDirectory: true)
        for folder in [web, api] { try fixture.write("package.json", in: folder) }
        try await fixture.commit("Two apps")
        let claude = try await fixture.addWorktree("Project/.claude/worktrees/one", branch: "one")
        let plain = try await fixture.addWorktree("Project/.worktrees/two", branch: "two")
        // The move takes nothing from here, so the scan doesn't offer it.
        let inner = try await fixture.addWorktree("Project/web/.claude/worktrees/inner", branch: "inner")
        // Nor from a folder that is in no repository.
        let loose = fixture.home.appendingPathComponent("Loose", isDirectory: true)
        try fixture.write("package.json", in: loose)
        let astray = try await fixture.addWorktree("Loose/.worktrees/astray", branch: "astray")
        for tree in [claude, plain, inner, astray] { try fill("node_modules/pkg/index.js", in: tree, fixture) }
        let now = later

        for projects in [[web], [web, api], [web, api, fixture.project, loose]] {
            let found = await WorktreeBuildScanner.scan(home: fixture.home, projects: projects, environment: [:], now: now)
            #expect(found.worktrees.map(\.name) == ["one", "two"])
            #expect(found.worktrees.map(\.tool) == ["Claude Code", nil])
            await expectMovable(found, fixture, now: now)
        }
        let outside = await WorktreeBuildScanner.scan(home: fixture.home, projects: [loose], environment: [:], now: now)
        #expect(outside.worktrees.isEmpty && outside.unchecked == 0)
    }

    @Test func aRepositorysRootIsTheNearestFolderWithItsOwnGitFolder() async throws {
        let fixture = try await project()
        defer { fixture.remove() }
        let files = FileManager.default
        func folder(_ path: String) throws -> URL {
            let url = fixture.home.appendingPathComponent(path, isDirectory: true)
            try files.createDirectory(at: url, withIntermediateDirectories: true)
            return url
        }
        func roots(_ projects: [URL]) -> [String] {
            WorktreePlaces.repositories(holding: projects, home: fixture.home).map(\.path)
        }
        let deep = try folder("Project/apps/web")
        #expect(roots([deep, fixture.project]) == [fixture.project.path, fixture.project.path])
        #expect(roots([try folder("Loose/app")]) == [])
        // A linked worktree only points at its repository.
        let tree = try await fixture.addWorktree("Project/.worktrees/two", branch: "two")
        #expect(roots([tree]) == [fixture.project.path])
        // Nothing is followed to a repository.
        let link = try folder("Elsewhere").appendingPathComponent("link", isDirectory: true)
        try files.createSymbolicLink(at: link, withDestinationURL: fixture.project)
        #expect(roots([link]) == [])
        // Neither the home itself nor anything above or beside it is looked at.
        _ = try folder(".git")
        #expect(roots([fixture.home, fixture.home.deletingLastPathComponent(), try folder("Loose/app")]) == [])
    }

    @Test func gitIsAskedAFewAtATimeAndAnswersKeepTheirOrder() async {
        let running = Mutex((now: 0, most: 0))
        let found = await WorktreeBuildScanner.answers(Array(0..<12), atOnce: 4, until: .distantFuture) { item in
            running.withLock { $0.now += 1; $0.most = max($0.most, $0.now) }
            // The later the item, the sooner it answers.
            try? await Task.sleep(for: .milliseconds((12 - item) * 5))
            running.withLock { $0.now -= 1 }
            return item == 5 ? nil : item * 10
        }
        #expect(found.answers == (0..<12).map { $0 == 5 ? nil : $0 * 10 })
        #expect(found.missed == 1)
        #expect(running.withLock { $0.most } == 4)
    }

    @Test func afterTheTimeIsUpNothingMoreIsAsked() async {
        let asked = Mutex<[Int]>([])
        let until = Date().addingTimeInterval(0.2)
        let found = await WorktreeBuildScanner.answers(Array(0..<10), atOnce: 2, until: until) { item in
            asked.withLock { $0.append(item) }
            try? await Task.sleep(for: .milliseconds(300))
            return item
        }
        #expect(asked.withLock { $0.sorted() } == [0, 1])
        #expect(found.answers == [0, 1] + Array(repeating: nil, count: 8))
        #expect(found.missed == 8)
    }

    @Test func cancellingAsksNothingMore() async {
        let asked = Mutex(0)
        let found = Task {
            await WorktreeBuildScanner.answers(Array(0..<10), atOnce: 4, until: .distantFuture) { item -> Int? in
                asked.withLock { $0 += 1 }
                try? await Task.sleep(for: .seconds(5))
                return Task.isCancelled ? nil : item
            }
        }
        let start = ContinuousClock.now
        try? await Task.sleep(for: .milliseconds(200))
        found.cancel()
        let result = await found.value
        #expect(ContinuousClock.now - start < .seconds(2))
        #expect(asked.withLock { $0 } == 4)
        // Cut off by the stop, so not counted as worktrees Room couldn't check.
        #expect(result.missed == 0)
        #expect(result.answers.allSatisfy { $0 == nil })
    }

    /// Outside a build the worktree's size is a lower bound; inside one the build waits.
    @Test(arguments: ["notes/locked", "node_modules/locked"])
    func aFolderThatCannotBeReadIsSaid(_ path: String) async throws {
        let fixture = try await project()
        defer { fixture.remove() }
        let tree = try await fixture.addWorktree(".t3/worktrees/shop/alpha", branch: "alpha")
        try fill("node_modules/pkg/index.js", in: tree, fixture)
        try fill("notes/todo.txt", in: tree, fixture)
        try fill(path + "/blob", in: tree, fixture)
        let locked = tree.appendingPathComponent(path, isDirectory: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: locked.path) }

        let found = await scan(fixture)

        #expect(found.unchecked == 0)
        let worktree = try #require(found.worktrees.first)
        let inside = path.hasPrefix("node_modules")
        #expect(worktree.builds.map(\.name) == ["node_modules"])
        #expect(worktree.builds.map(\.hold) == [inside ? .unread : nil])
        #expect(worktree.partial == !inside)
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
