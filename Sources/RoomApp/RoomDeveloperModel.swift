import Foundation
import Observation
import RoomCore

/// Roles reference shared read-only bookmarks; no second set of permissions is stored.
enum RoomDeveloperFolderRole: String, CaseIterable, Codable, Identifiable {
    case android, gradle, project, sdk, xcode, konan, simulators, simulatorRuntimes
    case codex, claudeCode, chatGPT, cursor, gemini, copilot, ollama, claudeApp, codexApp, lmStudio, huggingFace
    var id: String { rawValue }
    var requiresFolderPicker: Bool { self == .simulators || self == .simulatorRuntimes || aiTool != nil }
    static let storageRoles: [Self] = [.gradle, .sdk, .simulators, .simulatorRuntimes]
    static let deviceRoles: [Self] = [.android, .simulators]
    var title: String {
        switch self {
        case .android: "Android devices"
        case .gradle: "Gradle home"
        case .project: "Projects folder"
        case .sdk: "Android SDK"
        case .xcode: "Xcode DerivedData"
        case .konan: "Kotlin/Native home"
        case .simulators: "Simulator Devices"
        case .simulatorRuntimes: "Simulator Runtimes"
        case .codex: "Codex"
        case .claudeCode: "Claude"
        case .chatGPT: "ChatGPT"
        case .cursor: "Cursor"
        case .gemini: "Gemini CLI"
        case .copilot: "GitHub Copilot CLI"
        case .ollama: "Ollama"
        case .claudeApp: "Claude app"
        case .codexApp: "Codex app"
        case .lmStudio: "LM Studio"
        case .huggingFace: "Hugging Face"
        }
    }
    var symbol: String {
        switch self {
        case .android: "iphone.gen3"
        case .gradle: "shippingbox"
        case .project: "folder"
        case .sdk: "hammer"
        case .xcode: "hammer.fill"
        case .konan: "terminal"
        case .simulators: "iphone.gen3"
        case .simulatorRuntimes: "opticaldiscdrive"
        case .codex: "terminal"
        case .claudeCode, .gemini: "sparkle"
        case .chatGPT: "bubble.left.and.bubble.right"
        case .cursor: "cursorarrow.rays"
        case .copilot: "chevron.left.forwardslash.chevron.right"
        case .ollama, .lmStudio, .huggingFace: "shippingbox"
        case .claudeApp: "sparkle"
        case .codexApp: "terminal"
        }
    }

    var aiTool: DeveloperAITool? { DeveloperAITool(rawValue: rawValue) }

    static var aiRoles: [Self] { allCases.filter { $0.aiTool != nil } }

    func suggestedURL(in home: URL?) -> URL? {
        let path: String
        switch self {
        case .android: path = ".android/avd"
        case .gradle: path = ".gradle"
        case .project: return home
        case .sdk: path = "Library/Android/sdk"
        case .xcode: path = "Library/Developer/Xcode/DerivedData"
        case .konan: path = ".konan"
        case .simulators: path = "Library/Developer/CoreSimulator/Devices"
        case .simulatorRuntimes:
            return URL(fileURLWithPath: "/System/Library/AssetsV2/com_apple_MobileAsset_iOSSimulatorRuntime", isDirectory: true)
        case .codex: path = ".codex"
        case .claudeCode: path = ".claude"
        case .chatGPT: path = "Library/Caches/com.openai.chat"
        case .cursor: path = "Library/Application Support/Cursor"
        case .gemini: path = ".gemini"
        case .copilot: path = ".copilot"
        case .ollama: path = ".ollama"
        case .claudeApp: path = "Library/Application Support/Claude"
        case .codexApp: path = "Library/Application Support/Codex"
        case .lmStudio: path = ".lmstudio"
        case .huggingFace: path = ".cache/huggingface"
        }
        return home?.appendingPathComponent(path, isDirectory: true)
    }
}

struct RoomDeveloperLocation: Identifiable {
    let role: RoomDeveloperFolderRole
    let folder: RoomAccessFolder
    /// Found by Room rather than chosen; it can be skipped, and no access is stored for it.
    var isAutomatic = false
    var id: String { role.rawValue + ":" + folder.id }
}

nonisolated struct RoomDeveloperScanPart: Equatable, Sendable {
    enum State: Equatable, Sendable { case waiting, reading, done, stopped }
    let scope: DeveloperResourcesScope
    var state: State
}

/// Agent worktrees are read by their own engine (Direct edition); Developer's one scan starts and stops them too.
@MainActor
protocol RoomDeveloperWorktreeScanning: AnyObject {
    var isScanning: Bool { get }
    /// A remote check or a move is running, so a scan would be refused.
    var isBusy: Bool { get }
    /// What the last read found the worktrees to hold; nil before one.
    var measuredBytes: Int64? { get }
    func scan()
    func stop()
    func waitForScan() async
    #if !ROOM_APP_STORE
    /// The worktrees behind `measuredBytes`.
    var measuredItems: [AgentWorkItem] { get }
    var onWorktreeMoved: ((URL) -> Void)? { get set }
    #endif
}

@Observable @MainActor
final class RoomDeveloperModel {
    private struct RoleRecord: Codable, Equatable { let role: RoomDeveloperFolderRole; let folderID: String }
    private let access: RoomFileAccess
    private let defaults: UserDefaults
    @ObservationIgnored private let sampleActivity: @Sendable () async -> DeveloperActivitySnapshot
    @ObservationIgnored private let scanResources: @Sendable (DeveloperResourcesRequest, (@Sendable (DeveloperResourcesProgress) -> Void)?) async -> DeveloperResourcesReport
    private let key = "RoomDeveloperFolderRoles"
    private var records: [RoleRecord]
    private var stagedRemovals: Set<String> = []
    /// The approvals the current results were read through, as `accessRevision` entries.
    @ObservationIgnored private var scannedAccess: Set<String> = []
    private var task: Task<Void, Never>?
    private var generation = UUID()
    @ObservationIgnored private let discovery: RoomDeveloperDiscovery?
    private let skippedKey = "RoomDeveloperSkipped"
    /// Folders the person told Room to leave out.
    private(set) var skippedPaths: [String]
    private var foundProjects: [URL] = []
    private(set) var automaticLocations: [RoomDeveloperLocation] = []
    /// The project walk reached a limit, so some projects may be missing.
    private(set) var projectSearchPartial = false
    /// Projects of every kind and their build folders, from the home search.
    private(set) var projectScan: DeveloperProjectScan?
    let buildMeasurement: RoomBuildMeasurement
    /// Where the build-folder search is: nil when this scan does not include it.
    private(set) var buildFoldersState: RoomDeveloperScanPart.State?
    /// Projects whose build folders are ticked, by project path.
    private var tickedProjects: Set<String> = []
    /// Projects the person unticked since the last finished search.
    private(set) var untickedByHand: Set<String> = []
    /// Moves on with each tick by hand and each move, either of which ends Undo in Clean Up.
    private(set) var undoRevision = 0
    var keepDependencies = false
    /// Projects whose dependencies are kept whatever the general switch says; the rest can still be cleared.
    private(set) var keptDependencyProjects: RoomProjectKeeps = []
    private(set) var checkingProjectKeeps = false
    static let keptDependencyKey = "RoomKeptDependencyProjects"
    static let keptDependencyLimit = 500
    var ignoreStore: RoomIgnoreStore?

    func keepsDependencies(of projectID: String) -> Bool { keepDependencies || keptDependencyProjects.contains(projectID) }

