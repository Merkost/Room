import AppKit
import RoomCore
import SwiftUI

/// What the dock offers on Disk Map: map something, stop, rescan, or move the ticked rooms.
nonisolated struct RoomDiskDock: Equatable, Sendable {
    enum Step: Equatable, Sendable {
        case stop, scanHome, chooseFolder, mapPending, chooseAgain, rescan, mapAgain, moveToTrash(bytes: Int64), none
    }
    enum Side: Equatable, Sendable { case chooseAnother, mapAnother, rescan }
    let main: Step
    var side: Side?

    struct Input: Equatable, Sendable {
        var scanning = false
        /// False while a saved view cannot be shown: its recovery buttons stay with its notice.
        var showsMap = true
        var hasMap = false
        /// The home folder can be scanned from here: the place most people want.
        var offersHome = false
        var pendingFolder = false
        var lostAccess = false
        var cancelled = false
        var tickedBytes: Int64?
    }

    static func make(_ input: Input) -> RoomDiskDock {
        if input.scanning { return RoomDiskDock(main: .stop) }
        if !input.showsMap { return RoomDiskDock(main: .none) }
        if !input.hasMap {
            if input.pendingFolder { return RoomDiskDock(main: .mapPending, side: .chooseAnother) }
            return RoomDiskDock(main: input.offersHome ? .scanHome : .chooseFolder)
        }
        if input.lostAccess { return RoomDiskDock(main: .chooseAgain) }
        if let bytes = input.tickedBytes { return RoomDiskDock(main: .moveToTrash(bytes: bytes), side: .rescan) }
        return RoomDiskDock(main: input.cancelled ? .mapAgain : .rescan, side: .mapAnother)
    }
}

struct RoomDiskMapView: View {
    @Bindable var insights: RoomInsightsModel
    var rooms: RoomRoomsModel? = nil
    var savedViews: RoomSavedViewsStore? = nil
    var savedViewDisplay: RoomSavedViewDisplay? = nil
    var openSavedView: (UUID) -> Void = { _ in }
    var canInspectCacheSource: (URL) -> Bool = { _ in false }
    var inspectCacheSource: (URL) -> Void = { _ in }
    var cleanupAction: (RoomMapCleanupTarget) -> RoomMapCleanupAction? = { _ in nil }
    var activateCleanup: (RoomMapCleanupTarget) -> Void = { _ in }
    /// Disk Map folder moves (Direct). nil: no ticks.
    var folderTrash: RoomFolderTrashModel? = nil
    var folderMoved: (FolderTrashReceipt) -> Void = { _ in }
    /// The person's own big things nothing has changed in for months, by path, with the date of the last change.
    var untouched: [String: Date] = [:]
    static let untouchedKey = "RoomDiskMapUntouched"
    @AppStorage(RoomDiskMapView.untouchedKey) private var showsUntouched = false
    @Environment(\.openSettings) private var openSettings
    @Environment(\.roomAccent) private var accent
    @Environment(\.roomHide) private var privacy
    @Environment(\.roomBehindSheet) private var behindSheet
    @Environment(\.roomMotion) private var motion
    @Environment(\.roomScreenInsets) private var screenInsets
    @Environment(\.roomAcceptsFolderDrop) private var acceptsFolderDrop
    private var hidden: Bool { privacy.masksNow }
    @State private var find: RoomMapFindState?
    @State private var priorDisplay: (mode: Display, expanded: Bool, filter: String?)?
    @State private var layout: Display = .map
    @State private var expandedMap = false
    @AppStorage("RoomDiskMapShowsDots") private var showsDots = false
    @State private var filter: String?
    @State private var showsInspector = false
    @State private var hidesWideInspector = false
    @State private var showsIssues = false
    @State private var showsOther = false
    @State private var otherDetails: RoomTreeNode.OtherGroup?
    @State private var mapGeneration = 0
    @State private var mapStep: RoomMapStep?
    @State private var pointer = RoomMapPointer()
    @State private var draftView: SavedViewDraft?
    @State private var folderReview: RoomFolderTrashModel.Review?
    @State private var protectionNote: String?
    @State private var zoomAnchor = UnitPoint.center
    @State private var zoomInward = true
    @State private var glance = RoomDiskGlance()

    private struct SavedViewDraft: Identifiable {
        let id = UUID()
        let root: RoomTreeLocation
        let path: String
        let mode: RoomSavedViewMode
        let kind: StorageKind?
        let name: String
    }

    private var showsMap: Bool { savedViewDisplay?.showsMap ?? true }
    private var showsFolderStart: Bool { showsMap && model.current == nil && !insights.isScanningDisk }

    private enum Display: String, CaseIterable { case map = "Map", largest = "Largest 20", compare = "Compare" }
    private var model: RoomDiskMapModel { insights.diskMap }

