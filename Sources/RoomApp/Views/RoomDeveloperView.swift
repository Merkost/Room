import AppKit
import RoomCore
import SwiftUI

/// What the dock offers on Developer.
nonisolated struct RoomDeveloperDock: Equatable, Sendable {
    enum Step: Equatable, Sendable { case stop, allowHome, scan(again: Bool), review(Int64) }
    let main: Step
    /// Rescan beside Review, so ticking never hides it.
    var rescan = false

    static func make(scanning: Bool, needsHome: Bool, hasResults: Bool, reviewBytes: Int64 = 0) -> RoomDeveloperDock {
        if scanning { return RoomDeveloperDock(main: .stop) }
        if needsHome, !hasResults { return RoomDeveloperDock(main: .allowHome) }
        if reviewBytes > 0 { return RoomDeveloperDock(main: .review(reviewBytes), rescan: true) }
        return RoomDeveloperDock(main: .scan(again: hasResults))
    }
}

private enum RoomDeveloperLayoutState: Equatable { case intro, firstScan, workspace }

/// Everything about developer files on one screen: no tabs and no folder step.
struct RoomDeveloperView: View {
    @Bindable var model: RoomDeveloperModel
    #if !ROOM_APP_STORE
    @Bindable var agentWork: AgentWorkModel
    var memoryReport: MemoryReport?
    #endif
    /// Moves ticked build folders to Trash. nil in the App Store edition, where they are shown but not ticked.
    var folderTrash: RoomFolderTrashModel?
    var folderMoved: (FolderTrashReceipt) -> Void = { _ in }
    @State private var buildReview: RoomFolderTrashModel.Review?
    @Environment(\.roomHide) private var hide
    @Environment(\.roomAccent) private var accent
    @Environment(\.roomMotion) private var motion
    @State private var showingFolderPopover = false
    #if !ROOM_APP_STORE
    @State private var showingHandoffs = false
    @State private var handoffs = RoomHandoffModel()
    #endif
    @State private var folderListHeight: CGFloat = 200
    @State private var chosen: RoomDeveloperPage.Kind?
    @State private var openChip: String?
    @State private var showsContents = false
    private let confirmationPrefix = "developer/remove/"

    private var hasResults: Bool {
        model.report != nil || model.devicesReport != nil || model.storageReport != nil || model.aiToolsReport != nil
            || model.projectScan != nil
    }

    private var worktreesBytes: Int64 {
        #if ROOM_APP_STORE
        0
        #else
        agentWork.report?.items.reduce(Int64(0)) { $0 + $1.allocatedBytes } ?? 0
        #endif
    }

    private var page: RoomDeveloperPage {
        .make(headline: model.headline, worktreesBytes: worktreesBytes, projects: projectCount,
              clearable: canTick ? RoomDeveloperBuildFolders.bytes(model.projectScan, selection: model.suggestedProjects,
                                                                       keepingDependencies: model.keepDependencies) : 0)
    }

    /// Projects of every kind: the build-folder search and the Gradle and Xcode review, counted once.
    private var projectCount: Int {
        Set((model.report?.projects.map { URL(fileURLWithPath: $0.root).standardizedFileURL.path } ?? [])
            + (model.projectScan?.projects.map(\.id) ?? [])).count
    }

    private var canTick: Bool { folderTrash != nil }

    private var layoutState: RoomDeveloperLayoutState {
        if hasResults { return .workspace }
        return model.isScanning ? .firstScan : .intro
    }