    /// A normal change never evicts another project, even after a partial or narrower scan.
    @discardableResult
    func setKeepsDependencies(_ keep: Bool, of projectID: String) -> Bool {
        guard RoomProjectKeeps.isProjectPath(projectID) else { return false }
        guard keep != keptDependencyProjects.contains(projectID) else { return true }
        if keep {
            guard keptDependencyProjects.count < Self.keptDependencyLimit else { return false }
            keptDependencyProjects.insert(projectID)
        } else {
            keptDependencyProjects.remove(projectID)
            // Turning protection off must not add dependencies to an earlier build-only pick.
            let changed = RoomProtectionPath(projectID)
            tickedProjects = tickedProjects.filter { RoomProtectionPath($0) != changed }
            #if !ROOM_APP_STORE
            untickWorktrees { RoomProtectionPath($0.repository.path).overlaps(changed) }
            #endif
        }
        saveProjectKeeps()
        return true
    }

    /// At the limit, ask the filesystem for evidence off the main actor. A concurrent scan
    /// or list edit makes that evidence stale. The previous list stays intact on failure.
    func keepDependenciesForProject(_ id: String) async -> Bool {
        if setKeepsDependencies(true, of: id) { return true }
        guard !checkingProjectKeeps, !isScanning, !projectSearchPartial, let home,
              RoomProjectKeeps.isProjectPath(id), keptDependencyProjects.count == Self.keptDependencyLimit,
              let scan = projectScan, !scan.partial, buildFoldersState != .stopped,
              scan.projects.contains(where: { $0.id == id && $0.fullyRead }) else { return false }
        checkingProjectKeeps = true
        defer { checkingProjectKeeps = false }
        let original = keptDependencyProjects
        let skipped = skippedPaths
        let token = generation
        guard let vacant = await original.missingSibling(in: scan, home: home, skipping: skipped),
              !Task.isCancelled, !isScanning, generation == token, scan.scannedAt == projectScan?.scannedAt,
              original == keptDependencyProjects, skipped == skippedPaths else {
            return keptDependencyProjects.contains(id)
        }
        var updated = original
        updated.remove(vacant)
        updated.insert(id)
        keptDependencyProjects = updated
        saveProjectKeeps()
        return true
    }

    private func saveProjectKeeps() {
        defaults.set(keptDependencyProjects.paths.sorted(), forKey: Self.keptDependencyKey)
        reconcileBuildSelection()
    }

    var buildProtections: [RoomProtectionPath] {
        RoomSortKeep.currentPaths(sortKeeps?.records ?? [], at: Date())
            + (ignoreStore?.rules ?? []).map { RoomProtectionPath($0.path) }
    }

    var suggestedProjects: Set<String> {
        guard buildFoldersState != .stopped else { return [] }
        return RoomDeveloperBuildFolders.suggested(projectScan, now: Date(), keeps: sortKeeps?.records ?? [],
                                                    ignored: ignoreStore?.rules ?? [], keepDependencies: keepDependencies,
                                                    keptProjects: keptDependencyProjects)
    }

    /// Read through the current rules, even in the turn before the window has reconciled its ticks.
    var buildSelection: Set<String> {
        guard !tickedProjects.isEmpty else { return [] }
        let paths = buildProtections
        return Set((projectScan?.projects ?? []).filter {
            tickedProjects.contains($0.id) && !RoomDeveloperBuildFolders.overlaps($0, keptPaths: paths)
                && !RoomDeveloperBuildFolders.movable($0, keepingDependencies: keepDependencies, keptProjects: keptDependencyProjects).isEmpty
        }.map(\.id))
    }

    func reconcileBuildSelection() {
        tickedProjects = buildSelection
        #if !ROOM_APP_STORE
        tickedWorktrees = worktreeSelection
        #endif
    }

    @ObservationIgnored private var buildTask: Task<Void, Never>?
    /// Large folders no rule covers; nil until the person asks to have them described.
    private(set) var otherFolders: DeveloperOtherFolders.Result?
    private(set) var isLookingForOthers = false
    /// Words about those folders. Nothing it holds can tick a folder or move it.
    let otherDescriptions: RoomDescribeModel
    @ObservationIgnored private(set) var otherTask: Task<Void, Never>?
    private(set) var report: DeveloperResourcesReport?
    private(set) var devicesReport: DeveloperResourcesReport?
    private(set) var storageReport: DeveloperResourcesReport?
    private(set) var aiToolsReport: DeveloperResourcesReport?
    private(set) var summary: RoomDevSummary?
    private(set) var unreferenced: RoomDevUnreferenced
    @ObservationIgnored private let unreferencedStore: RoomDeveloperUnreferencedStore
    @ObservationIgnored private var unreferencedLoad: Task<Void, Never>?
    @ObservationIgnored private var unreferencedReadOnly = false
    @ObservationIgnored private let home: URL?
    @ObservationIgnored private let activityCenter: RoomActivityCenter?
    var worktrees: (any RoomDeveloperWorktreeScanning)? {
        didSet {
            #if !ROOM_APP_STORE
            // Told by the model that moves them, so every screen that moves one is covered.
            worktrees?.onWorktreeMoved = { [weak self] tree in self?.worktreeMoved(tree) }
            #endif
        }
    }
    #if !ROOM_APP_STORE
    private(set) var sharing: RoomDeveloperSharing?
    private static let compareAssetsKey = "RoomDeveloperCompareWorktreeAssets"
    private(set) var comparesWorktreeAssets = true

    func setComparesWorktreeAssets(_ enabled: Bool) {
        guard !isScanning, comparesWorktreeAssets != enabled else { return }
        comparesWorktreeAssets = enabled
        defaults.set(enabled, forKey: Self.compareAssetsKey)
        sharing?.reset()
    }

    var sharingProtections: [RoomProtectionPath] { buildProtections + skippedPaths.map(RoomProtectionPath.init) }
    var sharedAssets: RoomDeveloperAssets? { sharing?.current(protecting: sharingProtections) }

    func attachSharing(_ scanner: RoomDeveloperSharing) {
        guard let home = searchableHome, RoomProtectionPath(home.path) == RoomProtectionPath(scanner.folders.home.path),
              sharing?.folders !== scanner.folders else { return }
        sharing = scanner
    }

    /// Project folders this scan knows of: found, measured or chosen.
    private var knownProjects: [URL] {
        foundProjects + (projectScan?.projects.map(\.url) ?? [])
            + manualLocations.filter { $0.role == .project }.map(\.folder.url)
    }

    // MARK: Worktree builds

    /// Builds in agents' worktrees, from the last check.
    private(set) var worktreeScan: WorktreeBuildScan?
    /// Whether that check got through; a stopped first one holds only part of the worktrees.
    private var worktreeScanFinished = false
    /// Nil until a complete check says what the builds in worktrees come to.
    var worktreeBuildBytes: Int64? {
        worktreeScanFinished ? worktreeScan.map { RoomWorktreeBuildRows.buildBytes($0) } : nil
    }
    /// Where that check is: nil when this scan does not include it.
    private(set) var worktreeBuildsState: RoomDeveloperScanPart.State?
    /// Worktrees whose builds are ticked, by path. Nothing is ticked for the person.
    private var tickedWorktrees: Set<String> = []
    /// The list Clean Up asked Developer to open.
    var requestedKind: RoomDeveloperPage.Kind?

    /// Clean Up's way in. With no complete check yet, this starts the scan, which only reads.
    func openWorktrees() {
        requestedKind = .worktrees
        if worktreeBuildBytes == nil, canScan, !isScanning { scan() }
    }