    var body: some View {
        GeometryReader { geometry in
            let contentWidth = geometry.size.width - screenInsets.leading - screenInsets.trailing
            let isWide = contentWidth >= RoomTokens.Map.inspectorBreakpoint
            let screenSpace = RoomScreenScaffold<EmptyView>.space
            let top = geometry.frame(in: .named(screenSpace)).minY
            VStack(alignment: .leading, spacing: RoomTokens.Space.inner) {
                // Before there is a map its start screen holds the folder choices, and while one is made there is nothing
                // to switch between.
                let hasMenu = showsMap && !showsFolderStart && !insights.isScanningDisk
                if showsMap, let words = headerWords {
                    header(words, hasMenu: hasMenu, isWide: isWide)
                } else if hasMenu {
                    viewActions(isWide: isWide)
                }
                content(isWide: isWide)
                mapFooter
                    .padding(.top, RoomTokens.Screen2.footerGap - RoomTokens.Space.inner)
            }
            .padding(screenInsets)
            // The inspector offers its content more height than the window has; hold the screen to the height it was given.
            .frame(height: geometry.size.height, alignment: .topLeading)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            // The inspector keeps clear of a title bar this window draws itself, which put the headline lower than on
            // every other screen.
            .visualEffect { screen, area in
                screen.offset(y: top - area.frame(in: .named(screenSpace)).minY)
            }
            .inspector(isPresented: $showsInspector) {
                inspector
                    .inspectorColumnWidth(RoomTokens.Map.inspectorWidth)
            }
            .onChange(of: insights.diskInspectorRequest) { _, _ in
                closeFind()
                toggleInspector(isWide: isWide)
            }
            .onChange(of: isWide ? !hidesWideInspector : showsInspector, initial: true) { _, visible in
                insights.setDiskInspectorVisible(visible)
            }
            .onChange(of: isWide) { _, wide in if wide { showsInspector = false } }
            .onChange(of: insights.diskComparisonRequest) { _, _ in
                if model.canCompare {
                    closeFind()
                    layout = .compare
                }
            }
        }
        .background(RoomTokens.Surface.canvas)
        .roomDock(dockMain, side: dockSide)
        .task { if savedViewDisplay == nil { await insights.restoreDiskMap() } }
        .task(id: savedViewDisplay?.requestID) {
            closeFind()
            guard let display = savedViewDisplay, display.showsMap else { return }
            roomWithoutMotion {
                layout = display.view.mode == .map ? .map : .largest
                filter = display.view.kind?.rawValue
            }
        }
        .task { await insights.observeTreeChanges() }
        // Ticks end with the screen, so none can outlive a move made somewhere else.
        .onDisappear {
            closeFind()
            model.ticks.clear()
        }
        .onChange(of: find != nil && currentFind == nil) { _, stale in
            if stale { closeFind() }
        }
        .onChange(of: hidden) { _, _ in protectionNote = nil }
        .onChange(of: insights.isScanningDisk) { _, scanning in
            if scanning { protectionNote = nil }
        }
        .onChange(of: model.levelPath) { _, path in
            protectionNote = nil
            if activeFind == nil { filter = nil }
            pointer.item = nil
            if mapStep?.destination != path { mapStep = nil }
            announceLevel()
        }
        .onChange(of: model.current?.rootID) { _, _ in
            filter = nil
            layout = .map
            mapStep = nil
        }
        .onChange(of: model.current) { _, _ in pointer.item = nil }
        .onChange(of: filter) { _, _ in pointer.item = nil }
        .onChange(of: layout) { _, _ in
            mapStep = nil
            pointer.item = nil
        }
        .onChange(of: model.canCompare) { _, available in
            if !available, layout == .compare { layout = .map }
        }
        .onChange(of: motion.isFull) { _, _ in roomWithoutMotion { mapStep = nil } }
        .sheet(item: $draftView) { draft in
            RoomSavedViewNameEditor(title: "Save View", action: "Save", name: draft.name) { name in
                guard insights.savedViewLocation() == draft.root else { return false }
                return savedViews?.add(name: name, root: draft.root, nodePath: draft.path, kind: draft.kind,
                                       mode: draft.mode) != nil
            }
        }
        .sheet(item: $folderReview) { review in
            if let folderTrash {
                RoomFolderReviewSheet(review: review, model: folderTrash) { receipt, _ in
                    model.ticks.clear()
                    if let receipt { folderMoved(receipt) }
                }
            }
        }
        .sheet(isPresented: $showsIssues) {
            RoomScanIssuesSheet(issues: insights.diskReport?.issues.map { .init(place: $0.url, reason: $0.message) } ?? [], offersAccess: true)
        }
        .sheet(isPresented: $showsOther) {
            VStack(alignment: .leading, spacing: RoomTokens.Space.group) {
                Text("Other").font(RoomTokens.Typography.title)
                if let other = otherDetails {
                    Text(hidden ? "Size hidden" : "\(other.itemCount.formatted()) small items · \(other.isPartial ? "≥ " : "")\(RoomFormat.gb(other.allocatedBytes))")
                }
                Text("These items were counted together. Open a scanned folder to see what it holds.")
                    .foregroundStyle(RoomTokens.Ink.secondary)
                Button("Done") { showsOther = false }.keyboardShortcut(.defaultAction)
            }
            .padding(RoomTokens.Space.breath1)
        }
    }

    @ViewBuilder private func content(isWide: Bool) -> some View {
        if let blueprint = shownBlueprint {
            blueprintDetail(blueprint)
        } else if let savedViewDisplay, !savedViewDisplay.showsMap {
            savedViewPlaceholder(savedViewDisplay)
        } else if let level = displayedLevel {
            if model.hasLostAccess { accessNotice }
            if savedViewDisplay?.result == .rootOnly {
                Label("The saved folder is no longer in this scan. Showing the top folder.", systemImage: "folder")
                    .font(RoomTokens.Typography.caption)
                    .foregroundStyle(RoomTokens.Ink.secondary)
            }
            if let activeFind {
                findResults(for: activeFind, level: level)
            } else {
                details(level, isWide: isWide)
                    .frame(maxHeight: .infinity, alignment: .top)
                    .roomPanelArrival(enabled: model.blueprint?.phase == .done)
            }
        } else {
            folderStart
        }
    }

    private func findResults(for find: RoomMapFindState, level: RoomTreeNode) -> some View {
        let showInFinder: ((RoomMapSearch.Item) -> Void)?
        if model.hasLostAccess { showInFinder = nil }
        else { showInFinder = { item in revealMatch(item) } }
        return RoomDiskFindResults(find: find, level: level, rooms: diskRooms(level, searching: true),
                                   covered: coversFind, open: { item in visit(item) }, reveal: showInFinder)
    }

    private var mapFooter: some View {
        Group {
            if shownBlueprint != nil {
                footer(insights.isScanningDisk ? "A scan only reads. Nothing moves."
                       : "Only what was scanned before the stop is sized here.")
            } else if showsMap, model.level != nil {
                HStack(spacing: RoomTokens.Space.group) {
                    // What limits a search comes first: a ticked amount waits for the map to return.
                    if let note = activeFind.flatMap(findNote) {
                        footer(note)
                    } else if layout == .map, protectionNote == nil, !model.ticks.isEmpty {
                        footer(tickedLine)
                        Button("Clear") { model.ticks.clear() }.roomLink(accent).font(RoomTokens.Typography.body)
                    } else if activeFind == nil {
                        if protectionNote == nil {
                            footer(footerNote).fixedSize(horizontal: true, vertical: false)
                            dropHint
                            Spacer(minLength: 0)
                        } else {
                            footer(footerNote)
                        }
                        describeLink.fixedSize(horizontal: true, vertical: false)
                    }
                }
            }
        }
    }

    /// The map being made, or the one that was stopped while it is still on screen.
    private var shownBlueprint: RoomBlueprint? {
        guard let blueprint = model.blueprint else { return nil }
        if insights.isScanningDisk { return blueprint }
        let stoppedHere = blueprint.phase == .stopped && insights.diskReport?.cancelled == true
            && layout == .map && model.levelPath.isEmpty
        return stoppedHere ? blueprint : nil
    }

    private var headerWords: RoomDiskMapWords? {
        guard let blueprint = shownBlueprint else { return displayedLevel.flatMap(diskWords) }
        let root = model.rootURL
        let isHome = root.map(insights.isHomeFolder) ?? false
        return .mapping(name: isHome ? nil : root?.lastPathComponent ?? "folder", stopped: !insights.isScanningDisk,
                        measured: blueprint.measuredCount, total: blueprint.topLevelTotal, files: blueprint.files,
                        bytes: blueprint.bytesSoFar, hidden: hidden)
    }

    private func diskWords(_ level: RoomTreeNode) -> RoomDiskMapWords? {
        guard let current = model.current else { return nil }
        return RoomDiskMapWords.make(levelName: level.name, atRoot: level.relativePath.isEmpty,
                                     rootIsHome: insights.diskMap.rootURL.map(RoomDiskMapWords.isHome) ?? false,
                                     bytes: level.allocatedBytes, partial: level.isPartial,
                                     folders: level.children.filter(\.isDirectory).count, scannedAt: current.scannedAt, now: Date())
    }

