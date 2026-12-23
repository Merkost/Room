import RoomCore
import SwiftUI

/// Copy for the Clean Up ready state. The Store edition keeps its folder sentence first.
/// The check's progress line: determinate when the engine reports how many places it will read.
nonisolated enum RoomCachesProgress {
    static func isDeterminate(total: Int) -> Bool { total > 0 }

    static func line(completed: Int, total: Int) -> String? {
        guard isDeterminate(total: total) else { return nil }
        return "Scanning, \(min(completed, total)) of \(total) places"
    }
}

nonisolated enum RoomCachesReadyCopy {
    static let promise = "A scan only reads. You review before anything moves to Trash."

    static func lead(needsFolder: Bool) -> String {
        needsFolder ? "Choose a folder to scan, then review what can move to Trash." : promise
    }
}

/// What the dock offers on Clean Up: stop, check (or choose the folder to check), or review with a second way to check.
nonisolated struct RoomCachesDock: Equatable, Sendable {
    enum Step: Equatable, Sendable { case stop, check, chooseFolder, review(bytes: Int64), trash, none }
    let main: Step
    var checkAgain = false

    struct Input: Equatable, Sendable {
        var scanning = false
        var needsFolder = false
        /// A finished check could read none of the approved folders.
        var unreadableFolders = false
        var hasReport = false
        var partial = false
        var afterRestore = false
        /// nil when the hero offers no review.
        var reviewBytes: Int64?
        var movedWithNothingLeft = false
        /// What Room moved that is still in Trash: with nothing left to pick, the space still to get.
        var waitingBytes: Int64 = 0
    }

    static func make(_ input: Input) -> RoomCachesDock {
        if input.scanning { return RoomCachesDock(main: .stop) }
        if input.unreadableFolders { return RoomCachesDock(main: .chooseFolder) }
        let start: Step = input.needsFolder ? .chooseFolder : .check
        if !input.hasReport, !input.partial { return RoomCachesDock(main: start) }
        if input.afterRestore || input.partial { return RoomCachesDock(main: start) }
        if let bytes = input.reviewBytes, !(input.movedWithNothingLeft && bytes == 0) {
            return RoomCachesDock(main: .review(bytes: bytes), checkAgain: !input.needsFolder)
        }
        if input.waitingBytes > 0, !input.needsFolder {
            return RoomCachesDock(main: .trash, checkAgain: true)
        }
        return RoomCachesDock(main: start)
    }
}

struct RoomCachesView: View {
    @Environment(\.roomHide) private var hide
    @Environment(\.roomDisk) private var disk
    @Environment(\.roomBehindSheet) private var behindSheet
    @Environment(\.scenePhase) private var scenePhase
    private var hidden: Bool { hide.masksNow }
    let model: RoomViewModel
    let review: () -> Void
    let inspect: (RoomSource) -> Void
    let showHidden: () -> Void
    let restore: (RoomActivity) -> Void
    /// What to say about heavy agent worktrees, or nil. Never cleaned here.
    var agentWorktreeLine: String? = nil
    var reviewWorktrees: (() -> Void)? = nil
    let cleanUp: RoomCleanUpModel
    let developer: RoomDeveloperModel
    let insights: RoomInsightsModel
    var folderTrash: RoomFolderTrashModel? = nil
    /// Exact copies moves what the person picks, so it gets the folder model in both editions.
    var copiesTrash: RoomFolderTrashModel? = nil
    /// Looks at caches, and at projects where that was not done yet.
    let check: () -> Void
    /// The folders' receipt, and the caches' when both went in one review.
    var moved: (FolderTrashReceipt, UUID?) -> Void = { _, _ in }
    /// Receipts of what is still in Trash.
    var waiting: [RoomActivity] = []
    var doors = RoomCleanUpDoors()
    /// Told of a move from a review that worked towards an amount.
    var planMoved: (RoomSpacePlanProgress) -> Void = { _ in }
    var keeps = RoomSortStore.shared

    @Environment(\.roomAccent) private var accent
    @Environment(\.roomMotion) private var motion
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var undo: Undo?
    @State private var showsPlaces = false
    @State private var find = RoomCleanUpFindState()
    /// Both last until Clean Up is left: the long list of files opened, and the rows ticked by hand.
    @State private var showsAllFiles = false
    @State private var staying: Set<String> = []
    @State private var pointer = RoomCleanUpPointer()
    @State private var cloud = RoomCloudSearch()
    /// Whether Room could tick more, and whether Keep dependencies holds some of it back.
    @State private var additions = (canAdd: true, held: false)
    private struct MixedReview: Identifiable {
        let folders: RoomFolderTrashModel.Review
        let caches: RoomCleanupReview.CacheSnapshot?
        /// The scans its rows came from. A project may have been built again since an older one.
        let scan: RoomSpacePlanScan?
        /// Kept apart, because `scan` is nil while Developer looks again.
        let projects: Date?
        let goal: RoomSpacePlanGoal?
        var id: UUID { folders.id }
    }
    @State private var folderReview: MixedReview?
    /// Reads the ticked files that were opened since the scan, before their review opens.
    @State private var openingReview: Task<Void, Never>?
    @State private var reviewIsRead = false
    @State private var copyScope: RoomCopyScope?
    @AppStorage("RoomCleanUpView") private var mode = RoomCleanUpStage.Mode.list