    /// Folding every path again is slow, and one redraw asks for the rows many times.
    private struct RowsInput: Equatable {
        let scan: WorktreeBuildScan?
        let others: [AgentWorkItem]
        let keepDependencies: Bool
        let keptProjects: RoomProjectKeeps
        let protected: [RoomProtectionPath]
        /// The rows say how long ago, to the minute.
        let minute: Int
    }
    @ObservationIgnored private var lastRows: (input: RowsInput,
                                               rows: WorktreeRows)?

    /// The rows under today's rules, with what the older sheet knows.
    typealias WorktreeRows = (ready: [RoomWorktreeBuildRows.Row], none: [RoomWorktreeBuildRows.Row],
                              unchecked: [RoomWorktreeBuildRows.Row])

    var worktreeRows: WorktreeRows { worktreeRows(at: Date()) }

    func worktreeRows(at now: Date) -> WorktreeRows {
        // Every input is read on every call, so a view that drew cached rows still hears of a change.
        let input = RowsInput(scan: worktreeScan, others: worktrees?.measuredItems ?? [], keepDependencies: keepDependencies,
                              keptProjects: keptDependencyProjects, protected: sharingProtections,
                              minute: Int((now.timeIntervalSinceReferenceDate / 60).rounded(.down)))
        if let lastRows, lastRows.input == input { return lastRows.rows }
        let rows = RoomWorktreeBuildRows.rows(input.scan, others: input.others, keepDependencies: input.keepDependencies,
                                              keptProjects: input.keptProjects, protected: input.protected, now: now)
        lastRows = (input, rows)
        return rows
    }

    /// Read through the current rules, as `buildSelection` is.
    var worktreeSelection: Set<String> {
        guard !tickedWorktrees.isEmpty else { return [] }
        return Set(worktreeRows.ready.filter { !$0.movable.isEmpty && tickedWorktrees.contains($0.id) }.map(\.id))
    }

    func toggleWorktree(_ id: String) {
        guard !isScanning, worktreeRows.ready.contains(where: { $0.id == id && !$0.movable.isEmpty }) else { return }
        if tickedWorktrees.remove(id) == nil { tickedWorktrees.insert(id) }
        undoRevision += 1
    }

    /// The ticked folders, for the review sheet, in the list's order.
    var selectedWorktreeBuilds: [(build: WorktreeBuild, origin: WorktreeOrigin, name: String)] {
        let selection = worktreeSelection
        guard !selection.isEmpty, let worktrees = worktreeScan?.worktrees else { return [] }
        let origins = Dictionary(worktrees.map { ($0.id, WorktreeOrigin(tree: $0.tree, repository: $0.repository)) },
                                 uniquingKeysWith: { first, _ in first })
        return worktreeRows.ready.filter { selection.contains($0.id) }.flatMap { row in
            guard let origin = origins[row.id] else { return [(build: WorktreeBuild, origin: WorktreeOrigin, name: String)]() }
            return row.movable.map { (build: $0, origin: origin, name: row.name + " · " + $0.name) }
        }
    }

    /// Trees moved since the running check began: it may have measured one before it went.
    private var movedDuringCheck: Set<RoomProtectionPath> = []

    private func worktreeMoved(_ tree: URL) {
        movedDuringCheck.insert(RoomProtectionPath(tree.path))
        if let worktreeScan { replaceWorktreeScan(without([RoomProtectionPath(tree.path)], in: worktreeScan)) }
    }

    private func without(_ trees: Set<RoomProtectionPath>, in scan: WorktreeBuildScan) -> WorktreeBuildScan {
        var scan = scan
        scan.worktrees.removeAll { trees.contains(RoomProtectionPath($0.tree.path)) }
        return scan
    }

    private func untickWorktrees(where matches: (WorktreeBuilds) -> Bool) {
        tickedWorktrees.subtract((worktreeScan?.worktrees ?? []).filter(matches).map(\.id))
    }

    /// Runs after the project folders are measured, so it knows the projects and doesn't compete with that walk.
    private func checkWorktreeBuilds(token: UUID) async {
        guard generation == token, !Task.isCancelled, worktreeBuildsState == .waiting,
              let home = searchableHome, let check = discovery?.worktreeBuilds else { return }
        worktreeBuildsState = .reading
        resourceProgress = "Checking worktree builds…"
        activityCenter?.reportScanLabel(.developer, label: "Worktree builds", files: 0, bytes: 0)
        movedDuringCheck = []
        let result = await check(home, knownProjects, skippedPaths) { [weak self] count in
            Task { @MainActor [weak self] in self?.noteWorktreeProgress(count, token: token) }
        }
        await sortKeeps?.load()
        await ignoreStore?.load()
        guard generation == token else { return }
        let stopped = Task.isCancelled
        worktreeBuildsState = stopped ? .stopped : .done
        // A stopped check holds finished worktrees only, so its rows are true; an older complete one is worth more.
        if !stopped || worktreeScan == nil {
            replaceWorktreeScan(without(movedDuringCheck, in: result))
            worktreeScanFinished = !stopped
        }
    }

    private func noteWorktreeProgress(_ count: Int, token: UUID) {
        // Stop has its own words, and the state stays reading until the check returns.
        guard generation == token, worktreeBuildsState == .reading, task?.isCancelled == false, count > 0 else { return }
        resourceProgress = "Checking worktree builds · \(count.formatted()) worktree\(count == 1 ? "" : "s")"
        activityCenter?.reportScanLabel(.developer, label: "Worktree builds", files: count, bytes: 0)
    }

    /// Tools reuse folder names, so a tick stays only on a worktree of the same repository.
    private func replaceWorktreeScan(_ scan: WorktreeBuildScan) {
        func repositories(_ scan: WorktreeBuildScan?) -> [String: URL] {
            Dictionary((scan?.worktrees ?? []).map { ($0.id, $0.repository) }, uniquingKeysWith: { first, _ in first })
        }
        let before = repositories(worktreeScan), after = repositories(scan)
        worktreeScan = scan
        tickedWorktrees = tickedWorktrees.filter { before[$0] == after[$0] }
        tickedWorktrees = worktreeSelection
    }
    #endif
    /// What the agent worktrees hold, the same on every screen: the check's rows once there is a scan, the older
    /// sheet's reading before that.
    var worktreesSize: (bytes: Int64, partial: Bool) {
        #if !ROOM_APP_STORE
        if worktreeScan != nil { return RoomWorktreeBuildRows.total(worktreeRows) }
        return (worktrees?.measuredBytes ?? 0, worktrees?.measuredItems.contains(where: \.isPartial) ?? false)
        #else
        return (worktrees?.measuredBytes ?? 0, false)
        #endif
    }

    /// That size in words, or nil before anything read the worktrees.
    var worktreesFigure: String? {
        #if ROOM_APP_STORE
        let read = worktrees?.measuredBytes != nil
        #else
        let read = worktrees?.measuredBytes != nil || worktreeScan != nil
        #endif
        guard read else { return nil }
        let size = worktreesSize
        return size.partial ? RoomFormat.lowerBound(size.bytes) : RoomFormat.gb(size.bytes)
    }

    /// The Developer screen's total, for the screens that show it beside theirs.
    var headlineBytes: Int64 { RoomDeveloperPresentation.sum([headline.total, worktreesSize.bytes]) }

    /// Savings are a separate review and can overlap storage already in the inventory.
    var worktreeSavings: Int64 {
        #if ROOM_APP_STORE
        0
        #else
        guard !isScanning, sharing?.isRefreshing != true else { return 0 }
        return sharedAssets?.bytes ?? 0
        #endif
    }

