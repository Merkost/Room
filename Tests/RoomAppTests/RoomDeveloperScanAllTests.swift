import Foundation
import Synchronization
import Testing
@testable import RoomApp
@testable import RoomCore

@Suite("Developer: one scan reads everything") @MainActor
struct RoomDeveloperScanAllTests {
    @Test("One scan from any section reads every section that has a folder")
    func oneScanReadsEverySection() async throws {
        let fixture = try ScanAllFixture()
        defer { fixture.remove() }
        let scopes = Mutex<[DeveloperResourcesScope]>([])
        let model = fixture.model { request, _ in
            scopes.withLock { $0.append(request.scope) }
            return ScanAllFixture.report()
        }
        for role in [RoomDeveloperFolderRole.project, .android, .gradle, .codex] { model.attach(role: role, to: fixture.folderID) }

        model.scan()
        try await wait { !model.isScanning }

        #expect(scopes.withLock { $0 } == [.review, .devices, .toolStorage, .aiTools])
        #expect(model.report != nil)
        #expect(model.devicesReport != nil)
        #expect(model.storageReport != nil)
        #expect(model.aiToolsReport != nil)
        #expect(model.progress == "Review complete")
    }

    @Test("A section with no folder is skipped, and the scan is offered from every section")
    func sectionsWithoutFoldersAreSkipped() async throws {
        let fixture = try ScanAllFixture()
        defer { fixture.remove() }
        let scopes = Mutex<[DeveloperResourcesScope]>([])
        let model = fixture.model { request, _ in
            scopes.withLock { $0.append(request.scope) }
            return ScanAllFixture.report()
        }
        #expect(!model.canScan)
        #expect(!model.hasScannableFolders)
        model.attach(role: .codex, to: fixture.folderID)
        #expect(model.canScan)

        model.scan()
        try await wait { !model.isScanning }

        #expect(scopes.withLock { $0 } == [.aiTools])
        #expect(model.report == nil)
        #expect(model.aiToolsReport != nil)
    }

    @Test("Stop ends the whole scan, not just the section being read")
    func stopSkipsTheRemainingSections() async throws {
        let fixture = try ScanAllFixture()
        defer { fixture.remove() }
        let gate = ScanAllGate()
        let scopes = Mutex<[DeveloperResourcesScope]>([])
        let model = fixture.model { request, _ in
            scopes.withLock { $0.append(request.scope) }
            await gate.wait()
            return ScanAllFixture.report(cancelled: Task.isCancelled)
        }
        for role in [RoomDeveloperFolderRole.project, .android, .codex] { model.attach(role: role, to: fixture.folderID) }

        model.scan()
        try await wait { scopes.withLock { $0.count } == 1 }
        model.stop()
        await gate.open()
        try await wait { !model.isScanning }

        #expect(scopes.withLock { $0 } == [.review])
        #expect(model.report?.cancelled == true)
        #expect(model.devicesReport == nil)
        #expect(model.aiToolsReport == nil)
        #expect(model.progress == "Stopped · partial review")
    }

    @Test("Worktrees start and stop with the same scan")
    func worktreesJoinTheScan() async throws {
        let fixture = try ScanAllFixture()
        defer { fixture.remove() }
        let worktrees = ScanAllWorktrees()
        let model = fixture.model { _, _ in ScanAllFixture.report() }
        model.worktrees = worktrees
        #expect(model.canScan)
        #expect(!model.hasScannableFolders)

        model.scan()

        #expect(worktrees.scans == 1)
        #expect(model.isScanning)
        #expect(model.progress == "Scanning agent worktrees…")
        model.scan()
        #expect(worktrees.scans == 1)
        model.stop()
        #expect(worktrees.stops == 1)
        try await wait { !model.isScanning }
    }

    @Test("The scan, and its activity pill, last until the worktrees are read too")
    func scanOutlastsTheFolderParts() async throws {
        let fixture = try ScanAllFixture()
        defer { fixture.remove() }
        let worktrees = ScanAllWorktrees()
        let center = RoomActivityCenter()
        let model = fixture.model(activityCenter: center) { _, _ in ScanAllFixture.report() }
        model.worktrees = worktrees
        model.attach(role: .project, to: fixture.folderID)

        model.scan()
        try await wait { model.report != nil && model.progress == "Scanning agent worktrees…" }
        #expect(model.isScanning)
        #expect(showsDeveloperScan(center))

        #expect(model.scanTiles.map(\.title) == ["Projects", "Worktrees"])
        #expect(model.scanTiles.map(\.state) == [.done, .reading(fraction: nil)])

        worktrees.measuredBytes = 9_000_000_000
        worktrees.finish()
        try await wait { !model.isScanning }
        #expect(model.scanTiles.last?.value == RoomFormat.gb(9_000_000_000))
        #expect(model.progress == "Review complete")
        #expect(!showsDeveloperScan(center))
    }

