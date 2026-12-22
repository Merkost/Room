import AppKit
import Foundation
import Observation
import RoomCore

struct RoomCacheLocationGroup: Identifiable {
    struct Location: Identifiable {
        let id: String
        let title: String
        let url: URL
    }

    let id: String
    let title: String
    let isPersonal: Bool
    var locations: [Location]
}

nonisolated struct RoomCleanupCandidate: Equatable, Identifiable, Sendable {
    let id: UUID
    let name: String
    let url: URL
    let bytes: Int64
    let identity: FileIdentity?
    let fingerprint: String?
    let scannedDevice: UInt64?

    var shortParent: String { url.deletingLastPathComponent().pathComponents.suffix(2).joined(separator: "/") }

    var reclaimTarget: RoomReclaimTarget {
        RoomReclaimTarget(url: url, scanned: identity, fingerprint: fingerprint, bytes: bytes)
    }
}

@Observable
@MainActor
final class RoomViewModel {
    let cachesCheckStore: RoomCachesCheckStore
    let makeRoomStore: RoomMakeRoomStore?
    @ObservationIgnored private let mapStore: RoomTreeStore?
    private let sortKeeps: RoomSortStore?
    let activityCenter: RoomActivityCenter?
    let ignoreStore: RoomIgnoreStore?
    private(set) var sources: [RoomSource] = []
    private(set) var protectedSources: [RoomProtectedSource] = []
    private(set) var selection: Set<String> = []
    private(set) var activity: [RoomActivity] = []
    @ObservationIgnored private var historyRevision: UInt64 = 0
    /// Sources the person put something back to lately. Room stops ticking them; they can still be ticked by hand.
    private(set) var putBack: Set<String> = []
    private(set) var isAfterRestore = false
    private(set) var measuredSourceCount = 0
    private(set) var readableSourceCount = 0
    private(set) var cleanupProgress: [UUID: ActivityStatus] = [:]
    private(set) var movedReceiptID: UUID?
    private(set) var isScanning = false
    private(set) var scanScope: RoomCacheScanScope = .full
    private(set) var isPartialScan = false
    private(set) var currentScanPath = ""
    private(set) var scannedLocationCount = 0
    private(set) var scanLocationCount = 0
    /// This model's own move, restore or rule change.
    private(set) var working = false
    private(set) var activeRestore: (id: UUID, paths: Set<String>)?
    /// Folder moves, restores and sharing can outlive a window. Read the operation
    /// directly so commands and Quit see it before the next SwiftUI update.
    let folderTrash: RoomFolderTrashModel
    var isWorking: Bool { working || folderTrash.isMoving }
    private(set) var scanProgress: Double?
    private(set) var lastScanned: Date?
    private(set) var inspectionConfiguration: CacheConfiguration?
    private(set) var configurationRevision = UUID()
    var errorMessage: String?
    var operationAlert: RoomActionAlert?
    private(set) var scanIssues: [String] = []
    private(set) var availableBytes: Int64 = 0
    private(set) var capacityBytes: Int64 = 0

    @ObservationIgnored private var engine: CacheEngine
    @ObservationIgnored private var recoveryEngine: CacheEngine
    @ObservationIgnored private let usesInjectedEngine: Bool
    private var report: ScanReport?
    @ObservationIgnored private(set) var scanTask: Task<Void, Never>?
    @ObservationIgnored private var scanGeneration = UUID()
    @ObservationIgnored private let beforeScanPublication: (@MainActor (ScanReport) async -> Void)?
    @ObservationIgnored private var sourceGroups: [String: [CacheGroup]] = [:]
    @ObservationIgnored private var movedEntryIDs: Set<UUID> = []
    @ObservationIgnored private var ignoredEntryIDs: Set<UUID> = []
    @ObservationIgnored private var mapCleanupPaths = RoomMapCleanupPathIndex([])
    @ObservationIgnored private(set) var cleanupCandidatesByID: [UUID: RoomCleanupCandidate] = [:]
    private var candidateRevision = UUID()
    @ObservationIgnored private var candidateIndex: [String: CandidateIndex] = [:] {
        didSet {
            candidateRevision = UUID()
            cleanupCandidatesByID = candidateIndex.values.reduce(into: [:]) { byID, index in
                for item in index.items { byID[item.id] = item }
            }
            // Disk Map offers only what is ticked for you; the rest is chosen on Clean Up.
            mapCleanupPaths = RoomMapCleanupPathIndex(candidateIndex.filter { !RoomCacheRow.isHandPicked($0.key) }.values.flatMap { index in
                zip(index.items, index.scanPaths).compactMap { $0.bytes > 0 ? $1 : nil }
            })
        }
    }
    private var excludedEntryIDs: Set<UUID> = []

    @MainActor private final class CandidateIndex {
        let items: [RoomCleanupCandidate]
        let ids: Set<UUID>
        let bytesByID: [UUID: Int64]
        let bytes: Int64
        let idsByDevice: [UInt64?: Set<UUID>]
        let newestChange: Date?
        let scanPaths: [String]

        // A plan needs the original standardized file URLs. History and Disk Map
        // can reuse the path strings we collected when sorting the scan.
        lazy var paths = items.map { $0.url.standardizedFileURL.path }
        lazy var pathSet = Set(scanPaths.lazy.map(RoomRegrowth.scanKey))

        init?(entries: [CacheEntry]) {
            guard entries.contains(where: { $0.byteCount > 0 }) else { return nil }
            let keyed: [(entry: CacheEntry, path: String)] = entries.map { ($0, $0.url.path) }
            let ranked = keyed.sorted { a, b in
                if a.entry.byteCount != b.entry.byteCount { return a.entry.byteCount > b.entry.byteCount }
                return a.path < b.path
            }
            scanPaths = ranked.map { $0.path }
            items = ranked.map { entry, _ in
                RoomCleanupCandidate(id: entry.id, name: entry.name, url: entry.url, bytes: entry.byteCount,
                                     identity: entry.scannedIdentity, fingerprint: entry.scannedFingerprint,
                                     scannedDevice: entry.scannedDevice)
            }
            bytesByID = Dictionary(items.map { ($0.id, $0.bytes) }, uniquingKeysWith: { first, _ in first })
            ids = Set(bytesByID.keys)
            bytes = bytesByID.values.reduce(0, +)
            idsByDevice = items.reduce(into: [:]) { $0[$1.scannedDevice, default: []].insert($1.id) }
            newestChange = entries.lazy.map(\.modifiedAt).max()
        }

        func device(excluding excluded: Set<UUID> = []) -> UInt64? {
            let devices = idsByDevice.lazy.filter { !$0.value.isSubset(of: excluded) }.map(\.key)
            return RoomCleanUpList.commonDevice(devices)
        }
    }
    #if !ROOM_APP_STORE
    @ObservationIgnored private var checkingWeekly = false
    #endif

    #if ROOM_APP_STORE
    @ObservationIgnored private let fileAccess: RoomFileAccess
    @ObservationIgnored private let storeReview: RoomStoreFolderReview
    @ObservationIgnored private var storeReviewKey: StoreReviewKey?
    @ObservationIgnored private var storeReviewGeneration = UUID()
    @ObservationIgnored private var storeScanGrants: Set<String> = []
    private(set) var isPreparingStoreReview = false
    private(set) var lastStoreMoveCompleted = false
    private(set) var lastStoreRestoreCompleted = false

    private enum StoreReviewKey: Equatable { case cleanup(UUID, Set<UUID>), restore(RoomRestorePlan) }
    var approvedStoreFolderCount: Int { fileAccess.folders.count }
    var storeAccessRevision: [String] { fileAccess.folders.map { $0.id + ":" + $0.url.path }.sorted() }
    var npmBatch: NPMDiscoveryCoverage? { lastScanned != nil ? report?.npmDiscovery : nil }
    var canContinueNPM: Bool {
        npmBatch?.nextCursor != nil && !isScanning && canScan && !usesInjectedEngine
            && storeScanGrants == Set(storeAccessRevision)
    }
    var storeReviewLocations: [URL] { storeReview.locations }
    var storeGrantedPaths: Set<String> { storeReview.grantedPaths }
    var storeTrashPaths: Set<String> { storeReview.trashPaths }
    var storeAllLocationsGranted: Bool { storeReview.allGranted }
    var canRunStoreCleanup: Bool {
        canReviewCleanup && hasStoreCleanupApproval(for: selectedEntryIDs)
    }

    func hasStoreCleanupApproval(for entryIDs: Set<UUID>) -> Bool {
        guard let report else { return false }
        return storeReviewKey == .cleanup(report.id, entryIDs) && storeReview.allGranted
            && !isWorking && !isScanning && !isPreparingStoreReview
    }
    func canRunStoreRestore(_ plan: RoomRestorePlan) -> Bool {
        storeReviewKey == .restore(plan) && storeReview.allGranted && !isWorking && !isScanning && !isPreparingStoreReview
    }
    #endif

    var totalBytes: Int64 { sources.reduce(0) { $0 + $1.bytes } }
    var selectedBytes: Int64 {
        selection.reduce(0) { $0 + selectedBytes(for: $1) }
    }

    var isDeepScan: Bool { scanScope == .full }
    var clearableBytes: Int64 { sources.reduce(0) { $0 + $1.eligibleBytes } }
    /// Cache suggestions, leaving out what the person put back.
    var suggestedBytes: Int64 { sources.filter { !putBack.contains($0.id) }.reduce(0) { $0 + $1.eligibleBytes } }
    private(set) var recentRows: [RoomCacheRow] = []
    private(set) var offeredRows: [RoomCacheRow] = []
    private(set) var inUseRows: [RoomCacheRow] = []
    /// Everything Clean Up offers to move: ticked for you, used recently, installed apps' caches and open right now.
    var foundBytes: Int64 { clearableBytes + (recentRows + offeredRows + inUseRows).reduce(0) { $0 + $1.bytes } }
    /// While a scan runs: what each source will offer, as far as it was read.
    private(set) var foundSoFar: [String: Int64] = [:]
    /// Partial results regroup everything found so far, so they are taken a few times a second, not on every report.
    @ObservationIgnored private var lastPartialAt: ContinuousClock.Instant?
    @ObservationIgnored private var partialFiles = 0
    @ObservationIgnored private var partialBytes: Int64 = 0
    private static let partialInterval = Duration.milliseconds(250)
    var recentBytes: Int64 { recentRows.reduce(0) { $0 + $1.bytes } }
    var offeredBytes: Int64 { offeredRows.reduce(0) { $0 + $1.bytes } }
    /// What the check measured and leaves where it is, with what Room can say about each folder.
    let descriptions: RoomDescribeModel
    /// What the person ticked among the folders Clean Up sorted into groups.
    var found = RoomFoundSelection()
    /// Cache rows the person unticked, in whole or in part, since the last finished check.
    private(set) var untickedByHand: Set<String> = []
    /// Moves on with each tick by hand and each move, either of which ends Undo in Clean Up.
    private(set) var undoRevision = 0
    /// Installers left in Downloads, as of the last finished check. Never ticked.
    private(set) var installers: [RoomLeftItem] = []
    private(set) var downloadedInstallerPaths: Set<String> = []
    /// What came back after cleanups, for Make Room's ranking.
    @ObservationIgnored let regrowth: RoomRegrowthStore
    @ObservationIgnored private let findInstallers: (@Sendable () -> [OldInstaller])?
    var heldBytes: Int64 { max(0, totalBytes - clearableBytes) }
    var hasPartialMeasurements: Bool {
        isPartialScan || report?.npmDiscovery?.isBatch == true || !scanIssues.isEmpty || sources.contains(where: \.isPartial)
    }
    var hasReport: Bool { lastScanned != nil && report != nil }
    var movedReceipt: RoomActivity? { activity.first { $0.id == movedReceiptID } }
    var cachesStatus: String {
        if isScanning { return "Scanning…" }
        if isAfterRestore { return "Put back · scan again" }
        if movedReceipt != nil { return "Just now" }
        if isPartialScan { return "Stopped" }
        return cachesCheckStore.check?.caption(now: Date(), calendar: .current) ?? "Never scanned"
    }