    /// True while the one scan runs: the folder parts, then any worktrees still being read.
    private var isScanningResources = false
    private(set) var isChoosingFolder = false
    /// The agent worktree review (Direct edition), also opened from Clean Up's worktree line.
    var showingWorktrees = false
    private var resourceProgress = ""
    /// The parts of the running (or last) scan, for the scan animation.
    private(set) var scanParts: [RoomDeveloperScanPart] = []
    private(set) var scanIncludedWorktrees = false
    var isScanning: Bool { isScanningResources || worktrees?.isScanning == true }
    var progress: String {
        !isScanningResources && worktrees?.isScanning == true ? Self.worktreesProgress : resourceProgress
    }
    private static let worktreesProgress = "Scanning agent worktrees…"
    private static let buildFoldersProgress = "Measuring build folders…"
    private let sortKeeps: RoomSortStore?
    var errorMessage: String?

    init(access: RoomFileAccess = .shared, defaults: UserDefaults = .standard,
         unreferencedStore: RoomDeveloperUnreferencedStore = .init(),
         home: URL? = RoomDeveloperModel.standardHome,
         activityCenter: RoomActivityCenter? = nil,
         discovery: RoomDeveloperDiscovery? = nil,
         scanner: (@Sendable (DeveloperResourcesRequest, (@Sendable (DeveloperResourcesProgress) -> Void)?) async -> DeveloperResourcesReport)? = nil,
         activitySampler: (@Sendable () async -> DeveloperActivitySnapshot)? = nil,
         descriptions: RoomDescribeModel? = nil, sortKeeps: RoomSortStore? = nil) {
        self.otherDescriptions = descriptions ?? RoomDescribeModel(defaults: defaults, automatic: false)
        self.access = access
        self.defaults = defaults
        buildMeasurement = RoomBuildMeasurement(needs: defaults === UserDefaults.standard ? .shared : RoomBuildNeedStore(defaults: defaults))
        self.home = home
        self.activityCenter = activityCenter
        self.unreferencedStore = unreferencedStore
        self.unreferenced = unreferencedStore.writer == nil ? unreferencedStore.load() : .init()
        if let activitySampler { self.sampleActivity = activitySampler }
        else if scanner != nil { self.sampleActivity = { .unknown } }
        else { self.sampleActivity = { await DeveloperResourcesEngine.activitySnapshot() } }
        // Only the app passes this: without it a model reads just the folders attached to it.
        self.discovery = discovery
        self.sortKeeps = sortKeeps
        #if !ROOM_APP_STORE
        comparesWorktreeAssets = defaults.object(forKey: Self.compareAssetsKey) as? Bool ?? true
        #endif
        skippedPaths = defaults.stringArray(forKey: "RoomDeveloperSkipped") ?? []
        keptDependencyProjects = RoomProjectKeeps(defaults.stringArray(forKey: Self.keptDependencyKey) ?? [])
        let engine = DeveloperResourcesEngine()
        self.scanResources = scanner ?? { request, progress in await engine.scan(request: request, progress: progress) }
        records = defaults.data(forKey: key).flatMap { try? JSONDecoder().decode([RoleRecord].self, from: $0) } ?? []
        if unreferencedStore.writer != nil {
            unreferencedLoad = Task { [weak self] in
                let saved = await unreferencedStore.loadState()
                guard let self, !Task.isCancelled else { return }
                if let record = saved.value { self.unreferenced = record }
                self.unreferencedReadOnly = saved.isReadOnly
            }
        }
        refreshAutomaticLocations()
    }

    static var standardHome: URL? {
        #if ROOM_APP_STORE
        RoomStoreEnvironment.userHome
        #else
        FileManager.default.homeDirectoryForCurrentUser
        #endif
    }

    /// The home Room searches by itself. The App Store edition needs it allowed first.
    var searchableHome: URL? {
        guard discovery != nil, let home else { return nil }
        #if ROOM_APP_STORE
        return grant(containing: home) == nil ? nil : home
        #else
        return home
        #endif
    }

    /// Automatic search is on, but the App Store edition has not been allowed to read the home yet.
    var needsHomeAccess: Bool { discovery != nil && home != nil && searchableHome == nil }

    private func grant(containing url: URL) -> RoomAccessFolder? {
        let path = url.standardizedFileURL.path
        return access.folders.first {
            let parent = $0.url.standardizedFileURL.path
            return path == parent || path.hasPrefix(parent == "/" ? "/" : parent + "/")
        }
    }

    /// Holds the approval that covers `url` open while `body` runs. Only the resolved bookmark URL carries it,
    /// so a plain path to the same folder would open nothing after a relaunch.
    private func openScope(containing url: URL) -> () -> Void {
        #if ROOM_APP_STORE
        guard let scope = grant(containing: url)?.url, scope.startAccessingSecurityScopedResource() else { return {} }
        return { scope.stopAccessingSecurityScopedResource() }
        #else
        return {}
        #endif
    }

    private func findProjects(in home: URL, skipped: Set<String>) async -> DeveloperProjectFinder.Result? {
        let close = openScope(containing: home)
        defer { close() }
        return await discovery?.projects(home, skipped)
    }

    private func isSkipped(_ url: URL) -> Bool {
        let path = url.standardizedFileURL.path
        return skippedPaths.contains { path == $0 || path.hasPrefix($0 + "/") }
    }

    private func refreshAutomaticLocations() {
        guard discovery != nil, let home else { automaticLocations = []; return }
        func readable(_ url: URL) -> Bool {
            #if ROOM_APP_STORE
            // Existence cannot be checked outside a grant; the engine reports a missing folder quietly.
            guard grant(containing: url) != nil else { return false }
            let close = openScope(containing: url)
            defer { close() }
            return FileManager.default.fileExists(atPath: url.path)
            #else
            var directory: ObjCBool = false
            return FileManager.default.fileExists(atPath: url.path, isDirectory: &directory) && directory.boolValue
            #endif
        }
        let known: [(RoomDeveloperFolderRole, URL)] = RoomDeveloperFolderRole.allCases.compactMap { role in
            guard role != .project, let url = role.suggestedURL(in: home), readable(url) else { return nil }
            return (role, url)
        } + foundProjects.map { (.project, $0) }
        let chosen = Set(manualLocations.map { $0.role.rawValue + $0.folder.url.standardizedFileURL.path })
        automaticLocations = known.filter {
            !isSkipped($0.1) && !chosen.contains($0.0.rawValue + $0.1.standardizedFileURL.path)
        }.map { role, url in
            RoomDeveloperLocation(role: role,
                folder: RoomAccessFolder(id: "auto:" + url.path, name: url.lastPathComponent, url: url), isAutomatic: true)
        }
    }

    /// Leaves a found folder out of every later scan. Nothing in it changes.
    func skip(_ location: RoomDeveloperLocation) {
        guard !isScanning, location.isAutomatic else { return }
        let path = location.folder.url.standardizedFileURL.path
        guard !skippedPaths.contains(path) else { return }
        skippedPaths.append(path)
        defaults.set(skippedPaths, forKey: skippedKey)
        refreshAutomaticLocations()
        discardResults()
    }

    func include(_ path: String) {
        guard !isScanning else { return }
        skippedPaths.removeAll { $0 == path }
        defaults.set(skippedPaths, forKey: skippedKey)
        refreshAutomaticLocations()
        discardResults()
    }

