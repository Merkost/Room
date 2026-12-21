#if !ROOM_APP_STORE
import Darwin
import Foundation
import Synchronization
import Testing
@testable import RoomCore

@Suite("Worktree asset sharing")
struct CopyShareWorktreeTests {
    private struct Fixture {
        let home = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("RoomShareGit-\(UUID())", isDirectory: true)
        var project: URL { home.appendingPathComponent("Project", isDirectory: true) }
        var root: URL { home.appendingPathComponent(".t3/worktrees/Project", isDirectory: true) }
        var first: URL { root.appendingPathComponent("one", isDirectory: true) }
        var second: URL { root.appendingPathComponent("two", isDirectory: true) }
        var engine: CopySharing { CopySharing(home: home, records: home.appendingPathComponent("records")) }
        let image = "Screens/Red sky.png"
        let font = "Regular.woff2"
        func remove() { try? FileManager.default.removeItem(at: home) }

        @discardableResult
        func git(_ arguments: [String], in cwd: URL) async throws -> String {
            let result = try await AgentCommand.run(URL(fileURLWithPath: "/usr/bin/git"),
                AgentGit.options + arguments, cwd, 15)
            try #require(result.status == 0, "Fixture Git failed for \(arguments.first ?? "")")
            return result.text
        }

        func setup() async throws {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: project.appendingPathComponent("Screens"),
                                                    withIntermediateDirectories: true)
            try await git(["init", "--initial-branch=main"], in: project)
            for (i, name) in [image, font, "Source.swift", "Small.jpg", ".hidden.png"].enumerated() {
                let length = name == "Small.jpg" ? 8192 : 131_072
                try Data(repeating: UInt8(i + 1), count: length).write(to: project.appendingPathComponent(name))
            }
            try await git(["add", "."], in: project)
            try await git(["-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid",
                           "commit", "-m", "Images and fonts"], in: project)
            for tree in [first, second] {
                try await git(["worktree", "add", "-b", tree.lastPathComponent, tree.path], in: project)
                try Data(repeating: 7, count: 90_000).write(to: tree.appendingPathComponent("Untracked.png"))
            }
        }

