import AppKit
import Foundation
import Observation
import RoomCore

@Observable
@MainActor
final class RoomInsightsModel {
    private(set) var memoryReport: MemoryReport?
    private(set) var pressureHistory: RoomPressureHistory
    private(set) var memorySamples = RoomMemorySampleRing()
    #if DEBUG
    /// Screenshot fixture only: earlier samples, 20 s apart, so the curve has a shape on first sight.
    func debugSeedMemory(_ values: [Int64]) {
        let now = Date()
        for (index, value) in values.enumerated() {
            memorySamples.append(value, at: now.addingTimeInterval(Double(index - values.count) * 20), level: .normal)
        }
    }
    /// Screenshot fixture only: holds a map part-way, or stopped there.
    func debugMapping(url: URL, update: DiskScanProgress, stopped: Bool) {
        diskMap.begin(url: url)
        diskMap.accept(update)
        isScanningDisk = !stopped
        if stopped {
            diskMap.debugStop()
            diskReport = DiskMapReport(id: UUID(), url: url, scannedAt: .now, children: [], largestFiles: [],
                allocatedBytes: update.allocatedBytes, logicalBytes: update.allocatedBytes,
                fileCount: update.visitedFiles, issues: [], cancelled: true, isPartial: true)
        }
    }
    #endif
    private(set) var isScanningMemory = false
    let diskMap = RoomDiskMapModel()
    @ObservationIgnored let treeStore: RoomTreeStore
    @ObservationIgnored private var restoredDiskMap = false
    private(set) var diskReport: DiskMapReport?
    private(set) var isChoosingDiskFolder = false
    private(set) var isScanningDisk = false
    private(set) var diskProgress: DiskScanProgress?
    private(set) var diskURL: URL?
    private var rescanState = RoomDiskRescan()
    private(set) var quickRefreshNote: String?
    var quickRefreshReady: Bool { rescanState.seed != nil && rescanApprovalMatches }

    private(set) var diskInspectorRequest = 0
    private(set) var diskInspectorVisible = false
    private(set) var diskComparisonRequest = 0

    func toggleDiskInspector() { diskInspectorRequest += 1 }
    func setDiskInspectorVisible(_ visible: Bool) { diskInspectorVisible = visible }
    func compareDiskMap() { diskComparisonRequest += 1 }
    private(set) var homeTree: RoomStoredTree?
    private var homeMapRevision = UUID()
    var sortMapRevision: UUID? { isMappingHome || homeTree == nil ? nil : homeMapRevision }
    private(set) var applicationsTree: RoomStoredTree?
    private(set) var isMappingHome = false
    private(set) var stoppedMappingHome = false
    private(set) var homeMappingKinds: [String: Int64] = [:]
    private(set) var statusMessage: String?
    var accessFolders: [RoomAccessFolder] { fileAccess.folders }
    var unavailableAccessFolders: [RoomUnavailableAccessFolder] { fileAccess.unavailableFolders }
    var accessNote: String? { fileAccess.note }
    private(set) var analysisReport: StorageAnalysisReport?
    private(set) var isAnalyzingStorage = false
    private(set) var analysisStatus: String?
    /// What can be said about the shown map's large folders. It describes only when asked.
    let mapDescriptions: RoomDescribeModel
    /// How many items the local model is labelling, while it is.
    private(set) var localLabelCount: Int?
    var canAnalyzeStorage: Bool {
        guard !isAnalyzingStorage, !isScanningDisk, diskMap.current != nil,
              let root = diskMap.rootURL else { return false }
        return fileAccess.scope(for: root) != nil
    }
    let volumeHistory: RoomVolumeHistory
    private(set) var volumeCapacity: RoomVolumeCapacity?
    /// The last hour of readings, in memory only, to notice a fast fall as it happens.
    private(set) var freeSpaceTrend = RoomFreeSpaceTrend()
    private(set) var diskCapacitySampledAt: Date?
    var diskAvailableBytes: Int64 { volumeCapacity?.freeBytes ?? 0 }
    var diskCapacityBytes: Int64 { volumeCapacity?.capacityBytes ?? 0 }
    var requestedDestination: RoomInsightDestination?
    var requestedPinnedRoom: UUID?
    var requestedSettings = false
    var requestedSettingsTab: RoomSettingsTab?
    var requestedWelcome = false
    /// A disk-filling notice was opened: Overview shows where the space is.
    var requestedSpace = false
    /// Go to asked for Exact copies: Clean Up asks for the folder.
    var requestedCopies = false
    var requestedSpacePlan: RoomSpacePlanRequest?

    func takeSpacePlanRequest(whenAvailable available: Bool) -> RoomSpacePlanRequest? {
        guard available else { return nil }
        defer { requestedSpacePlan = nil }
        return requestedSpacePlan
    }

    @ObservationIgnored private let readMemory: @MainActor () async -> MemoryReport
    @ObservationIgnored private let waitForMemoryTick: @MainActor () async throws -> Void
    @ObservationIgnored private let pressureStore: RoomPressureHistoryStore
    @ObservationIgnored private let pressureWriter: RoomStateWriter?
    @ObservationIgnored private var pressureLoad: Task<Void, Never>?
    @ObservationIgnored private var bufferedPressure: [MemoryReport] = []
    @ObservationIgnored private var pressureReadOnly = false
    @ObservationIgnored private var savedHistorySuspended = false
    @ObservationIgnored private let activityCenter: RoomActivityCenter?
    @ObservationIgnored private var pressureDirty = false
    @ObservationIgnored private var monitorEnabled = false
    @ObservationIgnored private var memoryActive = false
    @ObservationIgnored private let diskEngine = DiskMapEngine()
    @ObservationIgnored private let storageAI: StorageAIEngine
    @ObservationIgnored private let fileAccess: RoomFileAccess
    @ObservationIgnored private let folderPicker: @MainActor (String, String, String, URL?) async -> URL?
    /// Full Disk Access already covers every folder, so there is nothing to select.
    @ObservationIgnored private let readsEverything: @MainActor () -> Bool
    @ObservationIgnored private let diskFallbackConfiguration: (@MainActor ([URL], URL) async -> CacheConfiguration)?
    @ObservationIgnored private var memoryTask: Task<Void, Never>?
    @ObservationIgnored private var diskTask: Task<Void, Never>?
    @ObservationIgnored private var isReviewingCompletedDiskScan = false
    @ObservationIgnored private var diskGeneration = UUID()
    @ObservationIgnored private var diskOpenGeneration = UUID()
    @ObservationIgnored private var cacheConfiguration: CacheConfiguration?
    @ObservationIgnored private var cacheConfigurationRevision = UUID()
    @ObservationIgnored private var analysisTask: Task<Void, Never>?
    @ObservationIgnored private var analysisRequest: UUID?
    @ObservationIgnored private var monitorTask: Task<Void, Never>?
    @ObservationIgnored private var capacityMonitorTask: Task<Void, Never>?
    @ObservationIgnored private var overviewActive = false
    @ObservationIgnored private var didSampleAtLaunch = false
    @ObservationIgnored private let capacityReader: @MainActor () throws -> RoomVolumeCapacity?
    @ObservationIgnored var onFreeSpaceSample: (@MainActor (RoomVolumeCapacity) -> Void)?
    @ObservationIgnored private let waitForCapacityTick: @MainActor () async throws -> Void
    @ObservationIgnored private let injectedHome: URL?