    @Test("A running remote check or move holds the scan back instead of silently skipping worktrees")
    func busyWorktreesHoldTheScan() throws {
        let fixture = try ScanAllFixture()
        defer { fixture.remove() }
        let worktrees = ScanAllWorktrees()
        let model = fixture.model { _, _ in ScanAllFixture.report() }
        model.worktrees = worktrees
        model.attach(role: .project, to: fixture.folderID)
        worktrees.isBusy = true

        #expect(!model.canScan)
        model.scan()
        #expect(!model.isScanning)
        #expect(worktrees.scans == 0)
    }

    @Test("Approving another folder mid-scan keeps the scan; losing a folder it reads ends it")
    func unrelatedApprovalKeepsTheScan() async throws {
        let fixture = try ScanAllFixture()
        defer { fixture.remove() }
        let gate = ScanAllGate()
        let model = fixture.model { _, _ in
            await gate.wait()
            return ScanAllFixture.report()
        }
        model.attach(role: .project, to: fixture.folderID)
        model.scan()

        let other = fixture.root.appendingPathComponent("other", isDirectory: true)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        _ = try fixture.access.remember(other)
        model.accessChanged()
        #expect(model.isScanning)

        fixture.access.forget(id: fixture.folderID)
        model.accessChanged()
        #expect(!model.isScanning)
        #expect(model.scanParts.isEmpty)
        await gate.open()
    }

    #if !ROOM_APP_STORE
    @Test("The whole scan waits for asset comparison and Stop discards late results")
    func assetComparisonLifecycle() async throws {
        let fixture = try ScanAllFixture()
        defer { fixture.remove() }
        let gate = ScanAllGate()
        let calls = Mutex(0)
        let (model, folders) = fixture.sharingModel()
        let sharing = RoomDeveloperSharing(folders: folders) { _, _, _, progress in
            calls.withLock { $0 += 1 }
            progress(316)
            await gate.wait()
            return RoomDeveloperAssets(incomplete: true)
        }
        model.attachSharing(sharing)
        model.scanForBuilds()
        try await wait { !model.isScanning }
        #expect(calls.withLock { $0 } == 0)
        #expect(sharing.state == nil)
        model.scanForBuilds()
        #expect(model.isScanning && sharing.state == nil)
        model.scan()
        #expect(sharing.state == .waiting)
        try await wait { sharing.state == .reading && model.progress.contains("316") }
        #expect(model.isScanning)
        #expect(model.scanTiles.last?.isReading == true)
        model.setComparesWorktreeAssets(false)
        #expect(model.comparesWorktreeAssets)
        model.scan()
        model.stop()
        await gate.open()
        try await wait { !model.isScanning }
        #expect(calls.withLock { $0 } == 1)
        #expect(sharing.state == .stopped && model.sharedAssets == nil)
        model.scan()
        try await wait { !model.isScanning }
        #expect(calls.withLock { $0 } == 2)
        #expect(model.sharedAssets?.incomplete == true)
        #expect(model.scanProblem != nil && model.progress == "Partial review")
        #expect(model.scanTiles.last?.state == .done)
        model.setComparesWorktreeAssets(false)
        #expect(sharing.state == nil && model.sharedAssets == nil)
        #expect(!fixture.sharingModel().0.comparesWorktreeAssets)
        model.scan()
        try await wait { !model.isScanning }
        #expect(calls.withLock { $0 } == 2 && model.scanProblem == nil)
        model.setComparesWorktreeAssets(true)
        model.scan()
        try await wait { !model.isScanning }
        #expect(calls.withLock { $0 } == 3)
    }