    var checkLocations: [RoomCacheLocationGroup] {
        #if ROOM_APP_STORE
        fileAccess.folders.map { folder in
            RoomCacheLocationGroup(id: folder.id, title: folder.name, isPersonal: true,
                locations: [.init(id: folder.id, title: folder.name, url: folder.url)])
        }
        #else
        Self.standardCheckLocations
        #endif
    }

    #if !ROOM_APP_STORE
    private static let standardCheckLocations: [RoomCacheLocationGroup] = {
        let roots = CacheConfiguration.standard.roots
        let ordered = roots.filter { $0.category != "agents" } + roots.filter { $0.category == "agents" }
        var orderedIDs: [String] = []
        var groups: [String: RoomCacheLocationGroup] = [:]
        for root in ordered {
            let id = familyID(root.id)
            if groups[id] == nil {
                orderedIDs.append(id)
                groups[id] = .init(id: id, title: familyTitle(id, fallback: root.title), isPersonal: false, locations: [])
            }
            groups[id]?.locations.append(.init(id: root.id, title: root.title, url: root.url))
        }
        return orderedIDs.compactMap { groups[$0] }
    }()
    #endif
    var canScan: Bool {
        #if ROOM_APP_STORE
        !isWorking && !isPreparingStoreReview
        #else
        !isWorking
        #endif
    }
    var canRescanFromMenu: Bool {
        #if ROOM_APP_STORE
        canScan && (usesInjectedEngine || (RoomStoreEnvironment.userHome != nil && !fileAccess.folders.isEmpty))
        #else
        canScan
        #endif
    }

    func rescanFromMenu() {
        guard canRescanFromMenu else { return }
        scan()
    }

    var canEditSelection: Bool {
        guard report != nil, !isScanning, !isPartialScan, !isWorking else { return false }
        #if ROOM_APP_STORE
        return !isPreparingStoreReview && storeScanGrants.isSubset(of: Set(storeAccessRevision))
        #else
        return true
        #endif
    }
    var canReviewCleanup: Bool { canEditSelection && selectedBytes > 0 }
    var cacheReviewSnapshot: RoomCleanupReview.CacheSnapshot? {
        guard canReviewCleanup, let report else { return nil }
        return .init(reportID: report.id, candidates: candidateRevision, rows: cleanupRows, selected: selection)
    }

    func isCurrentCleanupReview(_ snapshot: RoomCleanupReview.CacheSnapshot) -> Bool {
        snapshot.reportID == spacePlanReportID && snapshot.candidates == candidateRevision
    }
    func cleanupReviewIssue(in snapshot: RoomCleanupReview.CacheSnapshot, review: RoomCleanupReview,
                            hidden: Bool) -> String? {
        guard isCurrentCleanupReview(snapshot) else { return "The scan changed. Close this review and scan again." }
        guard !hidden else { return "Show names to review these items before moving them." }
        guard review.selected == selection, review.selectedEntryIDs == selectedEntryIDs else {
            return "Your selection changed. Close this review and check it again."
        }
        return nil
    }

    var menuReviewTarget: RoomCleanupReview.MenuTarget? {
        guard canEditSelection, let report, !hasPartialMeasurements,
              let check = cachesCheckStore.check, !check.partial, check.at == lastScanned,
              check.isCurrent(at: Date(), invalidatedAt: cachesCheckStore.invalidatedAt) else { return nil }
        let bytes = selectedBytes
        guard bytes > 0 else { return nil }
        return .init(reportID: report.id, candidates: candidateRevision, selected: selection,
                     excluded: excludedEntryIDs, bytes: bytes)
    }

    func menuReview(matching target: RoomCleanupReview.MenuTarget) -> RoomCleanupReview.CacheSnapshot? {
        guard target == menuReviewTarget else { return nil }
        return cacheReviewSnapshot
    }

    var cleanupRows: [RoomCleanupReview.Row] {
        sources.filter(\.isAvailable).map { source in
            cleanupRow(source.id, name: source.name, bytes: source.eligibleBytes,
                       consequence: source.cleanupConsequences.joined(separator: "\n"))
        } + recentRows.map { row in
            let source = sources.first { $0.id == row.sourceID }
            return cleanupRow(row.id, name: "\(row.name), \(row.note)", bytes: row.bytes,
                              consequence: Self.recentConsequence(source?.recentConsequences ?? []))
        } + offeredRows.map { row in
            let source = sources.first { $0.id == row.sourceID }
            return cleanupRow(row.id, name: "\(row.name), \(row.note)", bytes: row.bytes,
                              consequence: Self.offeredConsequence(source?.offeredConsequences ?? []))
        }
    }

