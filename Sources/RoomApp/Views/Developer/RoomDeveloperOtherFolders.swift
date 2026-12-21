import AppKit
import RoomCore
import SwiftUI

/// Copy for Developer's large folders that no rule covers.
nonisolated enum RoomDeveloperOtherCopy {
    static let title = "Other large folders"
    static let offer = "Large folders in your projects and home that Room’s rules don’t cover. Room can find them and say what they are."
    static let looking = "Looking for other large folders"
    static let none = "No other large folders found."
    static let partial = "The search reached a limit, so some may be missing."
    static let stays = "Room only describes these. It doesn’t remove them."
    static let home = "Hidden folders in your home"
    static let unknownProjects = "Looks like a project Room doesn’t know"

    static func progress(looking isLooking: Bool, preparing: Bool, done: Int, total: Int, folders: Int) -> String {
        if isLooking { return looking }
        if preparing { return "Looking inside \(folders) \(folders == 1 ? "folder" : "folders")" }
        return "Describing \(min(done + 1, total)) of \(total)"
    }
}

/// The other large folders as the page lists them: each project's, then home's, then projects of unknown kinds.
nonisolated struct RoomDeveloperOtherGroup: Identifiable, Equatable {
    let id: String
    let title: String
    /// The title is a project's name, which Hide masks.
    var titleIsName = false
    let folders: [DeveloperOtherFolders.Folder]

    var bytes: Int64 { folders.reduce(0) { $0 + $1.bytes } }

    /// `folders` come largest first and keep that order; the project holding the most comes first.
    static func make(_ folders: [DeveloperOtherFolders.Folder]) -> [RoomDeveloperOtherGroup] {
        let held: [DeveloperOtherFolders.Folder] = folders.filter { $0.place == .projectFolder }
        let byProject: [String: [DeveloperOtherFolders.Folder]] = Dictionary(grouping: held) { $0.project?.path ?? "" }
        var groups: [RoomDeveloperOtherGroup] = byProject.map { path, folders in
            RoomDeveloperOtherGroup(id: "project:" + path, title: (path as NSString).lastPathComponent,
                                    titleIsName: true, folders: folders)
        }
        groups.sort { first, second in
            first.bytes == second.bytes ? first.id < second.id : first.bytes > second.bytes
        }
        groups.append(RoomDeveloperOtherGroup(id: "home", title: RoomDeveloperOtherCopy.home,
                                              folders: folders.filter { $0.place == .homeData }))
        groups.append(RoomDeveloperOtherGroup(id: "unknown", title: RoomDeveloperOtherCopy.unknownProjects,
                                              folders: folders.filter { $0.place == .unknownProject }))
        return groups.filter { !$0.folders.isEmpty }
    }
}

/// Large folders no rule says anything about, each with what Room can say about it. Nothing here can be ticked, and
/// the one control only finds and describes them.
struct RoomDeveloperOtherSection: View {
    let model: RoomDeveloperModel

    @Environment(\.roomAccent) private var accent
    @Environment(\.roomHide) private var hide
    @State private var expanded: Set<String> = []
    @State private var open: String?

    /// Rows a group shows before "N more".
    static let groupRows = 4

    private var descriptions: RoomDescribeModel { model.otherDescriptions }
    private var isBusy: Bool { model.isLookingForOthers || descriptions.isBusy }

    var body: some View {
        if model.canDescribeOthers || model.otherFolders != nil || model.isLookingForOthers {
            VStack(alignment: .leading, spacing: 2) {
                head
                if let found = model.otherFolders {
                    if found.folders.isEmpty { caption(RoomDeveloperOtherCopy.none) }
                    ForEach(RoomDeveloperOtherGroup.make(found.folders)) { group($0) }
                    if found.partial { caption(RoomDeveloperOtherCopy.partial) }
                }
                footer
            }
            .onAppear { descriptions.isOnScreen = true }
            .onDisappear { descriptions.isOnScreen = false }
        }
    }