    @Test("Managed roots are bounded, deduplicated and protected before scanning")
    func managedRoots() async throws {
        let fixture = try ScanAllFixture()
        defer { fixture.remove() }
        let project = fixture.root.appendingPathComponent("App", isDirectory: true)
        for path in [".codex/worktrees", ".t3/worktrees", ".claude/worktrees", "App/.worktrees",
                     "App/.claude/worktrees", "App/.t3/worktrees", "App/.other/worktrees"] {
            try FileManager.default.createDirectory(at: fixture.root.appendingPathComponent(path), withIntermediateDirectories: true)
        }
        let (model, folders) = fixture.sharingModel()
        let protected = RoomProtectionPath(fixture.root.appendingPathComponent(".CODEX").path)
        let roots = await folders.worktreeShortcuts(projects: [project, project, fixture.root], protecting: [protected])
        #expect(roots.map { String($0.url.path.dropFirst(fixture.root.standardizedFileURL.path.count + 1)) } ==
            [".t3/worktrees", ".claude/worktrees", "App/.worktrees", "App/.claude/worktrees"])
        let second = fixture.root.appendingPathComponent("Personal/App", isDirectory: true)
        try FileManager.default.createDirectory(at: second.appendingPathComponent(".worktrees"), withIntermediateDirectories: true)
        let both = await folders.worktreeShortcuts(projects: [project, second], protecting: [protected])
        #expect(both.count == roots.count + 1)
        #expect(Set(both.map(\.title)).count == both.count)
        let wrong = RoomFolderTrashModel(home: project, directory: project.appendingPathComponent("records"))
        model.attachSharing(RoomDeveloperSharing(folders: wrong))
        #expect(model.sharing == nil)
        let skipped = try #require(model.automaticLocations.first { $0.folder.url.lastPathComponent == ".codex" })
        model.skip(skipped)
        #expect(model.sharingProtections.contains(protected))
    }

    @Test("Developer finds Git-clean savings, changes nothing and forgets stale plans")
    func worktreeAssetReview() async throws {
        let fixture = try ScanAllFixture()
        defer { fixture.remove() }
        let (model, folders) = fixture.sharingModel()
        let project = fixture.root.appendingPathComponent("Sample")
        let root = fixture.root.appendingPathComponent(".t3/worktrees/Sample")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        func git(_ arguments: [String]) async throws {
            let result = try await AgentCommand.run(URL(fileURLWithPath: "/usr/bin/git"),
                AgentGit.options + arguments, project, 20)
            try #require(result.status == 0)
        }
        try await git(["init", "--initial-branch=main"])
        let name = "Screen.png"
        let bytes = Data(repeating: 0x6A, count: 163_840)
        try bytes.write(to: project.appendingPathComponent(name))
        try await git(["add", name])
        try await git(["-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", "commit", "-m", "Asset"])
        let trees = ["first", "second"].map { root.appendingPathComponent($0) }
        for tree in trees { try await git(["worktree", "add", "-b", tree.lastPathComponent, tree.path]) }
        let copies = trees.map { $0.appendingPathComponent(name) }
        let before = copies.map { readSortStat($0.path)?.st_ino }
        let ignore = RoomIgnoreStore(state: RoomStateStore(directory: fixture.root.appendingPathComponent("State")))
        model.ignoreStore = ignore
        folders.ignoreStore = ignore
        model.attachSharing(RoomDeveloperSharing(folders: folders))
        model.scan()
        try await wait { !model.isScanning }
        let first = try #require(model.sharedAssets)
        #expect(first.copies == 1 && first.bytes > 0)
        #expect(model.worktreeSavings == first.bytes)
        #expect(first.opportunities.first?.location.title == "T3 worktrees")
        #expect(model.headline.total == 0 && model.selectedBuildBytes == 0)
        #expect(folders.activity.isEmpty)
        #expect(copies.map { readSortStat($0.path)?.st_ino } == before)
        let ids = try await ignore.add([(url: trees[0], accessFolderID: nil)])
        #expect(model.sharedAssets == nil)
        model.scan()
        try await wait { !model.isScanning }
        #expect(model.sharedAssets?.opportunities.isEmpty == true)
        try await ignore.remove(ids)

        // Two managed locations for the same repository must produce independent reviews.
        try await git(["worktree", "add", "-b", "extra", root.appendingPathComponent("extra").path])
        let other = fixture.root.appendingPathComponent(".codex/worktrees/Sample")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        for branch in ["third", "fourth"] {
            try await git(["worktree", "add", "-b", branch, other.appendingPathComponent(branch).path])
        }
        model.scan()
        try await wait { !model.isScanning }
        let reviews = try #require(model.sharedAssets?.opportunities)
        #expect(reviews.count == 2 && model.sharedAssets?.copies == 3)
        let t3 = try #require(reviews.first { $0.location.title == "T3 worktrees" })
        let second = try #require(reviews.first { $0.location.title == "Codex worktrees" })
        let plan = t3.review.plan
        #expect(RoomShareSelection().ids.isEmpty)
        let selected = try #require(plan.pairs.first)
        #expect(selected.project?.path == project.path && selected.worktree != nil)
        let result = await folders.share(plan, selected: [selected.id], protected: model.sharingProtections)
        let outcome = try #require(result)
        #expect(outcome.shared == 1)
        #expect(model.sharedAssets == nil && folders.activity.isEmpty)
        model.sharing?.finish(t3, outcome: outcome, selected: [selected.id], protecting: model.sharingProtections)
        try await wait { model.sharing?.isRefreshing == false }
        let remaining = try #require(model.sharedAssets)
        #expect(remaining.copies == 2 && remaining.opportunities.contains { $0.id == second.id })
        let refreshed = try #require(remaining.opportunities.first { $0.location.title == "T3 worktrees" })
        #expect(refreshed.id != t3.id && refreshed.review.plan.pairs.map(\.id) == plan.pairs.dropFirst().map(\.id))
        #expect(remaining.bytes == second.bytes + t3.bytes - selected.bytes)
        let rest = refreshed.review.plan
        let more = await folders.share(rest, selected: Set(rest.pairs.map(\.id)), protected: model.sharingProtections)
        let complete = try #require(more)
        #expect(complete.shared == 1)
        model.sharing?.finish(refreshed, outcome: complete, selected: Set(rest.pairs.map(\.id)), protecting: model.sharingProtections)
        #expect(model.sharedAssets?.opportunities.map(\.id) == [second.id])
        #expect(model.sharedAssets?.bytes == second.bytes)
        // An operation outside Developer invalidates its remaining offer.
        let otherPlan = second.review.plan
        let elsewhere = await folders.share(otherPlan, selected: Set(otherPlan.pairs.map(\.id)), protected: model.sharingProtections)
        #expect(elsewhere?.shared == 1)
        #expect(model.sharedAssets == nil && folders.activity.isEmpty)
        model.scan()
        try await wait { !model.isScanning }
        #expect(model.sharedAssets?.bytes == 0)
        #expect(model.worktreeSavings == 0)
        for copy in copies { #expect(try Data(contentsOf: copy) == bytes) }
        try Data("edit".utf8).write(to: copies[0])
        #expect(try Data(contentsOf: copies[1]) == bytes)
    }
    #endif

    private func showsDeveloperScan(_ center: RoomActivityCenter) -> Bool {
        if case .scanning(tool: .developer, _, _, _) = center.visible { return true }
        return false
    }

    private func wait(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while !condition() && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        try #require(condition())
    }
}