    var body: some View {
        Group {
            switch layoutState {
            case .intro:
                RoomScreenFrame(headline: .words("Your developer files"),
                                supporting: model.needsHomeAccess
                                    ? "Select your home folder and Room finds your projects, devices and tool storage."
                                    : "Room finds them by itself. macOS may ask about Documents, Desktop and Downloads.",
                                note: "A scan only reads. Nothing moves.", noteAccessory: AnyView(foldersLine)) {
                    RoomPreviewRooms(parts: RoomDeveloperPage.preview)
                } action: {
                    EmptyView()
                }
                .transition(.opacity)
            case .firstScan:
                RoomScreenFrame(headline: .words("Finding your developer files"),
                                supporting: RoomDeveloperWords.progress(model.progress, hidden: hide.masksNow),
                                note: "Room only reads sizes and version files") {
                    RoomScanBoard(tiles: model.scanTiles) { tile in
                        RoomDeveloperPage.Kind.allCases.first { $0.title == tile.title }?.color ?? RoomTokens.Kind.developer.mark
                    }
                } action: {
                    EmptyView()
                }
                .transition(.opacity)
            case .workspace:
                let page = page
                RoomScreenFrame(headline: page.headline,
                                supporting: model.isScanning
                                    ? RoomDeveloperWords.progress(model.progress, hidden: hide.masksNow)
                                    : unread.isEmpty ? page.supporting : "The scan stopped early",
                                supportingMasked: !model.isScanning && unread.isEmpty && page.supportingHasSize,
                                note: note, noteAccessory: AnyView(foldersLine), entersEvidence: false) {
                    workspace(page)
                } action: {
                    EmptyView()
                }
                .transition(.opacity)
            }
        }
        .animation(motion.animation(RoomTokens.Motion.fade), value: layoutState)
        .roomDock(dockMain, side: dockSide)
        .sheet(item: $buildReview) { review in
            if let folderTrash {
                RoomFolderReviewSheet(review: review, model: folderTrash) { receipt, _ in
                    guard let receipt else { return }
                    model.removeMoved(receipt)
                    if receipt.movedCount > 0 { folderMoved(receipt) }
                }
            }
        }
        .alert("Couldn’t add that folder", isPresented: Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })) {
            Button("OK") { model.errorMessage = nil }
        } message: { Text(hide.masksNow ? "Choose the folder again." : model.errorMessage ?? "") }
        #if !ROOM_APP_STORE
        .sheet(isPresented: $model.showingWorktrees) { worktreesSheet }
        .sheet(isPresented: $showingHandoffs) { RoomToolHandoffSheet(model: handoffs) }
        #endif
    }

    private var note: String? {
        if !model.isScanning, !unread.isEmpty { return "Not scanned yet: \(unread.formatted(.list(type: .and)))." }
        if canTick, !model.isScanning, page.shown(chosen) != .projects, !model.buildSelection.isEmpty {
            let count = model.buildSelection.count
            return hide.masksNow ? "Review selected projects" : "Review \(count) \(count == 1 ? "project" : "projects")"
        }
        return model.headline.partial || model.projectSearchPartial ? "Sizes marked ≥ are lower bounds." : nil
    }

    /// What a stopped scan never reached.
    private var unread: [String] {
        [(model.report == nil && model.projectScan == nil, "projects"), (model.devicesReport == nil, "devices"),
         (model.storageReport == nil, "tool storage"), (model.aiToolsReport == nil, "AI tools")].filter(\.0).map(\.1)
    }

    /// One button for the whole screen.
    static func scanTitle(isScanning: Bool, hasResults: Bool) -> String {
        isScanning ? "Stop" : hasResults ? "Scan again" : "Scan"
    }

    private var dock: RoomDeveloperDock {
        .make(scanning: model.isScanning, needsHome: model.needsHomeAccess, hasResults: hasResults,
              reviewBytes: canTick ? model.selectedBuildBytes : 0)
    }

    private var dockSide: RoomDockAction? {
        guard dock.rescan else { return nil }
        return RoomDockAction(title: Self.scanTitle(isScanning: false, hasResults: true), symbol: "arrow.clockwise",
                              enabled: model.canScan && !model.isChoosingFolder, identifier: "RoomDeveloperScanButton") { model.scan() }
    }

    private func reviewBuildFolders() {
        guard let folderTrash, let review = folderTrash.review(buildFolders: model.selectedBuildFolders) else { return }
        buildReview = review
    }

    private var dockMain: RoomDockAction {
        let dock = dock
        let id = "RoomDeveloperScanButton"
        switch dock.main {
        case .review(let bytes):
            return RoomDockAction(title: "Review", figure: hide.masksNow ? nil : RoomFormat.gb(bytes),
                                  enabled: folderTrash?.canMove == true, hint: "Review the ticked build folders.",
                                  identifier: "RoomDeveloperReview", perform: reviewBuildFolders)
        case .stop:
            let tiles = model.scanTiles
            return RoomDockAction(title: Self.scanTitle(isScanning: true, hasResults: hasResults), filled: false,
                                  stops: true, identifier: id,
                                  progress: .init(done: tiles.filter { $0.state == .done }.count, total: tiles.count)) {
                model.stop()
            }
        case .allowHome:
            return RoomDockAction(title: "Select home folder…", symbol: "folder.badge.plus",
                                  enabled: !model.isChoosingFolder, identifier: id) { model.allowHome() }
        case .scan(let again):
            return RoomDockAction(title: Self.scanTitle(isScanning: false, hasResults: again),
                                  symbol: again ? "arrow.clockwise" : "magnifyingglass", filled: !again,
                                  enabled: model.canScan && !model.isChoosingFolder, identifier: id) { model.scan() }
        }
    }

    // MARK: What it is made of

    /// The rooms, and what is in the chosen one.
    @ViewBuilder private func workspace(_ page: RoomDeveloperPage) -> some View {
        let shown = page.shown(chosen)
        if page.rooms.isEmpty {
            list(shown, width: 0)
        } else {
            RoomPictureAndList { rooms(page, shown: shown) } list: { list(shown, width: $0) }
        }
    }

    private func rooms(_ page: RoomDeveloperPage, shown: RoomDeveloperPage.Kind) -> some View {
        GeometryReader { area in
            let frames = RoomCleanUpStage.frames(page.rooms.map {
                // A room with nothing in it is still one that can be opened.
                RoomWeighted(id: $0.kind, bytes: max($0.bytes, page.total / 12))
            }, in: area.size,
                                                 gap: RoomTokens.Screen2.planGap, hidden: hide.masksNow)
            ZStack(alignment: .topLeading) {
                ForEach(page.rooms) { part in
                    if let frame = frames[part.kind] {
                        RoomDotTile(name: part.kind.title, value: part.bytes > 0 ? RoomFormat.gb(part.bytes) : "", glyph: part.kind.glyph,
                                    color: part.kind.color, size: frame.size, dots: part.bytes > 0 ? nil : 0,
                                    selected: part.kind == shown, going: part.kind == .projects ? goingShare(part) : nil) { chosen = part.kind }
                            .offset(x: frame.minX, y: frame.minY)
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Developer files")
    }

    /// What is ticked lights its own share of Projects.
    private func goingShare(_ part: RoomDeveloperPage.Part) -> Double? {
        let going = canTick ? model.selectedBuildBytes : 0
        return going > 0 && part.bytes > 0 ? min(1, Double(going) / Double(part.bytes)) : nil
    }

    private func rows(_ kind: RoomDeveloperPage.Kind) -> [RoomDeveloperLargestRow] {
        switch kind {
        case .projects: RoomDeveloperLargest.projects(model.summary, scan: model.projectScan, suggestions: model.suggestedProjects,
                                                          keepDependencies: model.keepDependencies)
        case .devices: RoomDeveloperLargest.devices(model.devicesReport)
        case .storage: RoomDeveloperLargest.storage(model.storageReport)
        case .aiTools: RoomDeveloperLargest.aiTools(model.aiToolsReport)
        case .worktrees:
            #if ROOM_APP_STORE
            []
            #else
            RoomDeveloperLargest.worktrees(agentWork.report)
            #endif
        }
    }

    private func list(_ kind: RoomDeveloperPage.Kind, width: CGFloat) -> some View {
        let rows = rows(kind)
        let selection = model.buildSelection
        let protected = model.buildProtections
        // What can be ticked comes first; what the tools keep elsewhere is cleared with their caches.
        let ticking = kind == .projects && canTick && rows.contains { $0.buildBytes > 0 }
        return RoomListPane(title: kind.title) { beside(kind, ticking: ticking) } rows: {
            if rows.isEmpty {
                Text("Nothing here.").font(RoomTokens.Typography.body).foregroundStyle(RoomTokens.Ink.secondary)
                    .padding(.top, RoomTokens.Space.row)
            }
            if ticking {
                ForEach(rows.filter { $0.buildBytes > 0 }) { tickRow($0, kind: kind, width: width, on: selection.contains($0.id), protected: protected) }
                let elsewhere = rows.filter { $0.buildBytes <= 0 }
                if !elsewhere.isEmpty {
                    RoomListPart(title: model.keepDependencies ? "Kept" : "Kept by Gradle and Xcode").padding(.top, RoomTokens.Space.group)
                    ForEach(elsewhere) { plainRow($0, kind: kind, width: width, dim: true) }
                }
            } else {
                ForEach(rows) { plainRow($0, kind: kind, width: width) }
            }
            if kind == .projects {
                versions.padding(.top, RoomTokens.Space.group)
                RoomDeveloperOtherSection(model: model).padding(.top, RoomTokens.Space.group)
            }
        }
        .id(kind)
    }

    /// The one thing that can be done with the list.
    @ViewBuilder private func beside(_ kind: RoomDeveloperPage.Kind, ticking: Bool) -> some View {
        switch kind {
        case .projects:
            HStack(spacing: RoomTokens.Space.inner) {
                if canTick, model.projectScan?.projects.contains(where: {
                    $0.buildFolders.contains { !$0.content.canRebuildOffline }
                }) == true {
                    Toggle("Keep dependencies", isOn: $model.keepDependencies)
                        .toggleStyle(.checkbox)
                        .help("Skip packages and mixed build folders.")
                } else if ticking { Text("Tick to clear old builds") }
                if model.projectScan?.buildBytes ?? 0 > 0 || model.report?.toolchains.contains(where: { $0.breakdown != nil }) == true {
                    Button("Details") { showsContents = true }
                        .roomLink(accent).accessibilityHint("Show builds, indexes and dependencies by project")
                        .popover(isPresented: $showsContents) {
                            RoomDeveloperContents(projects: model.projectScan?.projects ?? [], tools: model.report?.toolchains ?? [])
                        }
                }
            }
        case .devices: EmptyView()
        #if ROOM_APP_STORE
        case .storage, .aiTools, .worktrees: EmptyView()
        #else
        case .storage, .aiTools:
            Button("Tools that clean themselves ›") { showingHandoffs = true }.roomLink(accent)
                .accessibilityLabel("Tools that clean themselves")
        case .worktrees: Button("Review worktrees ›") { model.showingWorktrees = true }.roomLink(accent)
        #endif
        }
    }

    /// As wide as the list allows beside a bar and a size.
    static func nameColumn(width: CGFloat) -> CGFloat {
        min(RoomTokens.Developer.nameColumnMax, max(RoomTokens.Developer.nameColumnMin, width - RoomTokens.Developer.besideName))
    }

    private func evidence<Leading: View>(_ row: RoomDeveloperLargestRow, kind: RoomDeveloperPage.Kind, width: CGFloat, going: Int64? = nil,
                                         @ViewBuilder leading: @escaping () -> Leading) -> some View {
        RoomEvidenceRow(name: row.name, meta: row.meta, metaMask: row.metaMask, bytes: row.bytes, barColor: kind.color, going: going,
                        nameColumn: Self.nameColumn(width: width),
                        showsBar: width >= RoomTokens.Developer.barsBreak,
                        namesFirst: true, icon: leading)
    }

    private func plainRow(_ row: RoomDeveloperLargestRow, kind: RoomDeveloperPage.Kind, width: CGFloat, dim: Bool = false) -> some View {
        // Beside rows that can go, one with nothing to tick stays dim.
        evidence(row, kind: kind, width: width, going: dim ? 0 : nil) {
            RoomThingIcon(path: row.path, name: row.name, fallback: row.glyph, project: row.project)
        }
        .padding(.horizontal, RoomTokens.Space.row)
        .roomRowHover()
        .padding(.horizontal, -RoomTokens.Space.row)
        .contextMenu { finderItem(row.path) }
    }

    /// A project with build folders: the tick says whether they go in the review.
    private func tickRow(_ row: RoomDeveloperLargestRow, kind: RoomDeveloperPage.Kind, width: CGFloat,
                         on: Bool, protected: [RoomProtectionPath]) -> some View {
        let project = model.projectScan?.projects.first { $0.id == row.id }
        let held = project.map { RoomDeveloperBuildFolders.overlaps($0, keptPaths: protected) } ?? true
        let folders = project.map { RoomDeveloperBuildFolders.movable($0, keepingDependencies: model.keepDependencies) } ?? []
        return Button { model.toggleBuildFolders(row.id) } label: {
            evidence(row, kind: kind, width: width, going: on ? row.buildBytes : 0) {
                HStack(spacing: RoomTokens.Space.row) {
                    if held { Image(systemName: "lock").foregroundStyle(RoomTokens.Ink.secondary) }
                    else { RoomTick(on: on) }
                    RoomThingIcon(path: row.path, name: row.name, fallback: row.glyph, project: row.project)
                }
            }
            .padding(.horizontal, RoomTokens.Space.row)
            .contentShape(Rectangle())
        }
        .buttonStyle(RoomHoverButtonStyle(cornerRadius: RoomTokens.Radius.row))
        .padding(.horizontal, -RoomTokens.Space.row)
        .disabled(model.isScanning || held)
        .help(held ? "Kept by your selection or a Never Suggest rule." : hide.masksNow ? "" : ([project.map(RoomDeveloperBuildFolders.summary) ?? ""]
            + folders.map { "\($0.name)  \(RoomFormat.gb($0.bytes))" }).joined(separator: "\n"))
        .accessibilityLabel(RoomDeveloperWords.rowLabel(name: row.name,
            summary: project.map(RoomDeveloperBuildFolders.summary) ?? "", meta: row.meta, hidden: hide.masksNow))
        .accessibilityValue("\(hide.masksNow ? "size hidden" : RoomFormat.gb(row.buildBytes)) of build folders, \(on ? "chosen" : "not chosen")")
        .accessibilityAddTraits(on ? [.isSelected] : [])
        .accessibilityHint(held ? "Protected by your rules" : "Toggles this project's build folders in the review")
        .contextMenu {
            finderItem(row.path)
            ForEach(Array(folders.enumerated()), id: \.element.id) { index, folder in
                let name = hide.masksNow ? "folder \(index + 1)" : folder.name
                Button("Show \(name) in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([folder.url])
                }
            }
        }
    }

    @ViewBuilder private func finderItem(_ path: String?) -> some View {
        if let path {
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) }
        }
    }

    @ViewBuilder private var versions: some View {
        let chips = RoomDeveloperVersionChip.make(projects: model.report?.projects ?? [], summary: model.summary)
        if !chips.isEmpty {
            VStack(alignment: .leading, spacing: RoomTokens.Space.row) {
                RoomListPart(title: "Versions your projects use")
                RoomWrappingRow(spacing: RoomTokens.Space.tight + 2) {
                    ForEach(chips) { chip($0) }
                }
            }
        }
    }

    private func chip(_ chip: RoomDeveloperVersionChip) -> some View {
        Button { openChip = openChip == chip.id ? nil : chip.id } label: {
            HStack(spacing: 5) {
                RoomMaskable(chip.label, kind: .name)
                RoomMaskable(chip.detail).foregroundStyle(RoomTokens.Ink.secondary)
            }
            .font(RoomTokens.Typography.caption)
            .padding(.horizontal, RoomTokens.Space.row + 2)
            .padding(.vertical, 5)
            .background(RoomTokens.Surface.hover, in: .rect(cornerRadius: RoomTokens.Radius.row))
            .overlay {
                if chip.unused {
                    RoundedRectangle(cornerRadius: RoomTokens.Radius.row).strokeBorder(RoomTokens.Status.elevated, lineWidth: 1)
                }
            }
        }
        .buttonStyle(RoomPressStyle())
        .popover(isPresented: Binding(get: { openChip == chip.id }, set: { if !$0 { openChip = nil } }), arrowEdge: .bottom) {
            chipDetail(chip).padding(RoomTokens.Space.group).frame(minWidth: 200, alignment: .leading)
        }
    }

    private func chipDetail(_ chip: RoomDeveloperVersionChip) -> some View {
        VStack(alignment: .leading, spacing: RoomTokens.Space.row) {
            RoomMaskable(chip.label, kind: .name).font(RoomTokens.Typography.section)
            ForEach(chip.projects, id: \.self) { RoomMaskable($0, kind: .name) }
            if chip.unused {
                Text("No project Room found asks for it.").foregroundStyle(RoomTokens.Ink.secondary)
                if let key = chip.key, let line = RoomDevUnreferenced.caption(since: model.unreferenced.since[key],
                    now: Date(), thresholdDays: unusedThreshold) {
                    Text(line).foregroundStyle(RoomTokens.Ink.secondary)
                }
            }
            if let path = chip.path {
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) }
                    .roomLink(accent)
            }
        }
        .font(RoomTokens.Typography.body)
    }

    @AppStorage(RoomDevUnreferenced.preferenceKey) private var unusedThreshold = RoomDevUnreferenced.defaultThreshold

    #if !ROOM_APP_STORE
    private var worktreesSheet: some View {
        VStack(alignment: .leading, spacing: RoomTokens.Space.group) {
            ScrollView {
                RoomAgentWorkView(model: agentWork, memoryReport: memoryReport)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack {
                Spacer()
                Button("Done") { model.showingWorktrees = false }.roomSecondary().keyboardShortcut(.cancelAction)
            }
        }
        .padding(RoomTokens.Space.breath1)
        .frame(width: 720, height: 540)
    }
    #endif

    // MARK: Folders (optional)

    private var foldersLine: some View {
        HStack(spacing: RoomTokens.Space.tight) {
            Button(model.needsHomeAccess ? "Or choose single folders…" : "Choose folders…") { showingFolderPopover.toggle() }
                .roomLink(accent)
                .accessibilityIdentifier("RoomDeveloperFolders")
                .popover(isPresented: $showingFolderPopover, arrowEdge: .bottom) {
                    ScrollView {
                        folderPopover
                            .padding(RoomTokens.Space.group)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .onGeometryChange(for: CGFloat.self, of: \.size.height) { folderListHeight = $0 }
                    }
                    // As tall as the list, up to a height that fits the smallest window; beyond that it scrolls.
                    .frame(width: 380, height: min(folderListHeight, 460))
                }
        }
        .font(RoomTokens.Typography.caption)
        .lineLimit(1)
    }

    private var folderPopover: some View {
        VStack(alignment: .leading, spacing: RoomTokens.Space.row) {
            Text("Folders Room reads").font(RoomTokens.Typography.section).accessibilityHeading(.h2)
            ForEach(model.manualLocations, content: folderRow)
            ForEach(model.automaticLocations) { location in
                locationRow(location) {
                    Button("Skip") { model.skip(location) }
                        .roomLink(accent)
                        .disabled(model.isScanning)
                        .accessibilityLabel("Skip \(location.role.title)")
                }
            }
            if model.automaticLocations.isEmpty, model.manualLocations.isEmpty {
                Text("None yet. A scan finds them.").foregroundStyle(RoomTokens.Ink.secondary)
            }
            if !model.skippedPaths.isEmpty {
                Text("Skipped").font(RoomTokens.Typography.section).padding(.top, RoomTokens.Space.row)
                ForEach(model.skippedPaths, id: \.self) { path in
                    HStack {
                        RoomMaskable((path as NSString).abbreviatingWithTildeInPath, kind: .name)
                            .lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Button("Include") { model.include(path) }.roomLink(accent).disabled(model.isScanning)
                    }
                    .font(RoomTokens.Typography.caption)
                }
            }
            Menu("Add a folder…") {
                ForEach(RoomDeveloperFolderRole.allCases) { role in folderChoice(role) }
            }
            .roomDropdown()
            .disabled(model.isScanning || model.isChoosingFolder)
            .accessibilityIdentifier("RoomDeveloperAddFolder")
            RoomInlineUndoRows(prefix: confirmationPrefix)
        }
        .font(RoomTokens.Typography.body)
    }

    @ViewBuilder private func folderChoice(_ role: RoomDeveloperFolderRole) -> some View {
        let folders = model.reusableFolders(for: role)
        if folders.isEmpty {
            Button { model.addFolder(role: role) } label: { Label(role.title, systemImage: role.symbol) }
        } else {
            Menu {
                ForEach(Array(folders.enumerated()), id: \.element.id) { index, folder in
                    let name = hide.masksNow ? "Saved folder \(index + 1)"
                        : (folder.url.path as NSString).abbreviatingWithTildeInPath
                    Button { model.attach(role: role, to: folder.id) } label: {
                        Label(name, systemImage: "folder")
                    }
                    .accessibilityLabel("Use \(name) for \(role.title)")
                    .accessibilityIdentifier("RoomDeveloperReuse-\(role.id)-\(folder.id)")
                }
                Divider()
                Button { model.addFolder(role: role) } label: {
                    Label("Choose Folder…", systemImage: "folder.badge.plus")
                }
            } label: {
                Label(role.title, systemImage: role.symbol)
            }
        }
    }

    private func locationRow<Trailing: View>(_ location: RoomDeveloperLocation, @ViewBuilder trailing: () -> Trailing) -> some View {
        HStack(spacing: RoomTokens.Space.inner) {
            Image(systemName: location.role.symbol)
                .foregroundStyle(RoomTokens.Ink.secondary)
                .frame(width: 18)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: RoomTokens.Space.tight) {
                Text(location.role == .project ? "Project" : location.role.title)
                RoomMaskable((location.folder.url.path as NSString).abbreviatingWithTildeInPath, kind: .name)
                    .font(RoomTokens.Typography.caption)
                    .foregroundStyle(RoomTokens.Ink.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 0)
            trailing()
        }
    }

    private func folderRow(_ location: RoomDeveloperLocation) -> some View {
        locationRow(location) {
            RoomInlineConfirmButton(id: confirmationPrefix + location.id, title: "Stop reading…",
                confirmTitle: "Stop reading this folder?", doneLine: "Room no longer reads this folder. Its files are untouched.",
                isAllowed: !model.isScanning, stage: { model.stageRemoval(location) },
                commit: { model.commitRemoval(location) }, undo: { model.undoRemoval(location) })
                .help("Room stops reading this folder. Nothing in it is changed or deleted. Folder access is managed in Settings.")
        }
    }
}

