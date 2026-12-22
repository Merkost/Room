import AppKit
import RoomCore
import SwiftUI

struct RoomRootView: View {
    @Bindable var model: RoomViewModel
    @Bindable var insights: RoomInsightsModel
    @Bindable var memoryActions: MemoryActionsModel
    @Bindable var rooms: RoomRoomsModel
    @Bindable var navigation: RoomWindowNavigation
    #if !ROOM_APP_STORE
    @Bindable var agentWork: AgentWorkModel
    #endif
    var windowContext: RoomCommandWindowContext? = nil
    var isOnboardingBusy: () -> Bool = { false }
    var enableOnboardingMonitor: () -> Void = {}
    var showOnboardingMonitor: () -> Void = {}
    var folderDelivery: RoomDockFolderDelivery? = nil
    @State private var onboardingFollowUp: [RoomOnboardingEffect] = []
    @AppStorage("RoomAppearance") private var appearance = "dark"
    @Environment(\.roomHide) private var hide
    @Environment(\.openSettings) private var openSettings
    @Environment(\.roomMotion) private var motion
    #if DEBUG
    @State private var developer = RoomDeveloperModel.debugFixture() ?? RoomRootView.developerModel()
    #else
    @State private var developer = RoomRootView.developerModel()
    #endif
    #if DEBUG
    @State private var cleanUp = RoomCleanUpModel.debugInjected ?? RoomCleanUpModel()
    #else
    @State private var cleanUp = RoomCleanUpModel()
    #endif
    @State private var sheet: RoomSheet?
    @State private var showingCustomise = false
    @State private var editingRoom: UUID?
    @State private var savedViews = RoomSavedViewsStore()
    @State private var openedSavedView: RoomSavedViewDisplay?
    @State private var savedViewRetry = UUID()
    @State private var measuredDiskDevice: (volumeID: String, device: UInt64)?

    private var displayedDisk: RoomVolumeCapacity? {
        guard var disk = insights.volumeCapacity else { return nil }
        if let measuredDiskDevice, measuredDiskDevice.volumeID == disk.volumeID {
            disk.device = measuredDiskDevice.device
        }
        return disk
    }

    private static func developerModel() -> RoomDeveloperModel {
        RoomDeveloperModel(unreferencedStore: .init(writer: .shared), activityCenter: .shared, discovery: .standard,
                           descriptions: RoomDescribeModel(library: .shared, automatic: false),
                           sortKeeps: RoomFolderTrashModel.isAvailable ? .shared : nil)
    }

    private struct SavedViewRequest: Equatable {
        let route: RoomRoute
        let retry: UUID
    }

    private var savedViewDisplay: RoomSavedViewDisplay? {
        guard case .savedView(let id) = navigation.route,
              let view = savedViews.entries.first(where: { $0.id == id }) else { return nil }
        if let openedSavedView, openedSavedView.view.id == id {
            return RoomSavedViewDisplay(requestID: openedSavedView.requestID, view: view, result: openedSavedView.result)
        }
        return RoomSavedViewDisplay(requestID: savedViewRetry, view: view, result: nil)
    }

    private var destination: RoomDestination { navigation.destination }
    var isRoomBusyForFolderDrop: Bool {
        if sheet != nil || review != nil || plannedFolders != nil || blocksBackground || showsGoTo || sort != nil {
            return true
        }
        if model.isWorking || model.isScanning || model.descriptions.isBusy || developer.isScanning
            || developer.isChoosingFolder || scanEverything.isRunning || insights.isAnalyzingStorage {
            return true
        }
        #if !ROOM_APP_STORE
        if agentWork.isScanning || agentWork.isBusy || developer.showingWorktrees { return true }
        #endif
        return RoomCommandWindowContext.current == .modal
    }
    /// Screens drawn with `RoomScreenFrame` (headline, evidence, footer) manage their own scrolling.
    static let framedDestinations: Set<RoomDestination> = [.overview, .clean, .memory, .developer, .disk, .history]
    @State private var rowActivity = RoomPlaceActivity()
    /// Make room: the bytes the review chose (for "Moving 7 of 22 GB") and the toast after it lands.
    @State private var makeRoomTotal: Int64 = 0
    @State private var madeToast: RoomMadeToastState?
    private var folderTrash: RoomFolderTrashModel { model.folderTrash }
    @State private var sort: RoomSortModel?
    @State private var showsGoTo = false
    @State private var activePlan: RoomSpacePlanRequest?
    private var showsSpacePlan: Bool { activePlan != nil }
    #if !ROOM_APP_STORE
    /// Sharing identical worktree copies frees space without moving anything to Trash.
    @State private var planShare: RoomDeveloperAssets.Opportunity?
    @State private var planShared: Int64 = 0
    /// The free space the plan was aiming for when sharing began, so the plan resumes with what is still missing.
    @State private var goalBeforeSharing: RoomSpacePlanGoal?
    #if DEBUG
    @State private var unusedApps = RoomUnusedAppsModel.debugInjected ?? RoomUnusedAppsModel()
    @State private var showsUnusedApps = RoomUnusedAppsModel.debugShowsSheet
    #else
    @State private var unusedApps = RoomUnusedAppsModel()
    @State private var showsUnusedApps = false
    #endif
    @State private var requestedUnusedApps = false

    private var unusedAppsRequest: Date? {
        guard !model.isScanning else { return nil }
        if model.hasReport, let scanned = model.lastScanned { return scanned }
        return requestedUnusedApps || showsUnusedApps ? .distantPast : nil
    }
    #endif
    @State private var spacePlanTarget = 0
    @State private var spacePlanChanged = false
    @State private var spacePlanKeepsLoaded = false
    @State private var spacePlanActivity = 0
    @State private var spacePlanOptions: (request: SpacePlanAvailabilityRequest, choices: RoomMakeRoomPlan.Prepared)?
    @State private var offeredSpacePlan: RoomMakeRoomPlan?
    @State private var plannedFolders: RoomPlannedFolderReview?
    @State private var spacePlanMode: RoomSpacePlanMode = .additional
    @State private var planProgress: RoomSpacePlanProgress?
    @AppStorage(RoomSpacePlanMode.preferenceKey) private var preferredPlanMode: RoomSpacePlanMode = .additional
    @AppStorage(RoomMakeRoomPlan.preferenceKey) private var lastSpacePlanAmount = -1
    /// The cleanup review, drawn in the window over a scrim (mockup `.sheet`).
    @State private var review: RoomReviewKind?
    @State private var reviewByKeyboard = false
    @State private var goToByKeyboard = false
    #if DEBUG
    @State private var scanEverything = RoomScanEverything.debugInjected ?? RoomScanEverything()
    #else
    @State private var scanEverything = RoomScanEverything()
    #endif

    private var commandItems: [RoomCommandBar.Item] {
        RoomCommandBar.items(values: dockValues, availability: screenActionAvailability)
    }

    private var screenActionAvailability: RoomCommandBar.Availability {
        var availability = screenActionVisibility
        availability.canOpenFlows = canOpenScreenFlow
        return availability
    }

    private var screenActionVisibility: RoomCommandBar.Availability {
        #if ROOM_APP_STORE
        let foundUnusedApps = false
        #else
        let foundUnusedApps = model.hasReport && unusedApps.phase == .results
        #endif
        return RoomCommandBar.Availability(overviewScanVisible: scanEverything.isPresented, cleanUpScanning: model.isScanning,
            canChooseFolder: insights.canChooseDiskLocation, hasCapacity: insights.volumeCapacity != nil,
            hide: hide, foundUnusedApps: foundUnusedApps, isMoving: model.isWorking)
    }