    private static let monitorInterval: Duration = .seconds(20)

    init(access: RoomFileAccess = .shared,
         treeStore: RoomTreeStore = .shared,
         folderPicker: (@MainActor (String, String, String, URL?) async -> URL?)? = nil,
         readsEverything: @escaping @MainActor () -> Bool = { false },
         volumeHistory: RoomVolumeHistory = .init(),
         capacityReader: @escaping @MainActor () throws -> RoomVolumeCapacity? = RoomVolumeCapacity.read,
         waitForCapacityTick: @escaping @MainActor () async throws -> Void = {
             try await Task.sleep(for: RoomInsightsModel.monitorInterval)
         },
         pressureStore: RoomPressureHistoryStore = .init(),
         pressureWriter: RoomStateWriter? = nil,
         activityCenter: RoomActivityCenter? = nil,
         readMemory: (@MainActor () async -> MemoryReport)? = nil,
         waitForMemoryTick: @escaping @MainActor () async throws -> Void = {
             try await Task.sleep(for: RoomInsightsModel.monitorInterval)
         },
         diskFallbackConfiguration: (@MainActor ([URL], URL) async -> CacheConfiguration)? = nil,
         storageAI: StorageAIEngine? = nil,
         mapDescriptions: RoomDescribeModel? = nil,
         homeDirectory: URL? = nil) {
        injectedHome = homeDirectory
        self.storageAI = storageAI ?? StorageAIEngine()
        self.mapDescriptions = mapDescriptions ?? RoomDescribeModel(automatic: false)
        self.pressureStore = pressureStore
        self.pressureWriter = pressureWriter
        self.activityCenter = activityCenter
        pressureHistory = pressureWriter == nil ? pressureStore.load() : RoomPressureHistory()
        let engine = MemoryEngine()
        self.readMemory = readMemory ?? { await engine.scan() }
        self.waitForMemoryTick = waitForMemoryTick
        self.fileAccess = access
        self.treeStore = treeStore
        self.volumeHistory = volumeHistory
        self.capacityReader = capacityReader
        self.waitForCapacityTick = waitForCapacityTick
        self.folderPicker = folderPicker ?? { title, message, prompt, initial in
            await RoomNativeFolderPicker.shared.choose(title: title, message: message, prompt: prompt,
                initialURL: initial, treatsFilePackagesAsDirectories: true)
        }
        self.readsEverything = readsEverything
        self.diskFallbackConfiguration = diskFallbackConfiguration
        if let pressureWriter {
            pressureLoad = Task { [weak self] in
                let saved = await pressureWriter.store.load(RoomPressureHistory.self, from: .pressure,
                    legacy: { data in try JSONDecoder().decode(RoomPressureHistory.self, from: data) })
                guard let self, self.pressureLoad != nil, !Task.isCancelled else { return }
                self.pressureLoad = nil
                self.pressureReadOnly = saved.isReadOnly
                if let saved = saved.value, RoomPressureHistoryStore.isValid(saved) {
                    self.pressureHistory = saved
                }
                let buffered = self.bufferedPressure
                self.bufferedPressure.removeAll()
                for report in buffered { self.recordPressure(report) }
            }
        }
    }

    func beginMonitoring() {
        guard !monitorEnabled else { return }
        monitorEnabled = true
        updateMemoryMonitoring()
        if capacityMonitorTask == nil { restartCapacityMonitoring(sampleImmediately: true) }
    }

    func stopMonitoring() {
        monitorEnabled = false
        updateMemoryMonitoring()
        if !overviewActive { stopCapacityMonitoring() }
    }

    func setMemoryActive(_ active: Bool) {
        guard memoryActive != active else { return }
        memoryActive = active
        updateMemoryMonitoring()
    }

    private func updateMemoryMonitoring() {
        guard monitorEnabled || memoryActive else {
            monitorTask?.cancel()
            monitorTask = nil
            return
        }
        guard monitorTask == nil else { return }
        let wait = waitForMemoryTick
        monitorTask = Task { [weak self] in
            while !Task.isCancelled {
                guard self != nil else { return }
                self?.scanMemory()
                do { try await wait() } catch { return }
            }
        }
    }

    func setOverviewActive(_ active: Bool) {
        guard overviewActive != active else { return }
        overviewActive = active
        if active {
            restartCapacityMonitoring(sampleImmediately: true)
        } else if !monitorEnabled {
            stopCapacityMonitoring()
        }
    }

    func refreshDiskCapacity() {
        sampleDiskCapacity()
        if capacityMonitorTask != nil { restartCapacityMonitoring(sampleImmediately: false) }
    }

    func recordCapacityOnLaunch() {
        guard !didSampleAtLaunch else { return }
        didSampleAtLaunch = true
        sampleDiskCapacity(trigger: .launch)
    }

    func recordCapacityOnActivation() { sampleDiskCapacity(trigger: .activation) }

    func recordCapacityAfterScan() { sampleDiskCapacity(trigger: .scanCompleted) }

    private func sampleDiskCapacity(trigger: RoomVolumeTrigger = .monitorTick) {
        volumeCapacity = try? capacityReader()
        diskCapacitySampledAt = Date()
        if let capacity = volumeCapacity {
            freeSpaceTrend.record(free: capacity.freeBytes, volume: capacity.volumeID, at: diskCapacitySampledAt ?? Date())
            volumeHistory.record(capacity, volumeID: capacity.volumeID, trigger: trigger)
            onFreeSpaceSample?(capacity)
        }
    }

    private func restartCapacityMonitoring(sampleImmediately: Bool) {
        // Both consumers share a cadence. Resetting it for activation or a retry
        // also cancels any scheduled read before starting the new interval.
        stopCapacityMonitoring()
        let wait = waitForCapacityTick
        capacityMonitorTask = Task { [weak self] in
            guard !Task.isCancelled else { return }
            if sampleImmediately { self?.sampleDiskCapacity() }
            while !Task.isCancelled {
                do { try await wait() } catch { return }
                guard !Task.isCancelled, let self else { return }
                self.sampleDiskCapacity()
            }
        }
    }

    private func stopCapacityMonitoring() {
        capacityMonitorTask?.cancel()
        capacityMonitorTask = nil
    }

    func scanMemory() {
        guard !isScanningMemory else { return }
        isScanningMemory = true
        memoryTask = Task { [weak self, readMemory] in
            let result = await readMemory()
            guard let self else { return }
            self.memoryReport = result
            if !Task.isCancelled, result.totalBytes > 0,
               result.usedBytes > 0 || result.availableBytes > 0 {
                self.memorySamples.append(result.usedBytes, at: result.scannedAt,
                                          level: RoomPressureLevel(memoryPressureRaw: result.pressure.rawValue))
            }
            if !Task.isCancelled { self.recordPressure(result) }
            self.isScanningMemory = false
            self.memoryTask = nil
        }
    }

    private func recordPressure(_ report: MemoryReport) {
        guard !savedHistorySuspended, RoomPressureLevel(memoryPressureRaw: report.pressure.rawValue) != nil else { return }
        if pressureLoad != nil {
            bufferedPressure.append(report)
            if bufferedPressure.count > RoomPressureHistory.dayCount { bufferedPressure.removeFirst() }
            return
        }
        let previous = pressureHistory.day.buckets.last?.index
        pressureHistory.record(pressureRaw: report.pressure.rawValue, usedBytes: report.usedBytes,
                               swapBytes: RoomMonitorPresentation.measuredSwap(report), at: report.scannedAt)
        pressureDirty = true
        if let previous, pressureHistory.day.buckets.last?.index != previous { savePressureHistory() }
    }