    /// App Store edition: one approval of the home folder lets Room find the rest itself.
    func allowHome() {
        guard !isChoosingFolder, !isScanning, let home else { return }
        isChoosingFolder = true
        Task { [weak self] in
            defer { self?.isChoosingFolder = false }
            guard let selected = await RoomNativeFolderPicker.shared.choose(title: "Select your home folder",
                message: "Room finds your projects and build tools inside it. It only reads sizes and version files.",
                prompt: "Allow", initialURL: home) else { return }
            guard let self else { return }
            do { _ = try self.access.remember(selected) } catch { self.errorMessage = error.localizedDescription; return }
            self.refreshAutomaticLocations()
            self.isChoosingFolder = false
            self.scan()
        }
    }

    private func discardResults() {
        #if !ROOM_APP_STORE
        sharing?.reset()
        #endif
        buildMeasurement.reset()
        report = nil; devicesReport = nil; storageReport = nil; aiToolsReport = nil; summary = nil
        projectScan = nil; tickedProjects = []
        #if !ROOM_APP_STORE
        worktreeScan = nil; worktreeBuildsState = nil; tickedWorktrees = []
        #endif
        discardOthers()
    }

    var locations: [RoomDeveloperLocation] { manualLocations + automaticLocations }

    var manualLocations: [RoomDeveloperLocation] {
        records.compactMap { record in
            access.folders.first(where: { $0.id == record.folderID }).map { RoomDeveloperLocation(role: record.role, folder: $0) }
        }.filter { !stagedRemovals.contains($0.id) }
    }

    func reusableFolders(for role: RoomDeveloperFolderRole) -> [RoomAccessFolder] {
        let attached = Set(records.filter { $0.role == role }.map(\.folderID))
        return access.folders.filter { !attached.contains($0.id) }.sorted {
            $0.url.path == $1.url.path ? $0.id < $1.id : $0.url.path < $1.url.path
        }
    }
    private func scanLocations(for scope: DeveloperResourcesScope) -> [RoomDeveloperLocation] {
        switch scope {
        case .devices: locations.filter { RoomDeveloperFolderRole.deviceRoles.contains($0.role) }
        case .toolStorage: locations.filter { RoomDeveloperFolderRole.storageRoles.contains($0.role) }
        case .aiTools: locations.filter { $0.role.aiTool != nil }
        case .review: locations.filter { $0.role != .simulators && $0.role != .simulatorRuntimes && $0.role.aiTool == nil }
        }
    }
    /// Everything one scan reads, in order; a part with no folder is left out.
    private var scanPlan: [(scope: DeveloperResourcesScope, locations: [RoomDeveloperLocation])] {
        [DeveloperResourcesScope.review, .devices, .toolStorage, .aiTools]
            .map { ($0, scanLocations(for: $0)) }.filter { !$0.1.isEmpty }
    }
    var hasScannableFolders: Bool { !scanPlan.isEmpty || searchableHome != nil }
    var canScan: Bool {
        #if !ROOM_APP_STORE
        if sharing?.folders.isMoving == true { return false }
        #endif
        return !isChoosingFolder && worktrees?.isBusy != true && (hasScannableFolders || worktrees != nil)
    }
    var accessRevision: [String] { access.folders.map { $0.id + ":" + $0.url.path }.sorted() }
    var totalBytes: Int64 {
        guard let report else { return 0 }
        return RoomDeveloperPresentation.sum(report.androidDevices.map(\.allocatedBytes) + report.gradleResources.map(\.allocatedBytes))
    }

    func addFolder(role: RoomDeveloperFolderRole) {
        guard !isChoosingFolder, !isScanning else { return }
        isChoosingFolder = true
        let message = switch role {
        case .simulators: "Choose the Simulator Devices folder to measure each device’s installed apps and data."
        case .simulatorRuntimes: "Choose Simulator runtime bundles, Xcode runtime exports, or a folder containing their backing images."
        case _ where role.aiTool != nil: "Choose the tool’s data folder. Room measures known locations by file size alone."
        default: "Room reads sizes and version files here. It never changes anything in this folder."
        }
        Task { [weak self] in
            guard let self else { return }
            defer { self.isChoosingFolder = false }
            guard let selected = await RoomNativeFolderPicker.shared.choose(title: role.title,
                message: message,
                prompt: "Allow", initialURL: role.suggestedURL(in: self.home),
                treatsFilePackagesAsDirectories: role == .simulatorRuntimes) else { return }
            self.remember(selected, role: role)
        }
    }

    #if DEBUG
    #if !ROOM_APP_STORE
    /// Screenshot fixture only: a finished check of worktree builds.
    func debugInstall(worktreeScan scan: WorktreeBuildScan) {
        replaceWorktreeScan(scan)
        worktreeScanFinished = true
    }
    #endif
    func debugRemember(_ url: URL, role: RoomDeveloperFolderRole) { remember(url, role: role) }
    /// Screenshot fixture only: finished reports for every room without reading any folder.
    func debugInstall(review: DeveloperResourcesReport?, devices: DeveloperResourcesReport?,
                      storage: DeveloperResourcesReport?, aiTools: DeveloperResourcesReport?) {
        if let review { applyReview(review) }
        devicesReport = devices
        storageReport = storage
        aiToolsReport = aiTools
        resourceProgress = "Review complete"
    }
    /// Screenshot fixture only: holds the one scan with its first part read.
    func debugScanning() {
        let scopes: [DeveloperResourcesScope] = [.review, .devices, .toolStorage, .aiTools]
        scanParts = scopes.enumerated().map { .init(scope: $1, state: $0 == 0 ? .done : $0 == 1 ? .reading : .waiting) }
        isScanningResources = true
        resourceProgress = "Scanning devices…"
    }
    #endif

    private func remember(_ selected: URL, role: RoomDeveloperFolderRole) {
        do {
            let url = try access.remember(selected)
            guard let folder = access.folders.first(where: { $0.url.standardizedFileURL == url.standardizedFileURL }) else { return }
            attach(role: role, to: folder.id)
        } catch { errorMessage = error.localizedDescription }
    }

    /// Reuses only an already-approved shared bookmark; this never grants access.
    func attach(role: RoomDeveloperFolderRole, to folderID: String) {
        guard !isScanning, access.folders.contains(where: { $0.id == folderID }) else { return }
        let record = RoleRecord(role: role, folderID: folderID)
        guard !records.contains(record) else { return }
        records.append(record)
        persist()
        refreshAutomaticLocations()
        discardResults()
    }

    func stageRemoval(_ location: RoomDeveloperLocation) {
        guard !isScanning else { return }
        stagedRemovals.insert(location.id)
        refreshAutomaticLocations()
        discardResults()
    }

    func undoRemoval(_ location: RoomDeveloperLocation) {
        guard stagedRemovals.remove(location.id) != nil else { return }
        accessChanged()
    }

    func commitRemoval(_ location: RoomDeveloperLocation) {
        guard stagedRemovals.remove(location.id) != nil else { return }
        records.removeAll { $0.role == location.role && $0.folderID == location.folder.id }
        persist()
    }

    /// An approval changed. Only losing one that was read through discards the work: adding another folder (Overview's
    /// scan approving Home, say) must not cancel it.
    func accessChanged() {
        refreshAutomaticLocations()
        buildMeasurement.checkAccess(access.folders)
        guard !scannedAccess.isSubset(of: Set(accessRevision)) else { return }
        scannedAccess = []
        scanParts = []; scanIncludedWorktrees = false
        #if !ROOM_APP_STORE
        sharing?.reset()
        worktreeScan = nil; worktreeBuildsState = nil; tickedWorktrees = []
        #endif
        generation = UUID()
        task?.cancel(); task = nil; isScanningResources = false
        buildTask?.cancel(); buildTask = nil; buildFoldersState = nil
        activityCenter?.clear(.developer)
        report = nil; devicesReport = nil; storageReport = nil; aiToolsReport = nil; summary = nil; resourceProgress = ""
        projectScan = nil; tickedProjects = []
        discardOthers()
    }