    private struct Undo: Equatable {
        let rules: Set<UUID>
        let name: String
    }

    private var needsFolderApproval: Bool {
        #if ROOM_APP_STORE
        model.approvedStoreFolderCount == 0
        #else
        false
        #endif
    }

    private var waitingBytes: Int64 { waiting.reduce(0) { $0 + $1.waitingBytes } }

    private var hero: RoomCachesHero {
        #if ROOM_APP_STORE
        let store = true, hasFolders = model.approvedStoreFolderCount > 0
        #else
        let store = false, hasFolders = true
        #endif
        return .make(.init(hasReport: model.hasReport, remembered: !model.hasReport && model.cachesCheckStore.check != nil,
            partial: model.isPartialScan || model.isScanning, store: store, storeHasFolders: hasFolders,
            totalBytes: model.totalBytes, clearableBytes: model.clearableBytes, selectedBytes: model.selectedBytes,
            sourceCount: model.measuredSourceCount, readableSourceCount: model.readableSourceCount,
            recentBytes: model.recentBytes + model.offeredBytes))
    }

    private func words(_ items: [RoomCleanUpItem]) -> RoomCachesWords {
        RoomCachesWords.make(.init(
            scanning: model.isScanning, afterRestore: model.isAfterRestore, hasReport: model.hasReport,
            partial: model.isPartialScan, totalBytes: model.totalBytes,
            foundBytes: !items.isEmpty ? RoomCleanUpList.bytes(items) : model.foundBytes,
            selectedBytes: RoomCleanUpList.goingBytes(items), freeBytes: insights.volumeCapacity?.freeBytes,
            disk: disk, selectedDevice: RoomCleanUpList.commonDevice(items.lazy.filter(\.isTicked).map(\.scannedDevice)),
            // Unreadable caches are not the whole answer once something else was found.
            measured: items.isEmpty ? model.measuredSourceCount : 0, readable: model.readableSourceCount, checked: model.scannedLocationCount, toCheck: model.scanLocationCount,
            unreadable: model.scanIssues.count, rememberedBytes: model.cachesCheckStore.check?.bytes,
            needsFolder: needsFolderApproval, waitingBytes: waitingBytes, allComesBack: RoomCleanUpList.allComesBack(items)))
    }