    /// Every receipt, with what is still in Trash of it.
    private var allActivity: [RoomActivity] {
        (model.activity.map { model.makeRoomStore?.displayed($0) ?? $0 } + folderTrash.activity).sorted { $0.date > $1.date }
    }
    private var waitingBytes: Int64 { allActivity.reduce(0) { $0 + $1.waitingBytes } }
    @State private var toastTask: Task<Void, Never>?

    private var isMakingRoom: Bool { model.isWorking && !model.cleanupProgress.isEmpty }
    private var makeRoomMoved: Int64 { RoomMakeRoomProgress.movedBytes(model.cleanupProgress, totalBytes: makeRoomTotal) }

    /// What each engine is doing, for the sidebar rows (ring, sentence, counted dots, finished, failed).
    private var rowSignals: [RoomDestination: RoomRowSignal] {
        [.overview: RoomRowSignals.makeRoom(isMoving: isMakingRoom, movedBytes: makeRoomMoved, totalBytes: makeRoomTotal,
                                            madeBytes: model.movedReceipt?.bytes,
                                            failed: RoomMakeRoomProgress.failed(model.cleanupProgress)),
         .clean: RoomRowSignals.caches(isScanning: model.isScanning, checked: model.scannedLocationCount,
                                       of: model.scanLocationCount, clearableBytes: model.clearableBytes,
                                       unreadable: model.scanIssues.count),
         .developer: RoomRowSignals.developer(isScanning: developer.isScanning,
                                              progress: RoomDeveloperWords.progress(developer.progress, hidden: hide.masksNow),
                                              totalBytes: developer.headlineBytes,
                                              projects: developer.report?.projects.count ?? 0,
                                              error: developer.errorMessage),
         .disk: RoomRowSignals.diskMap(isScanning: insights.isScanningDisk,
                                       mapped: insights.diskMap.blueprint?.measuredCount ?? 0,
                                       of: insights.diskProgress?.topLevelTotal)]
    }

    private func stopPlace(_ place: RoomDestination) {
        switch place {
        case .clean: model.cancelScan()
        case .developer: developer.stop()
        case .disk: insights.cancelDiskScan()
        default: return
        }
        rowActivity.stop(place)
    }

    private var dockValues: RoomPlaceValue.Input {
        RoomPlaceValue.Input(freeBytes: insights.volumeCapacity?.freeBytes,
                               capacityBytes: insights.volumeCapacity?.capacityBytes,
                               mappedBytes: insights.diskMap.current?.tree.allocatedBytes,
                               cachesChecked: model.hasReport && !model.isScanning,
                               cachesReclaimableBytes: model.clearableBytes,
                               developerBytes: developerHeadlineBytes,
                               memoryUsedBytes: insights.memoryReport?.usedBytes,
                               receipts: allActivity.count, waitingBytes: waitingBytes)
    }

    /// The Developer row shows the figure the Developer screen's headline shows.
    private var developerHeadlineBytes: Int64 { developer.headlineBytes }

    /// What Make room would give back: the cache moves a completed check found eligible.
    private var couldGoBytes: Int64 {
        guard model.hasReport else { return 0 }
        return max(0, model.suggestedBytes - (isMakingRoom ? makeRoomMoved : 0))
    }
    private var colorScheme: ColorScheme? {
        switch appearance { case "light": .light; case "dark": .dark; default: nil }
    }
    private var screenActions: RoomScreenActions {
        var commands = destinationActions
        #if !ROOM_APP_STORE
        if showsUnusedApps { return RoomScreenActions(destination: commands.destination) }
        #endif
        commands.showHistory = { navigation.select(.screen(.history), origin: .controlActivation) }
        commands.openGoTo = { openGoTo(keyboard: true) }
        return commands
    }

    private var destinationActions: RoomScreenActions {
        switch destination {
        case .overview:
            RoomScreenActions(destination: .overview, canRescan: true, rescan: {
                insights.refreshDiskCapacity()
                rooms.measureNext()
            }, customise: { showingCustomise.toggle() })
        case .clean:
            RoomScreenActions(destination: .clean, canRescan: model.canRescanFromMenu, isScanning: model.isScanning,
                              rescan: model.rescanFromMenu, stop: model.cancelScan)
        case .disk:
            diskActions
        case .developer:
            RoomScreenActions(destination: .developer, canRescan: developer.canScan, isScanning: developer.isScanning,
                              rescan: developer.scan, stop: developer.stop)
        case .memory:
            RoomScreenActions(destination: .memory, canRescan: true, isScanning: insights.isScanningMemory,
                              rescan: insights.scanMemory)
        case .history: RoomScreenActions(destination: .history)
        }
    }

    private var diskActions: RoomScreenActions {
        let mayUseMap = savedViewDisplay?.showsMap ?? true
        var actions = RoomScreenActions(destination: .disk, canRescan: mayUseMap && insights.canRescanDisk,
            isScanning: insights.isScanningDisk, rescan: insights.rescanDisk, stop: insights.cancelDiskScan,
            canEnclose: mayUseMap && insights.canGoUpInApprovedMap, enclose: insights.encloseApprovedDiskFolder)
        guard mayUseMap else { return actions }
        if insights.diskMap.current != nil {
            actions.showDiskInspector = { insights.toggleDiskInspector() }
            actions.diskInspectorVisible = insights.diskInspectorVisible
        }
        if let title = diskComparisonTitle {
            actions.comparisonTitle = title
            actions.compareDiskMap = { insights.compareDiskMap() }
        }
        return actions
    }

    var body: some View {
        #if !ROOM_APP_STORE
        let request = unusedAppsRequest
        let appsEntry = screenActionVisibility.includes(.unusedApps) ? RoomUnusedAppsEntry(model: unusedApps, open: {
            openUnusedApps(keyboard: RoomSelectionOrigin.controlActivation == .keyboard)
        }) : nil
        windowBody
            .environment(\.roomUnusedAppsEntry, appsEntry)
            .task(id: request, priority: .utility) {
                if let request { await unusedApps.refresh(for: request) }
            }
        #else
        windowBody
        #endif
    }

    private var blocksBackground: Bool {
        #if !ROOM_APP_STORE
        showsSpacePlan || showsUnusedApps
        #else
        showsSpacePlan
        #endif
    }