    /// "Logs older than 30 days move to Trash" is untrue of a recent item ticked by hand.
    nonisolated static func withoutAgeRule(_ consequence: String) -> String {
        consequence.replacingOccurrences(of: #" older than \d+ days"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    nonisolated static func recentConsequence(_ consequences: [String]) -> String {
        (["Used recently. You ticked it yourself."] + consequences).joined(separator: "\n")
    }

    nonisolated static func offeredConsequence(_ consequences: [String]) -> String {
        (["An installed app’s cache. You ticked it yourself."] + consequences).joined(separator: "\n")
    }

    private func cleanupRow(_ key: String, name: String, bytes: Int64, consequence: String) -> RoomCleanupReview.Row {
        // An unchecked source can be added in Review. A partially checked one can
        // only be restored to the exact subset named when the review opened.
        let available = candidateIndex[key]?.ids ?? []
        let ids = selection.contains(key) ? selectedIDs(for: key) : available
        let partial = ids.count < available.count
        let single = partial && ids.count == 1 ? ids.first.flatMap { cleanupCandidatesByID[$0] } : nil
        let title: String
        if let single {
            let npm = key == "npm-downloads" || key == RoomCacheRow.recentKey("npm-downloads")
            title = RoomReviewNames.partial(name, entry: single, verifiedNPM: npm)
        } else {
            title = partial ? "\(name) · \(ids.count) of \(available.count)" : name
        }
        #if ROOM_APP_STORE
        let parents = Set(ids.compactMap { cleanupCandidatesByID[$0]?.url.deletingLastPathComponent().path })
        #else
        let parents = Set<String>()
        #endif
        return .init(id: key, name: title, bytes: bytes, consequence: consequence, entryIDs: ids,
                     parentFolders: parents, pickedBytes: partial ? selectedBytes(for: key) : bytes,
                     location: single?.url.path)
    }

    init(engine: CacheEngine? = nil, cachesCheckStore: RoomCachesCheckStore = RoomCachesCheckStore(),
         makeRoomStore: RoomMakeRoomStore? = nil, activityCenter: RoomActivityCenter? = nil,
         ignoreStore: RoomIgnoreStore? = nil, mapStore: RoomTreeStore? = nil, sortKeeps: RoomSortStore? = nil,
         access: RoomFileAccess? = nil, beforeScanPublication: (@MainActor (ScanReport) async -> Void)? = nil,
         storePicker: (@MainActor (URL, Bool) async -> URL?)? = nil, descriptions: RoomDescribeModel? = nil,
         findInstallers: (@Sendable () -> [OldInstaller])? = nil, regrowth: RoomRegrowthStore? = nil,
         folderTrash: RoomFolderTrashModel? = nil) {
        self.folderTrash = folderTrash ?? RoomFolderTrashModel()
        self.findInstallers = findInstallers
        self.regrowth = regrowth ?? .shared
        self.descriptions = descriptions ?? RoomDescribeModel(most: RoomDescribeModel.everyFolder)
        self.cachesCheckStore = cachesCheckStore
        self.makeRoomStore = makeRoomStore
        self.activityCenter = activityCenter
        self.ignoreStore = ignoreStore
        self.mapStore = mapStore
        self.sortKeeps = sortKeeps
        self.beforeScanPublication = beforeScanPublication
        #if ROOM_APP_STORE
        let access = access ?? .shared
        self.fileAccess = access
        self.storeReview = RoomStoreFolderReview(picker: storePicker)
        let initialEngine = engine ?? Self.makeStoreEngine(approvedFolders: access.folders.map(\.url))
        #else
        let initialEngine = engine ?? CacheEngine(configurationProvider: { .full })
        #endif
        self.engine = initialEngine
        recoveryEngine = initialEngine
        usesInjectedEngine = engine != nil
        self.folderTrash.ignoreStore = ignoreStore
        self.folderTrash.otherCleanupBusy = { [weak self] in self?.working == true }
    }

    func setScanScope(_ scope: RoomCacheScanScope) {
        guard !isWorking, !isScanning, scope != scanScope else { return }
        scanScope = scope
        #if ROOM_APP_STORE
        if !usesInjectedEngine { engine = Self.makeStoreEngine(approvedFolders: fileAccess.folders.map(\.url)) }
        discardStoreReview()
        #else
        let full = scope == .full
        engine = CacheEngine(configurationProvider: { full ? .full : .standard })
        #endif
        report = nil
        inspectionConfiguration = nil
        configurationRevision = UUID()
        sources = []
        recentRows = []
        offeredRows = []
        inUseRows = []
        descriptions.reset()
        sourceGroups = [:]
        candidateIndex = [:]
        excludedEntryIDs = []
        protectedSources = []
        selection = []
        lastScanned = nil
        isPartialScan = false
        activityCenter?.clear(.caches)
        scanIssues = []
        scanProgress = nil
        currentScanPath = ""
    }

    func scanDeep() {
        guard !isWorking, !isScanning else { return }
        setScanScope(.full)
        scan()
    }

    func scanStandard() {
        guard !isWorking, !isScanning else { return }
        setScanScope(.quick)
        scan()
    }

    func scan() {
        found.clear()
        scan(npmContinuation: nil)
    }

    #if ROOM_APP_STORE
    func continueNPM() {
        guard canContinueNPM, let nextCursor = npmBatch?.nextCursor else { return }
        scan(npmContinuation: nextCursor)
    }
    #endif

    private func scan(npmContinuation: String?) {
        guard !isWorking, !isScanning else { return }
        #if ROOM_APP_STORE
        guard !isPreparingStoreReview else { return }
        if !usesInjectedEngine {
            guard RoomStoreEnvironment.userHome != nil else { errorMessage = RoomStoreAccessError.homeUnavailable.localizedDescription; return }
            guard !fileAccess.folders.isEmpty else { chooseStoreFolder(scanAfterApproval: true); return }
            engine = Self.makeStoreEngine(approvedFolders: fileAccess.folders.map(\.url), npmContinuation: npmContinuation)
        }
        discardStoreReview()
        let approvedFolders = fileAccess.folders.map(\.url)
        storeScanGrants = Set(storeAccessRevision)
        #else
        if !usesInjectedEngine {
            let full = scanScope == .full
            engine = CacheEngine(configurationProvider: { full ? .full : .standard })
        }
        #endif
        let generation = UUID()
        scanGeneration = generation
        movedReceiptID = nil
        movedEntryIDs = []
        isAfterRestore = false
        isScanning = true
        isPartialScan = true
        foundSoFar = [:]
        lastPartialAt = nil
        partialFiles = 0
        partialBytes = 0
        lastScanned = nil
        if let previous = report { apply(previous, selectInitially: false, allowsCleanup: false) }
        report = nil
        selection = []
        excludedEntryIDs = []
        candidateIndex = [:]
        activityCenter?.reportScanLabel(.caches, label: "Scanning caches…", files: 0, bytes: 0)
        scanIssues = []
        scanProgress = 0
        scannedLocationCount = 0
        scanLocationCount = 0
        currentScanPath = "Preparing cache and temporary locations…"
        scanTask = Task { [weak self, engine] in
            await self?.ignoreStore?.load()
            await self?.sortKeeps?.load()
            guard self?.scanGeneration == generation else { return }
            #if ROOM_APP_STORE
            let scopes = approvedFolders.map { ($0, $0.startAccessingSecurityScopedResource()) }
            defer { Self.endStoreReadAccess(scopes) }
            #endif
            let result = await engine.scan { [weak self] progress in
                await self?.receiveProgress(progress, generation: generation)
            }
            let measuredConfiguration = result.cancelled || Task.isCancelled ? nil : await engine.resolvedInspectionConfiguration()
            await self?.beforeScanPublication?(result)
            let past = await self?.recoveryEngine.history() ?? []
            guard let self, self.scanGeneration == generation else { return }
            self.putBack = Self.putBack(past, now: Date())
            self.isScanning = false
            self.scanTask = nil
            if result.cancelled || Task.isCancelled {
                if !result.groups.isEmpty { self.apply(result, selectInitially: false, allowsCleanup: false) }
                self.activityCenter?.post(.stopped(measured: self.scannedLocationCount, of: self.scanLocationCount), from: .caches)
                self.selection = []
                self.report = nil
                self.lastScanned = nil
                self.isPartialScan = true
                self.scanIssues.append("The scan was stopped. These measurements are partial and cannot be cleaned.")
                return
            }
            self.isPartialScan = false
            self.scanProgress = 1
            self.inspectionConfiguration = measuredConfiguration
            self.configurationRevision = UUID()
            self.apply(result, selectInitially: npmContinuation == nil)
            if let at = self.lastScanned {
                self.cachesCheckStore.save(RoomCachesCheck(at: at, bytes: self.clearableBytes,
                                                           partial: self.hasPartialMeasurements))
            }
            let checked: RoomActivityPillState = self.measuredSourceCount > 0 && self.readableSourceCount == 0
                ? .failed(action: "Room couldn't read any caches.") : .ok(sentence: "Caches scanned")
            self.activityCenter?.post(checked, from: .caches)
            await self.refreshHistory()
        }
    }

    private func receiveProgress(_ progress: CacheScanProgress, generation: UUID) {
        guard scanGeneration == generation, isScanning else { return }
        currentScanPath = progress.currentPath
        scannedLocationCount = progress.completedRoots
        scanLocationCount = progress.totalRoots
        scanProgress = progress.totalRoots > 0 ? Double(progress.completedRoots) / Double(progress.totalRoots) : nil
        let now = ContinuousClock.now
        if !progress.partialReport.groups.isEmpty, lastPartialAt.map({ now - $0 >= Self.partialInterval }) ?? true {
            lastPartialAt = now
            apply(progress.partialReport, selectInitially: false, allowsCleanup: false)
            count(progress.found)
            partialFiles = progress.partialReport.groups.reduce(0) { $0 + $1.entries.reduce(0) { $0 + $1.fileCount } }
            partialBytes = progress.partialReport.totalBytes
        }
        // The place being measured is named on every report; only the totals behind it are as fresh as the last regroup.
        if !progress.currentPath.isEmpty {
            let name = progress.partialReport.groups.last(where: { $0.rootURL.path == progress.currentPath })?.title
                ?? URL(fileURLWithPath: progress.currentPath).lastPathComponent
            let label = "\(name) · \(progress.completedRoots) of \(progress.totalRoots) places"
            activityCenter?.reportScanLabel(.caches, label: label, files: partialFiles, bytes: partialBytes)
        }
    }

    private func count(_ found: Set<UUID>) {
        foundSoFar = sourceGroups.mapValues { groups in
            groups.flatMap(\.entries).filter { found.contains($0.id) && !ignoredEntryIDs.contains($0.id) }.reduce(0) { $0 + $1.byteCount }
        }
    }

    func cancelScan() {
        guard isScanning else { return }
        scanTask?.cancel()
        selection = []
    }

    func toggleSelection(id: String) {
        setSelection(id: id, selected: !selection.contains(id) || partiallySelectedSource(id))
    }

    @discardableResult
    func setReviewSelection(in snapshot: RoomCleanupReview.CacheSnapshot, id: String, selected: Bool) -> Bool {
        guard canEditSelection, isCurrentCleanupReview(snapshot), let index = candidateIndex[id],
              let row = snapshot.rows.first(where: { $0.id == id }),
              !row.entryIDs.isEmpty, row.entryIDs.isSubset(of: index.ids) else { return false }
        if selected {
            selection.insert(id)
            excludedEntryIDs.formUnion(index.ids.subtracting(row.entryIDs))
            excludedEntryIDs.subtract(row.entryIDs)
        } else {
            selection.remove(id)
        }
        noteByHand(id, unticked: !selected)
        selectionChanged()
        return true
    }

    func setSelection(id: String, selected: Bool) {
        guard canEditSelection, candidateIndex[id] != nil else { return }
        if selected { tick([id]) } else { untick([id]) }
        noteByHand(id, unticked: !selected)
    }

    /// Room's own ticking and unticking, which says nothing about what the person wants.
    func tick(_ ids: Set<String>) {
        guard canEditSelection else { return }
        for id in ids {
            guard let index = candidateIndex[id] else { continue }
            selection.insert(id)
            excludedEntryIDs.subtract(index.ids)
        }
        selectionChanged()
    }

    func untick(_ ids: Set<String>) {
        guard canEditSelection else { return }
        selection.subtract(ids)
        selectionChanged()
    }

    /// An unticked row stays remembered until all of it is ticked again.
    private func noteByHand(_ id: String, unticked: Bool) {
        if unticked {
            untickedByHand.insert(id)
        } else if !partiallySelectedSource(id) {
            untickedByHand.remove(id)
        }
        undoRevision += 1
    }

    func selectRecommended() {
        guard canEditSelection else { return }
        setRecommendedSelection()
        selectionChanged()
    }

    private func setRecommendedSelection() {
        untickedByHand = []
        undoRevision += 1
        selection = Set(candidateIndex.keys.filter(isTickedForYou))
        excludedEntryIDs = []
        if let sortKeeps { untickCaches(overlapping: RoomSortKeep.currentPaths(sortKeeps.records, at: .now)) }
    }

    func untickCaches(overlapping keptPaths: [RoomProtectionPath]) {
        guard !keptPaths.isEmpty else { return }
        let conflicts = selectedEntryIDs.filter { id in
            cleanupCandidatesByID[id].map { Self.touches($0.url, keptPaths) } ?? false
        }
        excludedEntryIDs.formUnion(conflicts)
        selection = selection.filter { !selectedIDs(for: $0).isEmpty }
    }

    /// Keeps are recorded by standardized path, so the other side is compared the same way.
    private static func touches(_ url: URL, _ keptPaths: [RoomProtectionPath]) -> Bool {
        let path = RoomProtectionPath(url.standardizedFileURL.path)
        return keptPaths.contains { $0.overlaps(path) }
    }

    func clearSelection() {
        guard canEditSelection else { return }
        selection = []
        excludedEntryIDs = []
        selectionChanged()
    }

    var selectedEntryIDs: Set<UUID> {
        selection.reduce(into: []) { $0.formUnion(selectedIDs(for: $1)) }
    }

    private func selectedIDs(for sourceID: String) -> Set<UUID> {
        guard selection.contains(sourceID), let index = candidateIndex[sourceID] else { return [] }
        return index.ids.subtracting(excludedEntryIDs)
    }

    func cleanupCandidates(for sourceID: String) -> [RoomCleanupCandidate] {
        candidateIndex[sourceID]?.items ?? []
    }

    func cleanupCandidates(matching ids: Set<UUID>) -> [UUID: RoomCleanupCandidate] {
        ids.reduce(into: [:]) { $0[$1] = cleanupCandidatesByID[$1] }
    }

    var reclaimScopes: [URL] {
        #if ROOM_APP_STORE
        fileAccess.folders.map(\.url)
        #else
        RoomFileAccess.shared.folders.map(\.url)
        #endif
    }

    func mapCleanupAction(at url: URL, includesContents: Bool = true) -> RoomMapCleanupAction? {
        if isScanning { return .checking }
        guard !isWorking else { return nil }
        guard hasReport else { return .check }
        guard canEditSelection else { return nil }
        let path = url.roomLexicallyNormalized.path
        if mapCleanupPaths.contains(path: path, includesContents: includesContents) { return .review }
        #if ROOM_APP_STORE
        if let folder = fileAccess.approval(for: url), !storeScanGrants.contains(folder.id + ":" + folder.url.path) {
            return .check
        }
        #endif
        return includesContents ? .empty : nil
    }

    func makeMapCleanup(at url: URL, includesContents: Bool = true) -> RoomMapCleanup? {
        guard canEditSelection, let report else { return nil }
        let path = url.roomLexicallyNormalized.path
        var seen: Set<UUID> = []
        var rows: [RoomCleanupReview.Row] = []
        for source in sources where source.isAvailable {
            for item in cleanupCandidates(for: source.id)
                where item.bytes > 0 && RoomMapCleanup.matches(item.url, path: path, includesContents: includesContents)
                    && seen.insert(item.id).inserted {
                #if ROOM_APP_STORE
                let parents = Set([item.url.deletingLastPathComponent().path])
                #else
                let parents = Set<String>()
                #endif
                rows.append(.init(id: item.id.uuidString, name: item.name, bytes: item.bytes,
                    consequence: source.cleanupConsequences.joined(separator: "\n"), entryIDs: [item.id],
                    parentFolders: parents, location: item.url.path, sourceID: source.id))
            }
        }
        guard !rows.isEmpty else { return nil }
        rows.sort { $0.bytes == $1.bytes ? ($0.location ?? "") < ($1.location ?? "") : $0.bytes > $1.bytes }
        let kept = sortKeeps.map { RoomSortKeep.currentPaths($0.records, at: .now) } ?? []
        let unticked = rows.filter { row in
            !kept.isEmpty && row.location.map { Self.touches(URL(fileURLWithPath: $0), kept) } == true
        }
        return RoomMapCleanup(location: url, reportID: report.id, rows: rows, includesContents: includesContents,
                              unticked: Set(unticked.map(\.id)))
    }

    func canCleanMapSelection(_ request: RoomMapCleanup, entryIDs: Set<UUID>) -> Bool {
        canEditSelection && !entryIDs.isEmpty && isCurrentMapSelection(request, entryIDs: entryIDs)
    }

    func isCurrentMapSelection(_ request: RoomMapCleanup, entryIDs: Set<UUID>) -> Bool {
        guard hasReport, report?.id == request.reportID else { return false }
        guard !entryIDs.isEmpty else { return true }
        guard request.includes(entryIDs) else { return false }
        let path = request.location.roomLexicallyNormalized.path
        var remaining = entryIDs
        for index in candidateIndex.values {
            for item in index.items where remaining.contains(item.id) && item.bytes > 0 && request.matches(item.url, path: path) {
                remaining.remove(item.id)
            }
            if remaining.isEmpty { return true }
        }
        return false
    }

    var spacePlanReportID: UUID? {
        !isScanning && !isPartialScan ? report?.id : nil
    }

    /// The quickest return a later scan saw for anything in this source, if it came back within a week.
    func returnedFast(_ sourceID: String) -> RoomRegrowth? {
        guard let index = candidateIndex[sourceID] else { return nil }
        return regrowth.fastest(in: index.pathSet)
    }

    var spacePlanCandidates: [RoomMakeRoomPlan.Candidate] {
        guard canEditSelection else { return [] }
        return sources.filter { $0.isAvailable && !$0.isPartial && !$0.isInspectionOnly && !putBack.contains($0.id) }
            .compactMap { source in
                guard let index = candidateIndex[source.id], !containsWholeDerivedData(source.id) else { return nil }
                return .init(id: source.id, bytes: source.eligibleBytes, kind: .cache(lossLabel(of: source.id, \.isEligible)),
                             paths: index.paths, scannedDevice: index.device(),
                             returnsWithin: regrowth.fastest(in: index.pathSet)?.days)
            }
    }

    func liveSpacePlanCandidates() async -> [RoomMakeRoomPlan.Candidate] {
        guard canEditSelection, let scan = spacePlanReportID else { return [] }
        let offered = spacePlanCandidates.filter { $0.tier != nil }
        let idsBySource = offered.map { ($0.id, candidateIndex[$0.id]?.ids ?? []) }
        let ids = idsBySource.reduce(into: Set<UUID>()) { $0.formUnion($1.1) }
        #if ROOM_APP_STORE
        let scopes = beginStoreReadAccess()
        defer { Self.endStoreReadAccess(scopes) }
        #endif
        let held = await engine.heldSpacePlanEntries(ids)
        guard !Task.isCancelled, canEditSelection, scan == spacePlanReportID else { return [] }
        let available = Set(idsBySource.filter { $0.1.isDisjoint(with: held) }.map(\.0))
        return spacePlanCandidates.filter { available.contains($0.id) }
    }

    /// Replace only the source ticks the plan manages, including any partial ticks within them.
    func applySpacePlan(_ plan: RoomMakeRoomPlan) {
        guard canEditSelection else { return }
        let managed = plan.managedIDs.intersection(candidateIndex.keys)
        selection = plan.replacingTicks(selection).intersection(candidateIndex.keys)
        for id in managed {
            if let items = candidateIndex[id] { excludedEntryIDs.subtract(items.ids) }
        }
        selectionChanged()
    }

    func makeSpacePlanCacheReview(_ plan: RoomMakeRoomPlan) -> RoomSpacePlanCacheReview? {
        guard canEditSelection, let scan = plan.scan, spacePlanReportID == scan.caches else { return nil }
        let sources = spacePlanCandidates.filter { $0.tier != nil && plan.pickedIDs.contains($0.id) }
        var seen: Set<UUID> = []
        let rows = sources.flatMap { source in
            cleanupCandidates(for: source.id).filter { seen.insert($0.id).inserted }.map { item in
                RoomCleanupReview.Row(id: item.id.uuidString, name: item.name, bytes: item.bytes, consequence: "",
                                      entryIDs: [item.id], parentFolders: [item.url.deletingLastPathComponent().path],
                                      location: item.url.path, sourceID: source.id)
            }
        }
        guard !rows.isEmpty else { return nil }
        return RoomSpacePlanCacheReview(scan: scan, sourceIDs: Set(sources.map(\.id)), rows: rows, goal: plan.reviewGoal)
    }

    func isCurrentSpacePlanReview(_ review: RoomSpacePlanCacheReview, entryIDs: Set<UUID>) -> Bool {
        guard spacePlanReportID == review.scan.caches, entryIDs.isSubset(of: review.entryIDs) else { return false }
        let available = review.sourceIDs.reduce(into: Set<UUID>()) { ids, sourceID in
            if !putBack.contains(sourceID), let index = candidateIndex[sourceID] { ids.formUnion(index.ids) }
        }
        return entryIDs.isSubset(of: available)
    }

    func setSpacePlanReviewSelection(_ review: RoomSpacePlanCacheReview, row: RoomCleanupReview.Row, selected: Bool) {
        guard canEditSelection, review.rows.contains(row),
              isCurrentSpacePlanReview(review, entryIDs: row.entryIDs) else { return }
        if selected {
            for key in review.sourceIDs {
                guard let index = candidateIndex[key], !index.ids.isDisjoint(with: row.entryIDs) else { continue }
                if selection.insert(key).inserted { excludedEntryIDs.formUnion(index.ids) }
            }
            excludedEntryIDs.subtract(row.entryIDs)
        } else {
            excludedEntryIDs.formUnion(row.entryIDs)
            selection = selection.filter { !selectedIDs(for: $0).isEmpty }
        }
        for key in review.sourceIDs where candidateIndex[key]?.ids.isDisjoint(with: row.entryIDs) == false {
            noteByHand(key, unticked: !selected)
        }
    }

    func source(containing path: String) -> RoomSource? {
        guard path.hasPrefix("/") else { return nil }
        let url = URL(fileURLWithPath: path)
        let matches = sourceGroups.flatMap { sourceID, groups in
            groups.filter { RoomFileAccess.contains(parent: $0.rootURL, child: url) }
                .map { (sourceID, $0.rootURL.path.count) }
        }
        guard let match = matches.max(by: { $0.1 < $1.1 }) else { return nil }
        return sources.first { $0.id == match.0 }
    }

    func isEntrySelected(_ id: UUID, sourceID: String) -> Bool {
        selection.contains(sourceID) && !excludedEntryIDs.contains(id) && candidateIndex[sourceID]?.ids.contains(id) == true
    }

    func selectedBytes(for sourceID: String) -> Int64 {
        guard selection.contains(sourceID), let index = candidateIndex[sourceID] else { return 0 }
        return index.bytes - excludedEntryIDs.intersection(index.ids).reduce(0) { $0 + (index.bytesByID[$1] ?? 0) }
    }

    func selectedDevice(for sourceID: String) -> UInt64? {
        guard selection.contains(sourceID) else { return nil }
        return candidateIndex[sourceID]?.device(excluding: excludedEntryIDs)
    }

    func partiallySelectedSource(_ sourceID: String) -> Bool {
        selection.contains(sourceID) && candidateIndex[sourceID].map { !$0.ids.isDisjoint(with: excludedEntryIDs) } == true
    }

    func toggleEntrySelection(id: UUID, sourceID: String) {
        guard canEditSelection, let index = candidateIndex[sourceID], index.ids.contains(id) else { return }
        if !selection.contains(sourceID) {
            selection.insert(sourceID)
            excludedEntryIDs.formUnion(index.ids)
            excludedEntryIDs.remove(id)
        } else if excludedEntryIDs.remove(id) == nil {
            excludedEntryIDs.insert(id)
        }
        if index.ids.isSubset(of: excludedEntryIDs) { selection.remove(sourceID) }
        noteByHand(sourceID, unticked: !isEntrySelected(id, sourceID: sourceID))
        selectionChanged()
    }

    private func selectionChanged() {
        #if ROOM_APP_STORE
        if case .cleanup(_, let previousIDs) = storeReviewKey {
            do { try reconcileCleanupReview(previousIDs: previousIDs) }
            catch { discardStoreReview(); errorMessage = error.localizedDescription }
        }
        #endif
    }

    @discardableResult
    func cleanSelected(reviewedIDs: Set<UUID>? = nil, showsAlert: Bool = true,
                       stillAllowed: () -> Bool = { true }) async -> ActivityReceipt? {
        let selected = selectedEntryIDs
        let ids = reviewedIDs ?? selected
        guard canReviewCleanup, ids.isSubset(of: selected) else { return nil }
        let recent = candidateIndex.filter { RoomCacheRow.isRecentKey($0.key) }
            .reduce(into: Set<UUID>()) { $0.formUnion($1.value.ids) }
        return await performCleanup(ids, includingRecent: ids.intersection(recent), keepsCacheSelection: ids != selected,
                                    showsAlert: showsAlert, stillAllowed: stillAllowed)
    }

    func cleanMapSelection(_ request: RoomMapCleanup, entryIDs: Set<UUID>) async {
        guard canCleanMapSelection(request, entryIDs: entryIDs) else { return }
        _ = await performCleanup(entryIDs, keepsCacheSelection: true)
    }

    private func performCleanup(_ ids: Set<UUID>, includingRecent: Set<UUID> = [], keepsCacheSelection: Bool,
                                showsAlert: Bool = true, stillAllowed: () -> Bool = { true }) async -> ActivityReceipt? {
        guard !ids.isEmpty, !isWorking, stillAllowed() else { return nil }
        operationAlert = nil
        #if ROOM_APP_STORE
        lastStoreMoveCompleted = false
        guard hasStoreCleanupApproval(for: ids) else { errorMessage = RoomStoreAccessError.approvalRequired.localizedDescription; return nil }
        let scopes = beginStoreReadAccess()
        #endif
        working = true
        defer {
            working = false
            #if ROOM_APP_STORE
            Self.endStoreReadAccess(scopes)
            discardStoreReview()
            #endif
        }
        #if ROOM_APP_STORE
        do {
            let required = try await engine.authorizationLocations(entryIDs: Array(ids))
            guard storeScanGrants.isSubset(of: Set(storeAccessRevision)) else { throw RoomStoreAccessError.reviewChanged }
            try storeReview.validate(exactly: required)
        } catch { errorMessage = error.localizedDescription; return nil }
        #endif
        await cachesCheckStore.invalidateBeforeFileChange(at: Date())
        guard !Task.isCancelled, stillAllowed() else { return nil }
        cleanupProgress = [:]
        let receipt = await engine.clean(entryIDs: ids, includingRecent: includingRecent) { [weak self] id, status in
            await self?.reportCleanupProgress(id: id, status: status)
        }
        await makeRoomStore?.recordMove(receipt: receipt)
        let movedPaths = receipt.items.filter { $0.status == .trashed }.map(\.originalURL)
        for url in movedPaths { await mapStore?.markChanged(under: url, at: receipt.date) }
        if !keepsCacheSelection {
            selection = []
            excludedEntryIDs = []
        }
        #if ROOM_APP_STORE
        lastStoreMoveCompleted = receipt.trashedCount > 0
        #endif
        if receipt.trashedCount > 0 {
            undoRevision += 1
            movedEntryIDs.formUnion(receipt.items.filter { $0.status == .trashed }.map(\.id))
            if let report { apply(report, selectInitially: false) }
        }
        var reasons: [RoomMoveFailure: Int] = [:]
        for item in receipt.items where item.status == .failed { reasons[item.failure ?? .other, default: 0] += 1 }
        if receipt.items.count < ids.count { reasons[.staleScan] = ids.count - receipt.items.count }
        let outcome = RoomMoveOutcome(movedCount: receipt.trashedCount, movedBytes: receipt.trashedBytes, failures: reasons,
            withoutRecoveryInfo: receipt.items.filter { $0.status == .trashed && $0.trashIdentity == nil }.count)
        activityCenter?.clear(.caches)
        activityCenter?.post(outcome.pill(receiptID: receipt.id, format: RoomFormat.gb), from: .makeRoom)
        if showsAlert {
            operationAlert = outcome.alert(format: RoomFormat.gb)
            if !receipt.issues.isEmpty { errorMessage = receipt.issues.prefix(4).map(\.message).joined(separator: "\n\n") }
        }
        await refreshHistory()
        // Whoever hears of the move looks its receipt up in History, so it has to be there first.
        if receipt.trashedCount > 0 { movedReceiptID = receipt.id }
        return receipt
    }

    private func reportCleanupProgress(id: UUID, status: ActivityStatus) {
        cleanupProgress[id] = status
    }

    func restore(record: RoomActivity) async {
        guard let plan = record.restorePlan else { return }
        await restore(plan: plan)
    }

    @discardableResult
    func restore(plan: RoomRestorePlan) async -> RoomRestoreOutcome? {
        guard !isWorking, !isScanning, plan.count > 0 else { return nil }
        // Avoid flashing a spinner for a fast rename. Verifying a large cache
        // can take longer, so mark only the rows the person asked to put back.
        let progress = Task {
            try await Task.sleep(for: .milliseconds(220))
            try Task.checkCancellation()
            let paths: Set<String> = switch plan.items {
            case .caches(let items): Set(items.map(\.originalURL.path))
            case .folders(let items): Set(items.map(\.originalPath))
            }
            activeRestore = (plan.id, paths)
        }
        defer { progress.cancel(); activeRestore = nil }
        errorMessage = nil
        operationAlert = nil
        guard case .caches(let requested) = plan.items else { return await restoreFolders(plan) }
        let scope = RoomRestoreScope.only(requested)
        #if ROOM_APP_STORE
        lastStoreRestoreCompleted = false
        guard canRunStoreRestore(plan) else {
            errorMessage = RoomStoreAccessError.approvalRequired.localizedDescription
            return nil
        }
        let scopes = beginStoreReadAccess()
        #endif
        working = true
        defer {
            working = false
            #if ROOM_APP_STORE
            Self.endStoreReadAccess(scopes)
            discardStoreReview()
            #endif
        }
        #if ROOM_APP_STORE
        let operationEngine: CacheEngine
        do {
            try storeReview.validate(exactly: storeReview.locations)
            let originalParents = storeReview.locations.filter { !storeReview.trashPaths.contains($0.path) }
            operationEngine = usesInjectedEngine ? recoveryEngine : Self.makeStoreEngine(
                approvedFolders: fileAccess.folders.map(\.url), restoreParents: originalParents)
            let parents = try await operationEngine.restoreAuthorizationLocations(receiptID: plan.id, scope: scope)
            let fallbackItems = try await operationEngine.restoreTrashAuthorizationLocations(receiptID: plan.id, scope: scope)
            guard Set(fallbackItems.map(\.path)).isSubset(of: storeReview.trashPaths) else { throw RoomStoreAccessError.reviewChanged }
            let reviewedTrash = storeReview.locations.filter { storeReview.trashPaths.contains($0.path) }
            try storeReview.validate(exactly: parents + reviewedTrash)
        } catch {
            errorMessage = error.localizedDescription
            await refreshHistory()
            return nil
        }
        await cachesCheckStore.invalidateBeforeFileChange(at: Date())
        let result = await operationEngine.restore(receiptID: plan.id, scope: scope, approvedTrashItems: storeReview.approvedTrashItems)
        lastStoreRestoreCompleted = result.restoredCount > 0
        #else
        await cachesCheckStore.invalidateBeforeFileChange(at: Date())
        let result = await recoveryEngine.restore(receiptID: plan.id, scope: scope)
        #endif
        let outcome = RoomRestoreOutcome(restored: result.restoredCount, skipped: result.skips)
        reportRestore(outcome)
        if result.restoredCount == 0 && !result.issues.isEmpty {
            errorMessage = result.issues.prefix(4).map(\.message).joined(separator: "\n\n")
        }
        if result.restoredCount > 0 {
            if result.receipt.finalWriteFailed {
                errorMessage = "Room couldn’t save the updated receipt. Check History before you quit."
            }
            report = nil
            selection = []
            excludedEntryIDs = []
            candidateIndex = [:]
            movedReceiptID = nil
            isAfterRestore = true
        }
        await refreshHistory()
        if result.restoredCount > 0 {
            let ids = Set(requested.map(\.id))
            let restoredAt = Date.now
            for item in result.receipt.items where item.status == .restored && ids.contains(item.id) {
                await mapStore?.markChanged(under: item.originalURL, at: restoredAt)
            }
        }
        await makeRoomStore?.checkNow()
        return outcome
    }

    private func restoreFolders(_ plan: RoomRestorePlan) async -> RoomRestoreOutcome? {
        guard case .folders(let targets) = plan.items, folderTrash.canMove else { return nil }
        guard let result = await folderTrash.restore(plan) else {
            errorMessage = "This receipt changed. Open History and choose the items again."
            return nil
        }
        let paths = Set(targets.map(\.originalPath))
        let restored = result.items.filter { $0.status == .restored && paths.contains($0.originalPath) }
        let skipped = targets.count - restored.count
        let outcome = RoomRestoreOutcome(restored: restored.count, skipped: skipped > 0 ? [.other: skipped] : [:])
        reportRestore(outcome)
        if restored.isEmpty {
            operationAlert = nil
            errorMessage = result.items.first { paths.contains($0.originalPath) }?.message
                ?? "Room couldn’t put these items back. Check Trash in Finder."
        } else if result.receiptWriteFailed {
            errorMessage = "Room couldn’t save the updated receipt. Check History before you quit."
        }
        let restoredAt = Date.now
        for item in restored {
            await mapStore?.markChanged(under: URL(fileURLWithPath: item.originalPath), at: restoredAt)
        }
        return outcome
    }

    private func reportRestore(_ outcome: RoomRestoreOutcome) {
        if let toast = outcome.toast {
            activityCenter?.clear(.makeRoom)
            activityCenter?.post(.ok(sentence: toast), from: .restore)
        }
        operationAlert = outcome.alert
    }

    func revealHistoryItem(_ item: RoomActivityItem, in receipt: RoomActivity,
                           hidden: () -> Bool = { RoomHideControl.shared.state.isOn },
                           show: (URL) -> Void = { NSWorkspace.shared.activateFileViewerSelecting([$0]) }) async -> Bool {
        guard !hidden(), !isWorking, !Task.isCancelled else { return false }
        #if ROOM_APP_STORE
        let scopes = fileAccess.folders.compactMap { folder -> (URL, Bool)? in
            guard item.path.hasPrefix(folder.url.path + "/") else { return nil }
            return (folder.url, folder.url.startAccessingSecurityScopedResource())
        }
        defer { Self.endStoreReadAccess(scopes) }
        #endif
        let verified: URL?
        if item.wasPutBack {
            verified = await receipt.verifiedRestoredURL(for: item)
        } else {
            guard item.canShowInTrash, receipt.details.contains(item) else { return false }
            switch receipt.originals {
            case .caches(let items):
                guard let saved = items.first(where: { $0.id == item.cacheID && $0.originalURL.path == item.path }) else { return false }
                verified = await recoveryEngine.verifiedTrashURL(receiptID: receipt.id, item: saved)
            case .folders(let items):
                guard let saved = items.first(where: { $0.originalPath == item.path }) else { return false }
                verified = await folderTrash.verifiedTrashURL(receiptID: receipt.id, item: saved)
            case nil: return false
            }
        }
        guard let url = verified, !hidden(), !isWorking, !Task.isCancelled else { return false }
        #if ROOM_APP_STORE
        let scoped = !item.wasPutBack && url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        #endif
        show(url)
        return true
    }

    func reveal(source: RoomSource) {
        let roots = sourceGroups[source.id, default: []].map(\.rootURL)
        guard !roots.isEmpty else { return }
        NSWorkspace.shared.activateFileViewerSelecting(roots)
    }

    func neverSuggest(_ source: RoomSource) async -> Set<UUID> {
        guard !isScanning, !isWorking else { return [] }
        working = true
        defer { working = false }
        return await addIgnoreLocations(sourceGroups[source.id, default: []].map(\.rootURL))
    }

    func chooseIgnoreLocation() async {
        guard !isScanning, !isWorking else { return }
        working = true
        defer { working = false }
        let folder = await RoomNativeFolderPicker.shared.choose(title: "Never Suggest",
            message: "Choose a folder to leave out of cleanup suggestions.", prompt: "Add Folder", initialURL: nil)
        if let folder { _ = await addIgnoreLocations([folder]) }
    }

    func removeIgnoreRules(_ ids: Set<UUID>) async {
        guard !isScanning, !isWorking, let ignoreStore else { return }
        working = true
        defer { working = false }
        do {
            try await ignoreStore.remove(ids)
            applyIgnoreChanges()
        } catch { errorMessage = error.localizedDescription }
    }

    private func addIgnoreLocations(_ locations: [URL]) async -> Set<UUID> {
        guard !isScanning, let ignoreStore else { return [] }
        do {
            #if ROOM_APP_STORE
            let approved = try locations.map { url -> (url: URL, accessFolderID: String?) in
                let folder = fileAccess.folders.filter { RoomFileAccess.contains(parent: $0.url, child: url) }
                    .max { $0.url.path.count < $1.url.path.count }
                guard let folder else { throw RoomIgnoreError.outsideApprovedFolder }
                return (url, folder.id)
            }
            #else
            let approved = locations.map { (url: $0, accessFolderID: nil as String?) }
            #endif
            let added = try await ignoreStore.add(approved)
            if !added.isEmpty { applyIgnoreChanges() }
            return added
        } catch {
            errorMessage = error.localizedDescription
            return []
        }
    }

    private func applyIgnoreChanges() {
        guard let report, !isScanning else { return }
        apply(report, selectInitially: false)
        if let at = lastScanned {
            cachesCheckStore.save(.init(at: at, bytes: clearableBytes, partial: hasPartialMeasurements))
        }
    }

    #if !ROOM_APP_STORE
    func weeklyQuickCheck() async -> RoomWeeklyCheckRecord? {
        guard !isWorking, !isScanning, !checkingWeekly else { return nil }
        checkingWeekly = true
        defer { checkingWeekly = false }
        await ignoreStore?.load()
        guard !isWorking, !isScanning, !Task.isCancelled,
              let disk = try? RoomVolumeCapacity.read(), let volume = disk.volumeID else { return nil }
        let rules = ignoreStore?.rules ?? []
        let report = await CacheEngine(configurationProvider: { .standard }).scan()
        guard !isWorking, !isScanning, !Task.isCancelled, !report.isPartial,
              let after = try? RoomVolumeCapacity.read(), after.volumeID == volume, after.device == disk.device else { return nil }
        let record = await RoomWeeklyCheck.measure(report: report, rules: rules, volumeID: volume)
        guard !isWorking, !isScanning, !Task.isCancelled, rules == (ignoreStore?.rules ?? []) else { return nil }
        return record
    }
    #endif

    func revealProtected(source: RoomProtectedSource) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: source.path)])
    }

    func openTrash() {
        #if ROOM_APP_STORE
        guard let home = RoomStoreEnvironment.userHome else { return }
        let trash = home.appendingPathComponent(".Trash", isDirectory: true)
        #else
        let trash = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash", isDirectory: true)
        #endif
        NSWorkspace.shared.open(trash)
    }

    /// Agent sources first, then by what could go; equal sizes go by name, so rows keep their places between checks.
    nonisolated static func listsBefore(_ a: (agents: Bool, bytes: Int64, name: String, id: String),
                                        _ b: (agents: Bool, bytes: Int64, name: String, id: String)) -> Bool {
        if a.agents != b.agents { return a.agents }
        if a.bytes != b.bytes { return a.bytes > b.bytes }
        let names = a.name.localizedStandardCompare(b.name)
        return names == .orderedSame ? a.id < b.id : names == .orderedAscending
    }

    private static func regrowthEvidence(in groups: [CacheGroup]) -> [String: RoomRegrowth.Seen] {
        Dictionary(groups.lazy.flatMap(\.entries).map {
            (RoomRegrowth.scanKey($0.url.path), RoomRegrowth.Seen(bytes: $0.byteCount, identity: $0.scannedIdentity))
        }, uniquingKeysWith: { $0.bytes >= $1.bytes ? $0 : $1 })
    }

    private func apply(_ result: ScanReport, selectInitially: Bool, allowsCleanup: Bool = true) {
        report = allowsCleanup ? result : nil
        if allowsCleanup, !result.cancelled {
            // Whatever Room moved and this complete scan finds again is evidence for the next plan.
            regrowth.record(RoomRegrowth.observe(activity, found: Self.regrowthEvidence(in: result.groups),
                                                 scannedAt: result.scannedAt, since: regrowth.forgottenAt))
        }
        if allowsCleanup { lastScanned = result.scannedAt }
        availableBytes = result.volume.availableBytes
        capacityBytes = result.volume.totalBytes
        scanIssues = result.issues.map { "\($0.url.path): \($0.message)" }
        measuredSourceCount = result.groups.count
        readableSourceCount = result.groups.filter { !$0.entries.isEmpty || $0.issues.isEmpty }.count
        let groups = result.groups.filter { !$0.entries.isEmpty || !$0.issues.isEmpty }
        let ignoreRules = ignoreStore?.rules ?? []
        ignoredEntryIDs = ignoreRules.isEmpty ? [] : Set(groups.flatMap { group in
            RoomIgnoreFilter.isIgnored(rootPath: group.rootURL.path, rules: ignoreRules) ? group.entries
                : group.entries.filter { RoomIgnoreFilter.keeps(path: $0.url.path, rules: ignoreRules) }
        }.map(\.id))
        sourceGroups = Dictionary(grouping: groups) { Self.familyID($0.id) }
        sources = sourceGroups.map { key, groups in
            let entries = groups.flatMap(\.entries).filter { !movedEntryIDs.contains($0.id) }
            let eligible = allowsCleanup ? entries.filter { $0.eligibility.isEligible && !ignoredEntryIDs.contains($0.id) } : []
            let reasons = Array(Set(entries.compactMap(\.eligibility.reason))).sorted()
            let title = Self.familyTitle(key, fallback: groups.first?.title ?? key)
            let roots = groups.map(\.rootURL)
            let paths = roots.map(\.path).sorted().joined(separator: "\n")
            let previewURL = Set(roots).count == 1 ? roots.first : nil
            let consequences = Array(Set(groups.map(\.consequence))).sorted().joined(separator: "\n\n")
            let cleanupConsequences = Array(Set(groups.filter { group in
                group.eligibleEntries.contains { !ignoredEntryIDs.contains($0.id) && !movedEntryIDs.contains($0.id) }
            }
                .map(\.consequence).filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })).sorted()
            let recentConsequences = Array(Set(groups.filter { group in
                group.recentEntries.contains { !ignoredEntryIDs.contains($0.id) && !movedEntryIDs.contains($0.id) }
            }.map { Self.withoutAgeRule($0.consequence) }.filter { !$0.isEmpty })).sorted()
            let offeredConsequences = Array(Set(groups.filter { group in
                group.entries.contains { $0.eligibility.isOffered && !ignoredEntryIDs.contains($0.id) && !movedEntryIDs.contains($0.id) }
            }.map(\.consequence).filter { !$0.isEmpty })).sorted()
            let issues = groups.flatMap(\.issues).map(\.message)
            let held = Dictionary(grouping: entries.filter { !allowsCleanup || !$0.eligibility.isEligible || ignoredEntryIDs.contains($0.id) }) {
                if ignoredEntryIDs.contains($0.id) { return "You asked Room not to suggest this" }
                return allowsCleanup ? ($0.eligibility.reason ?? "Held for review") : "Scan incomplete. Finish measuring before cleanup."
            }
                .map { RoomHeldReason(reason: $0.key, bytes: $0.value.reduce(0) { $0 + $1.byteCount }, count: $0.value.count) }
                .sorted { $0.bytes > $1.bytes }
            let inspectionOnly = groups.allSatisfy { $0.isInspectionOnly == true }
            let eligibilityNote = inspectionOnly
                ? "These resources stay in place. Manage them with their owning application or tool."
                : "Each source sets its own age and validation rules. Recent, changed, or unsupported items stay held."
            return RoomSource(
                id: key,
                name: title,
                subtitle: familySubtitle(key, fallback: groups.count == 1 ? groups.first?.subtitle : nil),
                path: paths,
                previewURL: previewURL,
                notes: ([consequences, eligibilityNote] + reasons + issues).filter { !$0.isEmpty }.joined(separator: "\n\n"),
                symbol: groups.first?.symbol ?? "shippingbox",
                category: RoomCategory(rawValue: groups.first?.category ?? "developer") ?? .developer,
                bytes: entries.reduce(0) { $0 + $1.byteCount },
                eligibleBytes: eligible.reduce(0) { $0 + $1.byteCount },
                entryCount: entries.count,
                selectableCount: eligible.count,
                blockedReason: !allowsCleanup ? "Measurement only until the scan completes." : eligible.isEmpty ? (held.first?.reason ?? reasons.first ?? issues.first ?? "No old, unchanged cache items are available.") : nil,
                isPartial: !allowsCleanup || groups.contains(where: \.isPartial),
                heldReasons: held,
                largestEntries: entries.sorted { $0.byteCount > $1.byteCount }.prefix(20).map {
                    RoomSourceEntry(name: $0.name, path: $0.url.path, bytes: $0.byteCount,
                        reason: ignoredEntryIDs.contains($0.id) ? "You asked Room not to suggest this" : $0.eligibility.reason)
                },
                isInspectionOnly: inspectionOnly,
                cleanupConsequences: cleanupConsequences,
                recentConsequences: recentConsequences,
                offeredConsequences: offeredConsequences
            )
        }.filter { $0.entryCount > 0 || $0.isPartial || $0.blockedReason != nil && movedEntryIDs.isEmpty }.sorted {
            Self.listsBefore((agents: $0.category == .agents, bytes: $0.eligibleBytes, name: $0.name, id: $0.id),
                             (agents: $1.category == .agents, bytes: $1.eligibleBytes, name: $1.name, id: $1.id))
        }
        // Entries that are not ticked for you, listed by what the person can do with them.
        func listed(_ sourceID: String, _ matches: (Eligibility) -> Bool) -> [CacheEntry] {
            guard allowsCleanup else { return [] }
            return (sourceGroups[sourceID] ?? []).flatMap(\.entries).filter {
                matches($0.eligibility) && $0.byteCount > 0 && !movedEntryIDs.contains($0.id) && !ignoredEntryIDs.contains($0.id)
            }
        }
        let now = Date()
        recentRows = sources.compactMap { source in
            let entries = listed(source.id, \.isRecent)
            guard let newest = entries.map(\.modifiedAt).max() else { return nil }
            return RoomCacheRow(id: RoomCacheRow.recentKey(source.id), sourceID: source.id, name: source.name,
                                previewURL: source.previewURL, note: RoomCacheRow.recentNote(newest: newest, now: now),
                                bytes: entries.reduce(0) { $0 + $1.byteCount })
        }.sorted { $0.bytes == $1.bytes ? $0.id < $1.id : $0.bytes > $1.bytes }
        offeredRows = sources.compactMap { source in
            let entries = listed(source.id, \.isOffered)
            guard let newest = entries.map(\.modifiedAt).max() else { return nil }
            return RoomCacheRow(id: RoomCacheRow.offeredKey(source.id), sourceID: source.id, name: source.name,
                                previewURL: source.previewURL, note: RoomCacheRow.unchangedNote(newest: newest, now: now),
                                bytes: entries.reduce(0) { $0 + $1.byteCount })
        }.sorted { $0.bytes == $1.bytes ? $0.id < $1.id : $0.bytes > $1.bytes }
        inUseRows = sources.compactMap { source in
            let entries = listed(source.id, \.isInUse)
            guard let reason = entries.max(by: { $0.byteCount < $1.byteCount })?.eligibility.reason else { return nil }
            return RoomCacheRow(id: "inuse:" + source.id, sourceID: source.id, name: source.name, previewURL: source.previewURL,
                                note: RoomCacheRow.inUseNote(reason), bytes: entries.reduce(0) { $0 + $1.byteCount })
        }.sorted { $0.bytes == $1.bytes ? $0.id < $1.id : $0.bytes > $1.bytes }
        protectedSources = result.protectedData.map {
            RoomProtectedSource(id: $0.id, name: $0.title, path: $0.url.path,
                reason: $0.reason, bytes: $0.byteCount)
        }
        // Built aside and assigned once: each assignment rebuilds the Disk Map path index.
        var candidates: [String: CandidateIndex] = [:]
        if allowsCleanup {
            candidates = sourceGroups.compactMapValues { groups in
                CandidateIndex(entries: groups.flatMap(\.eligibleEntries)
                    .filter { !movedEntryIDs.contains($0.id) && !ignoredEntryIDs.contains($0.id) })
            }
            for row in recentRows {
                if let index = CandidateIndex(entries: listed(row.sourceID, \.isRecent)) { candidates[row.id] = index }
            }
            for row in offeredRows {
                if let index = CandidateIndex(entries: listed(row.sourceID, \.isOffered)) { candidates[row.id] = index }
            }
        }
        candidateIndex = candidates
        if selectInitially {
            setRecommendedSelection()
            found.forgetHandUnticks()
        } else {
            selection.formIntersection(candidateIndex.keys)
            excludedEntryIDs.formIntersection(candidateIndex.values.reduce(into: Set<UUID>()) { $0.formUnion($1.ids) })
            selection = selection.filter { !selectedIDs(for: $0).isEmpty }
        }
        if allowsCleanup {
            #if ROOM_APP_STORE
            let scopes = fileAccess.folders.map(\.url)
            #else
            let scopes: [URL] = []
            #endif
            descriptions.update(Self.leftItems(in: groups, excluding: movedEntryIDs.union(ignoredEntryIDs)), scopes: scopes)
            Task { await refreshInstallers() }
        } else {
            descriptions.reset()
            installers = []
            downloadedInstallerPaths = []
        }
    }

    /// What would be lost with a source's items of one sort: the costliest of the rules that matched any of them.
    func lossLabel(of sourceID: String, _ matches: (Eligibility) -> Bool) -> RoomLossLabel {
        (sourceGroups[sourceID] ?? []).filter { $0.entries.contains { matches($0.eligibility) } }
            .map { RoomLossLabel.ofRule($0.id) }
            .max { $0.loss < $1.loss } ?? RoomLossLabel(loss: .unknown)
    }

    /// Whether everything this row would move is made or downloaded again. A whole DerivedData can hold more than that.
    func comesBack(_ sourceID: String, _ matches: (Eligibility) -> Bool) -> Bool {
        lossLabel(of: sourceID, matches).comesBack && !containsWholeDerivedData(sourceID, matches)
    }

    /// Only dates from items in this row count toward its age.
    func newestChange(for key: String) -> Date? { candidateIndex[key]?.newestChange }

    /// Use the current Never Suggest list even while a replacement scan is still running.
    var protectedCleanUpPaths: [String] {
        protectedSources.map(\.path) + (ignoreStore?.rules.map(\.path) ?? [])
    }

    var untouchedExclusions: Set<String> {
        Set(protectedCleanUpPaths).union(installers.lazy.map(\.id))
    }

    /// Looks for old installers again. The folder walk runs off the main thread.
    func refreshInstallers() async {
        guard let findInstallers, !isScanning else { return }
        let generation = scanGeneration
        let reportID = report?.id
        let lookup = Task.detached(priority: .utility) {
            let found = findInstallers()
            let downloaded = Set(found.filter { OldInstallerFinder.hasDownloadSource($0.url) }.map { $0.url.standardizedFileURL.path })
            return (found, downloaded)
        }
        let (found, downloaded) = await withTaskCancellationHandler { await lookup.value } onCancel: { lookup.cancel() }
        guard !Task.isCancelled, !isScanning, scanGeneration == generation, report?.id == reportID else { return }
        downloadedInstallerPaths = downloaded
        let rules = ignoreStore?.rules ?? []
        installers = found.filter { !RoomIgnoreFilter.keeps(path: $0.url.path, rules: rules) }.map { installer in
            RoomLeftItem(url: installer.url, place: .mapped, name: installer.url.lastPathComponent,
                         bytes: installer.bytes, files: installer.fileCount, modifiedAt: installer.changedAt,
                         reason: Self.unchangedSince(installer.changedAt), scannedDevice: installer.scannedDevice,
                         stamp: installer.stamp)
        }
    }

    nonisolated static func unchangedSince(_ date: Date) -> String {
        "Unchanged since \(date.formatted(.dateTime.day().month(.abbreviated).year()))"
    }

    /// Folders of some size in places Room only reads, and installed apps' caches it won't offer yet.
    nonisolated static func leftItems(in groups: [CacheGroup], excluding: Set<UUID>) -> [RoomLeftItem] {
        groups.flatMap { group -> [RoomLeftItem] in
            guard let place = FolderEvidence.place(forRootID: group.id) else { return [] }
            return group.entries.compactMap { entry in
                guard case .blocked(let reason) = entry.eligibility, entry.byteCount >= FolderEvidence.smallestSubject,
                      !excluding.contains(entry.id), entry.isDirectory ?? entry.url.hasDirectoryPath else { return nil }
                let name = group.id.hasPrefix(CacheRoot.appCachePrefix) ? group.title : entry.url.lastPathComponent
                return RoomLeftItem(url: entry.url, place: place, name: name, bytes: entry.byteCount,
                                    files: entry.fileCount, modifiedAt: entry.modifiedAt, reason: reason,
                                    isPartial: group.isPartial, holdsOtherPlaces: entry.holdsOtherPlaces == true,
                                    scannedDevice: entry.scannedDevice, scannedIdentity: entry.scannedIdentity)
            }
        }
    }

    #if DEBUG
    /// Screenshot fixture only: History shows these receipts instead of the engine's.
    var debugActivity: [RoomActivity]?
    /// Screenshot fixture only: shows a finished check without reading any folder.
    func debugInstall(_ result: ScanReport) {
        apply(result, selectInitially: true)
        selectRecommended()
    }
    /// Screenshot fixture only: holds a check part-way.
    func debugScanning(done: Int, total: Int) {
        if let report {
            apply(report, selectInitially: false, allowsCleanup: false)
            count(Set(report.groups.flatMap(\.entries).filter(\.eligibility.isSelectable).map(\.id)))
        }
        report = nil
        selection = []
        isScanning = true
        isPartialScan = true
        scannedLocationCount = done
        scanLocationCount = total
    }
    #endif

    nonisolated private static func source(_ item: ActivityItem) -> String {
        familyTitle(familyID(item.rootID), fallback: item.rootID.hasPrefix(CacheRoot.appCachePrefix)
            ? item.originalURL.lastPathComponent : item.originalURL.deletingLastPathComponent().lastPathComponent)
    }

    func refreshHistory() async {
        guard !Task.isCancelled else { return }
        historyRevision &+= 1
        let revision = historyRevision
        #if DEBUG
        if let debugActivity { activity = debugActivity; return }
        #endif
        #if ROOM_APP_STORE
        if !usesInjectedEngine { recoveryEngine = Self.makeStoreEngine(approvedFolders: fileAccess.folders.map(\.url)) }
        let scopes = beginStoreReadAccess()
        defer { Self.endStoreReadAccess(scopes) }
        #endif
        let current = recoveryEngine
        let receipts = await current.history()
        guard revision == historyRevision, !Task.isCancelled else { return }
        await makeRoomStore?.updateReceipts(receipts)
        guard revision == historyRevision, let rows = await Self.present(receipts, engine: current),
              revision == historyRevision, !Task.isCancelled else { return }
        activity = rows
    }

    @concurrent private static func present(_ receipts: [ActivityReceipt], engine: CacheEngine) async -> [RoomActivity]? {
        var rows: [RoomActivity] = []
        for receipt in receipts {
            guard !Task.isCancelled else { return nil }
            let availability = receipt.canRestore ? await engine.recoveryOptions(receipt) : [:]
            var restored = 0, failed = 0
            var moved: [(name: String, bytes: Int64)] = []
            var details: [RoomActivityItem] = []
            details.reserveCapacity(receipt.items.count)
            for item in receipt.items {
                guard !Task.isCancelled else { return nil }
                let source = Self.source(item)
                if item.status == .trashed || item.status == .restored {
                    moved.append((source, item.byteCount))
                    if item.status == .restored { restored += 1 }
                } else { failed += 1 }
                details.append(RoomActivityItem(cacheID: item.id, name: item.originalURL.lastPathComponent, path: item.originalURL.path,
                    message: item.message ?? (item.status == .trashed ? "In Trash" : item.status == .restored ? "Restored" : "Not moved"),
                    isRestored: item.status == .restored, canRestore: item.status == .trashed, bytes: item.byteCount,
                    source: source, device: item.originalIdentity.device, restoreState: availability[item.id],
                    identity: item.originalIdentity))
            }
            rows.append(RoomActivity(id: receipt.id, date: receipt.date, bytes: receipt.movedBytes,
                itemCount: receipt.items.count, restoredCount: restored, errorCount: max(failed, receipt.issues.count),
                canRestore: receipt.canRestore, title: RoomReceiptName.make(moved) ?? "Cleanup needs review",
                details: details, originals: .caches(receipt.items)))
        }
        return rows
    }

    #if ROOM_APP_STORE
    func chooseStoreFolder(scanAfterApproval: Bool = false) {
        guard !isWorking, !isScanning, !isPreparingStoreReview else { return }
        working = true
        Task { [weak self] in
            let selected = await RoomNativeFolderPicker.shared.choose(title: "Allow Room to inspect storage",
                message: "Choose a cache folder or another folder to inspect. Room remembers read-only access. Supported changes require a separate review and folder approval.",
                prompt: scanAfterApproval ? "Allow & Scan" : "Allow Folder", initialURL: RoomStoreEnvironment.userHome)
            guard let self else { return }
            self.working = false
            guard let selected else { return }
            do {
                _ = try self.fileAccess.remember(selected)
                if scanAfterApproval { self.scan() }
            } catch { self.errorMessage = "Folder access could not be saved. \(error.localizedDescription)" }
        }
    }

    func storeAccessChanged() {
        guard !isWorking else { return }
        let current = Set(storeAccessRevision)
        guard !storeScanGrants.isSubset(of: current) else { return }
        storeScanGrants = []
        scanGeneration = UUID()
        scanTask?.cancel()
        scanTask = nil
        isScanning = false
        selection = []
        excludedEntryIDs = []
        candidateIndex = [:]
        report = nil
        inspectionConfiguration = nil
        configurationRevision = UUID()
        sources = []
        recentRows = []
        offeredRows = []
        inUseRows = []
        descriptions.reset()
        sourceGroups = [:]
        protectedSources = []
        measuredSourceCount = 0
        readableSourceCount = 0
        scannedLocationCount = 0
        scanLocationCount = 0
        scanProgress = nil
        currentScanPath = ""
        scanIssues = []
        isPartialScan = true
        lastScanned = nil
        discardStoreReview()
        activityCenter?.post(.failed(action: "Folder access changed. Scan again."), from: .caches)
    }

    func prepareStoreCleanupReview() async {
        guard canReviewCleanup else { return }
        let ids = selectedEntryIDs
        await prepareStoreCleanupReview(for: ids) { self.selectedEntryIDs == ids }
    }

    func prepareStoreMapCleanupReview(_ request: RoomMapCleanup, entryIDs: Set<UUID>, mapIsCurrent: () -> Bool = { true }) async {
        guard mapIsCurrent(), canCleanMapSelection(request, entryIDs: entryIDs) else { return }
        await prepareStoreCleanupReview(for: entryIDs) { mapIsCurrent() && self.isCurrentMapSelection(request, entryIDs: entryIDs) }
    }

    func prepareStoreCleanupReview(for ids: Set<UUID>, isCurrent: () -> Bool) async {
        guard canEditSelection, !ids.isEmpty, isCurrent(), let report else { return }
        discardStoreReview()
        errorMessage = nil
        lastStoreMoveCompleted = false
        let token = storeReviewGeneration
        let scopes = beginStoreReadAccess()
        isPreparingStoreReview = true
        defer { Self.endStoreReadAccess(scopes); if token == storeReviewGeneration { isPreparingStoreReview = false } }
        do {
            let locations = try await engine.authorizationLocations(entryIDs: Array(ids))
            guard token == storeReviewGeneration, self.report?.id == report.id, isCurrent(),
                  storeScanGrants.isSubset(of: Set(storeAccessRevision)) else { return }
            try storeReview.add(locations)
            storeReviewKey = .cleanup(report.id, ids)
            postStoreApprovalNeeds()
        } catch { if token == storeReviewGeneration { errorMessage = error.localizedDescription } }
    }

    private func reconcileCleanupReview(previousIDs: Set<UUID>) throws {
        guard let report else { throw RoomStoreAccessError.reviewChanged }
        let selected = selection.flatMap { sourceID in
            cleanupCandidates(for: sourceID).filter { isEntrySelected($0.id, sourceID: sourceID) }
        }
        let locations = Set(selected.map { $0.url.deletingLastPathComponent().path })
        let expandedParents = Set(selected.filter { !previousIDs.contains($0.id) }
            .map { $0.url.deletingLastPathComponent().path })
        try reconcileCleanupReview(reportID: report.id, entryIDs: Set(selected.map(\.id)),
                                   locations: locations, expandedParents: expandedParents)
    }

    /// A review that opened with nothing ticked has not listed any folders to allow yet.
    var hasStoreCleanupReview: Bool {
        if case .cleanup = storeReviewKey { true } else { false }
    }

    func updateStoreMapCleanupReview(_ request: RoomMapCleanup, entryIDs: Set<UUID>) {
        guard entryIDs.isEmpty || canCleanMapSelection(request, entryIDs: entryIDs) else { return }
        updateStoreCleanupReview(reportID: request.reportID, entryIDs: entryIDs, rows: request.rows)
    }

    func updateStoreSpacePlanReview(_ review: RoomSpacePlanCacheReview, entryIDs: Set<UUID>) {
        guard isCurrentSpacePlanReview(review, entryIDs: entryIDs) else { return }
        updateStoreCleanupReview(reportID: review.scan.caches, entryIDs: entryIDs, rows: review.rows)
    }

    private func updateStoreCleanupReview(reportID: UUID, entryIDs: Set<UUID>, rows: [RoomCleanupReview.Row]) {
        guard case .cleanup(reportID, let previousIDs) = storeReviewKey else { return }
        let selected = rows.filter { !$0.entryIDs.isDisjoint(with: entryIDs) }
        let locations = Set(selected.flatMap(\.parentFolders))
        let expandedParents = Set(selected.filter { !$0.entryIDs.isSubset(of: previousIDs) }.flatMap(\.parentFolders))
        do {
            try reconcileCleanupReview(reportID: reportID, entryIDs: entryIDs,
                                       locations: locations, expandedParents: expandedParents)
        } catch {
            discardStoreReview()
            errorMessage = error.localizedDescription
        }
    }

    private func reconcileCleanupReview(reportID: UUID, entryIDs: Set<UUID>,
                                        locations: Set<String>, expandedParents: Set<String>) throws {
        let scopes = beginStoreReadAccess()
        defer { Self.endStoreReadAccess(scopes) }
        storeReview.narrow(to: locations.subtracting(expandedParents))
        try storeReview.add(locations.sorted().map { URL(fileURLWithPath: $0, isDirectory: true) })
        storeReviewKey = .cleanup(reportID, entryIDs)
        postStoreApprovalNeeds()
    }

    func prepareStoreRestoreReview(_ plan: RoomRestorePlan) async {
        guard !isWorking, !isScanning, !isPreparingStoreReview,
              case .caches(let selected) = plan.items, !selected.isEmpty else { return }
        let scope = RoomRestoreScope.only(selected)
        discardStoreReview()
        errorMessage = nil
        lastStoreRestoreCompleted = false
        let token = storeReviewGeneration
        let scopes = beginStoreReadAccess()
        isPreparingStoreReview = true
        defer { Self.endStoreReadAccess(scopes); if token == storeReviewGeneration { isPreparingStoreReview = false } }
        if !usesInjectedEngine { recoveryEngine = Self.makeStoreEngine(approvedFolders: fileAccess.folders.map(\.url)) }
        do {
            let items = try await recoveryEngine.recoveryItems(receiptID: plan.id, scope: scope)
            let recordedParents = items.compactMap { item -> (url: URL, identity: FileIdentity)? in
                guard let identity = item.originalParentIdentity else { return nil }
                return (item.originalURL.deletingLastPathComponent(), identity)
            }
            let parentsWithoutIdentity = items.filter { $0.originalParentIdentity == nil }.map { $0.originalURL.deletingLastPathComponent() }
            let fallbackURLs = try await recoveryEngine.restoreTrashAuthorizationLocations(receiptID: plan.id, scope: scope)
            var fallback: [(url: URL, identity: FileIdentity)] = []
            for url in fallbackURLs {
                guard let item = items.first(where: { $0.trashURL?.path == url.path }), let identity = item.trashIdentity else {
                    throw RoomStoreAccessError.reviewChanged
                }
                fallback.append((url, identity))
            }
            guard token == storeReviewGeneration else { return }
            try storeReview.prepare(parentsWithoutIdentity, recordedDirectories: recordedParents, trashItems: fallback)
            storeReviewKey = .restore(plan)
        } catch { if token == storeReviewGeneration { errorMessage = error.localizedDescription } }
    }

    func allowStoreReviewLocation(_ url: URL) async {
        guard !isWorking, !isScanning, !isPreparingStoreReview, storeReviewKey != nil else { return }
        errorMessage = nil
        working = true
        defer { working = false }
        do { try await storeReview.allow(url) }
        catch { errorMessage = error.localizedDescription }
        postStoreApprovalNeeds()
    }

    private func postStoreApprovalNeeds() {
        let missing = Set(storeReview.locations.map(\.path)).subtracting(storeReview.grantedPaths).count
        if missing > 0 { activityCenter?.post(.needsAccess(folders: missing), from: .access) }
        else { activityCenter?.clear(.access) }
    }

    func discardStoreReview() {
        guard !isWorking else { return }
        storeReviewGeneration = UUID()
        storeReviewKey = nil
        isPreparingStoreReview = false
        storeReview.discard()
        activityCenter?.clear(.access)
    }

    private func beginStoreReadAccess() -> [(URL, Bool)] {
        fileAccess.folders.map { ($0.url, $0.url.startAccessingSecurityScopedResource()) }
    }
    private static func endStoreReadAccess(_ scopes: [(URL, Bool)]) {
        for (url, active) in scopes where active { url.stopAccessingSecurityScopedResource() }
    }
    private static func makeStoreEngine(approvedFolders: [URL], npmContinuation: String? = nil,
                                        restoreParents: [URL]? = nil) -> CacheEngine {
        let activity = RoomStoreEnvironment.activityDirectory
        guard let home = RoomStoreEnvironment.userHome else {
            return CacheEngine(configuration: CacheConfiguration(roots: [], homeDirectory: FileManager.default.homeDirectoryForCurrentUser), activityDirectory: activity)
        }
        return CacheEngine(configurationProvider: {
            if let restoreParents {
                return CacheConfiguration.storeRecovery(approvedFolders: approvedFolders,
                    approvedOriginalParents: restoreParents, userHome: home)
            }
            return CacheConfiguration.store(approvedFolders: approvedFolders, userHome: home, npmContinuation: npmContinuation)
        },
            activityDirectory: activity, trashHomeDirectory: home)
    }
    #endif

    /// A whole DerivedData row can include checkouts and workspaces we cannot identify. Its detailed
    /// breakdown is read-only in Developer. Leave the whole cache unticked unless explicitly chosen.
    private func containsWholeDerivedData(_ key: String, _ matches: (Eligibility) -> Bool = \.isEligible) -> Bool {
        sourceGroups[key]?.contains(where: { $0.id == "xcode-derived" && $0.entries.contains { matches($0.eligibility) } }) == true
    }

    private func isTickedForYou(_ key: String) -> Bool {
        !RoomCacheRow.isHandPicked(key) && !putBack.contains(key) && !containsWholeDerivedData(key)
    }

    static let putBackFor: TimeInterval = 90 * 86_400

    static func putBack(_ receipts: [ActivityReceipt], now: Date) -> Set<String> {
        Set(receipts.filter { now.timeIntervalSince($0.date) < putBackFor }.flatMap(\.items)
            .filter { $0.status == .restored }.map { familyID($0.rootID) })
    }

    nonisolated private static func familyID(_ id: String) -> String {
        if id.hasPrefix(CacheRoot.appCachePrefix) { return id }
        if id.hasPrefix("store-npm-sha512-") { return "npm-downloads" }
        if id.hasPrefix("lmstudio-models") { return "lmstudio-models" }
        if id.hasPrefix("pnpm-store") { return "pnpm-store" }
        if id.hasPrefix("docker-disk") { return "docker-disk" }
        if Self.managedFamilies[id] != nil { return id }
        if id.hasPrefix("xcode-device-support") { return "xcode-device-support" }
        if id == "xcode-previews" || id == "xcode-playground-devices" { return id }
        if id.hasPrefix("poetry-") { return "poetry" }
        // An Electron app found by its profile: "app:<app>:<folder>" groups by app.
        if id.hasPrefix("app:"), let app = id.split(separator: ":").dropFirst().first { return "app:" + app }
        if id.hasPrefix("codex") { return "codex" }
        if id.hasPrefix("claude") { return "claude" }
        if id.hasPrefix("xcode") { return "xcode" }
        for prefix in ["cursor", "vscode", "antigravity", "swiftpm", "androidstudio", "jetbrains", "deno",
                       "cargo", "slack", "discord", "notion", "figma", "obsidian", "postman", "insomnia", "lmstudio-render"] {
            if id.hasPrefix(prefix) { return prefix }
        }
        for prefix in ["npm", "yarn", "pip"] {
            if id == prefix || id.hasPrefix(prefix + "-") { return prefix }
        }
        if id.hasPrefix("go-") { return "go" }
        return id
    }

    nonisolated private static func familyTitle(_ id: String, fallback: String) -> String {
        if id == "npm-downloads" { return "Verified npm downloads" }
        if let managed = Self.managedFamilies[id] { return managed.title }
        return familyTitles[id] ?? fallback
    }

    nonisolated private static let familyTitles = ["codex": "Codex", "claude": "Claude", "xcode": "Xcode", "gradle": "Gradle", "npm": "npm", "yarn": "Yarn", "pip": "Python packages", "homebrew": "Homebrew",
         "cursor": "Cursor", "vscode": "VS Code", "antigravity": "Antigravity", "swiftpm": "Swift packages", "androidstudio": "Android Studio",
         "jetbrains": "JetBrains", "deno": "Deno", "go": "Go", "cargo": "Rust packages", "slack": "Slack", "discord": "Discord",
         "notion": "Notion", "figma": "Figma", "obsidian": "Obsidian", "postman": "Postman", "insomnia": "Insomnia",
         "lmstudio-render": "LM Studio interface", "xcode-device-support": "Device support",
         "xcode-previews": "SwiftUI previews", "xcode-playground-devices": "Playground simulators", "poetry": "Poetry"]

    private func familySubtitle(_ id: String, fallback: String? = nil) -> String {
        if id == "npm-downloads" { return "Verified objects in the current batch" }
        if id.hasPrefix("store-selected-") { return "Approved folder · inspect only" }
        if let managed = Self.managedFamilies[id] { return managed.subtitle }
        if id.hasPrefix("sandbox-cache-") { return "Sandboxed app cache · inspect only" }
        if id.hasPrefix("custom-") { return "Custom tool location · inspect only" }
        if id.hasPrefix(CacheRoot.appCachePrefix) { return "The app’s own cache folder" }
        if id.hasPrefix("app:") { return "Downloaded web content and graphics caches" }
        if id.hasPrefix("update-") { return "A downloaded app update" }
        return ["codex": "Interface caches and old diagnostics", "claude": "Rendering caches and old diagnostics",
         "xcode": "Derived build data and indexes", "gradle": "Dependencies and build transforms",
         "npm": "Package downloads and execution cache", "yarn": "Package download cache", "pip": "Downloads and built wheels", "homebrew": "Downloaded package archives",
         "cursor": "Rendering and compiled extension caches", "vscode": "Rendering and compiled extension caches", "antigravity": "Rendering caches",
         "swiftpm": "Package metadata and downloaded artifacts", "androidstudio": "Indexes and compiler caches", "jetbrains": "Indexes and compiler caches",
         "deno": "Generated code and remote modules", "go": "Build cache and module downloads", "cargo": "Package archives and registry metadata",
         "slack": "Downloaded interface and rendering caches", "discord": "Downloaded interface and rendering caches",
         "notion": "Downloaded interface and rendering caches", "figma": "Downloaded interface and rendering caches",
         "obsidian": "Interface caches; vaults stay in place", "postman": "HTTP and compiled rendering caches",
         "insomnia": "HTTP and compiled rendering caches", "lmstudio-render": "Interface caches; model files stay in place",
         "temporary-karma": "Generated webpack test bundles",
         "cocoapods": "Downloaded pods and specs", "pnpm-cache": "Package metadata and one-off downloads",
         "dart-pub": "Packages from pub.dev", "simulator-caches": "Files simulators build again",
         "electron-downloads": "Downloaded app runtimes", "electron-builder": "Downloaded build tools",
         "typescript": "Downloaded type packages", "composer": "Package downloads", "ccache": "Compiled objects",
         "sccache": "Compiled objects", "android-user-cache": "Downloaded tool data",
         "xcode-device-support": "Debug symbols copied from your devices", "xcode-previews": "Simulators Xcode made for previews",
         "xcode-playground-devices": "Simulators Xcode made for playgrounds", "simulator-logs": "Old simulator logs",
         "corepack": "Package manager downloads", "github-cli": "Saved answers and run logs",
         "pkg-native": "Files packaged tools unpack", "prisma-engines": "Downloaded engines",
         "selenium": "Downloaded browser drivers", "poetry": "Downloads and package metadata", "pipenv": "Package downloads",
         "python-bytecode": "Compiled Python files", "blender-kernels": "Compiled render kernels",
         "ollama-logs": "Old logs", "lmstudio-logs": "Old logs", "chatgpt-cache": "Downloaded images and web content",
         "discovered-app-caches": "Other app cache folders · inspect only",
         "discovered-hidden-caches": "Hidden caches, models, and tools · inspect only",
         "discovered-temporary": "Other temporary items · inspect only",
         "discovered-logs": "App diagnostics · inspect only",
         "discovered-user-cache": "Per-user macOS caches · inspect only"][id] ?? fallback.flatMap { $0.isEmpty ? nil : $0 } ?? "Measured cache data"
    }

    nonisolated private static let managedFamilies: [String: (title: String, subtitle: String)] = [
        "pnpm-store": ("pnpm store", "Managed package store · inspect only"),
        "cargo-sources": ("Rust package sources", "Unpacked dependencies · inspect only"),
        "cargo-checkouts": ("Rust Git checkouts", "Dependency working trees · inspect only"),
        "bun-store": ("Bun store", "Managed package store · inspect only"),
        "uv-managed": ("uv cache", "Managed Python cache · inspect only"),
        "maven-repository": ("Maven repository", "Local packages · inspect only"),
        "nuget-packages": ("NuGet packages", "Installed package store · inspect only"),
        "ivy-cache": ("Ivy cache", "Managed package store · inspect only"),
        "gradle-distributions": ("Gradle distributions", "Downloaded Gradle runtimes · inspect only"),
        "konan-toolchains": ("Kotlin/Native toolchains", "Compiler dependencies · inspect only"),
        "android-sdk": ("Android SDK", "Installed developer tools · inspect only"),
        "apple-simulators": ("iOS simulators", "Simulator devices and data · inspect only"),
        "playwright-runtime": ("Playwright browsers", "Installed browser runtimes · inspect only"),
        "puppeteer-runtime": ("Puppeteer browsers", "Installed browser runtimes · inspect only"),
        "firebase-emulators": ("Firebase emulators", "Downloaded emulator runtimes · inspect only"),
        "claude-installations": ("Claude installations", "Installed agent versions · inspect only"),
        "claude-staging": ("Claude runtime staging", "Installation and staging data · inspect only"),
        "codex-runtimes": ("Codex runtimes", "Installed execution tools · inspect only"),
        "codex-runtime-packages": ("Codex runtime packages", "Installed tool packages · inspect only"),
        "android-devices": ("Android virtual devices", "Virtual devices and user data · inspect only"),
        "copilot-indexes": ("Copilot indexes", "Agent project context · inspect only"),
        "lmstudio-models": ("LM Studio models", "Local model weights · inspect only"),
        "lmstudio-models-legacy": ("LM Studio models", "Local model weights · inspect only"),
        "ollama-models": ("Ollama models", "Local model weights · inspect only"),
        "huggingface-models": ("Hugging Face models", "Downloaded models and data · inspect only"),
        "docker-disk": ("Docker storage", "Container images and volumes · inspect only")
    ]
}
