import AppKit
import RoomCore
import SwiftUI

/// Copy for the "Room leaves these" group.
nonisolated enum RoomCachesLeftCopy {
    static let offer = "Sort these on this Mac from their names and sizes."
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

    static func source(fromModel: Bool, described: String?) -> String {
        guard fromModel else { return "From the folder’s name and place." }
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
    /// Nil in the App Store edition, which names the groups and offers no tick.
    var folderTrash: RoomFolderTrashModel? = nil
    var moved: (FolderTrashReceipt) -> Void = { _ in }

    @Environment(\.roomAccent) private var accent
    @Environment(\.roomHide) private var hide
    @State private var showsAll: Set<String> = []
    @State private var open: String?
    @State private var review: RoomFolderTrashModel.Review?

    static let collapsedRows = 5

    private var descriptions: RoomDescribeModel { model.descriptions }

    private var groups: [RoomFoundGroup] { model.foundGroups(folderTrash) }

    var body: some View {
        let groups = groups
        VStack(alignment: .leading, spacing: 2) {
            if !groups.isEmpty {
                let junk = groups.filter { $0.category != nil }
                ForEach(Array(junk.enumerated()), id: \.element.id) { index, group in
                    section(group, first: first && index == 0)
                }
                if !junk.isEmpty { junkFooter(groups) }
                if let left = groups.first(where: { $0.category == nil }) {
                    section(left, first: first && junk.isEmpty)
                }
                footer
            }
        }
        .onAppear { descriptions.isOnScreen = true }
        .onDisappear { descriptions.isOnScreen = false }
        .onChange(of: Set(groups.flatMap(\.rows).filter(\.tickable).map(\.id))) { _, tickable in model.found.keep(tickable) }
        .sheet(item: $review) { review in
            if let folderTrash {
                // Asked again at the move: an app may have been opened, or a folder re-sorted, since the tick.
                RoomFolderReviewSheet(review: review, model: folderTrash, stillAllowed: {
                    RoomFoundList.stillTickable(review.requests.map(\.url), in: self.groups)
                }) { receipt in
                    guard let receipt, receipt.movedCount > 0 else { return }
                    model.found.clear()
                    moved(receipt)
                }
            }
        }
    }

    @ViewBuilder private func section(_ group: RoomFoundGroup, first: Bool) -> some View {
        let isLeft = group.category == nil
        let expanded = showsAll.contains(group.id)
        // A ticked row never hides behind "and N more".
        let shown = expanded ? group.rows : group.rows.enumerated()
            .filter { $0.offset < Self.collapsedRows || model.found.isTicked($0.element) }.map(\.element)
        RoomCachesHead(title: group.category?.title ?? "Room leaves these", bytes: group.bytes,
                       atLeast: group.rows.contains { $0.item.isPartial },
                       hint: hint(for: group), first: first)
        ForEach(shown) { row($0, isLeft: isLeft) }
        if expanded ? group.rows.count > Self.collapsedRows : shown.count < group.rows.count {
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
            return RoomCachesLeftCopy.hint(describing: descriptions.isDescribing, done: descriptions.done,
                                           total: descriptions.total)
        }
        return group.rows.contains(where: \.tickable) ? "yours to tick" : ""
    }

    private func row(_ found: RoomFoundRow, isLeft: Bool) -> some View {
        let item = found.item
        // An installer was found by its name and age, so there is nothing more to describe: pressing it shows it.
        let isInstaller = found.category == .installers
        let hidden = hide.masksNow
        let ticked = model.found.isTicked(found)
        let words = found.openApp.map { "Quit \($0) to tick it" }
            ?? (isInstaller ? item.reason
                : descriptions.state(of: item) == .describing ? "Describing…" : descriptions.description(of: item)?.line)
        return HStack(spacing: RoomTokens.Space.row) {
            if found.tickable {
                Button { model.found.toggle(found) } label: { RoomTick(on: ticked) }
                    .buttonStyle(.plain)
                    .disabled(!model.canEditSelection)
                    .accessibilityLabel(hidden ? "Tick this folder" : "Tick \(item.name)")
                    .accessibilityValue(ticked ? "chosen" : "not chosen")
            } else {
                // Where the other groups have a tick, so names stay in one column.
                Color.clear.frame(width: RoomTokens.Screen2.tick, height: RoomTokens.Screen2.tick)
            }
            Button {
                if isInstaller { reveal(item) } else { open = item.id }
            } label: {
                RoomEvidenceRow(name: item.name, meta: hidden ? "Details hidden" : words, bytes: item.bytes,
                                dimmed: !ticked, showsBar: false) {
                    RoomThingIcon(path: item.url.path, name: hidden ? nil : item.name, fallback: .box)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint(isLeft ? "Shows what Room knows about this folder. Room doesn’t remove it"
                                      : isInstaller ? "Shows it in Finder" : "Shows what Room knows about this folder")
            .popover(isPresented: Binding(get: { open == item.id }, set: { if !$0 { open = nil } }), arrowEdge: .bottom) {
                details(item)
            }
        }
        .contextMenu {
            if !isInstaller { Button("Show Details…") { open = item.id } }
            Button("Show in Finder") { reveal(item) }
        }
    }

    private func junkFooter(_ groups: [RoomFoundGroup]) -> some View {
        let chosen = model.found.chosen(in: groups)
        return VStack(alignment: .leading, spacing: RoomTokens.Space.tight) {
            if descriptions.hasModelWords {
                Text(RoomCachesLeftCopy.foundNote).fixedSize(horizontal: false, vertical: true)
            }
            if !chosen.isEmpty {
                let bytes = chosen.reduce(Int64(0)) { $0 + $1.item.bytes }
                Button(hide.masksNow ? "Review ticked folders…" : "Review \(chosen.count) ticked, \(RoomFormat.gb(bytes))…") {
                    review = folderTrash?.review(found: chosen.map { (url: $0.item.url, name: $0.item.name, bytes: $0.item.bytes) })
                }
                .roomLink(accent)
                .font(RoomTokens.Typography.body.weight(.medium))
                .disabled(folderTrash?.canMove != true || !model.canEditSelection)
                .accessibilityIdentifier("RoomCachesReviewFound")
            }
        }
        .font(RoomTokens.Typography.caption)
        .foregroundStyle(RoomTokens.Ink.secondary)
        .padding(.top, RoomTokens.Space.row)
    }

    private func details(_ item: RoomLeftItem) -> some View {
        let said = descriptions.description(of: item)
        return RoomFolderDetails(item: item, description: said, described: descriptions.describedDate(of: item),
                                 loss: RoomLossLabel.of(said, descriptions.subject(of: item)))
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
    /// The folders Caches sorted into groups, as they stand now: used by Caches and by the plan toward a goal.
    func foundGroups(_ folderTrash: RoomFolderTrashModel?) -> [RoomFoundGroup] {
        // What was moved from here is gone until it is put back.
        let trashed = folderTrash?.trashedPaths ?? []
        func present(_ item: RoomLeftItem) -> Bool {
            !trashed.contains(item.url.standardizedFileURL.path) || FileManager.default.fileExists(atPath: item.url.path)
        }
        let items = descriptions.items.filter(present)
        let running = NSWorkspace.shared.runningApplications.compactMap { app in
            app.bundleIdentifier.map { RoomRunningApp(bundleID: $0, name: app.localizedName ?? $0) }
        }
        return RoomFoundList.make(items: items, words: { descriptions.description(of: $0) },
                                  subject: { descriptions.subject(of: $0) },
                                  installers: installers.filter(present),
                                  protected: protectedSources.map(\.path), running: running,
                                  canMove: folderTrash != nil && RoomFolderTrashModel.isAvailable,
                                  movable: { folderTrash?.protection(for: $0) == nil })
    }
}