    private var windowContent: some View {
        RoomShellView(navigation: navigation, insights: insights, dockValues: dockValues,
                      activity: rowActivity.rows, stopPlace: stopPlace,
                      openGoTo: { openGoTo(keyboard: $0) }) {
            RoomScreenScaffold(title: screenActions.title, subtitle: nil,
                               scrolls: !Self.framedDestinations.contains(destination), chip: AnyView(topBar)) {
                screenContent
                    .environment(\.roomEnter, RoomEnterContext(animated: navigation.selectionOrigin == .pointer,
                                                                at: navigation.changedAt))
            }
            .overlay {
                if let madeToast, !madeToast.restored {
                    RoomReceiptDots().id(madeToast.receiptID)
                }
            }
            .overlay(alignment: .bottom) {
                if let madeToast {
                    RoomMadeToast(state: madeToast,
                                  canRestore: !hide.isOn && allActivity.first { $0.id == madeToast.receiptID }?.restoreTitle != nil
                                    && !model.isWorking && !model.isScanning,
                                  restore: restoreFromToast)
                        .padding(.bottom, RoomTokens.Screen2.toastBottom)
                        .transition(.roomToast(motion))
                }
            }
            .animation(motion.animation(RoomTokens.Motion.ui, fallback: RoomTokens.Motion.fade), value: madeToast)
        }
        .disabled(blocksBackground)
        .accessibilityHidden(blocksBackground)
        .modifier(RoomFolderDropTarget(insights: insights, delivery: folderDelivery,
            windowContext: windowContext, isRoomBusy: { isRoomBusyForFolderDrop }))
        .environment(\.roomBehindSheet, showsGoTo || review != nil || sheet != nil || blocksBackground)
        .overlay {
            if showsGoTo {
                RoomCommandBarView(items: commandItems, close: { closeGoTo(keyboard: true) }, run: runCommand,
                                   animated: !goToByKeyboard,
                                   home: insights.homeTree?.tree, root: insights.suggestedHome)
                    .transition(.opacity)
            }
        }
        .preferredColorScheme(colorScheme)
        .focusedSceneValue(\.roomScreen, screenActions)
        .roomSheetOverlay(isPresented: review != nil || blocksBackground, animated: !reviewByKeyboard) {
            presentedCard
        }
        #if !ROOM_APP_STORE
        .sheet(item: $planShare, onDismiss: returnFromPlanShare) { item in
            RoomShareSheet(review: item.review, model: folderTrash, protected: { developer.sharingProtections },
                           changed: developer.sharedAssets?.opportunities.contains { $0.id == item.id } != true) { outcome, selected in
                developer.sharing?.finish(item, outcome: outcome, selected: selected, protecting: developer.sharingProtections)
                if outcome.shared > 0 || outcome.recovery != nil { insights.refreshDiskCapacity() }
                planShared += outcome.bytes
            }
            .modifier(RoomAccentRoot())
            .preferredColorScheme(colorScheme)
        }
        #endif
        .sheet(item: $sheet, onDismiss: performOnboardingFollowUp) { selected in
            switch selected {
            case .review, .mapCleanup: EmptyView()
            case .source(let source): RoomSourceSheet(source: source, model: model)
            case .welcome:
                RoomOnboardingView(capacity: insights.volumeCapacity, isWorking: isOnboardingBusy(),
                                   needsPicker: !insights.hasRememberedHomeAccess, onFinish: finishWelcome)
                    .modifier(RoomMotionRoot())
                    .modifier(RoomAccentRoot())
                    .preferredColorScheme(colorScheme)
            case .protectedSources: RoomWhatStaysSheet(model: model)
            case .sharePicture(let picture): RoomSharePictureSheet(picture: picture, date: .now)
            #if ROOM_APP_STORE
            case .restore(let plan):
                if case .folders = plan.items {
                    RoomStoreFolderRestoreSheet(model: folderTrash, plan: plan) { _ in insights.refreshDiskCapacity() }
                } else {
                    RoomStoreRestoreSheet(model: model, plan: plan)
                }
            #endif
            }
        }
        .environment(\.roomDisk, displayedDisk)
        .onChange(of: displayedDisk, initial: true) { _, disk in
            if let disk { cleanUp.diskChanged(disk) }
        }
        .task(id: insights.diskCapacitySampledAt, priority: .utility) {
            guard let volumeID = insights.volumeCapacity?.volumeID, insights.volumeCapacity?.device == nil else {
                measuredDiskDevice = nil
                return
            }
            let device = await RoomVolumeCapacity.homeDevice(for: volumeID)
            if !Task.isCancelled { measuredDiskDevice = device.map { (volumeID, $0) } }
        }
        .environment(\.roomPreviewScan, RoomPreviewScan(caches: model.lastScanned, disk: insights.diskMap.current?.scannedAt))
        .alert(model.operationAlert?.title(hidden: hide.masksNow) ?? "Room couldn’t complete that",
               isPresented: Binding(get: { model.operationAlert != nil || model.errorMessage != nil }, set: { if !$0 { dismissAlert() } })) {
            if let alert = model.operationAlert {
                Button(alert.primary.rawValue) { performAlertAction(alert.primary) }
                if let secondary = alert.secondary { Button(secondary, role: .cancel, action: dismissAlert) }
            } else {
                Button("OK", action: dismissAlert)
            }
        } message: {
            Text(model.operationAlert?.message ?? RoomReviewPrivacy.error(model.errorMessage, hidden: hide.masksNow) ?? "")
        }
        .onAppear {
            developer.ignoreStore = model.ignoreStore
            #if DEBUG
            if RoomScanEverything.debugInjected != nil { return }
            #endif
            scanEverything.sources = RoomScanEverything.sources(cache: model, insights: insights, developer: developer)
        }
        .onAppear {
            #if !ROOM_APP_STORE
            developer.worktrees = agentWork
            if RoomFolderTrashModel.isAvailable {
                developer.attachSharing(RoomDeveloperSharing(folders: folderTrash))
            }
            #endif
            if navigation.needsWelcome { sheet = .welcome }
        }
        .onReceive(NotificationCenter.default.publisher(for: .roomSavedHistoryForgotten)) { _ in
            developer.clearUnreferencedHistory()
        }
        .onChange(of: model.ignoreStore?.rules) { _, _ in
            developer.reconcileBuildSelection()
            if showsSpacePlan { spacePlanActivity += 1 }
        }
        .onChange(of: developer.accessRevision) { _, _ in developer.accessChanged() }
        .onChange(of: model.configurationRevision, initial: true) { _, _ in
            insights.updateCacheConfiguration(model.inspectionConfiguration)
        }
        #if ROOM_APP_STORE
        .onChange(of: model.storeAccessRevision) { _, _ in model.storeAccessChanged() }
        #endif
        .onChange(of: insights.requestedDestination, initial: true) { _, _ in
            // Consume a menu review once. A busy window keeps its current screen and sheet.
            // A changed selection can still be inspected in Clean Up without opening a review.
            let allowReview = !hide.isOn && !navigation.needsWelcome && !scanEverything.isPresented
                && canOpenScreenFlow && !isRoomBusyForFolderDrop
            guard let target = navigation.consumeRequest(from: insights, allowReview: allowReview),
                  let snapshot = model.menuReview(matching: target) else { return }
            openReview(.caches(snapshot))
        }
    }

