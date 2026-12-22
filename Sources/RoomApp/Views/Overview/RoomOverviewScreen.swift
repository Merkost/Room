import AppKit
import RoomCore
import SwiftUI

/// Overview's words: the headline, the goal distance and the change since a previous reading.
nonisolated struct RoomOverviewWords: Equatable, Sendable {
    static let reviewPromise = "Nothing moves without a review"
    let headline: RoomHeadline
    let supporting: String?
    let changeNote: String?
    let changeHasSize: Bool

    static func make(freeBytes: Int64?, capacityBytes: Int64?, goalBytes: Int64?,
                     change: RoomVolumeChange) -> RoomOverviewWords {
        let headline: RoomHeadline = freeBytes.map { RoomHeadline(figure: RoomFormat.gb($0), words: "free") }
            ?? .words("Free space unavailable")
        var supporting: String?
        if let free = freeBytes, let capacity = capacityBytes {
            var line = "of \(RoomFormat.gb(capacity))"
            if let goal = goalBytes {
                if free >= goal {
                    line += free - goal >= 1_000_000_000 ? ", \(RoomFormat.gb(free - goal)) above your goal" : ", right at your goal"
                } else {
                    line += ", \(RoomFormat.gb(goal - free)) below your goal"
                }
            }
            supporting = line
        }
        var changeHasSize = false
        let note: String?
        switch change {
        case .since(let label, let used) where abs(used) >= 1_000_000_000:
            note = used < 0 ? "\(RoomFormat.gb(-used)) more free than \(label)" : "\(RoomFormat.gb(used)) less free than \(label)"
            changeHasSize = true
        case .since(let label, _):
            note = "About the same as \(label)"
        case .tracking, .volumeChanged:
            note = nil
        }
        return RoomOverviewWords(headline: headline, supporting: supporting, changeNote: note, changeHasSize: changeHasSize)
    }
}

/// What the dock offers on Overview: scan everything, stop the scan, or go on to what a scan found, with a second way
/// to scan again.
nonisolated struct RoomOverviewDock: Equatable, Sendable {
    enum Step: Equatable, Sendable { case scan, stop, review(bytes: Int64), cleanUp, trash }
    let main: Step
    var rescan = false

    /// `couldGo` is everything Clean Up would list, `ticked` what is ticked there.
    /// `waiting` is what Room moved that is still in Trash, once a scan has found nothing else to pick.
    static func make(scanning: Bool, couldGo: Int64, ticked: Int64, waiting: Int64 = 0) -> RoomOverviewDock {
        if scanning { return RoomOverviewDock(main: .stop) }
        guard couldGo > 0 else { return waiting > 0 ? RoomOverviewDock(main: .trash, rescan: true) : RoomOverviewDock(main: .scan) }
        return RoomOverviewDock(main: ticked > 0 ? .review(bytes: ticked) : .cleanUp, rescan: true)
    }
}

/// Overview: "64 GB free", what more there is to have, a floor plan of kinds and the three ways to get space back.
struct RoomOverviewScreen: View {
    let insights: RoomInsightsModel
    let navigate: (RoomDestination) -> Void
    let refresh: () -> Void
    var cacheModel: RoomViewModel? = nil
    /// Everything Clean Up would list.
    var couldGo: [RoomCleanUpItem] = []
    /// Whether a build short of space can lead to Clean Up now. Otherwise it leads to Developer.
    var leadsToCleanUp = false
    var scan: RoomScanEverything? = nil
    var worktreeSavings: Int64 = 0
    var openTrash: () -> Void = {}
    /// What Room moved that is still in Trash.
    var waitingBytes: Int64 = 0
    /// Opens One by one in Clean Up. Without it untouched files open the list.
    var oneByOne: (() -> Void)? = nil
    var sharePicture: (() -> Void)? = nil

    @State private var space = RoomSpaceModel()
    @State private var showsCoverage = false
    @State private var showsGrowth = false
    @State private var showsHistory = false
    @State private var earlierMap: RoomStoredTree?
    @State private var showsSpace = false