@MainActor private final class ScanAllWorktrees: RoomDeveloperWorktreeScanning {
    private(set) var isScanning = false
    private(set) var scans = 0
    private(set) var stops = 0
    var isBusy = false
    var measuredBytes: Int64?
    #if !ROOM_APP_STORE
    var measuredItems: [AgentWorkItem] { [] }
    var onWorktreeMoved: ((URL) -> Void)?
    #endif
    private var waiter: CheckedContinuation<Void, Never>?
    func scan() { scans += 1; isScanning = true }
    func stop() { stops += 1; finish() }
    func finish() { isScanning = false; waiter?.resume(); waiter = nil }
    func waitForScan() async {
        guard isScanning else { return }
        await withCheckedContinuation { waiter = $0 }
    }
}

private actor ScanAllGate {
    private var isOpen = false
    private var continuation: CheckedContinuation<Void, Never>?
    func wait() async {
        guard !isOpen else { return }
        await withCheckedContinuation { continuation = $0 }
    }
    func open() {
        isOpen = true
        continuation?.resume(); continuation = nil
    }
}

@MainActor private struct ScanAllFixture {
    let name = "RoomDeveloperScanAll-" + UUID().uuidString
    let root: URL
    let defaults: UserDefaults
    let access: RoomFileAccess
    let folderID: String

    init() throws {
        root = URL(fileURLWithPath: "/private/tmp/" + name, isDirectory: true)
        defaults = try #require(UserDefaults(suiteName: roomTestSuite(name)))
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        access = RoomFileAccess(defaults: defaults)
        _ = try access.remember(root)
        folderID = try #require(access.folders.first).id
    }

    func model(activityCenter: RoomActivityCenter? = nil, _ scanner: @escaping @Sendable (DeveloperResourcesRequest, (@Sendable (DeveloperResourcesProgress) -> Void)?) async -> DeveloperResourcesReport) -> RoomDeveloperModel {
        RoomDeveloperModel(access: access, defaults: defaults, unreferencedStore: .init(directory: root),
            activityCenter: activityCenter, scanner: scanner)
    }

    #if !ROOM_APP_STORE
    func sharingModel() -> (RoomDeveloperModel, RoomFolderTrashModel) {
        let model = RoomDeveloperModel(access: access, defaults: defaults, unreferencedStore: .init(directory: root),
            home: root, discovery: .init(projects: { _, _ in .init(projects: [], partial: false) }),
            scanner: { _, _ in Self.report() })
        return (model, RoomFolderTrashModel(home: root, directory: root.appendingPathComponent("records")))
    }
    #endif

    nonisolated static func report(cancelled: Bool = false) -> DeveloperResourcesReport {
        DeveloperResourcesReport(id: UUID(), scannedAt: Date(), androidDevices: [], gradleResources: [],
            projectWrappers: [], issues: [], cancelled: cancelled, isPartial: cancelled)
    }

    func remove() {
        defaults.removePersistentDomain(forName: roomTestSuite(name))
        try? FileManager.default.removeItem(at: root)
    }
}