    /// Reads every part that has a folder, one after another; each section fills as its part finishes.
    func scan() {
        #if !ROOM_APP_STORE
        // Scan everything can join a Clean Up inventory already in progress.
        if isScanningResources, task?.isCancelled == false, comparesWorktreeAssets,
           let sharing, sharing.state == nil {
            sharing.reset(scheduled: true)
            return
        }
        #endif
        scan(includingSharing: true)
    }

    /// Clean Up uses the project inventory, without requesting a comparison of worktree contents.
    func scanForBuilds() {
        scan(includingSharing: false)
    }

    private func scan(includingSharing: Bool) {
        guard canScan, !isScanning else { return }
        buildMeasurement.reset()
        let search = searchableHome
        refreshAutomaticLocations()
        errorMessage = nil
        discardOthers()
        worktrees?.scan()
        let token = UUID(); generation = token
        scanParts = []
        scanIncludedWorktrees = worktrees != nil
        #if !ROOM_APP_STORE
        sharing?.reset(scheduled: includingSharing && comparesWorktreeAssets)
        worktreeBuildsState = search != nil && discovery?.worktreeBuilds != nil ? .waiting : nil
        #endif
        isScanningResources = true
        resourceProgress = search != nil ? "Looking for projects…"
            : scanPlan.isEmpty ? Self.worktreesProgress : "Preparing review…"
        activityCenter?.reportScanLabel(.developer, label: "Developer", files: 0, bytes: 0)
        let skipped = Set(skippedPaths)
        // Known now, so the parts appear at once; projects found below join the first of them.
        if search == nil { plan(token: token) }
        startBuildFolders(in: search, skipped: skipped, token: token)
        task = Task { [weak self] in
            if let search {
                guard let found = await self?.findProjects(in: search, skipped: skipped) else { return }
                guard let self, self.generation == token else { return }
                self.foundProjects = found.projects
                self.projectSearchPartial = found.partial
                self.refreshAutomaticLocations()
                if Task.isCancelled { self.finishScan(token: token, progress: "Stopped · no resource scan started"); return }
                self.resourceProgress = "Preparing review…"
                self.plan(token: token)
            }
            let plan = self?.scanPlan ?? []
            var activity: DeveloperActivitySnapshot?
            var cancelled = false
            var partial = false
            for part in plan {
                self?.mark(part.scope, .reading, token: token)
                guard let result = await self?.read(part.scope, in: part.locations, activity: &activity, token: token) else { return }
                cancelled = result.cancelled || Task.isCancelled
                self?.mark(part.scope, cancelled ? .stopped : .done, token: token)
                partial = partial || result.isPartial
                if cancelled { break }
            }
            // Worktrees and build folders are read alongside; the scan (and its activity pill) ends when they do.
            if let worktrees = self?.worktrees, worktrees.isScanning {
                self?.showWorktreesProgress(token: token)
                await worktrees.waitForScan()
            }
            if let builds = self?.buildTask {
                if self?.buildFoldersState == .reading { self?.resourceProgress = Self.buildFoldersProgress }
                await builds.value
            }
            #if !ROOM_APP_STORE
            if !cancelled { await self?.checkWorktreeBuilds(token: token) }
            if !cancelled, !Task.isCancelled, self?.generation == token, self?.sharing?.state == .waiting {
                await self?.compareAssets(token: token)
                if self?.sharedAssets?.incomplete == true { partial = true }
            }
            #endif
            cancelled = cancelled || Task.isCancelled
            self?.finishScan(token: token, progress: cancelled ? "Stopped · partial review" : (partial ? "Partial review" : "Review complete"))
        }
    }

    #if !ROOM_APP_STORE
    /// Use this scan's project roots. Waiting for the inventory avoids competing with the
    /// build-folder walk, and cancellation propagates through Git and file comparisons.
    private func compareAssets(token: UUID) async {
        await sortKeeps?.load()
        await ignoreStore?.load()
        guard generation == token, !Task.isCancelled, let sharing else { return }
        resourceProgress = "Checking worktree assets…"
        activityCenter?.reportScanLabel(.developer, label: "Worktree assets", files: 0, bytes: 0)
        await sharing.scan(projects: knownProjects, protecting: sharingProtections) { [weak self] count in
            Task { @MainActor [weak self] in
                guard let self, self.generation == token, self.sharing?.state == .reading, count > 0 else { return }
                self.resourceProgress = "Checking worktree assets · \(count.formatted()) files"
                self.activityCenter?.reportScanLabel(.developer, label: "Worktree assets", files: count, bytes: 0)
            }
        }
    }
    #endif

    /// Records what this scan will read: its parts, and the approvals it reads them through.
    private func plan(token: UUID) {
        guard generation == token else { return }
        let plan = scanPlan
        let read = plan.flatMap(\.locations)
        #if ROOM_APP_STORE
        // A found folder is read through the grant that contains it, so losing that grant discards the results.
        let approvals = read.compactMap { $0.isAutomatic ? grant(containing: $0.folder.url) : $0.folder }
        #else
        // Found folders need no approval, so only chosen ones can be taken away.
        let approvals = read.filter { !$0.isAutomatic }.map(\.folder)
        #endif
        scannedAccess.formUnion(approvals.map { $0.id + ":" + $0.url.path })
        scanParts = plan.map { RoomDeveloperScanPart(scope: $0.scope, state: .waiting) }
    }

    /// One part of the scan. nil: the scan was replaced, or stopped before this part started reading.
    private func read(_ scope: DeveloperResourcesScope, in current: [RoomDeveloperLocation],
                      activity: inout DeveloperActivitySnapshot?, token: UUID) async -> DeveloperResourcesReport? {
        let approved = Dictionary(grouping: current.map(\.folder.url), by: \.path).compactMap { $0.value.first }
        let avdRoots = current.filter { $0.role == .android }.map(\.folder.url)
        // A found folder is read through the grant that contains it.
        let grants = current.filter(\.isAutomatic).compactMap { grant(containing: $0.folder.url)?.url }
        let scopes = (approved + Set(grants)).filter { $0.startAccessingSecurityScopedResource() }
        defer { scopes.forEach { $0.stopAccessingSecurityScopedResource() } }
        // Processes are sampled once per scan, and only when Android devices are part of it.
        if !avdRoots.isEmpty, activity == nil { activity = await sampleActivity() }
        guard generation == token else { return nil }
        guard !Task.isCancelled else {
            finishScan(token: token, progress: report == nil && devicesReport == nil && storageReport == nil && aiToolsReport == nil
                ? "Stopped · no resource scan started" : "Stopped · partial review")
            return nil
        }
        let request = DeveloperResourcesRequest(approvedFolders: approved, avdRoots: avdRoots,
            gradleHomes: current.filter { $0.role == .gradle }.map(\.folder.url),
            projectRoots: current.filter { $0.role == .project }.map(\.folder.url),
            sdkRoots: current.filter { $0.role == .sdk }.map(\.folder.url),
            derivedDataRoots: current.filter { $0.role == .xcode }.map(\.folder.url),
            konanRoots: current.filter { $0.role == .konan }.map(\.folder.url),
            simulatorDeviceRoots: current.filter { $0.role == .simulators }.map(\.folder.url),
            simulatorRuntimeRoots: current.filter { $0.role == .simulatorRuntimes }.map(\.folder.url),
            aiToolRoots: current.compactMap { location in
                location.role.aiTool.map { DeveloperAIToolRoot(tool: $0, url: location.folder.url) }
            }, scope: scope, activity: activity ?? .unknown,
            // Found projects add up to more than one chosen folder did, so the walk gets longer.
            limits: current.contains(where: \.isAutomatic)
                ? DeveloperResourcesLimits(maximumNodes: 400_000, timeLimit: 45) : DeveloperResourcesLimits())
        let result = await scanResources(request) { [weak self] update in
            Task { @MainActor [weak self] in
                guard let self, self.generation == token, self.isScanningResources,
                      self.scanParts.contains(where: { $0.scope == scope && $0.state == .reading }) else { return }
                self.resourceProgress = "\(update.phase) · \(update.inspectedCount.formatted()) items"
                self.activityCenter?.reportScanLabel(.developer, label: update.phase, files: update.inspectedCount, bytes: 0)
            }
        }
        if scope == .review { await unreferencedLoad?.value }
        guard generation == token else { return nil }
        switch scope {
        case .devices: devicesReport = result
        case .toolStorage: storageReport = result
        case .aiTools: aiToolsReport = result
        case .review: applyReview(result)
        }
        return result
    }