    func savePressureHistory() {
        guard pressureDirty, !pressureReadOnly else { return }
        if let pressureWriter { pressureWriter.submit(pressureHistory, to: .pressure) }
        else { pressureStore.save(pressureHistory) }
        pressureDirty = false
    }

    func suspendSavedHistory(_ value: Bool) {
        savedHistorySuspended = value
        if value { diskOpenGeneration = UUID(); discardQuickRefresh() }
        if value, isScanningDisk {
            diskTask?.cancel()
            diskGeneration = UUID()
            diskTask = nil
            isReviewingCompletedDiskScan = false
            isScanningDisk = false
            isMappingHome = false
            activityCenter?.clear(.diskMap)
        }
    }

    func clearDiskHistory() async {
        discardQuickRefresh()
        await treeStore.clearMemory()
        replaceHomeTree(nil)
        applicationsTree = nil
        diskURL = nil
        diskReport = nil
        diskMap.removeCurrent()
        stoppedMappingHome = false
    }

    func clearPressureHistory() {
        pressureLoad?.cancel()
        pressureLoad = nil
        bufferedPressure = []
        pressureHistory = RoomPressureHistory()
        pressureDirty = false
        pressureWriter?.discardPending(for: .pressure)
    }

    /// The folders macOS lets Room read.
    var readableFolders: [URL] { fileAccess.folders.map(\.url) }

    var suggestedHome: URL {
        if let injectedHome { return injectedHome }
        #if ROOM_APP_STORE
        return RoomStoreEnvironment.userHome ?? FileManager.default.homeDirectoryForCurrentUser
        #else
        return FileManager.default.homeDirectoryForCurrentUser
        #endif
    }

    var canChooseDiskLocation: Bool { !isScanningDisk && !isChoosingDiskFolder && !savedHistorySuspended }

    func chooseDiskFolder() {
        presentFolderPicker(initialURL: diskURL ?? suggestedHome, mapAfterApproval: true)
    }

    func chooseDiskFolderAndOpenMap() {
        presentFolderPicker(initialURL: diskURL ?? suggestedHome, mapAfterApproval: true, navigation: .diskMap)
    }

    func chooseAccessFolder() {
        presentFolderPicker(initialURL: suggestedHome, mapAfterApproval: false)
    }

    /// Retry only after the chosen folder was actually remembered. Cancelling leaves the summary intact.
    func chooseScanAccess(then retry: @escaping () -> Void) {
        guard canChooseDiskLocation else { return }
        isChoosingDiskFolder = true
        Task {
            let url = await folderPicker("Choose a folder", "Room reads names and sizes. Nothing moves.", "Select", suggestedHome)
            isChoosingDiskFolder = false
            guard let url, !savedHistorySuspended else { return }
            do {
                _ = try fileAccess.remember(url)
                retry()
            } catch { fileAccess.setNote("Room couldn’t remember this folder. Choose it again.") }
        }
    }

    func renewAccess(to folder: RoomUnavailableAccessFolder) {
        guard canChooseDiskLocation, let expected = folder.url else { return }
        isChoosingDiskFolder = true
        Task { [weak self] in
            guard let self else { return }
            defer { self.isChoosingDiskFolder = false }
            guard let approved = await self.folderPicker("Renew folder access",
                "Choose the same folder again to reconnect it.", "Renew Access", expected) else { return }
            do {
                try self.fileAccess.renew(id: folder.id, approvedURL: approved)
                await self.updateTreeApprovals()
                await self.refreshHomeMap()
                if self.diskMap.hasLostAccess, let map = self.diskMap.current,
                   let saved = await self.treeStore.entry(for: map.rootID), saved.root.location.approvalID == folder.id {
                    if self.diskMap.current?.rootID == map.rootID, self.diskMap.hasLostAccess {
                        self.showStored(saved)
                    }
                }
                self.fileAccess.setNote("Folder access renewed.")
            } catch {
                self.fileAccess.setNote("Choose the original folder to renew access, or add a different folder separately.")
            }
        }
    }

    var hasRememberedHomeAccess: Bool { fileAccess.scope(for: suggestedHome) != nil }

    func chooseHomeAccess() {
        #if ROOM_APP_STORE
        guard let home = RoomStoreEnvironment.userHome else {
            fileAccess.setNote("The account home could not be identified. Choose a folder explicitly.")
            return
        }
        #else
        let home = suggestedHome
        #endif
        presentFolderPicker(initialURL: home, mapAfterApproval: false, selectsHome: true)
    }

    private enum DiskPickerNavigation { case unchanged, diskMap, diskMapForNonHome }

    private func presentFolderPicker(initialURL: URL, mapAfterApproval: Bool, selectsHome: Bool = false,
                                     navigation: DiskPickerNavigation = .unchanged) {
        guard !isChoosingDiskFolder, !mapAfterApproval || canChooseDiskLocation else { return }
        isChoosingDiskFolder = true
        Task { [weak self] in
            guard let self else { return }
            defer { self.isChoosingDiskFolder = false }
            guard let url = await self.folderPicker(selectsHome ? "Select your home folder" : "Choose a folder",
                "Room looks at names and sizes. Nothing is changed or deleted.", "Select", initialURL) else { return }
            self.acceptSelectedFolder(url, mapAfterApproval: mapAfterApproval, navigation: navigation)
        }
    }

    func mapDroppedFolder(_ urls: [URL], implicitlyScoped: Bool = false,
                          isRoomBusy: @MainActor () -> Bool = { false }) async -> RoomFolderDrop.Refusal? {
        var openedURL: URL?
        var hasImplicitGrant = implicitlyScoped
        func endDropAccess() {
            openedURL?.stopAccessingSecurityScopedResource()
            openedURL = nil
            if hasImplicitGrant {
                urls.forEach { $0.stopAccessingSecurityScopedResource() }
                hasImplicitGrant = false
            }
        }
        defer { endDropAccess() }
        guard canChooseDiskLocation, !isRoomBusy() else { return .busy }
        isChoosingDiskFolder = true
        defer { isChoosingDiskFolder = false }
        if urls.count == 1, let url = urls.first, url.isFileURL, url.startAccessingSecurityScopedResource() {
            openedURL = url
        }
        let folder: URL
        switch await RoomFolderDrop.validate(urls) {
        case .failure(let refusal): return refusal
        case .success(let url): folder = url
        }
        func canProceed() -> Bool {
            !Task.isCancelled && !isScanningDisk && !savedHistorySuspended && !isRoomBusy()
        }
        guard canProceed() else { return .busy }
        let bookmark = try? await fileAccess.prepareDropBookmark(for: folder)
        // The system can grant write access for the drop. End that access before opening the read bookmark.
        endDropAccess()
        guard canProceed() else { return .busy }

        #if ROOM_APP_STORE
        guard let readBookmark = bookmark, readBookmark.url.startAccessingSecurityScopedResource() else { return .readAccess }
        let scope = readBookmark.url
        let scopePreopened = true
        #else
        let scope = bookmark?.url ?? URL(filePath: folder.path, directoryHint: .isDirectory)
        let scopePreopened = false
        #endif
        if let bookmark {
            do {
                try fileAccess.rememberDropBookmark(bookmark)
            } catch {
                #if ROOM_APP_STORE
                scope.stopAccessingSecurityScopedResource()
                #endif
                return error
            }
        } else {
            fileAccess.setNote("Access could not be remembered. Choose this folder again next time.")
        }
        scanAuthorizedDisk(url: scope, scope: scope, scopePreopened: scopePreopened)
        guard isScanningDisk else { return .busy }
        requestedDestination = .disk
        return nil
    }

