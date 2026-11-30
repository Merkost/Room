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
    @State private var width: CGFloat = 0
    @State private var expanded: Set<RoomDeveloperPage.Kind> = []
    @State private var openChip: String?
    private let confirmationPrefix = "developer/remove/"

    /// Rows a section shows before "N more".
    static let projectRows = 5
    static let sideRows = 3
    /// Below this the two columns stack.
    static let twoColumnWidth: CGFloat = 640

    private var hasResults: Bool {
        var results = model.report != nil || model.devicesReport != nil || model.storageReport != nil || model.aiToolsReport != nil
            || model.projectScan != nil
        #if !ROOM_APP_STORE
        results = results || agentWork.report != nil
        #endif
        return results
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
              clearable: canTick ? RoomDeveloperBuildFolders.staleBytes(model.projectScan, now: Date()) : 0)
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
                                    ? "Allow your home folder once and Room finds your projects, devices and tool storage."
                                    : "Room finds your projects, devices, build tools and AI tools by itself. macOS may ask about Documents, Desktop and Downloads.",
                                note: "Room only reads sizes and version files", scrollsEvidence: true) {
                    VStack(alignment: .leading, spacing: RoomTokens.Space.group) {
                        RoomDeveloperPreview()
                        foldersLine
                    }
                } action: {
                    EmptyView()
                }
                .transition(.opacity)
            case .firstScan:
                RoomScreenFrame(headline: .words("Finding your developer files"),
                                supporting: RoomDeveloperWords.progress(model.progress, hidden: hide.masksNow),
                                note: "Room only reads sizes and version files") {
                    RoomScanStrip(tiles: model.scanTiles)
                        .padding(.top, RoomTokens.Space.breath2)
                } action: {
                    EmptyView()
                }
                .transition(.opacity)
            case .workspace:
                let page = page
                RoomScreenFrame(headline: page.headline,
                                supporting: model.isScanning
                                    ? RoomDeveloperWords.progress(model.progress, hidden: hide.masksNow) : page.supporting,
                                supportingMasked: !model.isScanning && page.supportingHasSize,
                                note: note, noteAccessory: AnyView(foldersLine), scrollsEvidence: true,
                                entersEvidence: false) {
                    VStack(alignment: .leading, spacing: RoomTokens.Space.group) {
                        // The scan's rooms stand where the bar of earlier shares was, so no share is said twice.
                        if model.isScanning, !model.scanTiles.isEmpty {
                            RoomScanStrip(tiles: model.scanTiles).transition(.opacity)
                        } else if !page.parts.isEmpty {
                            composition(page)
                        }
                        columns(page)
                    }
                    .onGeometryChange(for: CGFloat.self, of: \.size.width) { width = $0 }
                    .animation(motion.animation(RoomTokens.Motion.ui, fallback: RoomTokens.Motion.fade), value: model.isScanning)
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
                RoomFolderReviewSheet(review: review, model: folderTrash) { receipt in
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
        model.headline.partial || model.projectSearchPartial ? "Sizes marked ≥ are lower bounds." : nil
    }

    /// One button for the whole screen.
    static func scanTitle(isScanning: Bool, hasResults: Bool) -> String {
        isScanning ? "Stop" : hasResults ? "Rescan all" : "Scan all"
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
            return RoomDockAction(title: hide.masksNow ? "Review" : "Review \(RoomFormat.gb(bytes))",
                                  enabled: folderTrash?.canMove == true, hint: "Review the ticked build folders.",
                                  identifier: "RoomDeveloperReview", perform: reviewBuildFolders)
        case .stop:
            let tiles = model.scanTiles
            return RoomDockAction(title: Self.scanTitle(isScanning: true, hasResults: hasResults), filled: false,
                                  identifier: id,
                                  progress: .init(done: tiles.filter { $0.state == .done }.count, total: tiles.count)) {
                model.stop()
            }
        case .allowHome:
            return RoomDockAction(title: "Allow Home Folder…", symbol: "folder.badge.plus",
                                  enabled: !model.isChoosingFolder, identifier: id) { model.allowHome() }
        case .scan(let again):
            return RoomDockAction(title: Self.scanTitle(isScanning: false, hasResults: again),
                                  symbol: again ? "arrow.clockwise" : "magnifyingglass",
                                  enabled: model.canScan && !model.isChoosingFolder, identifier: id) { model.scan() }
        }
    }

    // MARK: What it is made of

    private func color(_ kind: RoomDeveloperPage.Kind) -> Color {
        switch kind {
        case .projects: RoomTokens.Kind.developer.mark
        case .devices: RoomTokens.Kind.apps.mark
        case .storage: RoomTokens.Kind.archives.mark
        case .aiTools: RoomTokens.Kind.media.mark
        case .worktrees: RoomTokens.Kind.documents.mark
        }
    }

    private func composition(_ page: RoomDeveloperPage) -> some View {
        VStack(alignment: .leading, spacing: RoomTokens.Space.row) {
            GeometryReader { proxy in
                let gaps = CGFloat(max(0, page.parts.count - 1)) * 3
                HStack(spacing: 3) {
                    ForEach(page.parts) { part in
                        RoundedRectangle(cornerRadius: 3).fill(color(part.kind))
                            .frame(width: max(4, (proxy.size.width - gaps) * CGFloat(part.bytes) / CGFloat(max(1, page.total))))
                    }
                }
            }
            .frame(height: 10)
            // With Hide on the shares would still say how big each part is.
            .opacity(hide.masksNow ? 0 : 1)
            .accessibilityHidden(true)
            RoomWrappingRow(spacing: RoomTokens.Space.group) {
                ForEach(page.parts) { part in
                    HStack(spacing: 5) {
                        RoundedRectangle(cornerRadius: 2).fill(color(part.kind)).frame(width: 8, height: 8)
                        Text(part.kind.title)
                        RoomMaskable(RoomFormat.gb(part.bytes))
                    }
                    .font(RoomTokens.Typography.caption)
                    .foregroundStyle(RoomTokens.Ink.secondary)
                    .accessibilityElement(children: .combine)
                }
                // Beside the shares, where it is seen without scrolling.
                #if !ROOM_APP_STORE
                Button("Tools that clean themselves ›") { showingHandoffs = true }
                    .roomLink(accent)
                    .font(RoomTokens.Typography.caption.weight(.medium))
                    // The legend's own line height, so the link sits level with it.
                    .frame(height: 15)
                    .accessibilityLabel("Tools that clean themselves")
                #endif
            }
        }
    }

    @ViewBuilder private func columns(_ page: RoomDeveloperPage) -> some View {
        if width >= Self.twoColumnWidth {
            HStack(alignment: .top, spacing: RoomTokens.Space.breath2) {
                VStack(alignment: .leading, spacing: RoomTokens.Space.group) { leftColumn(page) }
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                VStack(alignment: .leading, spacing: RoomTokens.Space.group) { rightColumn(page) }
                    .frame(maxWidth: .infinity, alignment: .topLeading)
            }
        } else {
            VStack(alignment: .leading, spacing: RoomTokens.Space.group) {
                leftColumn(page)
                rightColumn(page)
            }
        }
    }

    @ViewBuilder private func leftColumn(_ page: RoomDeveloperPage) -> some View {
        section(.projects, page: page, rows: RoomDeveloperLargest.projects(model.summary, scan: model.projectScan),
                limit: Self.projectRows,
                trailing: model.report == nil && model.projectScan == nil ? nil
                    : canTick && model.projectScan?.projects.contains(where: { $0.buildBytes > 0 }) == true
                        ? "\(projectCount) found · tick to clear build folders" : "\(projectCount) found",
                empty: model.report == nil && model.projectScan == nil ? "Not read yet" : "No projects found")
        RoomDeveloperOtherSection(model: model)
        versions
    }

    @ViewBuilder private func rightColumn(_ page: RoomDeveloperPage) -> some View {
        section(.devices, page: page, rows: RoomDeveloperLargest.devices(model.devicesReport), limit: Self.sideRows,
                empty: model.devicesReport == nil ? "Not read yet" : "No virtual devices")
        section(.storage, page: page, rows: RoomDeveloperLargest.storage(model.storageReport), limit: Self.sideRows,
                empty: model.storageReport == nil ? "Not read yet" : "No tool storage")
        section(.aiTools, page: page, rows: RoomDeveloperLargest.aiTools(model.aiToolsReport), limit: Self.sideRows,
                empty: model.aiToolsReport == nil ? "Not read yet" : "No AI tool storage")
        #if !ROOM_APP_STORE
        section(.worktrees, page: page, rows: RoomDeveloperLargest.worktrees(agentWork.report), limit: Self.sideRows,
                empty: agentWork.report == nil ? "Not read yet" : "No agent worktrees",
                action: agentWork.report?.items.isEmpty == false ? ("Review…", { model.showingWorktrees = true }) : nil)
        #endif
    }

    private func head(_ title: String, bytes: Int64?, trailing: String?, action: (String, () -> Void)? = nil) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: RoomTokens.Space.inner) {
            Text(title).font(RoomTokens.Screen2.listName).foregroundStyle(RoomTokens.Ink.graphite)
            if let bytes, bytes > 0 {
                RoomMaskable(RoomFormat.gb(bytes)).font(RoomTokens.Screen2.listMeta).foregroundStyle(RoomTokens.Ink.secondary)
            }
            Spacer(minLength: RoomTokens.Space.row)
            if let trailing {
                Text(trailing).font(RoomTokens.Typography.caption).foregroundStyle(RoomTokens.Ink.tertiary)
            }
            if let action {
                Button(action.0, action: action.1).roomLink(accent).font(RoomTokens.Typography.caption)
            }
        }
        .padding(.bottom, RoomTokens.Space.tight)
        .overlay(alignment: .bottom) { Rectangle().fill(RoomTokens.Surface.line).frame(height: 1) }
        .accessibilityAddTraits(.isHeader)
    }

    private func section(_ kind: RoomDeveloperPage.Kind, page: RoomDeveloperPage, rows: [RoomDeveloperLargestRow], limit: Int,
                         trailing: String? = nil, empty: String, action: (String, () -> Void)? = nil) -> some View {
        let open = expanded.contains(kind)
        let shown = RoomDeveloperList.visible(rows, expanded: open, limit: limit)
        return VStack(alignment: .leading, spacing: 2) {
            head(kind.title, bytes: page.parts.first { $0.kind == kind }?.bytes, trailing: trailing, action: action)
            if rows.isEmpty {
                Text(empty).font(RoomTokens.Typography.caption).foregroundStyle(RoomTokens.Ink.tertiary)
                    .padding(.top, RoomTokens.Space.tight)
            }
            // Once any row has a tick, every row keeps the tick's room so icons and names line up.
            let ticking = kind == .projects && canTick && rows.contains { $0.buildBytes > 0 }
            ForEach(shown.shown) { row in
                if ticking, row.buildBytes > 0 {
                    tickRow(row, kind: kind)
                } else {
                    plainRow(row, kind: kind, reservesTick: ticking)
                }
            }
            if shown.hidden > 0 || open && rows.count > limit + 1 {
                Button(open ? "Show fewer" : "\(shown.hidden) more") {
                    if open { expanded.remove(kind) } else { expanded.insert(kind) }
                }
                .roomLink(accent)
                .font(RoomTokens.Typography.caption)
                .padding(.top, RoomTokens.Space.tight)
            }
        }
    }

    /// One name column for both sides, so their bars start in line: as wide as the column allows beside a bar and a size.
    static func nameColumn(width: CGFloat) -> CGFloat {
        let column = width >= twoColumnWidth ? (width - RoomTokens.Space.breath2) / 2 : width
        return min(RoomTokens.Developer.nameColumnMax,
                   max(RoomTokens.Developer.nameColumnMin, column - RoomTokens.Developer.besideName))
    }

    private func evidence<Leading: View>(_ row: RoomDeveloperLargestRow, kind: RoomDeveloperPage.Kind, dimmed: Bool = false,
                                         @ViewBuilder leading: @escaping () -> Leading) -> some View {
        RoomEvidenceRow(name: row.name, meta: row.meta, metaMask: row.metaMask, bytes: row.bytes, barColor: color(kind), dimmed: dimmed,
                        nameColumn: Self.nameColumn(width: width),
                        showsBar: width < Self.twoColumnWidth || width >= RoomTokens.Developer.barsBreak,
                        namesFirst: true, icon: leading)
    }

    private func plainRow(_ row: RoomDeveloperLargestRow, kind: RoomDeveloperPage.Kind, reservesTick: Bool = false) -> some View {
        evidence(row, kind: kind) {
            HStack(spacing: RoomTokens.Space.row) {
                if reservesTick { Color.clear.frame(width: RoomTokens.Screen2.tick, height: RoomTokens.Screen2.tick) }
                RoomThingIcon(path: row.path, name: row.name, fallback: row.glyph, project: row.project)
            }
        }
        .padding(.horizontal, RoomTokens.Space.row)
        .roomRowHover()
        .padding(.horizontal, -RoomTokens.Space.row)
        .contextMenu { finderItem(row.path) }
    }

    /// A project with build folders: the tick says whether they go in the review.
    private func tickRow(_ row: RoomDeveloperLargestRow, kind: RoomDeveloperPage.Kind) -> some View {
        let on = model.buildSelection.contains(row.id)
        let project = model.projectScan?.projects.first { $0.id == row.id }
        let folders = project?.buildFolders ?? []
        return Button { model.toggleBuildFolders(row.id) } label: {
            evidence(row, kind: kind, dimmed: !on) {
                HStack(spacing: RoomTokens.Space.row) {
                    RoomTick(on: on)
                    RoomThingIcon(path: row.path, name: row.name, fallback: row.glyph, project: row.project)
                }
            }
            .padding(.horizontal, RoomTokens.Space.row)
            .contentShape(Rectangle())
        }
        .buttonStyle(RoomHoverButtonStyle(cornerRadius: RoomTokens.Radius.row))
        .padding(.horizontal, -RoomTokens.Space.row)
        .disabled(model.isScanning)
        .help(hide.masksNow ? "" : ([project.map(RoomDeveloperBuildFolders.summary) ?? ""]
            + folders.map { "\($0.name)  \(RoomFormat.gb($0.bytes))" }).joined(separator: "\n"))
        .accessibilityLabel(RoomDeveloperWords.rowLabel(name: row.name,
            summary: project.map(RoomDeveloperBuildFolders.summary) ?? "", meta: row.meta, hidden: hide.masksNow))
        .accessibilityValue("\(hide.masksNow ? "size hidden" : RoomFormat.gb(row.buildBytes)) of build folders, \(on ? "chosen" : "not chosen")")
        .accessibilityAddTraits(on ? [.isSelected] : [])
        .accessibilityHint("Toggles this project's build folders in the review")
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
                head("Versions", bytes: nil, trailing: "what your projects use")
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
            Text(model.needsHomeAccess ? "Or choose single folders." : "Found on its own in your home folder.")
                .foregroundStyle(RoomTokens.Ink.secondary)
            Button("Folders…") { showingFolderPopover.toggle() }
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
            Text("to add or skip one.").foregroundStyle(RoomTokens.Ink.secondary)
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