    private func mark(_ scope: DeveloperResourcesScope, _ state: RoomDeveloperScanPart.State, token: UUID) {
        guard generation == token, let index = scanParts.firstIndex(where: { $0.scope == scope }) else { return }
        scanParts[index].state = state
    }

    private func showWorktreesProgress(token: UUID) {
        guard generation == token else { return }
        resourceProgress = Self.worktreesProgress
        activityCenter?.reportScanLabel(.developer, label: "Agent worktrees", files: 0, bytes: 0)
    }

    private func finishScan(token: UUID, progress: String) {
        guard generation == token else { return }
        #if !ROOM_APP_STORE
        sharing?.stop()
        if worktreeBuildsState == .reading || worktreeBuildsState == .waiting { worktreeBuildsState = .stopped }
        #endif
        isScanningResources = false
        task = nil
        if buildFoldersState == .reading || buildFoldersState == .waiting { buildTask?.cancel(); buildFoldersState = .stopped }
        buildTask = nil
        for index in scanParts.indices where scanParts[index].state != .done { scanParts[index].state = .stopped }
        activityCenter?.clear(.developer)
        resourceProgress = progress
    }

    private func applyReview(_ result: DeveloperResourcesReport) {
        report = result
        let summary = RoomDeveloperRooms.summarize(projects: result.projects, artifacts: result.toolchains,
                                                   scanPartial: result.isPartial || result.cancelled)
        self.summary = summary
        let orphanKeys = Set(summary.orphans.map { $0.artifact.key })
        let referencedKeys = Set(result.toolchains.map(\.key)).subtracting(orphanKeys)
        let updated = unreferenced.updated(orphanKeys: orphanKeys, referencedKeys: referencedKeys,
                                          scanComplete: !summary.partial, now: result.scannedAt)
        if updated != unreferenced {
            unreferenced = updated
            if !unreferencedReadOnly { unreferencedStore.save(updated) }
        }
    }

    // MARK: Build folders

    /// Searches the home for projects of every kind and measures their build folders, beside the other parts.
    private func startBuildFolders(in home: URL?, skipped: Set<String>, token: UUID) {
        buildTask?.cancel(); buildTask = nil
        guard let home, let read = discovery?.buildFolders else { buildFoldersState = nil; return }
        buildFoldersState = .reading
        #if ROOM_APP_STORE
        // The search reads through the home's grant; losing that grant must discard what it found.
        if let grant = grant(containing: home) { scannedAccess.insert(grant.id + ":" + grant.url.path) }
        #endif
        let close = openScope(containing: home)
        let progress: @Sendable (String) -> Void = { [weak self] name in
            guard let model = self else { return }
            Task { @MainActor in model.noteBuildProgress(name, token: token) }
        }
        buildTask = Task { [weak self] in
            defer { close() }
            let result = await read(home, skipped, progress)
            await self?.sortKeeps?.load()
            await self?.ignoreStore?.load()
            guard let self, self.generation == token else { return }
            let cancelled = Task.isCancelled
            self.projectScan = result
            // A stopped search suggests nothing: what it saw of each project may be too little to judge.
            self.buildFoldersState = cancelled ? .stopped : .done
            self.tickedProjects = self.suggestedProjects
            if !cancelled { self.untickedByHand = [] }
        }
    }

    /// Names the project being measured once the other parts are done and the scan is waiting on this one.
    private func noteBuildProgress(_ name: String, token: UUID) {
        guard generation == token, buildFoldersState == .reading,
              resourceProgress == Self.buildFoldersProgress || resourceProgress.hasPrefix("Measuring ") else { return }
        resourceProgress = "Measuring \(name)…"
    }

    private func canTickBuilds(_ projectID: String) -> Bool {
        guard !isScanning, let project = projectScan?.projects.first(where: { $0.id == projectID }) else { return false }
        return !RoomDeveloperBuildFolders.movable(project, keepingDependencies: keepDependencies,
                                                  keptProjects: keptDependencyProjects).isEmpty
            && !RoomDeveloperBuildFolders.overlaps(project, keptPaths: buildProtections)
    }

    func toggleBuildFolders(_ projectID: String) {
        guard canTickBuilds(projectID) else { return }
        if tickedProjects.remove(projectID) == nil {
            tickedProjects.insert(projectID)
            untickedByHand.remove(projectID)
        } else {
            untickedByHand.insert(projectID)
        }
        undoRevision += 1
    }

    /// Room's own ticking and unticking, which says nothing about what the person wants.
    func tick(_ ids: Set<String>) {
        tickedProjects.formUnion(ids.filter(canTickBuilds))
    }

    func untick(_ ids: Set<String>) { tickedProjects.subtract(ids) }

    func untickBuilds(overlapping kept: RoomProtectionPath) {
        let projects = (projectScan?.projects ?? []).filter {
            tickedProjects.contains($0.id) && RoomDeveloperBuildFolders.overlaps($0, keptPaths: [kept])
        }
        tickedProjects.subtract(projects.map(\.id))
        #if !ROOM_APP_STORE
        untickWorktrees { worktree in
            let origin = WorktreeOrigin(tree: worktree.tree, repository: worktree.repository)
            return worktree.builds.contains { RoomWorktreeBuildRows.isKept($0.url, origin, by: [kept]) }
        }
        #endif
    }

    /// Everything ticked: project build folders and, in the Direct edition, worktree builds.
    var selectedBuildBytes: Int64 {
        let projects = RoomDeveloperBuildFolders.bytes(projectScan, selection: buildSelection,
                                                       keepingDependencies: keepDependencies, keptProjects: keptDependencyProjects)
        #if ROOM_APP_STORE
        return projects
        #else
        return RoomDeveloperPresentation.sum([projects] + selectedWorktreeBuilds.map(\.build.bytes))
        #endif
    }

    /// The ticked folders, for the review sheet.
    var selectedBuildFolders: [(url: URL, project: URL, name: String, bytes: Int64)] {
        let selection = buildSelection
        return (projectScan?.projects ?? []).filter { selection.contains($0.id) }.flatMap { project in
            RoomDeveloperBuildFolders.movable(project, keepingDependencies: keepDependencies, keptProjects: keptDependencyProjects)
                .map { ($0.url, project.url, project.name + " · " + $0.name, $0.bytes) }
        }
    }