    private func acceptSelectedFolder(_ url: URL, mapAfterApproval: Bool, navigation: DiskPickerNavigation) {
        let approved: URL
        do {
            approved = try fileAccess.remember(url)
        } catch {
            fileAccess.setNote("Access could not be remembered. Choose this folder again next time.")
            approved = url
        }
        guard mapAfterApproval else { return }
        scanAuthorizedDisk(url: approved, scope: approved)
        if isScanningDisk,
           navigation == .diskMap || (navigation == .diskMapForNonHome &&
               approved.standardizedFileURL != suggestedHome.standardizedFileURL) {
            requestedDestination = .disk
        }
    }

    func scanHome() {
        guard canChooseDiskLocation else { return }
        let home = suggestedHome
        if readsEverything() || fileAccess.scope(for: home) != nil { scanDisk(url: home) }
        else {
            presentFolderPicker(initialURL: home, mapAfterApproval: true, selectsHome: true, navigation: .diskMapForNonHome)
        }
    }

    func scanDisk(url: URL) {
        guard canChooseDiskLocation else { return }
        if mappingScope(for: url) == nil, readsEverything() { _ = try? fileAccess.remember(url) }
        guard let scope = mappingScope(for: url) else {
            presentFolderPicker(initialURL: url, mapAfterApproval: true, selectsHome: isHomeFolder(url))
            return
        }
        scanAuthorizedDisk(url: url, scope: scope)
    }

    private var homeMediaFolders: [URL] {
        ["Pictures", "Music"].map { suggestedHome.appendingPathComponent($0, isDirectory: true) }
    }

    func isHomeFolder(_ url: URL) -> Bool {
        url.standardizedFileURL.path == suggestedHome.standardizedFileURL.path
    }

    private func mappingScope(for url: URL) -> URL? {
        guard let scope = fileAccess.scope(for: url) else { return nil }
        if let folder = homeMediaFolders.first(where: { RoomFileAccess.contains(parent: $0, child: url) }),
           !RoomFileAccess.contains(parent: folder, child: scope) { return nil }
        if DiskScanPolicy.isMediaLibrary(url), scope.standardizedFileURL.path != url.standardizedFileURL.path { return nil }
        return scope
    }

    private struct RefreshRequest: Sendable {
        let volume: String
        let device: UInt64
        let mode: DiskRefreshMode
        let previous: RoomDiskRescan
        let reset: Bool
        var seed: DiskRefreshSeed? { mode == .full ? nil : previous.seed }
    }

    private func scanAuthorizedDisk(url: URL, scope: URL, spliceAt: String? = nil, scopePreopened: Bool = false,
                                    refresh: RefreshRequest? = nil) {
        guard !savedHistorySuspended else {
            if scopePreopened { scope.stopAccessingSecurityScopedResource() }
            return
        }
        diskTask?.cancel()
        discardQuickRefresh()
        isReviewingCompletedDiskScan = false
        clearAnalysis()
        let generation = UUID()
        diskGeneration = generation
        diskOpenGeneration = UUID()
        let visibleRoot = spliceAt == nil ? url : diskURL ?? url
        let rootID = diskRootID(url: visibleRoot, scope: scope)
        let location = diskLocation(url: visibleRoot, scope: scope)
        let isHome = isHomeFolder(visibleRoot)
        let displayPath = diskDisplayPath(visibleRoot)
        let mapsHome = isHome && spliceAt == nil
        isMappingHome = mapsHome
        if mapsHome {
            stoppedMappingHome = false
            homeMappingKinds = [:]
        }
        if diskURL?.standardizedFileURL != visibleRoot.standardizedFileURL { diskReport = nil }
        diskURL = visibleRoot
        let spliceSource = spliceAt == nil ? nil : diskMap.current
        if spliceAt == nil { diskMap.begin(url: visibleRoot) }
        else { diskMap.beginSplice() }
        diskProgress = nil
        isScanningDisk = true
        statusMessage = nil
        let scanLabel = spliceAt == nil ? displayPath : diskDisplayPath(url)
        activityCenter?.reportScanLabel(.diskMap, label: scanLabel, files: 0, bytes: 0)
        let approved = scopePreopened ? [] : fileAccess.folders.map(\.url)
        let policy = DiskScanPolicy(skipApplicationContainers: true, separatelyMappedFolders: homeMediaFolders)
        diskTask = Task { [weak self, diskEngine] in
            #if ROOM_APP_STORE
            let scopes = scopePreopened ? [(scope, true)] : (approved + [scope]).map { ($0, $0.startAccessingSecurityScopedResource()) }
            defer { for (url, active) in scopes where active { url.stopAccessingSecurityScopedResource() } }
            #else
            let scopedAccess = scope.startAccessingSecurityScopedResource()
            defer { if scopedAccess { scope.stopAccessingSecurityScopedResource() } }
            #endif
            let update: @Sendable (DiskScanProgress) -> Void = { [weak self] progress in
                Task { @MainActor [weak self] in
                    guard let self, self.diskGeneration == generation, self.isScanningDisk else { return }
                    self.activityCenter?.reportScanLabel(.diskMap, label: scanLabel,
                        files: progress.visitedFiles, bytes: progress.allocatedBytes)
                    // A folder's own progress says nothing about the map around it.
                    guard spliceAt == nil else { return }
                    self.diskProgress = progress
                    self.diskMap.accept(progress)
                    if mapsHome {
                        for folder in progress.completedTopLevel {
                            for (kind, bytes) in folder.kindBytes {
                                self.homeMappingKinds[kind, default: 0] += bytes
                            }
                        }
                    }
                }
            }
            let mapped: DiskTreeReport
            if let refresh {
                let result = await diskEngine.refreshTree(url: url, policy: policy, volumeID: refresh.volume,
                    device: refresh.device, using: refresh.seed, mode: refresh.mode,
                    expecting: refresh.previous.identity, progress: update)
                guard let self, self.diskGeneration == generation else { return }
                guard let result, !Task.isCancelled, self.mappingScope(for: url) == scope,
                      self.diskLocation(url: url, scope: scope) == location else {
                    self.isMappingHome = false
                    self.diskProgress = nil
                    self.diskMap.beginSplice()
                    self.finishDiskScan()
                    self.activityCenter?.clear(.diskMap)
                    self.rescanState = refresh.previous
                    self.rescanState.invalidate()
                    self.quickRefreshNote = Task.isCancelled ? "Refresh stopped" : "Check access or choose the folder again"
                    return
                }
                mapped = result.map
                self.rescanState = RoomDiskRescan(mapped, location: location, previous: refresh.reset ? nil : refresh.previous,
                                                  mode: refresh.mode, prepared: result.seed)
                if refresh.mode == .manual {
                    if result.seed == nil { self.quickRefreshNote = "Use Scan again for this folder" }
                    else if refresh.seed == nil { self.quickRefreshNote = "Quick Refresh is ready" }
                }
            } else {
                mapped = await diskEngine.scanTree(url: url, policy: policy, progress: update)
            }
            guard let self, self.diskGeneration == generation else { return }
            let result = mapped.report
            self.activityCenter?.clear(.diskMap)
            if let spliceAt {
                guard !Task.isCancelled, let spliceSource, self.diskMap.current == spliceSource,
                      self.mappingScope(for: url) == scope,
                      self.diskMap.replaceSubtree(at: spliceAt, with: mapped) else {
                    self.quickRefreshNote = result.cancelled ? "Refresh stopped" : "Check access and run Scan again"
                    self.finishDiskScan()
                    return
                }
                // Even when the total is unchanged, a rename can invalidate the old list of largest files.
                self.diskReport = nil
                if let saved = await self.treeStore.splice(replacing: spliceSource, at: spliceAt, with: mapped) {
                    guard self.diskGeneration == generation else { return }
                    if self.homeTree?.rootID == saved.rootID { self.replaceHomeTree(saved) }
                    if self.applicationsTree?.rootID == saved.rootID { self.applicationsTree = saved }
                }
                guard self.diskGeneration == generation else { return }
                self.isScanningDisk = false
                self.diskTask = nil
                return
            }
            if refresh == nil { self.rescanState = RoomDiskRescan(mapped, location: location) }
            self.diskMap.record(mapped, rootID: rootID, displayPath: displayPath, isHome: isHome)
            self.diskReport = result
            self.isReviewingCompletedDiskScan = !result.cancelled
            if mapsHome {
                // Disk Map can display an unfinished walk while Overview retains the last finished reading.
                if self.diskMap.current?.isFinished == true || self.homeTree?.isFinished != true {
                    self.replaceHomeTree(self.diskMap.current)
                }
                self.isMappingHome = false
                self.stoppedMappingHome = result.cancelled
                self.volumeHistory.recordKinds(mapped.tree.kindBytes, at: mapped.report.scannedAt,
                    complete: !mapped.report.cancelled && !mapped.tree.isPartial, volumeID: mapped.volumeID)
            }
            #if !ROOM_APP_STORE
            if visibleRoot.standardizedFileURL == self.applicationsFolder { self.applicationsTree = self.diskMap.current }
            #endif
            if location != nil, !result.cancelled,
               let changedAt = self.diskMap.changedAt, changedAt <= result.scannedAt {
                self.diskMap.updateChangeDate(nil)
            }
            if Task.isCancelled, !result.cancelled { self.cancelDiskScan() }
            if let location, let map = self.diskMap.current {
                await self.updateTreeApprovals()
                guard self.diskGeneration == generation else { return }
                await self.treeStore.record(map, location: location, isHome: isHome)
                if let saved = await self.treeStore.entry(for: map.rootID), self.diskGeneration == generation {
                    self.diskMap.syncReferences(saved)
                    if mapsHome, self.homeTree != saved.current { self.replaceHomeTree(saved.current) }
                }
            }
            guard self.diskGeneration == generation else { return }
            // A stopped walk still publishes measured items. Once a completed
            // map has been stopped during source review, its UI has settled.
            guard result.cancelled || self.isReviewingCompletedDiskScan else { return }
            let configuration = result.cancelled
                ? self.cacheConfiguration ?? self.baseDiskConfiguration
                : await self.configurationForDisk(approved: approved + [scope], fallbackRoot: visibleRoot)
            guard self.diskGeneration == generation,
                  result.cancelled || (self.isReviewingCompletedDiskScan && !Task.isCancelled) else { return }
            self.analysisReport = StorageAnalyzer.analyze(report: result, configuration: configuration)
            self.finishDiskScan()
            if !Task.isCancelled { self.recordCapacityAfterScan() }
            if result.cancelled { self.statusMessage = "Scan stopped. You see only what was scanned so far." }
        }
    }