    private var windowWithSpacePlan: some View {
        windowContent
        .onChange(of: canPresentSpacePlan ? insights.requestedSpacePlan : nil, initial: true) { _, _ in
            guard let request = insights.takeSpacePlanRequest(whenAvailable: canPresentSpacePlan) else { return }
            startMakeRoom(request)
        }
        .onChange(of: insights.requestedSpacePlan) { _, next in
            // Opening the same link twice should only bring the existing plan forward.
            if let next, next == activePlan { insights.requestedSpacePlan = nil }
        }
        .onDisappear { insights.requestedSpacePlan = nil }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didLaunchApplicationNotification)) { _ in
            if showsSpacePlan { spacePlanActivity += 1 }
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didTerminateApplicationNotification)) { _ in
            if showsSpacePlan { spacePlanActivity += 1 }
        }
        .onChange(of: spacePlanScan) { _, scan in
            if showsSpacePlan, let options = spacePlanOptions, options.request.scan != scan {
                spacePlanChanged = true
                spacePlanOptions = nil
            }
        }
        .onChange(of: hide.masksNow) { if hide.masksNow { offeredSpacePlan = nil } }
        .onChange(of: insights.volumeCapacity?.volumeID) { _, volume in
            if planProgress?.goal.volumeID != volume { planProgress = nil }
            if let previous = activePlan?.previousGoal, previous.volumeID != volume { closeSpacePlan() }
        }
        .task(id: spacePlanAvailabilityRequest) {
            guard let request = spacePlanAvailabilityRequest else { return }
            _ = await readSpacePlanOptions(request)
        }
        .task(id: offeredSpacePlan) {
            guard let offeredSpacePlan else { return }
            await reviewSpacePlan(offeredSpacePlan)
            if !Task.isCancelled { self.offeredSpacePlan = nil }
        }
        .task(id: showsSpacePlan) {
            guard showsSpacePlan else { return }
            if RoomFolderTrashModel.isAvailable { await RoomSortStore.shared.load() }
            if !Task.isCancelled { spacePlanKeepsLoaded = true }
        }
    }

    private var windowBody: some View {
        windowWithSpacePlan
        .onChange(of: insights.requestedPinnedRoom, initial: true) { _, id in
            guard let id else { return }
            openPinnedRoom(id)
            insights.requestedPinnedRoom = nil
        }
        .onChange(of: insights.diskMap.current) { _, map in
            if let map, let root = insights.diskMap.rootURL { rooms.applyMap(map, root: root) }
        }
        .onChange(of: navigation.route, initial: true) { _, route in
            if route != .screen(.clean) { sort = nil }
            if destination != .overview { showingCustomise = false }
            if let place = route.highlightedScreen { rowActivity.open(place) }
            RoomHideControl.shared.cancelPeek()
            guard case .room(let id) = route, let url = rooms.url(for: id) else { return }
            insights.openDiskMap(rootURL: url, requestNavigation: false)
        }
        .task { await savedViews.load() }
        .modifier(RoomNavObservers(observe: observeNavigation))
        .task(id: SavedViewRequest(route: navigation.route, retry: savedViewRetry)) {
            openedSavedView = nil
            guard case .savedView(let id) = navigation.route else { return }
            await savedViews.load()
            guard !Task.isCancelled, let view = savedViews.visible.first(where: { $0.id == id }) else { return }
            let outcome = await insights.openSavedDiskView(view)
            guard !Task.isCancelled, navigation.route == .savedView(id) else { return }
            openedSavedView = RoomSavedViewDisplay(requestID: UUID(), view: view, result: outcome)
        }
        .onChange(of: savedViews.entries.map(\.id)) { old, new in
            for removed in Set(old).subtracting(new) { navigation.removeRoute(.savedView(removed)) }
        }
        .onChange(of: rooms.rooms.map(\.id)) { old, new in
            for removed in Set(old).subtracting(new) { navigation.removeRoute(.room(removed)) }
        }
        .onChange(of: insights.requestedSettings, initial: true) { _, requested in
            guard requested else { return }
            openSettings()
            insights.requestedSettings = false
        }
        .onChange(of: insights.requestedWelcome, initial: true) { _, requested in
            guard requested else { return }
            sheet = .welcome
            insights.requestedWelcome = false
        }
    }

    @ViewBuilder private var presentedCard: some View {
        #if !ROOM_APP_STORE
        if showsUnusedApps {
            RoomUnusedAppsSheet(model: unusedApps, waitingForCleanUp: model.isScanning,
                                openedWithKeyboard: reviewByKeyboard, close: { showsUnusedApps = false })
        } else {
            reviewOrSpacePlan
        }
        #else
        reviewOrSpacePlan
        #endif
    }

    @ViewBuilder private var reviewOrSpacePlan: some View {
        if showsSpacePlan { spacePlanSheet } else { reviewSheet }
    }

    @ViewBuilder private var reviewSheet: some View {
        switch review {
        case .caches(let snapshot):
            RoomCleanupReviewSheet(model: model, cacheSnapshot: snapshot, close: closeReview)
        case .spacePlan(let plan):
            RoomCleanupReviewSheet(model: model, spacePlan: plan, spacePlanScanIsCurrent: { spacePlanScan == plan.scan },
                                   adjustPlan: { closeReview(); adjustSpacePlan(plan.goal) },
                                   planMoved: { trackSpacePlan(plan.goal, receipts: [$0]) },
                                   close: closeReview)
        case .map(let context):
            RoomCleanupReviewSheet(model: model, mapCleanup: context.request, canAccessMapCleanup: {
                canAccessMapCleanup(context)
            }, close: closeReview)
        case nil:
            EmptyView()
        }
    }

    private var topBar: some View {
        HStack(spacing: RoomTokens.Space.row) {
            statusChip
            RoomTopBarActions(model: model, waitingBytes: waitingBytes, destination: destination,
                              openGoTo: { openGoTo(keyboard: RoomSelectionOrigin.controlActivation == .keyboard) },
                              show: { navigation.select(.screen($0), origin: RoomSelectionOrigin.controlActivation) })
        }
        // Customise Overview (View menu, ⌥⌘C) opens from the bar now that the toolbar is gone.
        .popover(isPresented: $showingCustomise, arrowEdge: .bottom) {
            RoomCustomisePopover(rooms: rooms, capacityBytes: insights.volumeCapacity?.capacityBytes ?? 210_000_000_000,
                selected: $editingRoom, hidden: hide.masksNow,
                canChoosePlanStyle: RoomOverviewStyle.isAvailable(homeKinds: insights.homeKinds),
                hasRecentReceipts: model.makeRoomStore != nil)
        }
    }

    /// The bar's status chip: shown only while there is something to say (work running, access needed, a move to undo).
    private var statusChip: some View {
        RoomActivityPill(stop: stopActivity, restore: restoreActivity,
                         showHistory: { navigation.select(.screen(.history), origin: .controlActivation) },
                         prefersQuietIdleLabel: true)
    }

    /// The welcome's effects (RoomOnboardingFlow). Skip always closes; a choice waits while work is running.
    private func finishWelcome(_ effects: [RoomOnboardingEffect]) -> Bool {
        guard effects == RoomOnboardingFlow.skipEffects || !isOnboardingBusy() else { return false }
        onboardingFollowUp = effects.filter { $0 != .markSeen && $0 != .close }
        if effects.contains(.markSeen) { navigation.dismissWelcome() }
        if effects.contains(.close) { sheet = nil }
        return true
    }

    private func performOnboardingFollowUp() {
        let effects = onboardingFollowUp
        onboardingFollowUp = []
        for effect in effects {
            switch effect {
            case .markSeen, .close: break
            case .navigate(let raw):
                if let destination = RoomDestination(rawValue: raw) { navigation.select(destination) }
            case .scanHome: insights.scanHome()
            case .scanDownloads: insights.scanDisk(url: insights.suggestedHome.appendingPathComponent("Downloads", isDirectory: true))
            case .chooseStoreCachesFolder:
                #if ROOM_APP_STORE
                model.chooseStoreFolder(scanAfterApproval: true)
                #endif
            case .startCachesCheck:
                #if !ROOM_APP_STORE
                model.scan()
                #endif
            case .enableMenuBar: enableOnboardingMonitor()
            case .showMonitorOnce: showOnboardingMonitor()
            }
        }
    }

    private var diskComparisonTitle: String? {
        guard let date = insights.diskMap.comparisons.first?.date else { return nil }
        let day = date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated))
        return String(localized: "menu.disk.compareDate", defaultValue: "Compare with \(day)")
    }

    private func openPinnedRoom(_ id: UUID) {
        guard insights.canChooseDiskLocation else { return }
        guard rooms.url(for: id) != nil else {
            rooms.chooseFolder(replacingApprovalFor: id)
            return
        }
        navigation.select(.room(id), origin: .controlActivation)
    }

    private var makeRoomEntry: (() -> Void)? {
        screenActionVisibility.includes(.makeRoom) ? { startMakeRoom() } : nil
    }

    private var sharePictureEntry: (() -> Void)? {
        screenActionVisibility.includes(.sharePicture) ? { openSharePicture() } : nil
    }

    private var screenSortEntry: (() -> Void)? {
        screenActionVisibility.includes(.sortThrough) ? sortEntry : nil
    }

    @ViewBuilder private var screenContent: some View {
        switch destination {
        case .overview:
            RoomOverviewScreen(insights: insights,
                               navigate: { navigation.select(.screen($0), origin: .controlActivation) },
                               refresh: insights.refreshDiskCapacity, cacheModel: model,
                               couldGo: cleanUp.items(cache: model, developer: developer,
                                                      folderTrash: RoomFolderTrashModel.isAvailable ? folderTrash : nil,
                                                      home: insights.suggestedHome),
                               makeRoom: makeRoomEntry,
                               makeRoomForBuild: makeRoomEntry == nil ? nil : { startMakeRoom(.free($0)) },
                               scan: scanEverything, worktreeSavings: developer.worktreeSavings,
                               openTrash: model.openTrash, waitingBytes: waitingBytes, sortThrough: screenSortEntry,
                               sharePicture: sharePictureEntry)
        case .clean:
            if let sort {
                sortScreen(sort)
            } else {
                RoomCachesView(model: model, review: openCacheReview,
                    inspect: { sheet = .source($0) }, showHidden: { sheet = .protectedSources },
                    restore: restoreFromCaches,
                    agentWorktreeLine: agentWorktreeLine, reviewWorktrees: reviewAgentWorktrees,
                    cleanUp: cleanUp, developer: developer, insights: insights,
                    folderTrash: RoomFolderTrashModel.isAvailable ? folderTrash : nil,
                    copiesTrash: RoomFolderTrashModel.movesPicked ? folderTrash : nil, check: checkCleanUp,
                    moved: showMoved, waiting: allActivity.filter { $0.waitingBytes > 0 }, sortThrough: screenSortEntry,
                    makeRoom: makeRoomEntry, doors: cleanUpDoors, plannedFolders: $plannedFolders)
                    .roomPanelArrival(enabled: navigation.selectionOrigin == .pointer, from: RoomTokens.Space.tight)
            }
        case .memory:
            RoomMemoryView(insights: insights, memoryActions: memoryActions)
        case .disk:
            // One column: the scaffold would lay two sibling views on top of each other.
            VStack(spacing: 0) {
                RoomPinnedChips(navigation: navigation, rooms: rooms, canOpenRooms: insights.canChooseDiskLocation,
                                openRoom: openPinnedRoom, savedViews: savedViews, openSavedView: openSavedView)
                RoomDiskMapView(insights: insights, rooms: rooms, savedViews: savedViews,
                    savedViewDisplay: savedViewDisplay, openSavedView: openSavedView,
                    canInspectCacheSource: { cacheSource(for: $0) != nil },
                    inspectCacheSource: inspectCacheSource, cleanupAction: mapCleanupAction,
                    activateCleanup: activateMapCleanup,
                    folderTrash: RoomFolderTrashModel.movesPicked ? folderTrash : nil,
                    folderMoved: { receipt in
                        if receipt.canRestore { showToast(RoomMadeToastState(receiptID: receipt.id, bytes: receipt.trashedBytes)) }
                    },
                    untouched: Dictionary(cleanUp.availableUntouched(cache: model).map { ($0.url.standardizedFileURL.path, $0.changedAt) },
                                          uniquingKeysWith: { first, _ in first }))
            }
        case .developer:
            #if ROOM_APP_STORE
            RoomDeveloperView(model: developer, disk: displayedDisk)
            #else
            RoomDeveloperView(model: developer, agentWork: agentWork, memoryReport: insights.memoryReport,
                              folderTrash: RoomFolderTrashModel.isAvailable ? folderTrash : nil,
                              disk: displayedDisk,
                              folderMoved: { receipt in
                                  if receipt.canRestore { showToast(RoomMadeToastState(receiptID: receipt.id, bytes: receipt.trashedBytes)) }
                              }, spaceShared: { insights.refreshDiskCapacity() })
            #endif
        case .history:
            RoomHistoryScreen(model: model, activity: allActivity, insights: insights, folders: folderTrash,
                              restore: restoreReceipt,
                              cleanUp: { navigation.select(.screen(.clean), origin: .controlActivation) },
                              planProgress: planProgress)
        }
    }

    private var sortEntry: (() -> Void)? {
        guard RoomFolderTrashModel.isAvailable else { return nil }
        return { startSorting() }
    }

    private func startSorting() {
        guard RoomFolderTrashModel.isAvailable else { return }
        navigation.select(.screen(.clean), origin: .controlActivation)
        if sort == nil {
            sort = RoomSortModel { [cleanUp, model, developer, diskMap = insights.diskMap] path in
                cleanUp.untick(overlapping: path, cache: model, diskMap: diskMap, developer: developer)
            }
        }
    }

    private func sortScreen(_ sort: RoomSortModel) -> some View {
        let revision = insights.sortMapRevision
        let map = revision == nil ? nil : insights.homeTree
        return RoomSortView(model: sort, home: insights.suggestedHome, folderTrash: folderTrash,
                            ignored: model.ignoreStore, hasMap: map != nil, isScanning: insights.isMappingHome,
                            isCurrentMap: { sort.isLoaded(revision: insights.sortMapRevision) },
                            canScan: insights.canChooseDiskLocation, scan: insights.scanHome, stop: insights.cancelDiskScan,
                            close: { self.sort = nil }) { receipt in
            cleanUp.removeMoved(receipt)
            model.found.removeMoved(receipt)
            showMoved(receipt, with: nil)
        }
        .task { await insights.refreshHomeMap() }
        .task(id: revision) {
            await sort.load(map: map, revision: revision, home: insights.suggestedHome, scopes: insights.readableFolders,
                            ignored: model.ignoreStore, trash: folderTrash)
        }
    }

    /// Clean Up's line about agent worktrees; Store has no Worktrees view, so no line.
    private var agentWorktreeLine: String? {
        #if ROOM_APP_STORE
        nil
        #else
        RoomAgentWorktreeHint.line(
            builds: developer.worktreeBuildBytes,
            total: RoomAgentWorktreeHint.total(scanned: RoomAgentWorktreeHint.scannedBytes(agentWork.report),
                measured: RoomAgentWorktreeHint.measuredBytes(model.protectedSources.map { ($0.id, $0.bytes) })),
            hidden: hide.masksNow)
        #endif
    }

    private var reviewAgentWorktrees: (() -> Void)? {
        #if ROOM_APP_STORE
        nil
        #else
        {
            developer.openWorktrees()
            navigation.select(.screen(.developer), origin: .controlActivation)
        }
        #endif
    }

    private func cacheSource(for url: URL) -> RoomSource? {
        guard !hide.masksNow, model.hasReport, !model.isScanning, !model.isWorking,
              insights.approvedMapScope(for: url) != nil else { return nil }
        return model.source(containing: url.path)
    }

    private func inspectCacheSource(_ url: URL) {
        guard let source = cacheSource(for: url) else { return }
        navigation.select(.screen(.clean), origin: .controlActivation)
        sheet = .source(source)
    }

    private func mapCleanupAction(_ target: RoomMapCleanupTarget) -> RoomMapCleanupAction? {
        guard !hide.masksNow, !insights.isScanningDisk, insights.approvedMapFolder(for: target.url) != nil else { return nil }
        return model.mapCleanupAction(at: target.url, includesContents: target.includesContents)
    }

    private func activateMapCleanup(_ target: RoomMapCleanupTarget) {
        guard insights.diskMap.cleanupTarget == target,
              let folder = insights.approvedMapFolder(for: target.url) else { return }
        switch mapCleanupAction(target) {
        case .check, .empty: model.scan()
        case .review:
            if let request = model.makeMapCleanup(at: target.url, includesContents: target.includesContents) {
                openReview(.map(RoomMapCleanupContext(request: request, target: target, route: navigation.route,
                                                      approvalID: folder.id)))
            }
        case .checking, nil: break
        }
    }

    private func canAccessMapCleanup(_ context: RoomMapCleanupContext) -> Bool {
        !hide.masksNow && !insights.isScanningDisk && navigation.route == context.route
            && insights.diskMap.cleanupTarget == context.target
            && insights.approvedMapFolder(for: context.target.url)?.id == context.approvalID
    }

    private func openSavedView(_ id: UUID) {
        guard insights.canChooseDiskLocation, savedViews.visible.contains(where: { $0.id == id }) else { return }
        if navigation.route == .savedView(id) {
            savedViewRetry = UUID()
        } else {
            navigation.select(.savedView(id), origin: .controlActivation)
        }
    }

    /// The nav-v3 observers (row signals, Make room, toast, one cleanup at a time), split from `body` so the
    /// type checker keeps up in both editions.
    private func observeNavigation<Content: View>(_ content: Content) -> some View {
        content
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await folderTrash.look() }
            #if !ROOM_APP_STORE
            RoomInterruptedShares.shared.prune()
            #endif
        }
            .task {
            if RoomFolderTrashModel.movesPicked { await folderTrash.load() }
            #if !ROOM_APP_STORE
            if RoomFolderTrashModel.isAvailable { await folderTrash.clearInterruptedShares() }
            #endif
        }
            .task(id: untouchedRequest) {
            await cleanUp.look(in: insights.homeTree, home: insights.suggestedHome,
                               excluding: untouchedRequest.listed, scopes: insights.readableFolders)
        }
            .onChange(of: isMakingRoom) { _, moving in
            if moving { makeRoomTotal = model.selectedBytes }
        }
            .onChange(of: model.movedReceiptID) { old, new in
            guard let new, new != old, madeToast?.alsoReceiptID != new, let receipt = model.activity.first(where: { $0.id == new }) else { return }
            showToast(RoomMadeToastState(receiptID: receipt.id, bytes: receipt.bytes))
        }
            .onChange(of: rowSignals, initial: true) { _, signals in
            rowActivity.update(signals, open: navigation.route.highlightedScreen)
        }
    }

    /// What Clean Up shows comes from three places. Projects are read here only when Developer has not done it yet.
    private func checkCleanUp() {
        model.scan()
        #if !ROOM_APP_STORE
        if developer.projectScan == nil, developer.canScan, !developer.isScanning { developer.scanForBuilds() }
        #endif
    }

    private struct UntouchedRequest: Equatable {
        let mapped: Date?
        let listed: Set<String>
        let trashed: Set<String>
    }

    private var untouchedRequest: UntouchedRequest {
        UntouchedRequest(mapped: insights.homeTree?.scannedAt, listed: model.untouchedExclusions,
                         trashed: folderTrash.trashedPaths)
    }

    private func showMoved(_ receipt: FolderTrashReceipt, with caches: UUID?) {
        // Every folder move ends here, the Disk Map's too.
        cleanUp.forgetPick()
        guard receipt.canRestore else { return }
        let cached = caches.flatMap { id in model.activity.first { $0.id == id } }
        showToast(RoomMadeToastState(receiptID: receipt.id, alsoReceiptID: cached?.id,
                                     bytes: receipt.trashedBytes + (cached?.bytes ?? 0)))
    }

    private func openReview(_ kind: RoomReviewKind) {
        reviewByKeyboard = RoomSelectionOrigin.controlActivation == .keyboard
        review = kind
    }

    private func openCacheReview() {
        if let snapshot = model.cacheReviewSnapshot { openReview(.caches(snapshot)) }
    }

    private func closeReview() {
        reviewByKeyboard = RoomSelectionOrigin.controlActivation == .keyboard
        review = nil
    }

    private var spacePlanStatus: RoomMakeRoomSheet.Status {
        if model.isScanning || (RoomFolderTrashModel.isAvailable && developer.isScanning) { return .scanning }
        guard model.canScan, spacePlanKeepsLoaded else { return .preparing }
        if model.canEditSelection {
            guard let request = spacePlanAvailabilityRequest, spacePlanOptions?.request == request else { return .preparing }
            return .ready
        }
        #if ROOM_APP_STORE
        return .needsScan(chooseFolder: model.approvedStoreFolderCount == 0)
        #else
        return .needsScan(chooseFolder: false)
        #endif
    }

    private var planFolderTrash: RoomFolderTrashModel? {
        RoomFolderTrashModel.isAvailable ? folderTrash : nil
    }

    private var spacePlanScan: RoomSpacePlanScan? {
        .current(cache: model, developer: developer, folderTrash: planFolderTrash, disk: displayedDisk)
    }

    private struct SpacePlanAvailabilityRequest: Equatable {
        let scan: RoomSpacePlanScan
        let activity: Int
        let installers: Set<String>
    }

    private var spacePlanAvailabilityRequest: SpacePlanAvailabilityRequest? {
        guard showsSpacePlan, spacePlanKeepsLoaded, model.canEditSelection, let scan = spacePlanScan else { return nil }
        return SpacePlanAvailabilityRequest(scan: scan, activity: spacePlanActivity, installers: model.downloadedInstallerPaths)
    }

    private func readSpacePlanOptions(_ request: SpacePlanAvailabilityRequest) async
        -> (choices: RoomMakeRoomPlan.Prepared, found: [RoomFoundRow])? {
        let liveCaches = await model.liveSpacePlanCandidates()
        guard !Task.isCancelled, request == spacePlanAvailabilityRequest else { return nil }
        let found = if let planFolderTrash {
            await model.foundGroupsInput(planFolderTrash).readGroups().flatMap(\.rows)
        } else {
            [RoomFoundRow]()
        }
        guard !Task.isCancelled, request == spacePlanAvailabilityRequest else { return nil }
        let candidates = cleanUp.spacePlanCandidates(cache: model, developer: developer, folderTrash: planFolderTrash,
            keeps: planFolderTrash == nil ? [] : RoomSortStore.shared.records, found: found, liveCaches: liveCaches)
        let choices = await RoomMakeRoomPlan.prepare(from: candidates, disk: displayedDisk)
        guard !Task.isCancelled, request == spacePlanAvailabilityRequest else { return nil }
        spacePlanOptions = (request, choices)
        return (choices, found)
    }

    private var spacePlanSheet: some View {
        RoomMakeRoomSheet(target: Binding(get: { spacePlanTarget }, set: {
            spacePlanTarget = $0
            preferredPlanMode = spacePlanMode
            lastSpacePlanAmount = $0
        }), mode: Binding(get: { spacePlanMode }, set: {
            spacePlanMode = $0
            preferredPlanMode = $0
            lastSpacePlanAmount = spacePlanTarget
        }), status: spacePlanStatus, prepared: spacePlanOptions?.choices,
                          scanOrigin: spacePlanScan,
                          disk: displayedDisk, scan: checkCleanUp,
                          changed: spacePlanChanged, checking: offeredSpacePlan != nil, refresh: {
                              spacePlanChanged = false
                              spacePlanActivity += 1
                              spacePlanOptions = nil
                              insights.refreshDiskCapacity()
                          }, largeFiles: { insights.largeFilesForReview() },
                          downloads: insights.suggestedHome.appendingPathComponent("Downloads", isDirectory: true),
                          startsKeepingDependencies: activePlan?.previousGoal?.keepDependencies ?? developer.keepDependencies,
                          sortThrough: sortEntry.map { sort in { closeSpacePlan(); sort() } },
                          reviewTrash: reviewPlanTrash, shareSpace: planShareOffer, cloudDrive: planCloudDrive,
                          pick: { if offeredSpacePlan == nil { offeredSpacePlan = $0 } }, close: closeSpacePlan)
    }

    #if !ROOM_APP_STORE
    /// The worktree copies that share the most. They stay separate files, so nothing has to be put back.
    private var bestShare: RoomDeveloperAssets.Opportunity? {
        guard RoomFolderTrashModel.isAvailable, folderTrash.canMove, !developer.isScanning,
              developer.sharing?.isRefreshing != true,
              let best = developer.sharedAssets?.opportunities.max(by: { $0.bytes < $1.bytes }), best.bytes > 0 else { return nil }
        return best
    }
    #endif

    /// Offered before Trash.
    private var planShareOffer: RoomMakeRoomSheet.ShareOffer? {
        #if !ROOM_APP_STORE
        guard let best = bestShare else { return nil }
        return RoomMakeRoomSheet.ShareOffer(bytes: best.bytes, place: best.location.title) { goal in
            guard goal.matches(displayedDisk), !hide.masksNow else { return }
            goalBeforeSharing = goal
            closeSpacePlan()
            planShare = best
        }
        #else
        return nil
        #endif
    }

    /// Where Clean Up's panel leads. The amount stays there meanwhile.
    private var cleanUpDoors: RoomCleanUpDoors {
        var doors = RoomCleanUpDoors(pick: pickForMe, history: { navigation.select(.screen(.history), origin: .controlActivation) })
        doors.cloudDrive = planCloudDrive
        #if ROOM_APP_STORE
        doors.bigFiles = {
            UserDefaults.standard.set(true, forKey: RoomDiskMapView.untouchedKey)
            navigation.select(.screen(.disk), origin: .controlActivation)
        }
        #else
        doors.bigFiles = screenSortEntry
        doors.share = bestShare.map { best in
            .init(bytes: best.bytes, place: best.location.title) {
                guard !hide.masksNow else { return }
                planShare = best
            }
        }
        #endif
        return doors
    }

    private func pickForMe() async {
        if RoomFolderTrashModel.isAvailable { await RoomSortStore.shared.load() }
        await cleanUp.pick(cache: model, developer: developer, folderTrash: planFolderTrash, home: insights.suggestedHome,
                           disk: { displayedDisk }, keeps: { planFolderTrash == nil ? [] : RoomSortStore.shared.records },
                           waiting: { RoomCleanUpList.sum(allActivity.waiting(on: displayedDisk).lazy.map(\.waitingBytes)) })
    }

    private var planCloudDrive: URL? {
        #if ROOM_APP_STORE
        nil
        #else
        CloudDownloadFinder.drive(home: insights.suggestedHome)
        #endif
    }

    private var reviewPlanTrash: (() -> Void)? {
        guard let device = displayedDisk?.device,
              allActivity.contains(where: { $0.receiptDevice == device && $0.waitingBytes > 0 }) else { return nil }
        return {
            closeSpacePlan()
            navigation.select(.screen(.history), origin: .controlActivation)
        }
    }

    private func adjustSpacePlan(_ goal: RoomSpacePlanGoal?) {
        insights.requestedSpacePlan = goal.map(RoomSpacePlanRequest.resume) ?? .standard
    }

    private func trackSpacePlan(_ goal: RoomSpacePlanGoal?, receipts: Set<UUID>) {
        guard let goal, !receipts.isEmpty else { return }
        planProgress = RoomSpacePlanProgress(goal: goal, receipts: receipts)
        insights.refreshDiskCapacity()
    }

    private var sharingFromPlan: Bool {
        #if ROOM_APP_STORE
        false
        #else
        planShare != nil
        #endif
    }

    private var canOpenScreenFlow: Bool {
        !blocksBackground && review == nil && sheet == nil && plannedFolders == nil && !sharingFromPlan
            && windowContext?.window != .modal && RoomCommandWindowContext.current != .modal
    }

    var canPresentSpacePlan: Bool { screenActionAvailability.includes(.makeRoom) && !showsGoTo }

    #if !ROOM_APP_STORE
    /// Wait for the native share sheet to finish dismissing. The next plan reads the disk
    /// again even on cancellation. Bytes shared are not a measurement of free space.
    private func returnFromPlanShare() {
        defer { goalBeforeSharing = nil; planShared = 0 }
        guard let goal = goalBeforeSharing else { return }
        insights.requestedSpacePlan = .resume(goal)
        if planShared > 0, !hide.masksNow {
            AccessibilityNotification.Announcement("Shared \(RoomFormat.gb(planShared)).").post()
        }
    }
    #endif

    private func startMakeRoom(_ request: RoomSpacePlanRequest = .standard) {
        guard canPresentSpacePlan else { return }
        insights.refreshDiskCapacity()
        let defaults = UserDefaults.standard
        let goal = RoomMenuBarSettings.goalEnabled(in: defaults) ? RoomMenuBarSettings.goalBytes(in: defaults) : nil
        guard let opening = request.opening(on: displayedDisk, remembered: Int64(lastSpacePlanAmount),
                                            mode: preferredPlanMode, goal: goal) else { return }
        spacePlanTarget = Int(opening.amount)
        spacePlanMode = opening.mode
        reviewByKeyboard = RoomSelectionOrigin.controlActivation == .keyboard
        spacePlanActivity += 1
        spacePlanOptions = nil
        spacePlanChanged = false
        activePlan = request
    }

    private func closeSpacePlan() {
        activePlan = nil
        offeredSpacePlan = nil
        spacePlanOptions = nil
    }

    private func reviewSpacePlan(_ offered: RoomMakeRoomPlan) async {
        var ready = false
        defer {
            if !ready, !Task.isCancelled, showsSpacePlan {
                spacePlanChanged = true
                insights.refreshDiskCapacity()
            }
        }
        guard !hide.masksNow, spacePlanStatus == .ready, offered.total > 0, offered.requestedBytes == spacePlanTarget,
              offered.mode == spacePlanMode,
              let request = spacePlanAvailabilityRequest, offered.scan == request.scan,
              let options = await readSpacePlanOptions(request) else { return }

        guard await request.scan.isOnCurrentDisk(), !Task.isCancelled, request == spacePlanAvailabilityRequest else { return }
        insights.refreshDiskCapacity()
        guard !hide.masksNow, let plan = offered.revalidated(against: options.choices, disk: displayedDisk) else { return }
        let caches = model.makeSpacePlanCacheReview(plan)
        let folderPaths = Set(plan.groups.flatMap(\.items).filter { caches?.sourceIDs.contains($0.id) != true }.flatMap(\.paths))
        let mixed: RoomPlannedFolderReview?
        if folderPaths.isEmpty {
            guard caches != nil else { return }
            mixed = nil
        } else {
            guard let folderTrash = planFolderTrash else { return }
            let selection = cleanUp.folderSelection(cache: model, developer: developer, found: options.found,
                                                    picked: plan.pickedIDs, keepDependencies: plan.keepDependencies)
            guard let folders = await selection.prepareReview(using: folderTrash),
                  !Task.isCancelled, request == spacePlanAvailabilityRequest, folders.dropped.isEmpty,
                  Set(folders.requests.map { $0.url.standardizedFileURL.path }) == folderPaths else { return }
            mixed = RoomPlannedFolderReview(folders: folders, caches: caches, scan: request.scan, currentScan: { spacePlanScan },
                                             goal: plan.reviewGoal, adjust: { adjustSpacePlan(plan.reviewGoal) },
                                             moved: { trackSpacePlan(plan.reviewGoal, receipts: $0) }, found: selection.found)
        }
        guard !Task.isCancelled, !hide.masksNow, request == spacePlanAvailabilityRequest,
              plan.requestedBytes == spacePlanTarget, plan.mode == spacePlanMode, case .ready = spacePlanStatus,
              plan.revalidated(against: options.choices, disk: displayedDisk) != nil else { return }
        ready = true
        cleanUp.applySpacePlan(plan, cache: model, developer: developer, found: options.found)
        if activePlan == .standard { lastSpacePlanAmount = Int(plan.requestedBytes) }
        closeSpacePlan()
        sort = nil
        navigation.select(.screen(.clean), origin: .controlActivation)
        if let mixed {
            plannedFolders = mixed
        } else if let caches {
            openReview(.spacePlan(caches))
        }
    }

    private func restoreFromCaches(_ record: RoomActivity) {
        guard let plan = record.restorePlan else { return }
        restoreReceipt(plan)
    }

    /// Go to opens instantly from the keyboard and with the UI spring from the pointer.
    private func openGoTo(keyboard: Bool) {
        guard !blocksBackground else { return }
        goToByKeyboard = keyboard
        let animation = keyboard ? nil : motion.animation(RoomTokens.Motion.scrim, fallback: RoomTokens.Motion.fade)
        withAnimation(animation) { showsGoTo.toggle() }
    }

    private func closeGoTo(keyboard: Bool) {
        let animation = keyboard ? nil : motion.animation(RoomTokens.Motion.quick, fallback: RoomTokens.Motion.fade)
        withAnimation(animation) { showsGoTo = false }
    }

    #if !ROOM_APP_STORE
    private func openUnusedApps(keyboard: Bool) {
        guard screenActionAvailability.includes(.unusedApps) else { return }
        requestedUnusedApps = true
        reviewByKeyboard = keyboard
        showsUnusedApps = true
    }
    #endif

    private func openSharePicture() {
        guard screenActionAvailability.includes(.sharePicture),
              let picture = RoomSharePicture.overview(capacity: insights.volumeCapacity, homeKinds: insights.homeKinds) else { return }
        sheet = .sharePicture(picture)
    }

    private func runCommand(_ item: RoomCommandBar.Item, keyboard: Bool) {
        if case .action(let action) = item.target, !screenActionAvailability.includes(action) { return }
        closeGoTo(keyboard: keyboard)
        let origin: RoomSelectionOrigin = keyboard ? .keyboard : .pointer
        func go(_ place: RoomDestination) {
            if keyboard {
                navigation.select(.screen(place), origin: origin)
            } else {
                withAnimation(RoomDock.selectionAnimation(origin: origin, motion: motion)) {
                    navigation.select(.screen(place), origin: origin)
                }
            }
        }
        switch item.target {
        case .place(let place): go(place)
        case .action(.settings):
            openSettings()
        case .action(.checkCaches):
            go(.clean)
            if model.canScan, !model.isScanning { model.scan() }
        case .action(.makeRoom):
            startMakeRoom()
        case .action(.scanProjects):
            go(.developer)
            if developer.canScan, !developer.isScanning { developer.scan() }
        case .action(.hideSizes):
            RoomHideControl.shared.toggle()
        case .action(.openTrash):
            model.openTrash()
        case .action(.space):
            go(.overview)
            insights.requestedSpace = true
        case .action(.sharePicture):
            openSharePicture()
        case .action(.chooseFolder):
            if destination == .disk { insights.chooseDiskFolder() } else { insights.chooseDiskFolderAndOpenMap() }
        case .action(.untouched):
            UserDefaults.standard.set(true, forKey: RoomDiskMapView.untouchedKey)
            go(.disk)
        case .action(.sortThrough):
            startSorting()
        case .action(.exactCopies):
            // Sort through stands in for Clean Up, where the folder is asked for.
            sort = nil
            go(.clean)
            insights.requestedCopies = true
        #if !ROOM_APP_STORE
        case .action(.unusedApps):
            openUnusedApps(keyboard: keyboard)
        #endif
        case .thing(let path):
            go(.disk)
            insights.openDiskMap(rootURL: insights.suggestedHome, relativePath: path, requestNavigation: false)
        }
    }

    /// Six seconds, then the toast leaves; History keeps the receipt.
    private func showToast(_ state: RoomMadeToastState, for duration: Duration = RoomTokens.Screen2.toastHold) {
        toastTask?.cancel()
        madeToast = state
        toastTask = Task {
            do { try await Task.sleep(for: duration) } catch { return }
            madeToast = nil
        }
    }

    /// Restore routes by owner: Disk Map folder receipts go back through their own engine, cache receipts through
    /// the cache receipt engine (Store opens its exact-item restore sheet).
    private func restoreReceipt(_ plan: RoomRestorePlan) {
        guard !hide.isOn, !model.isWorking, !model.isScanning else { return }
        Task { _ = await restoreAndDescribe(plan) }
    }

    private func restoreAndDescribe(_ plan: RoomRestorePlan) async -> String? {
        guard !hide.isOn, !model.isWorking, !model.isScanning else { return "Check History to restore" }
        #if ROOM_APP_STORE
        sheet = .restore(plan)
        return nil
        #else
        guard let result = await model.restore(plan: plan) else { return "Check History to restore" }
        if result.restored > 0 { insights.refreshDiskCapacity() }
        return RoomMadeToastState.cacheOutcome(itemCount: plan.count, restoredCount: result.restored,
                                               stillRestorable: result.skippedCount > 0)
        #endif
    }

    private func restoreFromToast() {
        guard let toast = madeToast, let receipt = allActivity.first(where: { $0.id == toast.receiptID }),
              let plan = receipt.restorePlan, !hide.isOn, !toast.restored, !model.isScanning, !model.isWorking else { return }
        let other = allActivity.first(where: { $0.id == toast.alsoReceiptID })?.restorePlan
        var restoring = toast
        restoring.restored = true
        showToast(restoring)
        Task {
            var outcome = await restoreAndDescribe(plan)
            if let other {
                let second = await restoreAndDescribe(other)
                if outcome == "Put back" { outcome = second }
            } else if toast.alsoReceiptID != nil, outcome == "Put back" {
                outcome = "Check History for the other items"
            }
            var done = restoring
            done.outcome = outcome ?? "Review the restore to put it back"
            showToast(done, for: outcome == "Put back" ? .seconds(2) : RoomTokens.Screen2.toastHold)
        }
    }

    private func restoreActivity(_ id: UUID) {
        guard !model.isScanning, !model.isWorking, let receipt = model.activity.first(where: { $0.id == id && $0.canRestore }) else { return }
        restoreFromCaches(receipt)
    }

    private func stopActivity(_ tool: RoomActivityPillState.Tool) {
        switch tool {
        case .caches: model.cancelScan()
        case .diskMap: insights.cancelDiskScan()
        case .developer: developer.stop()
        }
    }

    private func dismissAlert() {
        model.operationAlert = nil
        model.errorMessage = nil
    }

    private func performAlertAction(_ action: RoomActionAlert.Primary) {
        dismissAlert()
        switch action {
        case .checkAgain: model.scan()
        case .reviewAgain: openCacheReview()
        case .showSkipped, .showWhy: navigation.select(.screen(.history), origin: .programmatic)
        case .showInTrash: model.openTrash()
        case .ok: break
        }
    }
}