    /// Keep navigation on the same two lines as the folder changes.
    private func header(_ words: RoomDiskMapWords, hasMenu: Bool, isWide: Bool) -> some View {
        VStack(alignment: .leading, spacing: RoomTokens.Screen2.supportingGap) {
            HStack(alignment: .lastTextBaseline, spacing: RoomTokens.Space.group) {
                RoomHeadlineView(headline: words.headline, compact: true, lineLimit: 1)
                if hasMenu {
                    Spacer(minLength: 0)
                    viewActions(isWide: isWide)
                }
            }
            HStack(spacing: RoomTokens.Space.group) {
                if hasMenu, shownBlueprint == nil, displayedTrail.count > 1 {
                    RoomBreadcrumbs(trail: displayedTrail, hidden: hidden) { path in
                        if let activeFind { activeFind.search(in: path) }
                        else { step(to: path, animated: NSApp.currentEvent?.type == .leftMouseUp) }
                    }
                } else {
                    Text(words.supporting)
                }
                if let activeFind, !activeFind.scope.isEmpty {
                    Button("Whole map") { activeFind.search(in: "") }
                        .roomLink(accent)
                        .fixedSize()
                        .accessibilityIdentifier("RoomDiskMapFindWholeMap")
                } else if activeFind == nil, hasMenu, insights.canGoBackToHomeMap {
                    Button("Back to home folder") { Task { await insights.showHomeMap() } }
                        .roomLink(accent)
                        .fixedSize()
                        .accessibilityIdentifier("RoomDiskMapBackHome")
                }
            }
            .font(RoomTokens.Screen2.supporting)
            .foregroundStyle(RoomTokens.Ink.secondary)
            // Links are taller than text; the map stays where it is on the way in and out.
            .frame(height: RoomTokens.Screen2.supportingLine)
            .help(model.current.map { "Scanned \($0.scannedAt.formatted(.dateTime.weekday(.abbreviated).month().day().hour().minute()))" } ?? "")
        }
        .padding(.top, RoomTokens.Space.inner)
        .padding(.bottom, RoomTokens.Space.tight)
    }