    func cancelDiskScan() {
        diskTask?.cancel()
        guard isReviewingCompletedDiskScan, let diskReport else { return }
        finishDiskScan()
        let message = diskReport.cancelled || diskReport.lostRoot
            ? "Source review stopped. What was scanned so far is kept."
            : "Source review stopped. The scan is complete."
        analysisStatus = message
        analysisReport = StorageAnalyzer.analyze(report: diskReport,
            configuration: cacheConfiguration ?? baseDiskConfiguration)
    }

    private func finishDiskScan() {
        isReviewingCompletedDiskScan = false
        isScanningDisk = false
        diskTask = nil
    }

    func updateCacheConfiguration(_ configuration: CacheConfiguration?) {
        cacheConfiguration = configuration
        cacheConfigurationRevision = UUID()
        cancelStorageAnalysis()
        analysisStatus = nil
        guard let map = diskMap.current, let root = diskMap.rootURL,
              let measured = measuredDiskReport(for: map, root: root) else {
            analysisReport = nil
            mapDescriptions.reset()
            return
        }
        analysisReport = described(StorageAnalyzer.analyze(report: measured,
            configuration: configuration ?? baseDiskConfiguration))
    }

    private var baseDiskConfiguration: CacheConfiguration {
        #if ROOM_APP_STORE
        CacheConfiguration(roots: [], homeDirectory: suggestedHome)
        #else
        .standard
        #endif
    }

    private func configurationForDisk(approved: [URL], fallbackRoot: URL) async -> CacheConfiguration {
        if let cacheConfiguration { return cacheConfiguration }
        let revision = cacheConfigurationRevision
        let fallback: CacheConfiguration
        if let diskFallbackConfiguration {
            fallback = await diskFallbackConfiguration(approved, fallbackRoot)
        } else {
            #if ROOM_APP_STORE
            let home = RoomStoreEnvironment.userHome
            let lookup = Task.detached(priority: .utility) {
                home.map { CacheConfiguration.store(approvedFolders: approved, userHome: $0) }
                    ?? CacheConfiguration(roots: [], homeDirectory: fallbackRoot)
            }
            fallback = await withTaskCancellationHandler { await lookup.value } onCancel: { lookup.cancel() }
            #else
            // Expanded Direct discovery belongs to the explicit Clean Up check.
            fallback = baseDiskConfiguration
            #endif
        }
        if let cacheConfiguration { return cacheConfiguration }
        return cacheConfigurationRevision == revision ? fallback : baseDiskConfiguration
    }

    private func measuredDiskReport(for map: RoomStoredTree, root: URL) -> DiskMapReport? {
        diskReport.flatMap { report in
            report.url.roomLexicallyNormalized.path == root.roomLexicallyNormalized.path && report.scannedAt == map.scannedAt
                && report.allocatedBytes == map.tree.allocatedBytes && report.fileCount == map.tree.fileCount ? report : nil
        }
    }