private enum RoomReviewKind: Equatable {
    case caches(RoomCleanupReview.CacheSnapshot)
    case spacePlan(RoomSpacePlanCacheReview)
    case map(RoomMapCleanupContext)
    static func == (a: Self, b: Self) -> Bool {
        switch (a, b) {
        case (.caches(let x), .caches(let y)): x == y
        case (.spacePlan(let x), .spacePlan(let y)): x == y
        case (.map(let x), .map(let y)): x.request == y.request
        default: false
        }
    }
}

private struct RoomMapCleanupContext {
    let request: RoomMapCleanup
    let target: RoomMapCleanupTarget
    let route: RoomRoute
    let approvalID: String
}

private enum RoomSheet: Identifiable {
    case review, source(RoomSource), welcome, protectedSources
    case mapCleanup(RoomMapCleanupContext)
    case sharePicture(RoomSharePicture)
    #if ROOM_APP_STORE
    case restore(RoomRestorePlan)
    #endif
    var id: String {
        switch self {
        case .review: "review"
        case .mapCleanup: "map-cleanup"
        case .source(let source): "source-\(source.id)"
        case .welcome: "welcome"
        case .protectedSources: "protected"
        case .sharePicture: "share-picture"
        #if ROOM_APP_STORE
        case .restore(let record): "restore-\(record.id)"
        #endif
        }
    }
}

private struct RoomNavObservers<Observed: View>: ViewModifier {
    let observe: (AnyView) -> Observed
    func body(content: Content) -> some View { observe(AnyView(content)) }
}