    private var accessNotice: some View {
        HStack(spacing: RoomTokens.Space.inner) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Saved scan").font(RoomTokens.Typography.section)
                Text(hidden ? "Choose the folder again to scan it." :
                     "Room lost access to \(model.current?.displayPath ?? "this folder").")
                    .font(RoomTokens.Typography.caption)
                    .foregroundStyle(RoomTokens.Ink.secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 0)
        }
        .padding(RoomTokens.Space.inner)
        .background(RoomTokens.Surface.group, in: RoundedRectangle(cornerRadius: RoomTokens.Radius.row))
    }

    // MARK: Find

    private var excluded: Set<String> {
        RoomMapSearch.exclusions(under: model.rootURL, moved: trashedPaths)
    }

    private var coversFind: Bool {
        behindSheet || draftView != nil || folderReview != nil || showsIssues || showsOther
    }

    private var canFind: Bool {
        showsMap && !privacy.isOn && !insights.isScanningDisk && shownBlueprint == nil && model.level != nil
    }

    private var currentFind: RoomMapFindState? {
        guard let find, canFind, find.isCurrent(model, excluded: excluded) else { return nil }
        return find
    }

    private var activeFind: RoomMapFindState? {
        guard let currentFind, !currentFind.visiting else { return nil }
        return currentFind
    }

    private var displayedLevel: RoomTreeNode? {
        guard let activeFind else { return model.level }
        return model.current?.tree.descendant(at: activeFind.scope)
    }

    private var displayedTrail: [RoomTreeNode] {
        guard let activeFind else { return model.trail }
        return model.current?.tree.trail(to: activeFind.scope) ?? []
    }

    private func openFind() {
        guard canFind, !coversFind, !RoomHideControl.shared.state.isOn else { return }
        protectionNote = nil
        glance.thing = nil
        pointer.item = nil
        if let currentFind, currentFind.resume(in: model, excluded: excluded), let priorDisplay {
            layout = priorDisplay.mode == .compare && !model.canCompare ? .map : priorDisplay.mode
            expandedMap = priorDisplay.expanded
            filter = priorDisplay.filter
            self.priorDisplay = nil
        } else {
            closeFind()
            find = RoomMapFindState(model: model, home: insights.suggestedHome, excluded: excluded)
        }
    }

    private func closeFind() {
        find?.clear()
        find = nil
        priorDisplay = nil
    }

    private func visit(_ item: RoomMapSearch.Item) {
        guard !coversFind, !RoomHideControl.shared.state.isOn, let activeFind,
              activeFind.visit(item, in: model, excluded: excluded) else { return }
        priorDisplay = (layout, expandedMap, filter)
        layout = .map
        expandedMap = false
        filter = nil
        glance.thing = nil
    }

    private func revealMatch(_ item: RoomMapSearch.Item) {
        guard !coversFind, !RoomHideControl.shared.state.isOn, let activeFind,
              activeFind.accepts(item, in: model, excluded: excluded), let url = model.url(for: item.id) else { return }
        reveal(item.id, expecting: url)
    }

    /// Only what limits the search is said. Nothing is added when it covers everything.
    private func findNote(_ find: RoomMapFindState) -> String? {
        let grouped = find.shown?.grouped == true
        if find.shown?.partial == true || model.current?.isPartial == true {
            return grouped ? "Partial scan · Smaller items are grouped in Other" : "Only the scanned items are shown"
        }
        return grouped ? "Smaller items are grouped in Other" : nil
    }

    @ViewBuilder private func viewActions(isWide: Bool) -> some View {
        if let activeFind {
            RoomDiskFindField(find: activeFind, covered: coversFind, close: closeFind, open: visit)
        } else {
            mapActions(isWide: isWide)
        }
    }

    @ViewBuilder private var findButton: some View {
        if canFind {
            if currentFind?.visiting == true {
                Button(action: openFind) {
                    Label("Results", systemImage: "chevron.backward")
                }
                .roomLink(accent)
                .disabled(coversFind)
                .keyboardShortcut(coversFind ? nil : KeyboardShortcut("f", modifiers: .command))
                .accessibilityLabel("Return to search results")
                .accessibilityIdentifier("RoomDiskMapReturnToResults")
                .help("Return to search results (⌘F)")
            } else {
                RoomFindButton(title: "Find in Disk Map", identifier: "RoomDiskMapFind",
                               covered: coversFind, open: openFind)
            }
        }
    }

    /// The view switch, inspector, folders and saved views share one quiet "View" menu across from the headline
    /// (keyboard and menu bar commands are unchanged). Rescan sits in the dock.
    private func mapActions(isWide: Bool) -> some View {
        HStack(spacing: RoomTokens.Space.row) {
            findButton
            if layout == .map, model.level != nil, shownBlueprint == nil {
                Button {
                    glance.thing = nil
                    expandedMap.toggle()
                } label: {
                    HStack(spacing: RoomTokens.Space.tight) {
                        Image(systemName: expandedMap ? "sidebar.right" : "arrow.up.left.and.arrow.down.right")
                        Text(expandedMap ? "Show list" : "Expand map")
                    }
                }
                .roomDropdown(chevron: false)
                .accessibilityIdentifier("RoomDiskMapExpand")
            }
            Menu {
                if showsMap, model.current != nil, !insights.isScanningDisk {
                    Picker("Show", selection: $layout) {
                        Text(Display.map.rawValue).tag(Display.map)
                        Text(Display.largest.rawValue).tag(Display.largest)
                        if model.canCompare { Text(Display.compare.rawValue).tag(Display.compare) }
                    }
                    .pickerStyle(.inline)
                    if layout == .map {
                        Toggle("Show size dots", isOn: $showsDots)
                    }
                    let inspectorVisible = isWide ? !hidesWideInspector : showsInspector
                    Button(inspectorVisible ? "Hide Inspector" : "Show Inspector") { toggleInspector(isWide: isWide) }
                    Divider()
                }
                folders
                if let savedViews { viewsMenu(savedViews) }
            } label: {
                Text(layout == .map ? "View" : layout.rawValue)
            }
            .roomDropdown()
            .accessibilityLabel("Disk Map view options")
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private func toggleInspector(isWide: Bool) {
        if isWide { hidesWideInspector.toggle() }
        else { showsInspector.toggle() }
    }

    private var folders: some View {
        Menu("Folders") {
            Button(RoomCommandBar.Action.chooseFolder.title, action: insights.chooseDiskFolder)
                .disabled(!insights.canChooseDiskLocation)
            if showsMap, model.current != nil {
                Button("Full Scan", action: insights.fullRescanDisk)
                    .disabled(!insights.canRescanDisk)
                if insights.offersQuickRefresh {
                    Button(insights.quickRefreshReady ? "Quick Refresh" : "Prepare Quick Refresh", action: insights.quickRefreshDisk)
                        .help("Scan once, then verify each folder before reusing unchanged sizes. Applies to this map until you leave it.")
                        .accessibilityIdentifier("RoomDiskQuickRefresh")
                }
            }
            if !insights.accessFolders.isEmpty {
                Divider()
                Menu("Open Folder") { approvedFolderButtons }
                    .disabled(!insights.canChooseDiskLocation)
                Menu("Scan an Allowed Folder") {
                    ForEach(insights.accessFolders) { folder in
                        Button(hidden ? "Folder" : folder.name) { insights.scanDisk(url: folder.url) }
                    }
                }
                .disabled(!insights.canChooseDiskLocation)
            }
            Divider()
            #if !ROOM_APP_STORE
            Button("Scan Home Folder", action: insights.scanHome).disabled(!insights.canChooseDiskLocation)
            Button("Scan Applications", action: insights.mapApplications).disabled(!insights.canChooseDiskLocation)
            Button("Full Disk Access…", action: RoomFullDiskAccess.shared.openSettings)
            Divider()
            #endif
            Button("Folder access…") {
                insights.requestedSettingsTab = .folders
                openSettings()
            }
        }
        .accessibilityIdentifier("RoomDiskChangeFolderButton")
    }

    private var approvedFolderButtons: some View {
        ForEach(insights.accessFolders) { folder in
            Button(hidden ? "Folder" : folder.name) { insights.openDiskMap(rootURL: folder.url) }
        }
    }

    private func viewsMenu(_ store: RoomSavedViewsStore) -> some View {
        Menu("Views") {
            Button("Save View…") { prepareSavedView() }
                .disabled(!store.canAdd || !showsMap || layout == .compare || insights.savedViewLocation() == nil)
            if !store.visible.isEmpty {
                Divider()
                ForEach(store.visible) { view in
                    Button(hidden ? "Saved View" : view.name) { openSavedView(view.id) }
                        .disabled(!insights.canChooseDiskLocation)
                }
            }
        }
        .accessibilityIdentifier("RoomDiskSavedViewsMenu")
    }

    private func prepareSavedView() {
        guard layout != .compare, let root = insights.savedViewLocation(), let level = model.level else { return }
        let kind = filter.flatMap(StorageKind.init(rawValue:))
        let mode: RoomSavedViewMode = layout == .largest ? .largest : .map
        let suggested: String
        if hidden {
            suggested = "Disk Map View"
        } else if mode == .largest {
            suggested = "Largest 20 in \(level.name)"
        } else if let kind {
            suggested = "\(kind.title) in \(level.name)"
        } else {
            suggested = level.name
        }
        draftView = SavedViewDraft(root: root, path: model.levelPath, mode: mode, kind: kind,
                                   name: RoomSavedView.cleanName(String(suggested.prefix(80))) ?? "Disk Map View")
    }

    /// A saved view that is not on screen yet speaks like the other screens: its name, one line, one way on.
    private func savedViewPlaceholder(_ display: RoomSavedViewDisplay) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            RoomHeadlineView(headline: RoomHeadline(figure: nil, words: display.view.name, masksFigure: false,
                                                    masksWords: true))
                .padding(.top, RoomTokens.Screen2.headlineTop)
            Text(display.result == .needsAccess ? "Folder access is needed to open this view."
                 : display.result == .unavailable ? "Room couldn’t open this view." : "Opening saved view…")
                .font(RoomTokens.Screen2.supporting)
                .foregroundStyle(RoomTokens.Ink.secondary)
                .padding(.top, RoomTokens.Screen2.supportingGap)
            HStack(spacing: RoomTokens.Space.inner) {
                if display.result == .needsAccess {
                    Button("Folder access…") {
                        insights.requestedSettingsTab = .folders
                        openSettings()
                    }
                    .roomSecondary()
                } else if display.result == .unavailable {
                    Button("Try Again") { openSavedView(display.view.id) }
                        .roomSecondary()
                        .disabled(!insights.canChooseDiskLocation)
                }
                viewActions(isWide: false)
            }
            .padding(.top, RoomTokens.Space.group)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    @ViewBuilder private var folderStart: some View {
        if let pending = model.pendingFolder {
            startScreen(title: "This folder isn’t scanned yet",
                        message: hidden ? "Scan this folder to see what takes up space." :
                            "Scan “\(pending.lastPathComponent)” to see what takes up space.",
                        pending: pending)
        } else {
            startScreen(title: "Map a folder", message: acceptsFolderDrop
                        ? "Choose a location or drop a folder here." : "Choose a location to scan.")
        }
    }

    private func startScreen(title: String, message: String, pending: URL? = nil) -> some View {
        RoomScreenFrame(headline: .words(title), supporting: message, note: "A scan only reads. Nothing moves.",
                        noteAccessory: AnyView(startChoices.fixedSize(horizontal: true, vertical: false)), compactHeader: true) {
            RoomDiskStartMap(places: startPlaces(pending: pending))
                .disabled(!insights.canChooseDiskLocation)
        } action: {
            if pending != nil { dropHint }
        }
        // This screen already keeps clear of the bars.
        .environment(\.roomScreenInsets, EdgeInsets())
    }

    /// Folders the person already allowed that have no room of their own on the start map.
    private var startFolders: [RoomAccessFolder] {
        #if ROOM_APP_STORE
        insights.accessFolders
        #else
        insights.accessFolders.filter { !RoomDiskMapWords.isHome($0.url) && $0.url.path != "/Applications" }
        #endif
    }

    /// Places that are on the start map whatever has been allowed.
    private var fixedStartPlaces: Int {
        #if ROOM_APP_STORE
        1
        #else
        3
        #endif
    }

    private func startPlaces(pending: URL?) -> [RoomStartPlace] {
        var places: [RoomStartPlace] = []
        if let pending {
            places.append(RoomStartPlace(id: "pending", title: hidden ? "This folder" : pending.lastPathComponent,
                note: "The folder you picked", glyph: .target, tint: accent.text, kind: .documents) { insights.scanDisk(url: pending) })
        }
        #if !ROOM_APP_STORE
        places.append(RoomStartPlace(id: "home", title: "Home folder", note: "Everything of yours, hidden files too",
            glyph: .overview, tint: RoomTokens.Kind.developer.mark, kind: .developer, action: insights.scanHome))
        places.append(RoomStartPlace(id: "applications", title: "Applications", note: "What your apps take",
            glyph: .grid, tint: RoomTokens.Kind.apps.mark, kind: .apps, action: insights.mapApplications))
        #endif
        let fixed = fixedStartPlaces + (pending == nil ? 0 : 1)
        places += startFolders.prefix(RoomDiskStartLayout.shown(folders: startFolders.count, fixed: fixed)).map { folder in
            RoomStartPlace(id: folder.id, title: hidden ? "Folder" : folder.name, note: "A folder you allowed",
                glyph: .doc, tint: RoomTokens.Kind.documents.mark, kind: .documents) { insights.openDiskMap(rootURL: folder.url) }
        }
        places.append(RoomStartPlace(id: "choose", title: "Choose a folder…", note: "Any folder or disk you pick",
            glyph: .folder, tint: accent.text, action: insights.chooseDiskFolder))
        return Array(places.prefix(RoomDiskStartLayout.maxPlaces))
    }

    /// The other places to start, as quiet links.
    private var startChoices: some View {
        HStack(spacing: RoomTokens.Space.group) {
            if startFolders.count > RoomDiskStartLayout.shown(folders: startFolders.count, fixed: fixedStartPlaces) {
                Menu("All folders") { approvedFolderButtons }
                    .roomDropdown()
                    .fixedSize()
                    .disabled(!insights.canChooseDiskLocation)
            }
            #if !ROOM_APP_STORE
            RoomFullDiskAccessLink()
            #endif
            Button("Folder access…") {
                insights.requestedSettingsTab = .folders
                openSettings()
            }
            .roomLink(accent)
            if let savedViews, !savedViews.visible.isEmpty {
                viewsMenu(savedViews).roomDropdown().fixedSize()
            }
        }
        .font(RoomTokens.Typography.body)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("RoomDiskStartChoices")
    }

    private func details(_ level: RoomTreeNode, isWide: Bool) -> some View {
        let visible = layout == .compare ? level : filtered(level)
        let hasOther = (visible.other?.allocatedBytes ?? 0) > 0
        let hasItems = hasOther || (layout == .map
            ? visible.children.contains(where: { $0.allocatedBytes > 0 })
            : !visible.children.isEmpty)
        return VStack(alignment: .leading, spacing: RoomTokens.Space.inner) {
            if layout == .largest, hasItems { RoomMapKindControl(node: level, hidden: hidden, filter: $filter) }
            HStack(alignment: .top, spacing: RoomTokens.Space.inner) {
                VStack(alignment: .leading, spacing: RoomTokens.Space.row) {
                    if layout != .compare, !hasItems {
                        emptyMap(level)
                        readout(visible, hint: false)
                    } else if layout == .map {
                        mapAndList(level)
                            // The map takes the room the window has (no dead band under it at any height).
                            .frame(minHeight: RoomTokens.Screen2.mapMinHeight, maxHeight: .infinity)
                            .layoutPriority(1)
                    } else if layout == .compare, let date = model.current?.scannedAt, model.canCompare {
                        RoomCompareOverlay(references: model.comparisons, current: level, currentDate: date,
                                           hidden: hidden, open: { path in
                            filter = nil
                            layout = .map
                            model.show(path)
                        }, close: { layout = .map })
                        .frame(minHeight: RoomTokens.Screen2.mapMinHeight, maxHeight: .infinity)
                    } else {
                        RoomLargestTable(level: visible, hidden: hidden, selection: model.selectedPath) {
                            activate($0, false, false)
                        }
                        readout(visible, hint: false)
                    }
                }
                .frame(maxHeight: .infinity, alignment: .top)
                .roomPanelChange(layout)
                if isWide && !hidesWideInspector && layout != .map { wideInspector }
            }
        }
    }

    // MARK: Room map (nav-v3)

    private var ticksAvailable: Bool { RoomFolderTrashModel.movesPicked && folderTrash != nil }

    /// Folders that are in Trash now and were moved after this map was made. Restore or a rescan brings them back.
    private var trashedPaths: Set<String> {
        guard let folderTrash, let mapped = model.current?.scannedAt else { return [] }
        return Set(folderTrash.receipts.filter { $0.date > mapped }.flatMap(\.items)
            .filter { $0.status == .trashed }.map(\.originalPath))
    }

    private func mapAndList(_ level: RoomTreeNode) -> some View {
        let rooms = diskRooms(level)
        let picked = pickedRoom(level)
        let old = picked == nil && !expandedMap ? things(untouchedNodes(level), from: level.relativePath, isUntouched: true) : []
        return GeometryReader { area in
            let gap = RoomTokens.Space.breath2
            let listWidth = max(RoomTokens.ListPane.mapListMin, area.size.width * (1 - RoomTokens.ListPane.mapShare) - gap)
            HStack(alignment: .top, spacing: gap) {
                RoomDiskRoomsView(level: level.relativePath,
                                  transition: RoomDiskZoom.transition(inward: zoomInward, anchor: zoomAnchor, motion: motion),
                                  rooms: rooms, picked: model.selectedPath,
                                  spotlight: picked.flatMap { choice in
                                      rooms.contains(where: { $0.id == choice.id }) ? nil : rooms.first(where: { $0.isOther })?.id
                                  }, selection: model.ticks,
                                  going: model.ticks.inside(rooms.map(\.id), of: tickedRooms),
                                  about: showsUntouched ? RoomDiskRoomsLayout.shares(old.map(\.room), in: rooms.map(\.id)) : [:],
                                  glance: glance,
                                  revealList: expandedMap ? { expandedMap = false } : nil,
                                  ticksAvailable: ticksAvailable, pick: { model.select($0); protectionNote = nil },
                                  toggle: toggleTick, stepInside: { stepInside($0, from: $1) })
                if !expandedMap {
                    list(level, picked: picked, old: old).frame(width: listWidth)
                }
            }
        }
    }

    private func pickedRoom(_ level: RoomTreeNode) -> RoomDiskRoom? {
        model.selectedPath.flatMap { path in
            // One too small for a room of its own can still be what was asked for.
            diskRooms(level).first { $0.id == path } ?? visibleChildren(level).first { $0.relativePath == path }.map(diskRoom)
        }
    }

    /// The biggest things in the room being looked at, or in everything on the map.
    private func list(_ level: RoomTreeNode, picked: RoomDiskRoom?, old: [RoomDiskThing]) -> some View {
        let showsOld = showsUntouched && !old.isEmpty
        let things = showsOld ? old : things(level, in: picked)
        return RoomDiskList(title: picked?.room.name ?? "Biggest", masksTitle: picked != nil,
                            tabs: old.isEmpty ? [] : [
                                RoomListTab(title: "Biggest", isOn: !showsOld) { showsUntouched = false },
                                RoomListTab(title: "Untouched", isOn: showsOld) { showsUntouched = true }
                            ], things: things, ticks: ticksAvailable,
                            selection: model.ticks,
                            toggle: { tick($0.room) }, open: { stepInside($0.id, from: .center) },
                            reveal: { reveal($0.id, expecting: $0.url) },
                            pin: rooms.map { rooms in { thing in if let url = thing.url { rooms.pin(url: url) } } }, glance: glance) {
            if let picked {
                HStack(spacing: RoomTokens.Space.inner) {
                    if picked.canStepInside { Button("Open") { stepInside(picked.id, from: .center) }.roomLink(accent) }
                    Button("Show all") { model.select(nil) }.roomLink(accent)
                }
            } else if showsOld {
                HStack(spacing: RoomTokens.Space.tight) {
                    RoomMaskable(RoomFormat.gb(old.reduce(0) { $0 + $1.room.bytes })).foregroundStyle(accent.text)
                    Text("in all")
                }
            } else if things.contains(where: \.tickable) {
                ViewThatFits(in: .horizontal) {
                    Text("Tick what can go").fixedSize()
                    Color.clear.frame(width: 0, height: 0).accessibilityHidden(true)
                }
            }
        }
        .id(level.relativePath + "|" + (picked?.id ?? "") + (showsOld ? "|old" : ""))
    }

    private func untouchedNodes(_ level: RoomTreeNode) -> [RoomTreeNode] {
        guard !untouched.isEmpty, let tree = model.current?.tree, let root = model.rootURL?.standardizedFileURL.path else { return [] }
        return RoomDiskBiggest.untouched(untouched.keys, root: root, level: level, tree: tree)
    }

    private func things(_ level: RoomTreeNode, in picked: RoomDiskRoom?) -> [RoomDiskThing] {
        let visible = visibleChildren(level)
        let found: [RoomTreeNode] = if let picked, picked.isOther {
            RoomDiskBiggest.find(in: Array(visible.dropFirst(diskRooms(level).count - 1)), openFirst: false)
        } else if let picked, let node = visible.first(where: { $0.relativePath == picked.id }) {
            RoomDiskBiggest.find(in: node.children.isEmpty ? [node] : node.children, openFirst: false)
        } else {
            RoomDiskBiggest.find(in: visible, openFirst: model.levelPath.isEmpty)
        }
        let base = picked.map { $0.isOther ? level.relativePath : $0.id } ?? level.relativePath
        return things(found, from: base)
    }

    /// A list of untouched things only has to say for how long.
    private func things(_ nodes: [RoomTreeNode], from base: String, isUntouched: Bool = false) -> [RoomDiskThing] {
        let trashed = trashedPaths
        return nodes.compactMap { node in
            let url = model.url(for: node.relativePath), path = url?.standardizedFileURL.path
            if let path, trashed.contains(where: { path == $0 || path.hasPrefix($0 + "/") }) { return nil }
            let protection = folderTrash.map { $0.protection(for: url) } ?? .unverified
            // What needs a warning, and code, is ticked on the map after a look inside rather than offered here.
            let risky = folderTrash.flatMap { trash in url.map { !FolderTrashEngine.pathCautions(for: $0, home: trash.home).isEmpty } } ?? true
            let kind = StorageKind.dominant(node.kindBytes)
            let age = path.flatMap { untouched[$0] }.map {
                RoomCacheRow.age(newest: $0, now: Date()) + (isUntouched ? "" : " ago")
            }
            return RoomDiskThing(room: .init(path: node.relativePath, name: node.name, bytes: node.allocatedBytes, protection: protection),
                                 url: url,
                                 note: age ?? RoomDiskBiggest.place(of: node.relativePath, in: base), noteIsName: age == nil,
                                 isFolder: node.isDirectory, canStepInside: node.isDirectory && node.canStepInside,
                                 tickable: ticksAvailable && protection == nil && !risky && kind != .developer)
        }
    }

    private func visibleChildren(_ level: RoomTreeNode, moved: Set<String>? = nil) -> [RoomTreeNode] {
        let moved = moved ?? excluded
        guard !moved.contains(where: { $0.isEmpty || $0 == level.relativePath || level.relativePath.hasPrefix($0 + "/") })
        else { return [] }
        return level.children.filter { $0.allocatedBytes > 0 && !moved.contains($0.relativePath) }
            .sorted { $0.allocatedBytes == $1.allocatedBytes ? $0.relativePath < $1.relativePath : $0.allocatedBytes > $1.allocatedBytes }
    }

    private func diskRoom(_ child: RoomTreeNode) -> RoomDiskRoom { diskRoom(child, searching: false, moved: excluded) }

    private func diskRoom(_ child: RoomTreeNode, searching: Bool, moved: Set<String>) -> RoomDiskRoom {
        let protection: FolderProtection?
        if searching { protection = nil }
        else if let folderTrash { protection = folderTrash.protection(for: model.url(for: child.relativePath)) }
        else { protection = .unverified }
        let kind = StorageKind.dominant(child.kindBytes)
        let preview: [RoomDiskPreview.Part]
        if searching || showsDots || hidden {
            preview = []
        } else {
            preview = RoomDiskPreview.parts(of: child) { moved.contains($0) }
        }
        return RoomDiskRoom(room: .init(path: child.relativePath, name: child.name, bytes: child.allocatedBytes,
                                        protection: protection),
                            kind: kind,
                            // A photo library or an app is one item in Find, so a result room never opens it.
                            canStepInside: child.isDirectory && child.canStepInside && !(searching && RoomDiskBiggest.isWhole(child)),
                            isOther: false, preview: preview)
    }

    private func diskRooms(_ level: RoomTreeNode, searching: Bool = false) -> [RoomDiskRoom] {
        let moved = excluded
        let visible = visibleChildren(level, moved: moved)
        let limit = RoomDiskRoomsLayout.kept(visible.map(\.allocatedBytes), foldedBytes: level.other?.allocatedBytes ?? 0)
        var rooms = visible.prefix(max(1, limit)).map { diskRoom($0, searching: searching, moved: moved) }
        let folded = visible.dropFirst(max(1, limit)).reduce(Int64(0)) { $0 + $1.allocatedBytes } + (level.other?.allocatedBytes ?? 0)
        if folded > 0 {
            rooms.append(RoomDiskRoom(room: .init(path: level.relativePath + RoomDiskRoomsLayout.other, name: "Other", bytes: folded,
                                                  protection: .unverified),
                                      kind: nil, canStepInside: false, isOther: true))
        }
        return rooms
    }

    private func toggleTick(_ room: RoomDiskRoom) { tick(room.room) }

    /// Stepping into a folder redraws the map. Say where it landed, without a name while Hide is on.
    private func announceLevel() {
        guard let level = model.level else { return }
        let count = visibleChildren(level, moved: excluded).count
        let spoken = hidden ? "Folder opened" : "\(level.name), \(count) \(count == 1 ? "item" : "items")"
        AccessibilityNotification.Announcement(spoken).post()
    }

    private func tick(_ room: RoomMapSelection.Room) {
        if let protection = model.ticks.toggle(room) {
            protectionNote = protection.sentence(name: hidden ? "this folder" : room.name)
        } else {
            protectionNote = nil
        }
    }

    private func stepInside(_ path: String, from anchor: UnitPoint) {
        zoomAnchor = anchor
        zoomInward = true
        let pointer = RoomSelectionOrigin.controlActivation == .pointer
        if pointer, let animation = motion.animation(RoomTokens.Motion.zoom, fallback: RoomTokens.Motion.fade) {
            withAnimation(animation) { _ = model.go(to: path) }
        } else {
            _ = model.go(to: path)
        }
    }

    private var tickedLine: String {
        let home = insights.diskMap.rootURL.map(RoomDiskMapWords.isHome) == true
        let tree = model.current?.tree
        let line = model.ticks.line(in: tickedRooms, levelBytes: tree?.allocatedBytes ?? 0,
                                  place: home ? "your home" : hidden ? "this folder" : tree?.name ?? "this folder")
        return RoomHideMask.display(line, kind: .figure, hide: privacy)
    }

    private var footerNote: String {
        if let note = insights.quickRefreshNote, protectionNote == nil { return note }
        guard layout == .map, ticksAvailable else { return "Room reads sizes only. Nothing moves from here" }
        return protectionNote ?? "Nothing moves without a review"
    }

    private func footer(_ note: String) -> some View {
        Text(note)
            .font(RoomTokens.Typography.body)
            .foregroundStyle(RoomTokens.Ink.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, minHeight: RoomTokens.Overview.actionHeight, alignment: .leading)
    }

    @ViewBuilder private var dropHint: some View {
        if acceptsFolderDrop {
            ViewThatFits(in: .horizontal) {
                Text("Drop a folder here to scan it")
                    .font(RoomTokens.Typography.body)
                    .foregroundStyle(RoomTokens.Ink.secondary)
                    .fixedSize()
                    .accessibilityIdentifier("RoomDiskDropHint")
                Color.clear.frame(width: 0, height: 0).accessibilityHidden(true)
            }
        }
    }

    private var describeLink: some View {
        RoomMapDescribeLink(atRoot: model.levelPath.isEmpty, analysis: insights.analysisReport,
            status: insights.analysisStatus, isAnalyzing: insights.isAnalyzingStorage,
            canAnalyze: insights.canAnalyzeStorage, model: insights.mapDescriptions,
            localItems: insights.localLabelCount, masked: hidden, describe: insights.analyzeStorage,
            stop: insights.cancelStorageAnalysis)
    }

    /// What is ticked, wherever on the map it is.
    private var tickedRooms: [RoomMapSelection.Room] {
        guard ticksAvailable, layout == .map, !model.ticks.isEmpty, let tree = model.current?.tree else { return [] }
        return model.ticks.ticked.compactMap { path in
            tree.descendant(at: path).map { .init(path: path, name: $0.name, bytes: $0.allocatedBytes, protection: nil) }
        }
    }

    private static var offersHome: Bool {
        #if ROOM_APP_STORE
        false
        #else
        true
        #endif
    }

    private var dock: RoomDiskDock {
        let rooms = tickedRooms
        return .make(.init(scanning: insights.isScanningDisk, showsMap: showsMap, hasMap: model.level != nil,
                           offersHome: Self.offersHome, pendingFolder: model.pendingFolder != nil, lostAccess: model.hasLostAccess,
                           cancelled: model.current?.cancelled == true,
                           tickedBytes: rooms.isEmpty ? nil : model.ticks.bytes(in: rooms)))
    }

    private var dockMain: RoomDockAction? {
        let canChoose = insights.canChooseDiskLocation
        switch dock.main {
        case .stop:
            return RoomDockAction(title: "Stop", filled: false, stops: true, identifier: "RoomDiskStopButton",
                                  progress: model.blueprint.flatMap { map in
                                      map.topLevelTotal.map { .init(done: map.measuredCount, total: $0) }
                                  }, perform: insights.cancelDiskScan)
        case .scanHome:
            return RoomDockAction(title: "Scan home folder", symbol: "magnifyingglass", enabled: canChoose,
                                  hint: "A scan only reads", identifier: "RoomDiskScanHome", perform: insights.scanHome)
        case .chooseFolder:
            return RoomDockAction(title: "Choose a folder…", symbol: "folder.badge.plus", enabled: canChoose,
                                  identifier: "RoomDiskChooseFolder", perform: insights.chooseDiskFolder)
        case .mapPending:
            let pending = model.pendingFolder
            return RoomDockAction(title: "Scan folder", symbol: "magnifyingglass", enabled: canChoose,
                                  identifier: "RoomDiskMapPendingFolder", stamp: pending?.path ?? "") {
                if let pending { insights.scanDisk(url: pending) }
            }
        case .chooseAgain:
            return RoomDockAction(title: "Choose folder again…", symbol: "folder.badge.plus", enabled: canChoose,
                                  identifier: "RoomDiskChooseFolderAgain", perform: insights.chooseDiskFolder)
        case .rescan, .mapAgain:
            return RoomDockAction(title: "Scan again", symbol: "arrow.clockwise", filled: false,
                                  enabled: insights.canRescanDisk, identifier: "RoomDiskScanButton", perform: insights.rescanDisk)
        case .moveToTrash(let bytes):
            return RoomDockAction(title: "Review", figure: hidden ? nil : RoomFormat.gb(bytes),
                                  enabled: folderTrash?.canMove == true,
                                  hint: "Opens a review. These are your own files, not caches",
                                  identifier: "RoomDiskMoveToTrash", stamp: model.ticks.ticked.joined(separator: "|")) {
                openFolderReview(tickedRooms)
            }
        case .none:
            return nil
        }
    }

    private var dockSide: RoomDockAction? {
        switch dock.side {
        case .chooseAnother:
            return RoomDockAction(title: "Choose another folder…", symbol: "folder.badge.plus",
                                  enabled: insights.canChooseDiskLocation, identifier: "RoomDiskChooseFolder",
                                  perform: insights.chooseDiskFolder)
        case .mapAnother:
            return RoomDockAction(title: "Scan another folder…", symbol: "folder.badge.plus",
                                  enabled: insights.canChooseDiskLocation, identifier: "RoomDiskMapAnotherFolder",
                                  perform: insights.chooseDiskFolder)
        case .rescan:
            return RoomDockAction(title: "Scan again", symbol: "arrow.clockwise", enabled: insights.canRescanDisk,
                                  identifier: "RoomDiskScanButton", perform: insights.rescanDisk)
        case nil:
            return nil
        }
    }

    private func openFolderReview(_ rooms: [RoomMapSelection.Room]) {
        guard let folderTrash else { return }
        // Two things can share a name ("build"), so those say where they are.
        let names = Dictionary(rooms.map { ($0.name, 1) }, uniquingKeysWith: +)
        let chosen = rooms.compactMap { room in
            model.url(for: room.path).map { url in
                (url: url, name: names[room.name, default: 0] > 1 ? "\(room.name) in \(url.deletingLastPathComponent().lastPathComponent)" : room.name,
                 bytes: room.bytes, scanned: model.current?.tree.descendant(at: room.path)?.scannedID)
            }
        }
        #if ROOM_APP_STORE
        let review = RoomFolderTrashModel.readingShared { folderTrash.review(chosen) }
        #else
        let review = folderTrash.review(chosen)
        #endif
        if let review {
            folderReview = review
            // Unverifiable rooms leave the selection; the review says how many.
            let kept = Set(review.requests.map(\.url))
            model.ticks.keep { path in model.url(for: path).map(kept.contains) ?? false }
        } else if chosen.allSatisfy({ $0.scanned == nil }) {
            protectionNote = "Scan again before moving from this map"
        } else {
            protectionNote = chosen.count == 1 ? "Room could not check this, so it stays"
                                               : "Room could not check these, so they stay"
        }
    }

    private func emptyMap(_ level: RoomTreeNode) -> some View {
        let isFiltered = filter != nil
        let hasMeasuredItems = level.fileCount > 0 || !level.children.isEmpty || level.other != nil
        let title = isFiltered ? "No matching items" : level.isPartial ? "This scan is incomplete" :
            hasMeasuredItems ? "No items to show" : "This folder is empty"
        let message = isFiltered ? "Clear the filter to see the rest." :
            level.isPartial ? "Room couldn’t read everything in this folder." :
            hasMeasuredItems ? "Only items that use disk space show here." : "Scan again after adding files to this folder."
        return RoomEmptyFeedback(title: title, message: message,
                                 symbol: isFiltered ? "line.3.horizontal.decrease" : "folder",
                                 prominent: true) {
            if isFiltered {
                Button("Clear Filter") { filter = nil }
                    .roomSecondary()
                    .accessibilityIdentifier("RoomDiskClearFilter")
            } else if layout == .map, !level.children.isEmpty {
                Button("Show Largest 20") { layout = .largest }
                    .roomSecondary()
            }
        }
    }

    /// Like the finished map: the rooms take the window, and the counts sit under the headline.
    private func blueprintDetail(_ blueprint: RoomBlueprint) -> some View {
        VStack(alignment: .leading, spacing: RoomTokens.Space.row) {
            RoomScanningRooms(map: blueprint)
                .equatable()
                // The finished map's floor, so the footer line stays above the bar in the smallest window.
                .frame(minHeight: RoomTokens.Screen2.mapMinHeight, maxHeight: .infinity)
                .layoutPriority(1)
            if let earlier = blueprint.earlierDate, blueprint.rooms.contains(where: \.isEarlier) {
                Text("Dim rooms show their size from \(earlier.formatted(.dateTime.month().day())).")
                    .font(RoomTokens.Typography.caption)
                    .foregroundStyle(RoomTokens.Ink.secondary)
            }
        }
    }

    private var wideInspector: some View {
        inspector
            .frame(width: RoomTokens.Map.inspectorWidth)
            .roomPanelArrival()
    }

    private func readout(_ level: RoomTreeNode, hint: Bool) -> some View {
        let target = cleanupTarget(in: level)
        let action = target.flatMap(cleanupAction)
        let showsCleanupTarget = action == .review || action == .empty
        return HStack(spacing: RoomTokens.Space.row) {
            RoomMapContextReadout(level: level, pointer: pointer, selectedPath: model.selectedPath,
                                  hidden: hidden, showsHint: hint, showsCleanupTarget: showsCleanupTarget)
            if let target, let action {
                RoomMapCleanupControl(action: action) { activateCleanup(target) }
            }
            if let date = model.changedAt, date > model.current?.scannedAt ?? .distantPast {
                Text("Changed since this scan")
                    .font(RoomTokens.Typography.caption)
                    .foregroundStyle(RoomTokens.Ink.secondary)
                    .lineLimit(1)
            } else if let date = model.current?.scannedAt {
                Text("Scanned \(date.formatted(.dateTime.month().day()))")
                    .font(RoomTokens.Typography.caption)
                    .foregroundStyle(RoomTokens.Ink.secondary)
                    .lineLimit(1)
            }
            if let issueCount = model.current?.issueCount, issueCount > 0, insights.diskReport != nil {
                Button(hidden ? "Read issues" : "\(issueCount) folders or items couldn’t be read") { showsIssues = true }
                    .buttonStyle(.borderless)
            }
        }
    }

    private func cleanupTarget(in level: RoomTreeNode) -> RoomMapCleanupTarget? {
        guard !hidden, !insights.isScanningDisk, let target = model.cleanupTarget,
              RoomMapReadoutContent.node(at: target.path, inside: level) != nil else { return nil }
        return target
    }

    @ViewBuilder private var inspector: some View {
        if insights.isScanningDisk, let blueprint = model.blueprint, blueprint.phase == .scanning {
            RoomBlueprintInspector(blueprint: blueprint, hidden: hidden)
        } else {
            mapInspector
        }
    }

    private var mapInspector: some View {
        let shown = model.selectedPath.flatMap { model.current?.tree.descendant(at: $0) } ?? model.level
        let url = shown.flatMap { model.url(for: $0.relativePath) }
        let cacheSource = url.flatMap { candidate in
            insights.analysisReport?.findings.contains {
                $0.item.url.path == candidate.path && $0.disposition == .cache
            } == true && canInspectCacheSource(candidate) ? candidate : nil
        }
        return RoomMapInspector(node: shown, url: url,
            parent: model.level, pin: rooms.map { $0.pin(url:) }, showSizes: !hidden,
            isScanning: insights.isScanningDisk, analysis: insights.analysisReport, descriptions: insights.mapDescriptions,
            stepIn: {
                if let shown { step(to: shown.relativePath, animated: NSApp.currentEvent?.type == .leftMouseUp) }
            },
            map: { if let url = shown.flatMap({ model.url(for: $0.relativePath) }) { insights.scanDisk(url: url) } },
            rescan: { if let shown { insights.rescanMappedFolder(shown.relativePath) } },
            inspectCacheSource: cacheSource.map { candidate in { inspectCacheSource(candidate) } })
    }

    private func activate(_ path: String, _ open: Bool, _ pointer: Bool) {
        if path.hasSuffix(RoomDiskRoomsLayout.other) {
            if open {
                let parent = path.dropLast(RoomDiskRoomsLayout.other.count)
                otherDetails = model.current?.tree.descendant(at: String(parent)).flatMap { filtered($0).other }
                showsOther = true
            }
            return
        }
        if open, step(to: path, animated: pointer) { return }
        model.select(path)
    }

    @discardableResult
    private func step(to path: String, animated: Bool) -> Bool {
        guard animated, layout == .map, let prior = model.level, prior.relativePath != path else {
            return model.go(to: path)
        }
        zoomInward = path.hasPrefix(prior.relativePath) && path.count > prior.relativePath.count
        if !zoomInward { zoomAnchor = .center }
        let previous = filtered(prior)
        let selection = model.selectedPath
        let generation = mapGeneration + 1
        var opened = false
        withAnimation(motion.animation(RoomTokens.Motion.zoom)) {
            opened = model.go(to: path)
            guard opened else { return }
            filter = nil
            mapGeneration = generation
            mapStep = RoomMapStep(generation: generation, previous: previous, selection: selection,
                                  destination: path, into: prior.relativePath.isEmpty || path.hasPrefix(prior.relativePath + "/"))
        } completion: {
            guard mapStep?.generation == generation else { return }
            roomWithoutMotion { mapStep = nil }
        }
        return opened
    }

    private func reveal(_ path: String) { reveal(path, expecting: nil) }

    private func reveal(_ path: String, expecting expected: URL?) {
        guard !hidden, let url = model.url(for: path), expected == nil || expected == url,
              insights.approvedMapScope(for: url) != nil else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    private func filtered(_ node: RoomTreeNode) -> RoomTreeNode {
        guard let filter else { return node }
        func onlyKind(_ node: RoomTreeNode) -> RoomTreeNode? {
            guard let bytes = node.kindBytes[filter], bytes > 0 else { return nil }
            var filtered = node
            filtered.allocatedBytes = bytes
            filtered.children = node.children.compactMap(onlyKind)
            filtered.kindBytes = [filter: bytes]
            let measured = filtered.children.reduce(Int64(0)) { $0 + $1.allocatedBytes }
            if !node.children.isEmpty, bytes > measured {
                filtered.other = .init(itemCount: 0, allocatedBytes: bytes - measured, isPartial: node.isPartial)
            } else {
                filtered.other = nil
            }
            return filtered
        }
        var blank = node
        blank.allocatedBytes = 0
        blank.children = []
        blank.other = nil
        return onlyKind(node) ?? blank
    }
}