    private var head: some View {
        let folders = model.otherFolders?.folders ?? []
        let bytes = folders.reduce(Int64(0)) { $0 + $1.bytes }
        let atLeast = folders.contains(where: \.partial)
        return HStack(alignment: .firstTextBaseline, spacing: RoomTokens.Space.inner) {
            Text(RoomDeveloperOtherCopy.title).font(RoomTokens.Screen2.listName).foregroundStyle(RoomTokens.Ink.graphite)
            if bytes > 0 {
                RoomMaskable(atLeast ? RoomFormat.lowerBound(RoomFormat.gb(bytes)) : RoomFormat.gb(bytes))
                    .font(RoomTokens.Screen2.listMeta).foregroundStyle(RoomTokens.Ink.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(.bottom, RoomTokens.Space.tight)
        .overlay(alignment: .bottom) { Rectangle().fill(RoomTokens.Surface.line).frame(height: 1) }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder private func group(_ group: RoomDeveloperOtherGroup) -> some View {
        Group {
            if group.titleIsName { RoomMaskable(group.title, kind: .name) } else { Text(group.title) }
        }
        .font(RoomTokens.Screen2.groupLabel)
        .foregroundStyle(RoomTokens.Ink.tertiary)
        .padding(.top, RoomTokens.Space.row)
        .accessibilityAddTraits(.isHeader)
        let shown = RoomDeveloperList.visible(group.folders, expanded: expanded.contains(group.id), limit: Self.groupRows)
        ForEach(shown.shown) { row($0) }
        if shown.hidden > 0 || expanded.contains(group.id) && group.folders.count > Self.groupRows + 1 {
            Button(expanded.contains(group.id) ? "Show fewer" : "\(shown.hidden) more") {
                if expanded.remove(group.id) == nil { expanded.insert(group.id) }
            }
            .roomLink(accent)
            .font(RoomTokens.Typography.caption)
            .padding(.top, RoomTokens.Space.tight)
        }
    }

    private func row(_ folder: DeveloperOtherFolders.Folder) -> some View {
        let item = RoomLeftItem(other: folder)
        let hidden = hide.masksNow
        let words = descriptions.state(of: item) == .describing ? "Describing…" : descriptions.words(at: item.id)?.line
        // A folder in a project reads by its name; one on its own needs to say where it is.
        let name = folder.place == .unknownProject ? RoomFolderDetails.path(folder.url) : item.name
        return Button { open = folder.id } label: {
            RoomEvidenceRow(name: name, meta: hidden ? "Details hidden" : words, bytes: folder.bytes,
                            value: folder.partial ? RoomFormat.lowerBound(RoomFormat.gb(folder.bytes)) : nil,
                            dimmed: true, showsBar: false) {
                RoomThingIcon(path: nil, fallback: .folder)
            }
            .padding(.horizontal, RoomTokens.Space.row)
            .contentShape(Rectangle())
        }
        .buttonStyle(RoomHoverButtonStyle(cornerRadius: RoomTokens.Radius.row))
        .padding(.horizontal, -RoomTokens.Space.row)
        // A narrow column cuts the line off; the pointer still gets all of it.
        .help(hidden ? "" : words ?? "")
        .accessibilityHint("Shows what Room knows about this folder. Room doesn’t remove it")
        .popover(isPresented: Binding(get: { open == folder.id }, set: { if !$0 { open = nil } }), arrowEdge: .bottom) {
            RoomFolderDetails(item: item, description: descriptions.words(at: item.id),
                              described: descriptions.describedDate(of: item), subject: descriptions.subject(of: item))
        }
        .contextMenu {
            Button("Show Details…") { open = folder.id }
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([folder.url]) }
        }
    }

    @ViewBuilder private var footer: some View {
        let found = model.otherFolders?.folders
        VStack(alignment: .leading, spacing: RoomTokens.Space.tight) {
            if isBusy {
                line(RoomDeveloperOtherCopy.progress(looking: model.isLookingForOthers,
                        preparing: descriptions.isPreparing, done: descriptions.done, total: descriptions.total,
                        folders: descriptions.items.count),
                     action: "Stop", identifier: "RoomDeveloperStopDescribing", perform: model.stopDescribingOthers)
                    .monospacedDigit()
            } else if let found {
                if let note = descriptions.note { Text(note) }
                if !found.isEmpty {
                    // Nothing held means a run was stopped before it looked inside.
                    if descriptions.items.isEmpty || descriptions.availability == .ready && descriptions.undescribed > 0 {
                        describeLine(RoomCachesLeftCopy.offer)
                    } else if let reason = RoomCachesLeftCopy.unavailable(descriptions.availability) {
                        Text(reason)
                    }
                    Text(RoomDeveloperOtherCopy.stays).foregroundStyle(RoomTokens.Ink.tertiary)
                }
            } else {
                describeLine(RoomDeveloperOtherCopy.offer)
            }
        }
        .font(RoomTokens.Typography.caption)
        .foregroundStyle(RoomTokens.Ink.secondary)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.top, RoomTokens.Space.tight)
    }

    private func describeLine(_ text: String) -> some View {
        line(text, action: "Describe", identifier: "RoomDeveloperDescribe", perform: model.describeOthers)
    }

    private func line(_ text: String, action: String, identifier: String, perform: @escaping () -> Void) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: RoomTokens.Space.inner) {
            Text(text)
            Button(action, action: perform)
                .roomLink(accent)
                .font(RoomTokens.Typography.caption.weight(.medium))
                .accessibilityLabel(action == "Stop" ? "Stop describing" : action)
                .accessibilityIdentifier(identifier)
        }
    }

    private func caption(_ text: String) -> some View {
        Text(text).font(RoomTokens.Typography.caption).foregroundStyle(RoomTokens.Ink.tertiary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, RoomTokens.Space.tight)
    }
}