        func scan() async -> ExactCopyReport {
            await engine.worktreeScan(in: root)
        }
    }

    @Test func onlyMatchingCleanAssetsCanBeSharedAndNeverTrashed() async throws {
        let f = Fixture()
        defer { f.remove() }
        try await f.setup()
        let unmanaged = await ExactCopyScanner.scan(in: f.root)
        #expect(await f.engine.plan(in: f.root, groups: unmanaged.groups).pairs.isEmpty)
        let report = await f.scan()
        #expect(!report.incomplete)
        #expect(report.groups.count == 2)
        #expect(Set(report.groups.flatMap(\.files).map(\.url.lastPathComponent)) == ["Red sky.png", f.font])
        for group in report.groups {
            let last = try #require(group.files.last)
            #expect(group.requests(keeping: group.id, selected: [last.url]).isEmpty)
        }
        let plan = await f.engine.plan(in: f.root, groups: report.groups)
        #expect(plan.pairs.count == 2)
        let primary = f.project.appendingPathComponent(f.image)
        let inode = readSortStat(primary.path)?.st_ino
        let result = await f.engine.share(plan, selected: Set(plan.pairs.map(\.id)))
        #expect(result.shared == 2 && result.skipped == 0 && result.recovery == nil)
        for tree in [f.first, f.second] {
            let status = try await f.git(["status", "--porcelain", "-uno"], in: tree)
            #expect(status.isEmpty)
        }
        #expect(readSortStat(primary.path)?.st_ino == inode)
        let again = await f.scan()
        let repeated = await f.engine.plan(in: f.root, groups: again.groups)
        #expect(repeated.pairs.isEmpty && repeated.alreadyShared == 2)
        let counts = Mutex<[Int]>([])
        let savings = await f.engine.worktreeScan(in: f.root, purpose: .findSavings) { count in
            counts.withLock { $0.append(count) }
        }
        #expect(counts.withLock { $0.last } == savings.inspectedAssets)
        #expect(savings.inspectedAssets > 0)
        #expect(savings.groups.isEmpty && !savings.incomplete)

        // A new private copy can share with an already shared original.
        let third = f.root.appendingPathComponent("third", isDirectory: true)
        try await f.git(["worktree", "add", "-b", "third", third.path], in: f.project)
        let more = await f.engine.worktreeScan(in: f.root, purpose: .findSavings)
        let additions = await f.engine.plan(in: f.root, groups: more.groups)
        #expect(additions.pairs.count == 2)
        #expect(additions.pairs.allSatisfy { $0.id.path.hasPrefix(third.path + "/") })
    }

    @Test func matchingUncommittedBytesAndStagedChangesAreExcluded() async throws {
        let f = Fixture()
        defer { f.remove() }
        try await f.setup()
        for tree in [f.first, f.second] {
            let altered = Data(repeating: 42, count: 131_072)
            try altered.write(to: tree.appendingPathComponent(f.image))
            try altered.write(to: tree.appendingPathComponent(f.font))
            try await f.git(["add", f.font], in: tree)
        }
        let report = await f.scan()
        #expect(report.groups.isEmpty)
    }

    @Test func worktreeSettingsAreInspectedIndividuallyAndChangesInvalidateReview() async throws {
        let f = Fixture()
        defer { f.remove() }
        try await f.setup()
        try await f.git(["config", "extensions.worktreeConfig", "true"], in: f.project)
        let plain = await f.scan()
        #expect(plain.groups.count == 2 && !plain.incomplete)
        try await f.git(["config", "--worktree", "user.name", "Fixture"], in: f.first)
        try await f.git(["config", "--worktree", "core.sparseCheckout", "false"], in: f.first)
        let reviewed = await f.scan()
        let plan = await f.engine.plan(in: f.root, groups: reviewed.groups)
        #expect(plan.pairs.count == 2)
        try await f.git(["config", "--worktree", "user.email", "example@example.invalid"], in: f.second)
        #expect(await f.engine.share(plan, selected: Set(plan.pairs.map(\.id))).skipped == 2)
        try await f.git(["config", "--worktree", "filter.fixture.clean", "/usr/bin/false"], in: f.second)
        #expect(await f.scan().groups.isEmpty)
    }

    @Test func activityAndGitChangesInvalidateBothEndsAfterReview() async throws {
        let f = Fixture()
        defer { f.remove() }
        try await f.setup()
        let report = await f.scan()
        let plan = await f.engine.plan(in: f.root, groups: report.groups)
        let pair = try #require(plan.pairs.first)
        let before = readSortStat(pair.id.path)?.st_ino
        let held = try FileHandle(forReadingFrom: f.second.appendingPathComponent("Source.swift"))
        #expect(await f.scan().groups.isEmpty)
        #expect(await f.engine.share(plan, selected: [pair.id]).skipped == 1)
        try held.close()
        try await f.git(["worktree", "lock", f.first.path], in: f.project)
        #expect(await f.scan().groups.isEmpty)
        #expect(await f.engine.share(plan, selected: [pair.id]).skipped == 1)
        try await f.git(["worktree", "unlock", f.first.path], in: f.project)
        try await f.git(["add", "Untracked.png"], in: f.second)
        #expect(await f.engine.share(plan, selected: [pair.id]).skipped == 1)
        #expect(readSortStat(pair.id.path)?.st_ino == before)
    }

    @Test func exclusionsApplyBeforeReadingAndNoOtherHiddenFolderIsAuthorized() async throws {
        let f = Fixture()
        defer { f.remove() }
        try await f.setup()
        let protected = [RoomProtectionPath(f.first.path)]
        #expect(await f.engine.worktreeScan(in: f.root, protecting: protected).groups.isEmpty)
        #expect(await f.engine.worktreeScan(in: f.home).groups.isEmpty)
        let top = f.root.deletingLastPathComponent()
        let groups = await f.engine.worktreeScan(in: top).groups
        #expect(groups.count == 2)
        #expect(await f.engine.plan(in: f.home, groups: groups).pairs.isEmpty)
        let fake = f.home.appendingPathComponent(".other/worktrees")
        try FileManager.default.createDirectory(at: fake.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: fake, withDestinationURL: top)
        #expect(await f.engine.worktreeScan(in: fake).groups.isEmpty)
        try FileManager.default.removeItem(at: f.first.appendingPathComponent(".git"))
        try FileManager.default.createSymbolicLink(at: f.first.appendingPathComponent(".git"),
                                                 withDestinationURL: f.second.appendingPathComponent(".git"))
        #expect(await f.scan().groups.isEmpty)
    }
}
#endif