    /// Describes the shown map's large folders that Room's rules leave open. Words can add protection to a folder and
    /// nothing else: no category, colour or Trash choice follows from them.
    func analyzeStorage() {
        guard canAnalyzeStorage, let map = diskMap.current, let root = diskMap.rootURL else { return }
        let scanned = measuredDiskReport(for: map, root: root)
        let request = UUID()
        let generation = diskGeneration
        analysisRequest = request
        isAnalyzingStorage = true
        analysisStatus = nil
        let approved = fileAccess.folders.map(\.url)
        analysisTask = Task { [weak self, storageAI, mapDescriptions] in
            defer { self?.finishStorageAnalysis(request: request) }
            #if ROOM_APP_STORE
            let scopes = approved.map { ($0, $0.startAccessingSecurityScopedResource()) }
            defer { for (url, active) in scopes where active { url.stopAccessingSecurityScopedResource() } }
            #endif
            guard let configuration = await self?.configurationForDisk(approved: approved, fallbackRoot: root),
                  !Task.isCancelled else { return }
            let report: DiskMapReport
            if let scanned { report = scanned }
            else { report = await Task.detached(priority: .utility) { map.metadataReport(for: root) }.value }
            guard self?.isCurrentAnalysis(request, generation, map, root) == true else { return }
            let baseline = StorageAnalyzer.analyze(report: report, configuration: configuration)
            self?.analysisReport = baseline
            let folders = StorageAnalyzer.describable(baseline).map(RoomLeftItem.init(mapped:))
            await mapDescriptions.refreshAvailability()
            guard self?.isCurrentAnalysis(request, generation, map, root) == true else { return }
            mapDescriptions.describe(folders, scopes: approved)
            await mapDescriptions.settle()
            guard self?.isCurrentAnalysis(request, generation, map, root) == true else { return }

            var result = baseline
            var note: String?
            if baseline.findings.isEmpty {
                note = "There was nothing to describe."
            } else if mapDescriptions.availability == .ready {
                note = folders.isEmpty ? "Room’s own rules already cover every large folder here." : mapDescriptions.note
            } else {
                // The Direct edition's local model is the one fallback, and only where Apple's isn't ready.
                let local = await storageAI.availability()
                guard self?.isCurrentAnalysis(request, generation, map, root) == true else { return }
                if local.isAvailable, local.provider == "Local model" {
                    self?.localLabelCount = min(StorageAIEngine.localCandidateLimit,
                                                baseline.findings.filter { $0.disposition == .review }.count)
                    result = await storageAI.analyze(report: report, configuration: configuration,
                        includesLogicalBytes: scanned != nil)
                    guard self?.isCurrentAnalysis(request, generation, map, root) == true else { return }
                    note = result.availability.reason
                } else {
                    note = Self.unavailableNote(mapDescriptions.availability)
                }
            }
            guard let self else { return }
            self.analysisReport = self.described(result)
            let parts = [scanned == nil ? "Described the saved scan." : nil, note].compactMap { $0 }
            self.analysisStatus = parts.isEmpty ? nil : parts.joined(separator: " ")
        }
    }

    /// Whether the map and the request an analysis began with are still the ones on screen.
    private func isCurrentAnalysis(_ request: UUID, _ generation: UUID, _ map: RoomStoredTree, _ root: URL) -> Bool {
        !Task.isCancelled && analysisRequest == request && diskGeneration == generation && diskMap.rootURL == root
            && diskMap.current == map && fileAccess.scope(for: root) != nil
    }

    nonisolated static func unavailableNote(_ availability: FolderModelAvailability) -> String {
        RoomCachesLeftCopy.unavailable(availability) ?? "This Mac can’t use Apple’s model. Room’s own rules are shown."
    }

    private func described(_ report: StorageAnalysisReport) -> StorageAnalysisReport {
        StorageAnalyzer.protecting(report, with: mapDescriptions.wordsByPath)
    }

    private func clearAnalysis() {
        cancelStorageAnalysis()
        analysisReport = nil
        analysisStatus = nil
        mapDescriptions.reset()
    }

    private func finishStorageAnalysis(request: UUID) {
        guard analysisRequest == request else { return }
        analysisRequest = nil
        isAnalyzingStorage = false
        localLabelCount = nil
        analysisTask = nil
    }

    /// Stop keeps what has been described, and the protection it adds.
    func cancelStorageAnalysis() {
        if isAnalyzingStorage {
            analysisStatus = "Stopped. Earlier descriptions kept."
            mapDescriptions.stop()
            analysisReport = analysisReport.map(described)
        }
        analysisRequest = nil
        analysisTask?.cancel()
        analysisTask = nil
        isAnalyzingStorage = false
        localLabelCount = nil
    }

    func stageAccessRemoval(id: String) {
        stopReadingAccessFolder(id: id)
        fileAccess.stageRemoval(id: id)
    }

    func undoAccessRemoval(id: String) { fileAccess.undoRemoval(id: id) }

    func forgetAccessFolder(id: String) {
        stopReadingAccessFolder(id: id)
        fileAccess.forget(id: id)
        Task {
            await updateTreeApprovals()
            await treeStore.forget(approvalID: id)
            await refreshHomeMap()
        }
        fileAccess.setNote("Folder removed from Room. System access can be changed in Privacy & Security.")
    }

    private func stopReadingAccessFolder(id: String) {
        if let folder = accessFolders.first(where: { $0.id == id }),
           let diskURL, RoomFileAccess.contains(parent: folder.url, child: diskURL) {
            cancelDiskScan()
            discardQuickRefresh()
            clearAnalysis()
            diskGeneration = UUID()
            diskReport = nil
            diskProgress = nil
            self.diskURL = nil
            diskMap.removeCurrent()
            finishDiskScan()
            isMappingHome = false
            activityCenter?.clear(.diskMap)
        }
    }