    @AppStorage(RoomMenuBarSettings.goalBytesKey) private var storedGoal = Int(RoomMenuBarSettings.defaultGoalBytes)
    @AppStorage("RoomGoalEnabled") private var goalEnabled = true
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.roomAccent) private var accent
    @Environment(\.roomHide) private var hide
    @Environment(\.roomMotion) private var motion

    private var capacity: RoomVolumeCapacity? { insights.volumeCapacity }
    private var cachesChecked: Bool { cacheModel?.hasReport == true }
    private var couldGoBytes: Int64 { RoomCleanUpList.bytes(couldGo) }

    private var words: RoomOverviewWords {
        RoomOverviewWords.make(freeBytes: capacity?.freeBytes, capacityBytes: capacity?.capacityBytes,
                               goalBytes: goalEnabled ? RoomMenuBarSettings.clampGoalBytes(Int64(storedGoal)) : nil,
                               change: insights.volumeHistory.log.change(now: Date(), calendar: .current))
    }

    private var plan: RoomOverviewFloorPlan {
        let kinds = insights.homeKinds
        return RoomOverviewFloorPlan.make(kinds: kinds?.kinds, notMappedBytes: kinds?.notMappedBytes ?? 0,
                                          freeBytes: capacity?.freeBytes ?? 0, capacityBytes: capacity?.capacityBytes ?? 0,
                                          couldGo: Dictionary(grouping: couldGo, by: \.kind.rawValue).mapValues(RoomCleanUpList.bytes))
    }

    private var isScanShowing: Bool { scan?.isPresented == true }

    /// What there is to have on top of what is free.
    private var more: some View {
        Button { navigate(.clean) } label: {
            RoomMaskable(RoomCleanUpList.destinations(couldGo).reviewTitle)
                .font(RoomTokens.Typography.bodyStrong).foregroundStyle(accent.text)
                .lineLimit(1).minimumScaleFactor(0.85)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(hide.masksNow ? Text("Files to review. Sizes hidden.")
                                                  : Text(RoomCleanUpList.destinations(couldGo).reviewAccessibility))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Opens Clean Up")
        .accessibilityIdentifier("RoomOverviewMore")
    }

    private var refreshesForDrop: Bool {
        guard let volume = capacity?.volumeID, insights.diskMap.current?.volumeUUID == volume else { return false }
        // Ready means a quick check against the last walk; anything else would be a full walk.
        return insights.canQuickRefresh && insights.quickRefreshReady && !insights.isScanningDisk
    }

    /// Free space falling fast right now, from the readings Room already takes.
    @ViewBuilder private var falling: some View {
        if let drop = insights.freeSpaceTrend.drop(now: Date()) {
            Button {
                // A quick refresh shows which folders changed, but only of a map of this disk. Anything else
                // would be a long scan the person did not ask for, so Disk Map opens and they choose.
                if refreshesForDrop { insights.rescanDisk() }
                navigate(.disk)
            } label: {
                HStack(spacing: RoomTokens.Space.tight) {
                    Image(systemName: "arrow.down.right").accessibilityHidden(true)
                    Text(drop.line(hidden: hide.masksNow))
                    Image(systemName: "chevron.right").font(RoomTokens.Typography.micro).accessibilityHidden(true)
                }
                .font(RoomTokens.Typography.body.weight(.medium))
                .foregroundStyle(RoomTokens.Status.elevated)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(refreshesForDrop ? "Opens Disk Map and refreshes it to show which folders changed." : "Opens Disk Map.")
            .accessibilityHint(refreshesForDrop ? "Opens Disk Map and refreshes it" : "Opens Disk Map")
            .accessibilityIdentifier("RoomOverviewFalling")
        }
    }

    #if !ROOM_APP_STORE
    /// A share cut short left a copy that differs from the file. Both stay; the person decides.
    @ViewBuilder private var interruptedShare: some View {
        let kept = RoomInterruptedShares.shared.kept
        if !kept.isEmpty {
            Button {
                NSWorkspace.shared.activateFileViewerSelecting(RoomInterruptedShares.shared.files)
            } label: {
                HStack(spacing: RoomTokens.Space.tight) {
                    Image(systemName: "doc.on.doc").accessibilityHidden(true)
                    Text(kept.count == 1 ? "A share was cut short. Room kept a copy to check."
                                         : "Shares were cut short. Room kept \(kept.count) copies to check.")
                    Image(systemName: "chevron.right").font(RoomTokens.Typography.micro).accessibilityHidden(true)
                }
                .font(RoomTokens.Typography.body.weight(.medium))
                .foregroundStyle(RoomTokens.Status.elevated)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(hide.masksNow)
            .help("Shows the kept copy in Finder. Keep the version you want and delete the other.")
            .accessibilityHint("Shows the kept copy in Finder")
            .accessibilityIdentifier("RoomOverviewInterruptedShare")
        }
    }
    #endif

    /// A build measured in Developer that free space no longer covers.
    @ViewBuilder private var buildRoom: some View {
        if let free = capacity?.freeBytes,
           let need = RoomBuildReadiness.warning(RoomBuildNeedStore.shared.needs(), free: free, device: capacity?.device) {
            let line = RoomBuildReadiness.line(need, free: free, hidden: hide.masksNow)
            Button {
                makeRoom(for: need)
            } label: {
                HStack(spacing: RoomTokens.Space.tight) {
                    Image(systemName: "hammer").accessibilityHidden(true)
                    Text(line)
                    Image(systemName: "chevron.right").font(RoomTokens.Typography.micro).accessibilityHidden(true)
                }
                .font(RoomTokens.Typography.body.weight(.medium))
                .foregroundStyle(RoomTokens.Status.elevated)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint(leadsToCleanUp ? "Opens Clean Up with the space this build needs" : "Opens Developer")
            .accessibilityIdentifier("RoomOverviewBuildRoom")
        }
    }

    func makeRoom(for need: RoomBuildNeed) {
        if leadsToCleanUp { insights.requestedCleanUp = .amount(RoomBuildReadiness.wanted(need)) } else { navigate(.developer) }
    }

    /// Untouched files can be gone through one by one. The rest is ticked in Clean Up's list.
    func openWay(_ part: RoomCleanUpItem.Part) {
        if part == .untouched, let oneByOne { oneByOne() } else { navigate(.clean) }
    }

    /// What the last disk-filling notice named, for two days.
    @ViewBuilder private var grew: some View {
        #if !ROOM_APP_STORE
        if let line = RoomGrowth.overviewLine(RoomGrowthScheduler.shared.news, now: Date(), hidden: hide.masksNow,
                                              format: RoomFormat.gb) {
            Button { showsGrowth = true } label: {
                HStack(spacing: RoomTokens.Space.tight) {
                    Text(line)
                    Image(systemName: "chevron.right").font(RoomTokens.Typography.micro).accessibilityHidden(true)
                }
                .font(RoomTokens.Typography.body.weight(.medium))
                .foregroundStyle(RoomTokens.Ink.graphite)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Shows what grew when free space dropped")
            .accessibilityIdentifier("RoomOverviewGrew")
            .popover(isPresented: $showsGrowth) {
                if let news = RoomGrowthScheduler.shared.news { RoomGrowthPopover(news: news) }
            }
        }
        #endif
    }

    private var links: some View {
        HStack(spacing: RoomTokens.Space.group) {
            Button { showsSpace = true } label: {
                RoomFooterLinkLabel(symbol: "chart.pie") { Text(RoomCommandBar.Action.space.title) }
            }
            .roomLink(accent)
            .accessibilityIdentifier("RoomOverviewSpace")
            if let sharePicture {
                Button(action: sharePicture) {
                    RoomFooterLinkLabel(symbol: "photo") { Text(RoomCommandBar.Action.sharePicture.title) }
                }
                .roomLink(accent)
                .accessibilityIdentifier("RoomOverviewSharePicture")
            }
            if waitingBytes > 0 {
                let title = "\(RoomFormat.gb(waitingBytes)) in Trash"
                Button { navigate(.history) } label: {
                    RoomFooterLinkLabel(symbol: "chevron.right") { RoomMaskable(title) }
                }
                .roomLink(accent)
                .accessibilityLabel(hide.masksNow ? "In Trash, size hidden" : title)
                .accessibilityHint("Opens History")
                .accessibilityIdentifier("RoomOverviewTrash")
            }
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    @ViewBuilder private var coverage: some View {
        if let scan, !scan.incomplete.isEmpty {
            Button { showsCoverage = true } label: {
                Label(RoomScanTile.progress(scan.tiles), systemImage: "exclamationmark.circle")
                    .font(RoomTokens.Typography.caption)
            }
            .roomLink(accent)
            .accessibilityHint("Review scan coverage")
            .accessibilityIdentifier("RoomScanCoverage")
            .popover(isPresented: $showsCoverage) {
                RoomScanCoveragePopover(scan: scan, insights: insights)
            }
        }
    }

    @ViewBuilder private func volumeChange(_ words: RoomOverviewWords) -> some View {
        if words.changeNote != nil || earlierMap != nil {
            Button { showsHistory = true } label: {
                HStack(spacing: RoomTokens.Space.tight) {
                    if let note = words.changeNote {
                        if words.changeHasSize { RoomMaskable(note) } else { Text(note) }
                    } else {
                        Text("Your week")
                    }
                    Image(systemName: "chevron.right").font(RoomTokens.Typography.micro).accessibilityHidden(true)
                }
                .font(RoomTokens.Typography.body)
                .foregroundStyle(RoomTokens.Ink.secondary)
                .lineLimit(1)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("RoomOverviewYourWeek")
            .accessibilityHint("Show storage history")
            .disabled(hide.masksNow)
            .popover(isPresented: $showsHistory, arrowEdge: .bottom) {
                let now = Date.now
                let growth = RoomOverviewHistoryGrowth.largest(earlierMap, insights.homeTree,
                    volume: capacity?.volumeID, now: now)
                RoomOverviewHistoryPopover(log: insights.volumeHistory.log,
                    goal: goalEnabled ? RoomMenuBarSettings.clampGoalBytes(Int64(storedGoal)) : nil,
                    latestReceipt: cacheModel?.makeRoomStore?.latest, growth: growth, now: now) { path in
                    showsHistory = false
                    insights.openHomeLocation(path)
                }
            }
        }
    }

    var body: some View {
        let words = words
        let tiles = isScanShowing ? scan?.tiles ?? [] : []
        let running = scan?.isRunning == true
        RoomScreenFrame(headline: isScanShowing ? .words(running ? "Scanning your Mac" : "Scan finished") : words.headline,
                        supporting: isScanShowing ? RoomScanTile.progress(tiles) : words.supporting,
                        supportingMasked: !isScanShowing,
                        note: isScanShowing ? "A scan only reads. Nothing moves." : RoomOverviewWords.reviewPromise,
                        noteAccessory: isScanShowing ? nil : AnyView(links),
                        separatesNoteAccessory: !isScanShowing,
                        headlineAccessory: isScanShowing || couldGoBytes == 0 ? nil : AnyView(more),
                        headlineLineLimit: 1) {
            VStack(alignment: .leading, spacing: RoomTokens.Space.group) {
                if isScanShowing {
                    RoomScanBoard(tiles: tiles, color: Self.color) { id in
                        if let destination = Self.destination(id) { navigate(destination) }
                    }
                    .transition(.opacity)
                } else if capacity != nil {
                    VStack(spacing: RoomTokens.Screen2.planGap) {
                        RoomOverviewFloorPlanView(plan: plan, prompt: mapPrompt)
                        if couldGoBytes > 0 {
                            RoomOverviewWays(ways: RoomOverviewWays.ways(couldGo, dots: plan.dots), open: openWay,
                                             hasOneByOne: oneByOne != nil)
                        }
                    }
                    HStack(spacing: RoomTokens.Space.inner) {
                        volumeChange(words)
                        Spacer(minLength: 0)
                        if worktreeSavings > 0, !hide.masksNow {
                            Button { navigate(.developer) } label: {
                                RoomFooterLinkLabel(symbol: "square.on.square") {
                                    RoomMaskable("Worktrees · Save up to \(RoomFormat.planFree(worktreeSavings))")
                                }
                            }
                            .roomLink(accent)
                            .accessibilityIdentifier("RoomOverviewWorktreeSavings")
                            .accessibilityHint("Review identical files in Developer")
                        }
                        coverage
                    }
                    falling
                    grew
                    buildRoom
                    #if !ROOM_APP_STORE
                    interruptedShare
                    #endif
                } else {
                    Button("Read free space again", action: retryCapacity).roomLink(accent)
                    coverage
                }
            }
        } action: {
            EmptyView()
        }
        .roomDock(dockMain(running: running), side: dockSide(running: running))
        .sheet(isPresented: $showsSpace) {
            RoomSpaceSheet(insights: insights, space: space, navigate: navigate, openTrash: openTrash)
        }
        .onChange(of: insights.requestedSpace, initial: true) { _, requested in
            guard requested else { return }
            showsSpace = true
            insights.requestedSpace = false
        }
        .animation(motion.animation(RoomTokens.Motion.page, fallback: RoomTokens.Motion.fade), value: isScanShowing)
        .animation(motion.animation(RoomTokens.Motion.fade), value: running)
        .onAppear { updateCapacityMonitoring() }
        .task {
            await insights.refreshHomeMap()
            await insights.observeTreeChanges()
        }
        .onChange(of: scenePhase) { _, _ in updateCapacityMonitoring() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didChangeOcclusionStateNotification)) { notification in
            guard let window = notification.object as? NSWindow,
                  window.identifier == RoomApplicationDelegate.primaryWindowID else { return }
            updateCapacityMonitoring(in: window)
        }
        .task(id: insights.settledMapRevision) {
            earlierMap = nil
            let previous = await insights.previousHomeTreeForHistory()
            if !Task.isCancelled { earlierMap = previous }
        }
        .onChange(of: capacity?.volumeID) { _, _ in
            showsHistory = false
            Task { earlierMap = await insights.previousHomeTreeForHistory() }
        }
        .onChange(of: hide.masksNow) { _, masked in if masked { showsHistory = false } }
        .onChange(of: insights.homeTree == nil) { _, lost in if lost { showsHistory = false } }
        .onDisappear { insights.setOverviewActive(false) }
    }

    /// Before the home folder is scanned the used space is one room. The dock's scan looks into it; once that has run
    /// without the home folder, the room offers it itself.
    private var mapPrompt: RoomOverviewFloorPlanView.Prompt? {
        guard insights.homeKinds == nil else { return nil }
        if insights.isScanningDisk { return .init(title: "Scanning your home folder") }
        guard couldGoBytes > 0 else { return .init(title: "Not scanned yet") }
        return .init(title: "See what fills it ›", disabled: insights.isChoosingDiskFolder) { insights.scanHome() }
    }

    private func dock(running: Bool) -> RoomOverviewDock {
        // After Put Back the list is out of date, so Clean Up offers no review either.
        let ticked = isScanShowing || cacheModel?.isAfterRestore == true ? 0 : RoomCleanUpList.goingBytes(couldGo)
        return .make(scanning: running, couldGo: isScanShowing ? 0 : couldGoBytes, ticked: ticked,
                     waiting: isScanShowing || !cachesChecked ? 0 : waitingBytes)
    }

    func dockMain(running: Bool) -> RoomDockAction {
        switch dock(running: running).main {
        case .stop:
            let asked = (scan?.tiles ?? []).filter { $0.state != .skipped }
            return RoomDockAction(title: "Stop", filled: false, stops: true, identifier: "RoomOverviewScanButton",
                                  progress: .init(done: asked.filter { $0.state == .done }.count, total: asked.count)) {
                scan?.stop()
            }
        case .scan:
            return RoomDockAction(title: "Scan your Mac", symbol: "magnifyingglass", hint: "A scan only reads",
                                  identifier: "RoomOverviewScanButton", perform: scanEverything)
        case .review(let bytes):
            return .review(bytes, hidden: hide.masksNow, enabled: cacheModel?.isWorking != true,
                           identifier: "RoomOverviewReview") { insights.requestedCleanUp = .review }
        case .cleanUp:
            return RoomDockAction(title: "Clean Up", enabled: cacheModel?.isWorking != true,
                                  hint: "Opens Clean Up, where you pick what goes",
                                  identifier: "RoomOverviewCleanUp", perform: { navigate(.clean) })
        case .trash:
            return .trash(openTrash)
        }
    }

    private func dockSide(running: Bool) -> RoomDockAction? {
        guard dock(running: running).rescan else { return nil }
        return RoomDockAction(title: "Scan again", identifier: "RoomOverviewScanButton", perform: scanEverything)
    }

    static func destination(_ tile: String) -> RoomDestination? {
        switch RoomScanEverything.Part(rawValue: tile) {
        case .caches: .clean
        case .disk: .disk
        case .developer: .developer
        case .memory: .memory
        case nil: nil
        }
    }

    static func color(_ tile: RoomScanTile) -> Color {
        switch RoomScanEverything.Part(rawValue: tile.id) {
        case .disk: RoomTokens.Kind.documents.mark
        case .memory: RoomTokens.Kind.media.mark
        case .caches, .developer, nil: RoomTokens.Kind.developer.mark
        }
    }

    func scanEverything() { scan?.start() }

    func openDiskMap() { navigate(.disk) }

    func retryCapacity() { refresh() }

    private func updateCapacityMonitoring(in window: NSWindow? = nil) {
        let primary = window ?? NSApp?.windows.first { $0.identifier == RoomApplicationDelegate.primaryWindowID }
        let windowVisible = primary?.occlusionState.contains(.visible) ?? true
        insights.setOverviewActive(scenePhase == .active && windowVisible)
    }
}

private struct RoomScanCoveragePopover: View {
    let scan: RoomScanEverything
    let insights: RoomInsightsModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.roomAccent) private var accent

    var body: some View {
        VStack(alignment: .leading, spacing: RoomTokens.Space.inner) {
            RoomListPart(title: "Scan coverage")
            ForEach(scan.incomplete) { tile in
                HStack(spacing: RoomTokens.Space.inner) {
                    Text(tile.title).font(RoomTokens.Typography.bodyStrong)
                    Spacer()
                    Text(tile.detail).font(RoomTokens.Typography.caption).foregroundStyle(RoomTokens.Ink.secondary)
                }
            }
            HStack {
                if scan.needsAccess {
                    Button("Choose folders…") {
                        dismiss()
                        insights.chooseScanAccess { scan.retryIncomplete(afterChoosingFolders: true) }
                    }.roomSecondary().disabled(!insights.canChooseDiskLocation)
                }
                Spacer()
                Button("Retry skipped") {
                    dismiss()
                    scan.retryIncomplete()
                }.roomPrimary(accent)
            }
        }
        .padding(RoomTokens.Space.group).frame(width: 360)
    }
}

/// When a screen plays its arrival (headline and evidence fade up): pointer or programmatic visits, never keyboard,
/// never under the welcome, once per launch for Overview (REVIEW §4.1).
nonisolated enum RoomOverviewArrival {
    static func plays(origin: RoomSelectionOrigin, needsWelcome: Bool, hasLeftOverview: Bool) -> Bool {
        origin != .keyboard && !needsWelcome && !hasLeftOverview
    }
}
