import AppKit
import RoomCore
import SwiftUI

/// Copy for the "Room leaves these" group.
nonisolated enum RoomCachesLeftCopy {
    static let offer = "Sort these on this Mac from their names, sizes and dates."
    static let foundNote = "Nothing here is ticked for you. Lines that start Likely or Possibly come from Apple’s on-device model and can be wrong."

    /// Why there is no offer to describe, or nil where it would only be noise.
    static func unavailable(_ availability: FolderModelAvailability) -> String? {
        switch availability {
        case .ready, .unsupported: nil
        case .turnedOff: "Turn on Apple Intelligence in System Settings to have Room describe these."
        case .notReady: "Apple Intelligence is still getting ready."
        }
    }

    static func hint(describing: Bool, done: Int, total: Int) -> String {
        describing ? "described \(done) of \(total)" : "over 50 MB each"
    }

    /// When a folder has no useful label, show the reason for keeping it once.
    static func display(_ description: FolderDescription?, hold: RoomFoundHold?) -> FolderDescription? {
        guard hold != .changed, let description else { return nil }
        if hold != nil, description.kind == .unknown, description.owner == nil,
           description.project == nil, description.explanation == nil, !description.marksDocuments { return nil }
        return description
    }

    static func source(fromModel: Bool, described: String?) -> String {
        guard fromModel else { return "From names and location." }
        let day = described.map { ", \($0)" } ?? ""
        return "Described on this Mac from names, sizes and dates\(day). It can be wrong."
    }
}

/// Folders Room has no cleanup rule for. Those that can be named as junk are listed by kind for the person to tick;
/// nothing is ever ticked for them. App data, their own files and whatever Room can't place stay where they are.
struct RoomCachesLeft: View {
    let model: RoomViewModel
    /// Whether this is the first group on the page.
    var first = false
    let groups: [RoomFoundGroup]
    var filtered = false
    /// Where this edition ticks what it lists here.
    var showOnMap: (URL) -> Void = { _ in }
    let tick: (RoomFoundRow) -> Void
    var keptUntil: (RoomFoundRow) -> Date? = { _ in nil }

    @Environment(\.roomAccent) private var accent
    @Environment(\.roomHide) private var hide
    @State private var showsAll: Set<String> = []
    @State private var open: String?
    @FocusState private var previewFocused: String?

    static let collapsedRows = 5