    func openAppleIntelligenceSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.Siri-Settings.extension") else { return }
        NSWorkspace.shared.open(url)
    }

    /// Opens the Disk Map at something Clean Up found, where it can be ticked: in the folder it is in, or `inside` it
    /// when its contents are what to pick. False when it is outside the home folder.
    @discardableResult
    func showOnDiskMap(_ url: URL, inside: Bool = false) -> Bool {
        let home = suggestedHome
        guard RoomFileAccess.contains(parent: home, child: url) else { return false }
        let path = String(RoomFileAccess.lexicalPath(url).dropFirst(RoomFileAccess.lexicalPath(home).count + 1))
        guard !path.isEmpty else { return false }
        if canChooseDiskLocation, homeTree?.tree.descendant(at: path) != nil {
            openHomeLocation(path, inside: inside)
        } else {
            // The home map groups small things, so scan the folder to name them. During a scan this only goes there.
            requestedDestination = .disk
            scanDisk(url: inside ? url : url.deletingLastPathComponent())
        }
        return true
    }

    /// Restore the measured Home map even if the last open map was for another folder.
    /// When a grant has expired, ask for only the requested folder.
    func openHomeLocation(_ path: String, inside: Bool = true) {
        let home = suggestedHome
        guard canChooseDiskLocation,
              let target = RoomTreeLocation(approvalID: "", relativePath: path).resolve(under: home) else { return }
        guard mappingScope(for: target) != nil else {
            presentFolderPicker(initialURL: target, mapAfterApproval: true, navigation: .diskMap)
            return
        }
        guard mappingScope(for: home) != nil, let measured = homeTree,
              measured.tree.descendant(at: path) != nil else {
            requestedDestination = .disk
            scanDisk(url: target)
            return
        }
        if diskMap.current == measured, diskMap.rootURL?.standardizedFileURL == home.standardizedFileURL {
            diskMap.show(path, inside: inside)
            requestedDestination = .disk
            return
        }
        let generation = UUID()
        diskOpenGeneration = generation
        Task {
            let saved = await treeStore.homeEntry()
            guard diskOpenGeneration == generation, canChooseDiskLocation, mappingScope(for: target) != nil else { return }
            if let saved, saved.current.rootID == measured.rootID, saved.current.volumeUUID == measured.volumeUUID,
               saved.current.tree.descendant(at: path) != nil {
                showStored(saved)
                diskMap.show(path, inside: inside)
                requestedDestination = .disk
                await treeStore.open(saved.current.rootID)
            } else {
                requestedDestination = .disk
                scanDisk(url: target)
            }
        }
    }

    func openDiskMap(rootURL: URL, relativePath: String? = nil, requestNavigation: Bool = true) {
        guard canChooseDiskLocation, let approval = fileAccess.scope(for: rootURL) else { return }
        let generation = UUID()
        diskOpenGeneration = generation
        if requestNavigation { requestedDestination = .disk }
        if diskMap.openRetained(rootURL) {
            if let relativePath {
                let path = [diskMap.levelPath, relativePath].filter { !$0.isEmpty }.joined(separator: "/")
                diskMap.show(path)
            }
            return
        }
        let id = diskRootID(url: rootURL, scope: approval)
        Task {
            let saved = await treeStore.entry(for: id)
            guard diskOpenGeneration == generation, canChooseDiskLocation,
                  fileAccess.scope(for: rootURL) == approval else { return }
            if let saved {
                showStored(saved)
                if let relativePath { diskMap.show(relativePath) }
                await treeStore.open(id)
            } else {
                clearAnalysis()
                diskURL = rootURL
                diskReport = nil
                statusMessage = nil
                diskMap.showUnmapped(rootURL)
            }
        }
    }

    func savedViewLocation() -> RoomTreeLocation? {
        guard canChooseDiskLocation, let current = diskMap.current, !current.cancelled,
              let root = diskMap.rootURL, let scope = mappingScope(for: root) else { return nil }
        return diskLocation(url: root, scope: scope)
    }

    func openSavedDiskView(_ view: RoomSavedView) async -> RoomSavedViewOpenResult {
        guard canChooseDiskLocation else { return .unavailable }
        guard view.isValid, let folder = accessFolders.first(where: { $0.id == view.root.approvalID }),
              let rootURL = view.root.resolve(under: folder.url),
              let scope = mappingScope(for: rootURL) else { return .needsAccess }
        let generation = UUID()
        diskOpenGeneration = generation
        let rootID = diskRootID(url: rootURL, scope: scope)

        func navigateToSavedNode() -> RoomSavedViewOpenResult {
            if diskMap.go(to: view.nodePath) { return .opened }
            diskMap.go(to: "")
            return .rootOnly
        }

        if diskMap.rootURL?.standardizedFileURL == rootURL.standardizedFileURL,
           diskMap.current?.rootID == rootID, diskMap.current?.cancelled == false {
            return navigateToSavedNode()
        }

        let saved = await treeStore.entry(for: rootID)
        guard !Task.isCancelled, diskOpenGeneration == generation, canChooseDiskLocation else { return .unavailable }
        guard accessFolders.contains(where: { $0.id == folder.id && $0.url == folder.url }),
              mappingScope(for: rootURL) == scope else { return .needsAccess }
        if let saved, saved.root.location == diskLocation(url: rootURL, scope: scope), !saved.current.cancelled {
            showStored(saved)
            let result = navigateToSavedNode()
            await treeStore.open(rootID)
            return result
        }

        scanAuthorizedDisk(url: rootURL, scope: scope)
        let scan = diskTask
        let scanGeneration = diskGeneration
        await scan?.value
        guard !Task.isCancelled, diskGeneration == scanGeneration, diskMap.current?.rootID == rootID,
              diskMap.current?.cancelled == false, !isScanningDisk else { return .unavailable }
        return navigateToSavedNode()
    }

    var homeKinds: RoomHomeKinds? {
        guard let homeTree, let volumeCapacity else { return nil }
        var roots = [(path: suggestedHome.standardizedFileURL.path, map: homeTree)]
        #if !ROOM_APP_STORE
        if let apps = applicationsTree, !apps.cancelled, fileAccess.scope(for: applicationsFolder) != nil {
            roots.append((path: applicationsFolder.path, map: apps))
        }
        #endif
        return try? RoomHomeMap.kinds(roots: roots, capacityBytes: volumeCapacity.capacityBytes,
            freeBytes: volumeCapacity.freeBytes, capacityVolumeUUID: volumeCapacity.volumeID).get()
    }

    private var applicationsFolder: URL { URL(fileURLWithPath: "/Applications", isDirectory: true) }

    #if !ROOM_APP_STORE
    func mapApplications() { scanDisk(url: applicationsFolder) }
    #endif

    func refreshHomeMap() async {
        // A stopped first map exists only here; a complete one is read again, so a forgotten folder leaves it.
        if !isMappingHome, !stoppedMappingHome || homeTree?.cancelled == false {
            let revision = homeMapRevision
            let saved = await treeStore.home()
            if !isMappingHome, revision == homeMapRevision, homeTree != saved { replaceHomeTree(saved) }
        }
        #if !ROOM_APP_STORE
        if let scope = fileAccess.scope(for: applicationsFolder) {
            applicationsTree = await treeStore.current(rootID: diskRootID(url: applicationsFolder, scope: scope))
        }
        #endif
    }

    private func replaceHomeTree(_ tree: RoomStoredTree?) {
        homeTree = tree
        homeMapRevision = UUID()
    }

    /// A shortfall can be explored without opening a permission panel. Only use existing, still-authorised
    /// maps of the displayed volume. Reveal in Finder is the only action on a personal file here.
    func largeFilesForReview() -> [DiskMapItem] {
        guard let volume = volumeCapacity?.volumeID else { return [] }
        var files: [DiskMapItem] = []
        if let map = homeTree, map.volumeUUID == volume, map.isFinished,
           mappingScope(for: suggestedHome) != nil {
            files = map.metadataReport(for: suggestedHome).largestFiles
        }
        if let map = diskMap.current, let root = diskMap.rootURL, map.volumeUUID == volume, map.isFinished,
           !isHomeFolder(root), mappingScope(for: root) != nil {
            files += map.metadataReport(for: root).largestFiles
        }
        var seen = Set<String>()
        return Array(files.filter { !$0.isDirectory && $0.allocatedBytes > 0 && seen.insert($0.id).inserted }
            .sorted { $0.allocatedBytes > $1.allocatedBytes }.prefix(20))
    }

    func previousHomeTreeForHistory() async -> RoomStoredTree? {
        guard !savedHistorySuspended, let homeTree, homeTree.isFinished,
              let volume = homeTree.volumeUUID, volume == volumeCapacity?.volumeID,
              let previous = await treeStore.previous(rootID: homeTree.rootID),
              self.homeTree == homeTree, previous.rootID == homeTree.rootID, previous.isFinished,
              previous.scannedAt < homeTree.scannedAt, previous.volumeUUID == volume else { return nil }
        return previous
    }

    func restoreDiskMap() async {
        guard !restoredDiskMap else { return }
        restoredDiskMap = true
        let generation = diskOpenGeneration
        await updateTreeApprovals()
        guard let saved = await treeStore.launchMap(), diskOpenGeneration == generation,
              diskURL == nil, canChooseDiskLocation else { return }
        showStored(saved)
    }

    /// True when Disk Map shows another folder than home, and a home map exists to go back to.
    var canGoBackToHomeMap: Bool {
        guard let home = diskMap.catalog.homeRootID, !isScanningDisk else { return false }
        return diskMap.current?.rootID != home
    }

    /// "Back to home folder": the top of the saved home map. Reads nothing new.
    func showHomeMap() async {
        if let home = diskMap.catalog.homeRootID, diskMap.current?.rootID == home {
            diskMap.go(to: "")
            return
        }
        let generation = diskOpenGeneration
        guard let saved = await treeStore.homeEntry(), diskOpenGeneration == generation, !isScanningDisk else { return }
        showStored(saved)
        await treeStore.open(saved.current.rootID)
    }

    func observeTreeChanges() async {
        let updates = await treeStore.changes
        for await id in updates {
            await refreshHomeMap()
            guard let map = diskMap.current, map.rootID == id,
                  !isScanningDisk || isReviewingCompletedDiskScan else { continue }
            let root = await treeStore.root(for: id)
            guard diskMap.current?.rootID == id, diskMap.current?.scannedAt == map.scannedAt,
                  !isScanningDisk || isReviewingCompletedDiskScan else { continue }
            if let root {
                diskMap.updateChangeDate(root.changedAt)
            } else if !isReviewingCompletedDiskScan {
                diskURL = nil
                diskReport = nil
                diskMap.removeCurrent()
            }
        }
    }

    private func showStored(_ saved: RoomTreeStore.SavedMap) {
        discardQuickRefresh()
        let root = saved.root
        let url = accessFolders.first(where: { $0.id == root.location.approvalID })
            .flatMap { root.location.resolve(under: $0.url) }
        diskURL = url
        diskReport = nil
        diskProgress = nil
        statusMessage = nil
        clearAnalysis()
        diskMap.restore(saved.current, previous: saved.previous, recent: saved.recent, root: root, url: url)
    }

    func updateTreeApprovals() async {
        await treeStore.setApprovals(Dictionary(uniqueKeysWithValues: accessFolders.map { ($0.id, $0.url) }))
    }

    func rescanMappedFolder(_ relativePath: String) {
        guard canChooseDiskLocation, !relativePath.isEmpty, let url = diskMap.url(for: relativePath) else { return }
        guard let scope = mappingScope(for: url) else {
            presentFolderPicker(initialURL: url, mapAfterApproval: true)
            return
        }
        scanAuthorizedDisk(url: url, scope: scope, spliceAt: relativePath)
    }

    private func discardQuickRefresh() {
        rescanState = RoomDiskRescan()
        quickRefreshNote = nil
    }

    private var rescanApprovalMatches: Bool {
        guard let location = rescanState.location else { return true }
        guard let diskURL, let scope = mappingScope(for: diskURL) else { return false }
        return diskLocation(url: diskURL, scope: scope) == location
    }

    var canQuickRefresh: Bool {
        canVerifyRoot && rescanApprovalMatches && diskMap.current?.isPartial == false && rescanState.local
    }

    var offersQuickRefresh: Bool { canQuickRefresh && (quickRefreshReady || rescanAction == .prepare) }
    var rescanAction: RoomDiskRescan.Action { canQuickRefresh ? rescanState.next : .full }

    private var canVerifyRoot: Bool {
        guard canRescanDisk, let diskURL, let current = diskMap.current,
              current.volumeUUID?.isEmpty == false, current.tree.scannedDevice != nil,
              let scope = mappingScope(for: diskURL), diskLocation(url: diskURL, scope: scope) != nil,
              diskMap.rootURL?.standardizedFileURL.path == diskURL.standardizedFileURL.path else { return false }
        return current.rootID == diskRootID(url: diskURL, scope: scope)
    }

    func quickRefreshDisk() {
        guard canQuickRefresh else { return }
        rescan(.manual)
    }

    private func rescan(_ mode: DiskRefreshMode, reset: Bool = false) {
        guard canRescanDisk, let url = diskURL else { return }
        guard rescanApprovalMatches else {
            rescanState.invalidate()
            quickRefreshNote = "Access changed. Choose the folder again."
            return
        }
        guard canVerifyRoot else { scanDisk(url: url); return }
        guard let scope = mappingScope(for: url),
              let volume = diskMap.current?.volumeUUID, let device = diskMap.current?.tree.scannedDevice else { return }
        scanAuthorizedDisk(url: url, scope: scope, refresh: .init(volume: volume, device: device, mode: mode,
                                                                 previous: rescanState, reset: reset))
    }

    var canRescanDisk: Bool {
        guard canChooseDiskLocation, diskMap.current != nil, let diskURL else { return false }
        return fileAccess.scope(for: diskURL) != nil
    }

    func rescanDisk() {
        rescan(rescanAction == .full ? .full : .automatic)
    }

    func fullRescanDisk() { rescan(.full, reset: true) }

    var canGoUpInApprovedMap: Bool { diskMap.canStepOut }

    func encloseApprovedDiskFolder() { diskMap.stepOut() }

    func diskGoUp() { diskMap.stepOut() }

    @discardableResult
    func stepInsideDisk(_ item: DiskMapItem) -> Bool { diskMap.openRetained(item.url) }

    private func diskLocation(url: URL, scope: URL) -> RoomTreeLocation? {
        guard let folder = fileAccess.folders.first(where: { $0.url == scope }) else { return nil }
        let parts = url.standardizedFileURL.pathComponents.dropFirst(scope.standardizedFileURL.pathComponents.count)
        return RoomTreeLocation(approvalID: folder.id, relativePath: parts.joined(separator: "/"))
    }

    private func diskRootID(url: URL, scope: URL) -> String {
        #if ROOM_APP_STORE
        if let location = diskLocation(url: url, scope: scope) {
            return location.approvalID + "-" + RoomTreeRootID.direct(standardizedPath: location.relativePath)
        }
        #endif
        return RoomTreeRootID.direct(standardizedPath: url.standardizedFileURL.path)
    }

    private func diskDisplayPath(_ url: URL) -> String {
        guard RoomFileAccess.contains(parent: suggestedHome, child: url) else { return url.lastPathComponent }
        let parts = url.standardizedFileURL.pathComponents.dropFirst(suggestedHome.standardizedFileURL.pathComponents.count)
        return parts.isEmpty ? "~" : "~/" + parts.joined(separator: "/")
    }

    func approvedMapScope(for url: URL) -> URL? { fileAccess.scope(for: url) }
    func approvedMapFolder(for url: URL) -> RoomAccessFolder? { fileAccess.approval(for: url) }

    func reveal(item: DiskMapItem) { NSWorkspace.shared.activateFileViewerSelecting([item.url]) }

    func revealDiskRoot() {
        guard let diskURL else { return }
        NSWorkspace.shared.activateFileViewerSelecting([diskURL])
    }

    func openActivityMonitor() {
        let url = URL(fileURLWithPath: "/System/Applications/Utilities/Activity Monitor.app", isDirectory: true)
        if !NSWorkspace.shared.open(url) { statusMessage = "Activity Monitor could not be opened." }
    }

    func activateProcess(id: Int32) {
        if let application = NSRunningApplication(processIdentifier: id),
           !application.isTerminated, application.activate() { return }
        openActivityMonitor()
    }
}

extension RoomLeftItem {
    /// A large folder on a map that Room's rules leave open.
    nonisolated init(mapped finding: StorageFinding) {
        let item = finding.item
        self.init(url: item.url, place: .mapped, name: item.name, bytes: item.allocatedBytes, files: item.fileCount,
                  modifiedAt: item.modifiedAt, reason: nil)
    }
}