    var body: some View {
        let groups = model.hasReport || model.isPartialScan ? model.foundGroups(folderTrash) : []
        let items = cleanUp.items(cache: model, developer: developer, folderTrash: folderTrash,
                                  home: insights.suggestedHome, foundGroups: groups, keeps: sortKeeps)
        let searchable = !hide.isOn && !model.isAfterRestore && (!items.isEmpty || !groups.isEmpty || !model.inUseRows.isEmpty)
        let report = searchable ? model.spacePlanReportID : nil
        let finding = find.isOpen(for: report, hide: hide)
        let shown = items.isEmpty ? cleanUp.foundSoFar(model) : items
        let words = words(shown)
        let starts = shown.isEmpty && !model.hasReport && (model.isScanning || !model.isPartialScan)
        let draws = !finding && !shown.isEmpty && mode != .list && !model.isAfterRestore
        let question = cleanUp.addQuestion(cache: model, developer: developer, folderTrash: folderTrash, disk: disk,
                                           keeps: sortKeeps, found: groups.flatMap(\.rows))
        RoomScreenFrame(headline: words.headline, supporting: words.supporting, supportingMasked: true,
                        note: draws ? nil : footerNote(words),
                        noteAccessory: AnyView(footerActions(shown, draws: draws, starts: starts)),
                        headlineAccessory: AnyView(headlineActions(hasItems: !items.isEmpty && !model.isAfterRestore, report: report, finding: finding)),
                        headlineLineLimit: 1,
                        entersEvidence: !(model.hasReport || model.isScanning || model.isPartialScan)) {
            GeometryReader { area in
                HStack(alignment: .top, spacing: RoomTokens.Space.breath1) {
                    Group {
                        if draws {
                            drawing(shown, report: report)
                        } else if finding {
                            RoomCleanUpFindList(find: find, scope: .scope(model: model, items: items, groups: groups),
                                                model: model, items: items) { matches in
                                placesList(items, groups: groups, matches: matches)
                            }
                        } else if starts {
                            RoomCleanUpStart(parts: Self.preview)
                        } else {
                            listColumn(items, groups: groups, shown: shown)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    Divider()
                    panel(items).frame(width: RoomTokens.CleanUp.panelWidth(in: area.size.width))
                }
            }
        } action: {
            EmptyView()
        }
        .roomDock(dockMain(items), side: dockSide(items))
        .onChange(of: question, initial: true) { _, question in
            // While nothing can be ticked, as during a move, the last answer stands, so the panel doesn’t say “short”.
            guard question == nil || model.canEditSelection else { return }
            additions = question == nil ? (true, false) : askAdditions(groups.flatMap(\.rows))
        }
        .onChange(of: report) { find.close() }
        .onChange(of: cleanUp.amount != nil && scenePhase == .active, initial: true) { _, shows in insights.setAmountShown(shows) }
        .onDisappear {
            find.close()
            openingReview?.cancel()
            insights.setAmountShown(false)
        }
        .onChange(of: RoomFoundSelection.available(in: groups), initial: true) { _, available in
            if model.hasReport && !model.isScanning { model.found.reconcile(available) }
        }
        .foregroundStyle(RoomTokens.Ink.graphite)
        .sheet(item: $copyScope) { scope in
            RoomExactCopies(scope: scope, trash: copiesTrash ?? folderTrash, protected: { developer.buildProtections }, moved: { receipt in
                cleanUp.removeMoved(receipt)
                moved(receipt, nil)
            }, shared: { insights.refreshDiskCapacity() })
        }
        .sheet(item: $folderReview) { review in
            if let folderTrash { reviewSheet(review, folderTrash: folderTrash) }
        }
        .task(id: undo) {
            guard undo != nil else { return }
            do { try await Task.sleep(for: .seconds(8)) } catch { return }
            undo = nil
        }
        .task { await insights.refreshHomeMap() }
        .onChange(of: insights.requestedCopies, initial: true) { _, requested in
            guard requested else { return }
            insights.requestedCopies = false
            // What changed since Go to was used drops the request; it isn't kept for later.
            guard !coversFind, RoomCommandBar.Availability(cleanUpScanning: model.isScanning, hide: hide,
                                                           isMoving: model.isWorking).includes(.exactCopies) else { return }
            Task { await chooseCopiesFolder() }
        }
        .onChange(of: cleanUp.reviewRequested, initial: true) { _, requested in
            // Without a button to press the request is dropped; it isn't kept for later.
            guard requested, cleanUp.takeReviewRequest(), !coversFind, case .review = dock(items).main,
                  let button = dockMain(items), button.enabled, !button.waiting else { return }
            button.perform()
        }
        .onChange(of: reviewIsRead) { _, ready in
            guard ready else { return }
            reviewIsRead = false
            // Something else may have opened, or a move begun, while the files were read.
            if !coversFind, model.canEditSelection { openReview() }
        }
        #if !ROOM_APP_STORE
        .onChange(of: cleanUp.oneByOneRequested && !isFindingBigFiles, initial: true) { _, ready in
            if ready { showListForOneByOne(items) }
        }
        #endif
    }

    // MARK: The list

    private func listColumn(_ items: [RoomCleanUpItem], groups: [RoomFoundGroup], shown: [RoomCleanUpItem]) -> some View {
        #if ROOM_APP_STORE
        scrollingList(items, groups: groups, shown: shown, oneByOne: nil)
        #else
        RoomOneByOneColumn(cleanUp: cleanUp, cache: model, developer: developer, insights: insights, keeps: keeps, items: items,
                           covered: coversFind, isFinding: isFindingBigFiles, rows: currentRows, toggle: { toggle($0) }) { link in
            scrollingList(items, groups: groups, shown: shown, oneByOne: link)
        }
        #endif
    }

    private func scrollingList(_ items: [RoomCleanUpItem], groups: [RoomFoundGroup], shown: [RoomCleanUpItem],
                               oneByOne: AnyView?) -> some View {
        ScrollView {
            Group {
                if model.isScanning {
                    RoomCleanUpScanList(items: shown)
                } else {
                    list(items, groups: groups, oneByOne: oneByOne)
                }
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .padding(.horizontal, RoomTokens.Space.row)
            .padding(.bottom, RoomTokens.Space.group)
        }
        .padding(.horizontal, -RoomTokens.Space.row)
        .roomScrollFade()
    }

    #if !ROOM_APP_STORE
    private func currentRows() -> [RoomCleanUpItem] {
        cleanUp.items(cache: model, developer: developer, folderTrash: folderTrash, home: insights.suggestedHome, keeps: sortKeeps)
    }

    private var isFindingBigFiles: Bool {
        model.isScanning || model.isFindingInstallers || insights.isMappingHome || cleanUp.isSearching(insights.homeTree)
    }

    /// One by one takes the list's place, so the list comes first. With nothing to go through what is on screen stays,
    /// and the request is dropped.
    private func showListForOneByOne(_ items: [RoomCleanUpItem]) {
        guard cleanUp.oneByOneRequested else { return }
        guard !RoomCleanUpModel.cards(items).isEmpty else { return cleanUp.forgetOneByOne() }
        find.close()
        mode = .list
    }
    #endif

    private func drawing(_ shown: [RoomCleanUpItem], report: UUID?) -> some View {
        VStack(alignment: .leading, spacing: RoomTokens.Space.row) {
            #if ROOM_APP_STORE
            npmBatch
            #endif
            RoomCleanUpStageView(items: shown, mode: model.isScanning ? .rooms : mode, pointer: pointer, enabled: model.canEditSelection,
                                 left: model.isScanning ? max(0, model.scanLocationCount - model.scannedLocationCount) : nil,
                                 toggle: { toggle($0) }, showOnMap: showOnMap, showList: { ids in
                                     guard !model.isScanning else { return }
                                     if let report { find.open(report, only: ids) } else { mode = .list }
                                 })
        }
    }

    // MARK: The panel

    private var sortKeeps: [RoomSortKeep] { RoomFolderTrashModel.isAvailable ? keeps.records : [] }

    private func askAdditions(_ found: [RoomFoundRow]) -> (canAdd: Bool, held: Bool) {
        (cleanUp.canAdd(cache: model, developer: developer, folderTrash: folderTrash, disk: disk, keeps: sortKeeps, found: found),
         cleanUp.holdsDependencies(cache: model, developer: developer, folderTrash: folderTrash, disk: disk, keeps: sortKeeps,
                                   found: found))
    }

    private func panel(_ items: [RoomCleanUpItem]) -> some View {
        let selection = RoomCleanUpSelection(items)
        let inTrash = waiting.waiting(on: disk)
        let waits = RoomCleanUpList.sum(inTrash.lazy.map(\.waitingBytes))
        let reading = disk.flatMap { cleanUp.amount?.reading(disk: $0, items: items, waiting: waits) }
        let state = RoomCleanUpPanelState(
            amount: cleanUp.amount, reached: cleanUp.reached, reading: reading, disk: disk,
            hasScan: currentScan != nil,
            canAdd: additions.canAdd, picked: cleanUp.canUndoPick(cache: model, developer: developer), places: selection.count,
            help: help(items, waiting: waits), dockOpensTrash: dock(items).main == .trash, hide: hide)
        return RoomCleanUpPanel(
            state: state, selection: selection, ring: RoomCleanUpRing(selection, reading: reading, waiting: waits),
            amount: cleanUp.amount, capacityBytes: disk?.capacityBytes ?? 0, progress: scanProgress,
            hint: items.contains(where: \.tickable), isPicking: cleanUp.isPicking,
            isBusy: model.isWorking || model.isScanning,
            keepDependencies: additions.held ? Binding { developer.keepDependencies } set: { developer.keepDependencies = $0 } : nil,
            sharePlace: doors.share?.place, cloud: cloud,
            act: .init(setAmount: { cleanUp.setAmount($0, disk: disk) }, pick: { Task { await doors.pick() } },
                       undo: { cleanUp.undoPick(cache: model, developer: developer) }, help: follow,
                       openTrash: model.openTrash,
                       putBack: { if let one = RoomCleanUpPanelState.putBack(inTrash) { restore(one) } else { doors.history() } }))
            .roomCloudSearch(cloud, in: state.isShort ? doors.cloudDrive : nil)
    }

    private func help(_ items: [RoomCleanUpItem], waiting: Int64) -> [RoomCleanUpPanelState.Help] {
        RoomCleanUpPanelState.offers(bigFiles: doors.bigFiles == nil ? nil : RoomCleanUpPanelState.bigFiles(items, on: disk),
                                     share: doors.share?.bytes ?? 0, cloud: cloud.offer != nil, waiting: waiting)
    }

    private func follow(_ help: RoomCleanUpPanelState.Help) {
        switch help {
        case .bigFiles: doors.bigFiles?()
        case .share: doors.share?.open()
        case .trash: doors.history()
        // Its link opens its own list.
        case .cloud: break
        }
    }

    private var coversFind: Bool {
        behindSheet || folderReview != nil || copyScope != nil
    }

    private func headlineActions(hasItems: Bool, report: UUID?, finding: Bool) -> some View {
        HStack(spacing: RoomTokens.Space.row) {
            if finding {
                RoomCleanUpFindField(find: find, covered: coversFind)
            } else {
                if let report {
                    RoomFindButton(title: "Find in Clean Up", identifier: "RoomCleanUpFind", covered: coversFind) {
                        find.open(report)
                    }
                }
                if hasItems { viewSwitch }
            }
        }
    }

    private var viewSwitch: some View {
        Picker("View", selection: $mode) {
            Text("List").tag(RoomCleanUpStage.Mode.list)
            Text("Rooms").tag(RoomCleanUpStage.Mode.rooms)
            Text("Age").tag(RoomCleanUpStage.Mode.age)
        }
        .pickerStyle(.segmented).labelsHidden()
        .controlSize(.large)
        .frame(width: RoomTokens.CleanUp.switchWidth, height: RoomTokens.Control.height)
        .accessibilityIdentifier("RoomCleanUpView")
    }

    private var scanProgress: RoomDockProgress? {
        guard model.isScanning else { return nil }
        return RoomDockProgress(done: model.scannedLocationCount, total: model.scanLocationCount)
    }

    private func footerActions(_ shown: [RoomCleanUpItem], draws: Bool, starts: Bool) -> some View {
        HStack(spacing: RoomTokens.Space.group) {
            if draws {
                readout(shown)
            } else if starts && !model.isScanning {
                placesLink
            } else {
                if !shown.isEmpty { findBigFiles }
                accessLink
            }
            if !model.isScanning {
                Button(RoomCommandBar.Action.exactCopies.title) {
                    Task { await chooseCopiesFolder() }
                }
                .roomLink(accent)
                .disabled(hidden || model.isWorking)
                .accessibilityIdentifier("RoomFindCopies")
            }
            #if !ROOM_APP_STORE
            RoomUnusedAppsLink()
            #endif
        }
    }

    private func chooseCopiesFolder() async {
        let start = insights.suggestedHome.appendingPathComponent("Downloads", isDirectory: true)
        #if ROOM_APP_STORE
        let shortcuts: [RoomFolderShortcut] = []
        #else
        let shortcuts = await folderTrash?.worktreeShortcuts() ?? []
        #endif
        guard let folder = await RoomNativeFolderPicker.shared.choose(title: "Find exact copies",
            message: "Room compares local file contents in this folder. Nothing moves.",
            prompt: "Compare", initialURL: start, shortcuts: shortcuts) else { return }
        copyScope = RoomCopyScope(folder)
    }

    private func readout(_ items: [RoomCleanUpItem]) -> some View {
        HStack(spacing: RoomTokens.Space.group) {
            RoomCleanUpReadout(pointer: pointer, unit: RoomCleanUpStage.unit(for: RoomCleanUpList.bytes(items)),
                               selectionHint: RoomCleanUpList.destinations(items).selectionHint,
                               scanning: model.isScanning, showDate: mode == .age && !model.isScanning)
            findBigFiles
            accessLink
        }
    }

    @ViewBuilder private var findBigFiles: some View {
        if insights.homeTree == nil, !insights.isScanningDisk, !model.isScanning {
            Button("Find big files") { insights.scanHome() }
                .roomLink(accent)
                .disabled(insights.isChoosingDiskFolder)
                .help("Select your home folder and Room finds big files you haven’t changed for months.")
                .accessibilityIdentifier("RoomCleanUpMapHome")
        }
    }

    /// Offered once a scan has met a folder it could not read.
    @ViewBuilder private var accessLink: some View {
        #if !ROOM_APP_STORE
        if !model.scanIssues.isEmpty, !model.isScanning { RoomFullDiskAccessLink() }
        #endif
    }

    /// Before a first scan: the three ways to get space back that it will fill.
    private static let preview: [RoomPreviewRooms.Part] = [
        .init(title: RoomCleanUpItem.Part.caches.title, detail: "Files apps and tools make again", glyph: .caches,
              color: RoomTokens.Kind.developer.mark),
        .init(title: RoomCleanUpItem.Part.builds.title, detail: "From projects you left alone", glyph: .term,
              color: RoomTokens.Kind.documents.mark),
        .init(title: RoomCleanUpItem.Part.untouched.title, detail: "Your files, only if you pick them", glyph: .film,
              color: RoomTokens.Kind.media.mark),
    ]

    @ViewBuilder private var placesLink: some View {
        HStack(spacing: RoomTokens.Space.group) {
            if !model.checkLocations.isEmpty {
                Button("Where Room looks") { showsPlaces.toggle() }
                    .roomLink(accent)
                    .font(RoomTokens.Typography.body.weight(.medium))
                    .popover(isPresented: $showsPlaces, arrowEdge: .top) {
                        places(checked: false).padding(RoomTokens.Space.group).frame(minWidth: RoomTokens.CleanUp.places, alignment: .leading)
                    }
            }
        }
    }

    private func placesList(_ items: [RoomCleanUpItem], groups: [RoomFoundGroup], matches: RoomCleanUpSearch.Results? = nil,
                            oneByOne: AnyView? = nil) -> some View {
        RoomCachesPlaces(model: model, inspect: inspect,
                         neverSuggest: model.ignoreStore != nil ? { neverSuggest($0) } : nil,
                         groups: matches?.groups(in: groups) ?? groups, matches: matches,
                         others: items.filter { $0.part != .caches && !$0.isFound },
                         toggle: { toggle($0) }, tickFound: { cleanUp.toggle($0, cache: model, keeps: keeps) },
                         keptUntil: Dictionary(items.compactMap { item in item.keptUntil.map { (item.id, $0) } },
                                               uniquingKeysWith: { first, _ in first }),
                         staying: staying, showsAllFiles: $showsAllFiles, oneByOne: oneByOne, showOnMap: showOnMap)
            .opacity(model.isAfterRestore ? 0.6 : 1)
    }

    private func list(_ items: [RoomCleanUpItem], groups: [RoomFoundGroup], oneByOne: AnyView?) -> some View {
        VStack(alignment: .leading, spacing: RoomTokens.Space.group) {
            #if ROOM_APP_STORE
            npmBatch
            #endif
            if model.hasReport || model.isPartialScan {
                placesList(items, groups: groups, oneByOne: oneByOne)
            }
            if let line = agentWorktreeLine, let reviewWorktrees, !model.isScanning {
                worktreeHint(line, review: reviewWorktrees)
            }
            if model.hasReport || model.isPartialScan, allClear, items.isEmpty { places(checked: true) }
            if let store = model.ignoreStore, !store.rules.isEmpty {
                Button(store.rules.count == 1 ? "1 place you hid" : "\(store.rules.count) places you hid",
                       action: showHidden)
                    .roomLink(accent)
                    .font(RoomTokens.Typography.caption)
            }
            if let undo {
                HStack {
                    Text("Room won’t suggest \(hidden ? "that place" : undo.name) again.")
                    Button("Undo") { restoreSuggestion(undo) }.roomLink(accent)
                        .disabled(model.isScanning || model.isWorking)
                }
                .font(RoomTokens.Typography.caption)
                .transition(.opacity)
            }
        }
    }

    private func toggle(_ item: RoomCleanUpItem) {
        staying.insert(item.id)
        cleanUp.toggle(item, cache: model, developer: developer, folderTrash: folderTrash, keeps: keeps)
    }

    /// The map covers the home folder. Anything elsewhere is shown in Finder.
    private func showOnMap(_ url: URL, inside: Bool) {
        if !insights.showOnDiskMap(url, inside: inside) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    }

    private var currentScan: RoomSpacePlanScan? {
        .current(cache: model, developer: developer, folderTrash: folderTrash, disk: disk)
    }

    private func reviewChosen() {
        openingReview?.cancel()
        #if !ROOM_APP_STORE
        let touched = folderTrash == nil ? [] : cleanUp.tickedAndTouched(cache: model)
        if !touched.isEmpty {
            let home = insights.suggestedHome
            openingReview = Task {
                await cleanUp.renewOpened(touched, cache: model) { await $0.current(under: home) }
                if !Task.isCancelled { reviewIsRead = true }
            }
            return
        }
        #endif
        openReview()
    }

    /// Caches alone keep their own review, where single items can be unticked. Anything else joins one review.
    private func openReview() {
        if let folderTrash {
            let found = model.foundGroups(folderTrash).flatMap(\.rows)
            if let chosen = cleanUp.folderSelection(cache: model, developer: developer, found: found).review(using: folderTrash) {
                folderReview = MixedReview(folders: chosen, caches: model.cacheReviewSnapshot, scan: currentScan,
                                           projects: developer.projectScan?.scannedAt, goal: cleanUp.reviewGoal(on: disk))
                return
            }
        }
        review()
    }

    private func reviewSheet(_ review: MixedReview, folderTrash: RoomFolderTrashModel) -> some View {
        let rows = review.caches?.reclaimRows(in: model) ?? []
        let ids = Set(rows.flatMap(\.entryIDs))
        return RoomFolderReviewSheet(review: review.folders, model: folderTrash,
                                     caches: rows.isEmpty ? nil : RoomReviewedCaches(rows: rows) { chosen in
            await model.cleanSelected(reviewedIDs: chosen, showsAlert: false) {
                guard let snapshot = review.caches, !chosen.isEmpty, chosen.isSubset(of: ids) else { return false }
                return model.isCurrentCleanupReview(snapshot) && !RoomHideControl.shared.state.masksNow
            }
        }, scanIsCurrent: {
            currentScan == review.scan && developer.projectScan?.scannedAt == review.projects
        }, goal: review.goal, stillAllowed: { requests in
            let found = requests.filter { request in
                switch request.offer {
                case .installer, .folder: true
                case .untouched, nil: false
                }
            }
            if !found.isEmpty {
                let groups = await model.foundGroupsInput(folderTrash).readGroups()
                guard RoomFoundList.stillTickable(found, in: groups) else { return false }
            }
            return !Task.isCancelled && cleanUp.stillLists(requests, cache: model)
        }) { receipt, caches in
            if let progress = RoomSpacePlanProgress(goal: review.goal, folders: receipt, caches: caches) { planMoved(progress) }
            guard let receipt, receipt.movedCount > 0 else { return }
            model.found.clear()
            developer.removeMoved(receipt)
            cleanUp.removeMoved(receipt)
            moved(receipt, caches.flatMap { $0.trashedCount > 0 ? $0.id : nil })
        }
    }

    #if ROOM_APP_STORE
    @ViewBuilder private var npmBatch: some View {
        if let batch = model.npmBatch, batch.isBatch {
            HStack(spacing: RoomTokens.Space.inner) {
                Text(batch.hasMore ? "npm totals reflect this batch" : "Last npm batch")
                    .font(RoomTokens.Typography.body).foregroundStyle(RoomTokens.Ink.secondary)
                if batch.hasMore {
                    Button("Next npm batch", action: model.continueNPM)
                        .roomLink(accent)
                        .disabled(!model.canContinueNPM)
                        .accessibilityIdentifier("RoomCachesNextNPMBatch")
                }
            }
            .help("npm sizes and selections apply to the current batch.")
        }
    }
    #endif

    private func dock(_ items: [RoomCleanUpItem]) -> RoomCachesDock {
        var reviewBytes: Int64?
        if case .review = hero.primary { reviewBytes = RoomCleanUpList.goingBytes(items) }
        if items.contains(where: \.tickable) { reviewBytes = RoomCleanUpList.goingBytes(items) }
        return .make(.init(scanning: model.isScanning, needsFolder: needsFolderApproval,
                           unreadableFolders: hero.primary == .chooseFolderAndCheck && items.isEmpty, hasReport: model.hasReport,
                           partial: model.isPartialScan, afterRestore: model.isAfterRestore, reviewBytes: reviewBytes,
                           movedWithNothingLeft: model.movedReceipt != nil,
                           // Where nothing could be read, reading again comes first.
                           waitingBytes: model.hasReport && hero.primary != .check ? waitingBytes : 0))
    }

    private func dockMain(_ items: [RoomCleanUpItem]) -> RoomDockAction? {
        switch dock(items).main {
        case .stop:
            return RoomDockAction(title: "Stop", filled: false, stops: true, identifier: "RoomCachesCheck",
                                  progress: scanProgress,
                                  perform: model.cancelScan)
        case .check:
            let again = model.hasReport && !model.isPartialScan
            return RoomDockAction(title: again ? "Scan again" : String(localized: "caches.action.check",
                                  defaultValue: "Scan", table: "Caches", bundle: RoomCopy.bundle),
                                  symbol: again ? "arrow.clockwise" : "magnifyingglass", filled: !(again && hero.primary == .none),
                                  enabled: model.canScan, identifier: "RoomCachesCheck", perform: check)
        case .chooseFolder:
            return RoomDockAction(title: String(localized: "caches.action.choose", defaultValue: "Choose a folder…",
                                                table: "Caches", bundle: RoomCopy.bundle),
                                  symbol: "folder.badge.plus", enabled: model.canScan, identifier: "RoomCachesCheck",
                                  perform: chooseFolder)
        case .review(let bytes):
            let enabled = model.canEditSelection && folderTrash?.isMoving != true
            guard bytes > 0 else {
                return RoomDockAction(title: "Choose what goes", enabled: enabled, waiting: true,
                                      identifier: "RoomCachesReview", perform: reviewChosen)
            }
            return .review(bytes, hidden: hidden, enabled: enabled, identifier: "RoomCachesReview", perform: reviewChosen)
        case .trash:
            return .trash(model.openTrash)
        case .none:
            return nil
        }
    }

    private func dockSide(_ items: [RoomCleanUpItem]) -> RoomDockAction? {
        if model.descriptions.isDescribing, !model.isScanning {
            return RoomDockAction(title: "Stop describing", symbol: "stop.fill", identifier: "RoomCachesStopDescribing",
                                  perform: model.descriptions.stop)
        }
        guard dock(items).checkAgain else { return nil }
        return RoomDockAction(title: "Scan again", enabled: model.canScan, identifier: "RoomCachesCheckAgain", perform: check)
    }

    private func chooseFolder() {
        #if ROOM_APP_STORE
        model.chooseStoreFolder(scanAfterApproval: true)
        #else
        check()
        #endif
    }

    /// A finished check that found nothing: the page says where Room looked instead of standing empty.
    private var allClear: Bool {
        model.hasReport && !model.isScanning && !model.isPartialScan && model.scanIssues.isEmpty
            && model.foundBytes == 0
    }

    @ViewBuilder
    private func places(checked: Bool) -> some View {
        let groups = model.checkLocations
        if !groups.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
                if checked { RoomGroupLabel(text: "Where Room looked") }
                ForEach(Array(groups.prefix(Self.readyRows)), id: \.id) { group in
                    let title = hidden && group.isPersonal ? "Folder hidden" : group.title
                    HStack(spacing: RoomTokens.Space.row) {
                        RoomThingIcon(path: group.locations.first?.url.path, name: hidden ? nil : group.title, fallback: .box)
                        Text(title).font(RoomTokens.Screen2.listName).foregroundStyle(RoomTokens.Ink.graphite).lineLimit(1)
                        Group {
                            if group.locations.count > 1 {
                                Text(hidden ? "Locations hidden" : "\(group.locations.count) locations")
                            } else if let location = group.locations.first {
                                locationPath(location.url)
                            }
                        }
                        .font(RoomTokens.Screen2.listMeta).foregroundStyle(RoomTokens.Ink.secondary).lineLimit(1)
                        Spacer(minLength: RoomTokens.Space.group)
                        // The headline says what happened; a row only marks that it was looked at.
                        if checked {
                            Image(systemName: "checkmark")
                                .font(RoomTokens.Screen2.listMeta)
                                .foregroundStyle(RoomTokens.Ink.tertiary)
                                .accessibilityLabel("Nothing to move")
                        }
                    }
                    .frame(minHeight: RoomTokens.Screen2.listRow)
                    .padding(.horizontal, RoomTokens.Space.row)
                    .roomRowHover()
                    .padding(.horizontal, -RoomTokens.Space.row)
                    .accessibilityElement(children: .combine)
                }
                if groups.count > Self.readyRows {
                    Text(groups.count - Self.readyRows == 1 ? "and 1 more place" : "and \(groups.count - Self.readyRows) more places")
                        .font(RoomTokens.Typography.body).foregroundStyle(RoomTokens.Ink.secondary)
                        .padding(.top, RoomTokens.Space.row)
                }
            }
        }
    }

    private static let readyRows = 7

    /// Before a scan the supporting line already promises what the note would.
    private func footerNote(_ words: RoomCachesWords) -> String? {
        model.hasReport || model.isScanning || model.isPartialScan ? words.note : nil
    }

    @ViewBuilder
    private func locationRow(_ group: RoomCacheLocationGroup) -> some View {
        let title = hidden && group.isPersonal ? "Folder hidden" : group.title
        if group.locations.count > 1 {
            DisclosureGroup {
                VStack(alignment: .leading, spacing: RoomTokens.Space.row) {
                    ForEach(group.locations) { location in
                        locationLine(location.title) { locationPath(location.url) }
                    }
                }
                .padding(.leading, RoomTokens.Space.group)
                .padding(.vertical, RoomTokens.Space.row)
            } label: {
                locationLine(title) {
                    Text(hidden ? "Locations hidden" : "\(group.locations.count) locations")
                        .font(RoomTokens.Typography.caption)
                        .foregroundStyle(RoomTokens.Ink.secondary)
                }
            }
        } else if let location = group.locations.first {
            locationLine(title) { locationPath(location.url) }
        }
    }

    private func locationLine<Detail: View>(_ title: String, @ViewBuilder detail: () -> Detail) -> some View {
        HStack(spacing: RoomTokens.Space.inner) {
            Text(title).font(RoomTokens.Typography.body).lineLimit(1)
                .frame(idealWidth: 148, maxWidth: 148, alignment: .leading)
            detail()
            Spacer(minLength: 0)
        }
        .frame(minHeight: 34)
        .accessibilityElement(children: .combine)
    }

    private func locationPath(_ url: URL) -> some View {
        #if ROOM_APP_STORE
        let home = RoomStoreEnvironment.userHome
        #else
        let home: URL? = FileManager.default.homeDirectoryForCurrentUser
        #endif
        let path = home.map { RoomPillPath.abbreviate(url.path, home: $0.path) } ?? url.path
        return Text(hidden ? "Location hidden" : path)
            .font(RoomTokens.Typography.caption.monospaced())
            .foregroundStyle(RoomTokens.Ink.secondary)
            .lineLimit(1)
            .truncationMode(.middle)
            .textSelection(.enabled)
    }

    /// One quiet line and one secondary button; Developer does the reviewing.
    private func worktreeHint(_ line: String, review: @escaping () -> Void) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: RoomTokens.Space.inner) {
            Text(line)
                .font(RoomTokens.Typography.body)
                .foregroundStyle(RoomTokens.Ink.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button(RoomAgentWorktreeHint.actionTitle, action: review)
                .roomLink(accent)
                .font(RoomTokens.Typography.body.weight(.medium))
                .accessibilityIdentifier("RoomCachesReviewWorktrees")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .transition(.opacity)
    }

    private func neverSuggest(_ source: RoomSource) {
        Task {
            let ids = await model.neverSuggest(source)
            if !ids.isEmpty { undo = Undo(rules: ids, name: source.name) }
        }
    }

    private func restoreSuggestion(_ removed: Undo) {
        Task {
            await model.removeIgnoreRules(removed.rules)
            if undo == removed { undo = nil }
        }
    }
}