    /// Takes what moved to Trash off the page, so it never counts twice.
    func removeMoved(_ receipt: FolderTrashReceipt) {
        let moved = Set(receipt.items.filter { $0.status == .trashed }.map(\.originalPath))
        guard !moved.isEmpty else { return }
        undoRevision += 1
        #if !ROOM_APP_STORE
        if var scan = worktreeScan {
            for index in scan.worktrees.indices {
                scan.worktrees[index].builds.removeAll { moved.contains($0.url.standardizedFileURL.path) }
            }
            replaceWorktreeScan(scan)
        }
        #endif
        guard let scan = projectScan else { return }
        buildMeasurement.reset()
        projectScan = RoomDeveloperBuildFolders.removing(moved, from: scan)
        tickedProjects = buildSelection.filter { id in projectScan?.projects.contains { $0.id == id && $0.buildBytes > 0 } == true }
    }

    #if DEBUG
    /// Screenshot fixture only.
    func debugInstall(projects: DeveloperProjectScan) {
        projectScan = projects
        tickedProjects = suggestedProjects
        untickedByHand = []
    }
    #endif

    // MARK: Other large folders

    /// Offered once the projects are known, and only where Room searches the home itself.
    var canDescribeOthers: Bool {
        searchableHome != nil && discovery?.otherFolders != nil && projectScan != nil && !isScanning
    }

    /// The person asked: finds the large folders no rule covers and says what they are. It changes nothing that can be
    /// ticked or moved.
    func describeOthers() {
        guard canDescribeOthers, !isLookingForOthers, let home = searchableHome, let find = discovery?.otherFolders
        else { return }
        if let found = otherFolders {
            // Apple Intelligence may have been switched on since the folders were found.
            otherTask = Task { [weak self] in
                await self?.otherDescriptions.refreshAvailability()
                guard let self, !Task.isCancelled, self.otherFolders == found else { return }
                self.describe(found, home: home)
            }
            return
        }
        let projects = projectScan?.projects ?? []
        let skipped = Set(skippedPaths)
        // Hidden folders the page already measures as a tool's storage are explained there.
        let known = Set(RoomDeveloperFolderRole.allCases.compactMap { role -> String? in
            guard role != .project, let path = role.suggestedURL(in: home)?.standardizedFileURL.path else { return nil }
            let prefix = home.standardizedFileURL.path + "/"
            return path.hasPrefix(prefix) ? path.dropFirst(prefix.count).split(separator: "/").first.map(String.init) : nil
        })
        let close = openScope(containing: home)
        isLookingForOthers = true
        let token = generation
        otherTask = Task { [weak self] in
            defer { close() }
            let found = await find(home, projects, known, skipped)
            guard let self, !Task.isCancelled, self.generation == token else { return }
            self.isLookingForOthers = false
            self.otherFolders = found
            self.describe(found, home: home)
        }
    }

    private func describe(_ found: DeveloperOtherFolders.Result, home: URL) {
        #if ROOM_APP_STORE
        let scopes = [grant(containing: home)?.url].compactMap { $0 }
        #else
        let scopes: [URL] = []
        #endif
        otherDescriptions.describe(found.folders.map(RoomLeftItem.init(other:)), scopes: scopes)
    }

    /// Stop keeps the folders found and what has been said about them.
    func stopDescribingOthers() {
        otherTask?.cancel(); otherTask = nil
        isLookingForOthers = false
        otherDescriptions.stop()
    }

    /// The projects those folders were found beside are being read again, or can no longer be read.
    private func discardOthers() {
        otherTask?.cancel(); otherTask = nil
        isLookingForOthers = false
        otherFolders = nil
        otherDescriptions.reset()
    }

    #if DEBUG
    /// Screenshot fixture only.
    func debugInstall(otherFolders: DeveloperOtherFolders.Result) { self.otherFolders = otherFolders }
    #endif

    func clearUnreferencedHistory() {
        buildMeasurement.reset()
        unreferencedLoad?.cancel()
        unreferencedLoad = nil
        unreferencedStore.writer?.discardPending(for: .developerUnreferenced)
        unreferenced = RoomDevUnreferenced()
    }

    func stop() {
        #if !ROOM_APP_STORE
        sharing?.stop()
        #endif
        if buildMeasurement.busy { buildMeasurement.reset() }
        if worktrees?.isScanning == true { worktrees?.stop() }
        buildTask?.cancel()
        guard isScanningResources else { return }
        task?.cancel()
        resourceProgress = "Stopping…"
    }
    private func persist() { if let data = try? JSONEncoder().encode(records) { defaults.set(data, forKey: key) } }

    /// Use only locations from this Developer scan. Keep the original bookmark
    /// alive during each read, and require the same approval at completion.
    func buildApprovals(for scope: DeveloperBuildScope) -> [RoomAccessFolder]? {
        guard !isScanning, !isChoosingFolder, buildFoldersState != .stopped,
              buildProjects.contains(where: { $0.path == scope.project.path }) else { return nil }
        let tools = buildTools
        guard scope.shared.allSatisfy({ url in tools.contains { !$0.xcode && $0.url.path == url.path } }),
              scope.derivedData.allSatisfy({ url in tools.contains { $0.xcode && $0.url.path == url.path } })
        else { return nil }
        var grants: [RoomAccessFolder] = []
        for url in scope.roots {
            guard !isSkipped(url) else { return nil }
            if let grant = grant(containing: url) {
                if !grants.contains(grant) { grants.append(grant) }
            } else {
                #if ROOM_APP_STORE
                return nil
                #else
                guard let home = searchableHome, RoomFileAccess.contains(parent: home, child: url) else { return nil }
                #endif
            }
        }
        return grants
    }
}

extension RoomLeftItem {
    nonisolated init(other folder: DeveloperOtherFolders.Folder) {
        self.init(url: folder.url, place: folder.place, name: folder.url.lastPathComponent, bytes: folder.bytes,
                  files: folder.files, modifiedAt: folder.modifiedAt, reason: nil, isPartial: folder.partial,
                  tools: folder.tools)
    }
}

struct RoomGradleVersionGroup: Identifiable {
    let version: String?
    let resources: [GradleDeveloperResource]
    let projects: [GradleProjectWrapper]
    var id: String { version ?? "shared" }
    var title: String { version.map { "Gradle \($0)" } ?? "Shared resources" }
    var bytes: Int64 { RoomDeveloperPresentation.sum(resources.map(\.allocatedBytes)) }
}

enum RoomDeveloperPresentation {
    nonisolated static func sum(_ bytes: [Int64]) -> Int64 {
        bytes.reduce(0) { result, value in
            let addition = result.addingReportingOverflow(max(0, value))
            return addition.overflow ? Int64.max : addition.partialValue
        }
    }
    static func groups(_ resources: [GradleDeveloperResource]) -> [RoomGradleVersionGroup] {
        Dictionary(grouping: resources, by: { $0.version ?? "" }).map { key, values in
            let uses = values.flatMap(\.projectUses)
            let projects = Dictionary(grouping: uses, by: \.id).compactMap { $0.value.first }.sorted { $0.projectURL.path < $1.projectURL.path }
            return RoomGradleVersionGroup(version: key.isEmpty ? nil : key, resources: values.sorted { $0.allocatedBytes > $1.allocatedBytes }, projects: projects)
        }.sorted { $0.bytes == $1.bytes ? $0.id < $1.id : $0.bytes > $1.bytes }
    }
    static func activityTitle(_ state: DeveloperResourceActivityState) -> String {
        switch state {
        case .observedUse: "Use observed"
        case .possibleUse: "Possible use"
        case .notObserved: "No use in sample"
        case .unknown: "Activity unknown"
        }
    }
    static func referenceTitle(_ count: Int) -> String {
        count == 0 ? "No selected project reference" : "\(count) selected \(count == 1 ? "project" : "projects")"
    }
}