    private var descriptions: RoomDescribeModel { model.descriptions }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if !groups.isEmpty {
                let junk = groups.filter { $0.category != nil }
                ForEach(Array(junk.enumerated()), id: \.element.id) { index, group in
                    section(group, first: first && index == 0)
                }
                if !junk.isEmpty, descriptions.hasModelWords {
                    Text(RoomCachesLeftCopy.foundNote)
                        .font(RoomTokens.Typography.caption)
                        .foregroundStyle(RoomTokens.Ink.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, RoomTokens.Space.row)
                }
                if let left = groups.first(where: { $0.category == nil }) {
                    section(left, first: first && junk.isEmpty)
                }
                if !filtered { footer }
            }
        }
        .onAppear { descriptions.isOnScreen = true }
        .onDisappear { descriptions.isOnScreen = false }
    }

    @ViewBuilder private func section(_ group: RoomFoundGroup, first: Bool) -> some View {
        let isLeft = group.category == nil
        let expanded = filtered || showsAll.contains(group.id)
        // A ticked row never hides behind "and N more".
        let shown = expanded ? group.rows : group.rows.enumerated()
            .filter { $0.offset < Self.collapsedRows || model.found.isTicked($0.element) }.map(\.element)
        RoomCachesHead(title: group.category?.title ?? "Room leaves these", bytes: group.bytes,
                       atLeast: group.rows.contains { $0.item.isPartial },
                       hint: hint(for: group), first: first)
        ForEach(shown) { row($0, isLeft: isLeft) }
        if !filtered, expanded ? group.rows.count > Self.collapsedRows : shown.count < group.rows.count {
            Button(expanded ? "Show fewer" : "and \(group.rows.count - shown.count) more") {
                if showsAll.remove(group.id) == nil { showsAll.insert(group.id) }
            }
            .roomLink(accent)
            .font(RoomTokens.Typography.body)
            .padding(.top, RoomTokens.Space.tight)
            .accessibilityIdentifier(isLeft ? "RoomCachesLeftMore" : "RoomCachesFoundMore-\(group.id)")
        }
    }

    private func hint(for group: RoomFoundGroup) -> String {
        if group.category == nil {
            if filtered { return "" }
            return RoomCachesLeftCopy.hint(describing: descriptions.isDescribing, done: descriptions.done,
                                           total: descriptions.total)
        }
        return group.rows.contains(where: \.tickable) ? "yours to tick" : ""
    }

    private func row(_ found: RoomFoundRow, isLeft: Bool) -> some View {
        let item = found.item
        // An installer was found by its name and age, so there is nothing more to describe: pressing it shows it.
        let isInstaller = found.category == .installers
        let onMap = found.hold == .readOnly
        let previewURL = isInstaller ? item.url : nil
        let hidden = hide.masksNow
        let ticked = model.found.isTicked(found)
        let words: String?
        if found.hold == .changed { words = found.hold?.line }
        else if let app = found.openApp, found.hold == .inUse { words = "Quit \(app) to tick it" }
        else if isInstaller { words = keptUntil(found).map { RoomCleanUpList.keptNote($0) } ?? item.reason }
        else if descriptions.state(of: item) == .describing { words = "Describing…" }
        else { words = RoomCachesLeftCopy.display(descriptions.description(of: item), hold: found.hold)?.line ?? found.hold?.line }
        return HStack(spacing: RoomTokens.Space.row) {
            if found.tickable {
                Button { tick(found) } label: { RoomTick(on: ticked) }
                    .buttonStyle(.plain)
                    .disabled(!model.canEditSelection)
                    .accessibilityLabel(hidden ? "Tick this folder" : "Tick \(item.name)")
                    .accessibilityValue(ticked ? "chosen" : "not chosen")
            } else {
                // Where the other groups have a tick, so names stay in one column.
                Color.clear.frame(width: RoomTokens.Screen2.tick, height: RoomTokens.Screen2.tick)
            }
            Button {
                if !isInstaller { open = item.id } else if onMap { showOnMap(item.url) } else { reveal(item) }
            } label: {
                RoomEvidenceRow(name: item.name, meta: hidden ? "Details hidden" : words, bytes: item.bytes,
                                dimmed: !ticked, stacked: true, showsBar: false) {
                    RoomThumbnail(url: previewURL, fallback: isInstaller ? .doc : .folder)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focused($previewFocused, equals: item.id)
            .accessibilityHint(isLeft ? "Shows what Room knows about this folder. Room doesn’t remove it"
                                      : !isInstaller ? "Shows what Room knows about this folder"
                                      : onMap ? "Shows it on the Disk Map" : "Shows it in Finder")
            .popover(isPresented: Binding(get: { open == item.id }, set: { if !$0 { open = nil } }), arrowEdge: .bottom) {
                details(found)
            }
        }
        .roomQuickLook(previewURL, focusedRow: { $previewFocused.wrappedValue == item.id }) {
            if !isInstaller { Button("Show Details…") { open = item.id } }
            if onMap { Button("Show on the Disk Map") { showOnMap(item.url) } }
            Button("Show in Finder") { reveal(item) }
        }
    }

    private func details(_ row: RoomFoundRow) -> some View {
        let item = row.item
        let said = RoomCachesLeftCopy.display(descriptions.description(of: item), hold: row.hold)
        return RoomFolderDetails(item: item, description: said, described: descriptions.describedDate(of: item),
                                 loss: RoomLossLabel.of(said, descriptions.subject(of: item)), showsReclaim: true,
                                 subject: row.hold == .changed ? nil : descriptions.subject(of: item), hold: row.hold,
                                 showOnMap: row.hold == .readOnly ? { open = nil; showOnMap(item.url) } : nil)
    }

    @ViewBuilder private var footer: some View {
        if !descriptions.isDescribing, descriptions.undescribed > 0 {
            VStack(alignment: .leading, spacing: RoomTokens.Space.tight) {
                if let note = descriptions.note { Text(note) }
                if descriptions.availability == .ready {
                    HStack(alignment: .firstTextBaseline, spacing: RoomTokens.Space.inner) {
                        Text(RoomCachesLeftCopy.offer).fixedSize(horizontal: false, vertical: true)
                        Button("Sort them", action: descriptions.describe)
                            .roomLink(accent)
                            .font(RoomTokens.Typography.caption.weight(.medium))
                            .accessibilityIdentifier("RoomCachesDescribe")
                    }
                } else if let reason = RoomCachesLeftCopy.unavailable(descriptions.availability) {
                    Text(reason).fixedSize(horizontal: false, vertical: true)
                }
            }
            .font(RoomTokens.Typography.caption)
            .foregroundStyle(RoomTokens.Ink.secondary)
            .padding(.top, RoomTokens.Space.row)
        }
    }

    private func reveal(_ item: RoomLeftItem) {
        NSWorkspace.shared.activateFileViewerSelecting([item.url])
    }
}

extension RoomViewModel {
    /// The folders Clean Up sorted into groups, as they stand now.
    func foundGroups(_ folderTrash: RoomFolderTrashModel?) -> [RoomFoundGroup] {
        foundGroupsInput(folderTrash).groups()
    }

    func foundGroupsInput(_ folderTrash: RoomFolderTrashModel?) -> RoomFoundList.Input {
        let items = descriptions.items
        return .init(items: items,
                     words: Dictionary(items.compactMap { item in descriptions.description(of: item).map { (item.id, $0) } },
                                       uniquingKeysWith: { first, _ in first }),
                     subjects: Dictionary(items.compactMap { item in descriptions.subject(of: item).map { (item.id, $0) } },
                                          uniquingKeysWith: { first, _ in first }),
                     installers: installers, protected: protectedCleanUpPaths,
                     trashed: folderTrash?.trashedPaths ?? [], running: RoomRunningApp.current(), folderTrash: folderTrash)
    }
}