extension DeveloperStorageKind {
    var title: String {
        switch self {
        case .gradleDaemon: "Gradle Daemon Data"
        case .gradleJDKs: "Gradle JDKs"
        case .androidSystemImages: "Android System Images"
        case .simulatorDevices: "Simulator Device Data"
        case .simulatorRuntimeBundle: "Simulator Runtime Bundle"
        case .simulatorRuntimeImage: "Simulator Runtime Image"
        }
    }

    var symbol: String {
        switch self {
        case .gradleDaemon: "terminal"
        case .gradleJDKs: "shippingbox"
        case .androidSystemImages: "opticaldiscdrive"
        case .simulatorDevices: "iphone.gen3"
        case .simulatorRuntimeBundle: "shippingbox"
        case .simulatorRuntimeImage: "opticaldiscdrive"
        }
    }

    var detail: String {
        switch self {
        case .gradleDaemon: "Logs and coordination data for Gradle background processes."
        case .gradleJDKs: "JDKs managed by Gradle for builds."
        case .androidSystemImages: "Installed operating system images shared by Android virtual devices."
        case .simulatorDevices: "Installed apps and device data. Xcode manages simulator runtimes separately."
        case .simulatorRuntimeBundle: "Stand-alone package for a shared Simulator operating system."
        case .simulatorRuntimeImage: "Allocated space used by the stored disk image for a shared Simulator operating system."
        }
    }
}
