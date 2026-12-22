#if !ROOM_APP_STORE
import AppKit
import RoomCore
import SwiftUI

/// Developer's Worktrees list: a row is a worktree, its tick is for the builds in it.
struct RoomDeveloperWorktreeList: View {
    @Bindable var model: RoomDeveloperModel
    @Binding var query: String
    /// The list's width, which decides the name column and whether there is room for bars.
    let width: CGFloat
    /// Whether the ticked sizes need a decimal to add up to the review's figure.
    let precise: Bool
    @Environment(\.roomHide) private var hide
    @Environment(\.roomAccent) private var accent

    private typealias Rows = RoomWorktreeBuildRows

    var body: some View {
        let all = model.worktreeRows
        let filter = hide.masksNow ? "" : query.trimmingCharacters(in: .whitespacesAndNewlines)
        let rows = Rows.matching(all, filter)
        let empty = all.ready.isEmpty && all.none.isEmpty && all.unchecked.isEmpty
        let field = hide.masksNow || empty ? nil :
            AnyView(RoomInventoryFilter(title: RoomDeveloperPage.Kind.worktrees.title, query: $query,
                                        identifier: "RoomDeveloperFilter"))
        let selection = model.worktreeSelection
        RoomListPane(title: RoomDeveloperPage.Kind.worktrees.title, heading: field) {
            HStack(spacing: RoomTokens.Space.inner) {
                if Rows.offersKeepDependencies(all.ready) { RoomKeepDependenciesToggle(model: model) }
                Button("Review worktrees ›") { model.showingWorktrees = true }.roomLink(accent)
            }
        } rows: {
            if rows.ready.isEmpty && rows.none.isEmpty && rows.unchecked.isEmpty {
                Text(filter.isEmpty ? "Nothing here." : "No matches").font(RoomTokens.Typography.body)
                    .foregroundStyle(RoomTokens.Ink.secondary)
                    .padding(.top, RoomTokens.Space.row)
            }
            ForEach(rows.ready) { tickRow($0, on: selection.contains($0.id)) }
            if !rows.none.isEmpty {
                RoomListPart(title: "No builds to move").padding(.top, RoomTokens.Space.group)
                ForEach(rows.none) { plainRow($0) }
            }
            if !rows.unchecked.isEmpty {
                RoomListPart(title: "Not checked").padding(.top, RoomTokens.Space.group)
                ForEach(rows.unchecked) { plainRow($0) }
            }
        }
    }

    private func tickRow(_ row: Rows.Row, on: Bool) -> some View {
        let lock = Rows.lockReason(row)
        let shown = Rows.shown(row, precise: on && precise)
        return RoomTickRow { model.toggleWorktree(row.id) } label: {
            evidence(shown, going: on ? RoomDeveloperPresentation.sum(row.movable.map(\.bytes)) : 0) {
                if lock != nil {
                    Image(systemName: "lock").foregroundStyle(RoomTokens.Ink.secondary)
                        .frame(width: RoomTokens.Screen2.tick)
                } else {
                    RoomTick(on: on)
                }
            }
        }
        .disabled(model.isScanning || lock != nil)
        // With Hide on the list of folders goes, but a lock still says why it is there.
        .help(hide.masksNow ? lock ?? "" : Rows.help(row, hidden: false))
        .accessibilityLabel(Rows.label(shown, on: on, hidden: hide.masksNow))
        .accessibilityAddTraits(on ? [.isSelected] : [])
        .accessibilityHint(lock == nil ? "Toggles this worktree's build folders in the review"
                           : hide.masksNow ? lock ?? "" : "")
        .contextMenu { finderItems(row) }
    }

    private func plainRow(_ row: Rows.Row) -> some View {
        evidence(row, going: 0) {
            // Where the others have a tick, so the names line up.
            Color.clear.frame(width: RoomTokens.Screen2.tick, height: RoomTokens.Screen2.tick)
        }
        .padding(.horizontal, RoomTokens.Space.row)
        .roomRowHover()
        .padding(.horizontal, -RoomTokens.Space.row)
        .help(Rows.help(row, hidden: hide.masksNow))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Rows.label(row, on: false, hidden: hide.masksNow))
        .contextMenu { finderItems(row) }
    }

    private func evidence<Mark: View>(_ row: Rows.Row, going: Int64, @ViewBuilder mark: @escaping () -> Mark) -> some View {
        RoomEvidenceRow(name: row.name, meta: row.meta, metaMask: row.metaMask, bytes: row.bytes,
                        value: row.partial ? RoomFormat.lowerBound(row.bytes) : nil,
                        barColor: RoomDeveloperPage.Kind.worktrees.color, dimmed: row.unchecked, going: going,
                        nameColumn: RoomDeveloperView.nameColumn(width: width, most: RoomTokens.Developer.worktreeNameColumnMax),
                        showsBar: width >= RoomTokens.Developer.barsBreak, namesFirst: true) {
            HStack(spacing: RoomTokens.Space.row) {
                mark()
                RoomThingIcon(path: row.id, name: row.name, fallback: .branch, project: false)
            }
        }
    }

    @ViewBuilder private func finderItems(_ row: Rows.Row) -> some View {
        Button("Show in Finder") { reveal(URL(fileURLWithPath: row.id)) }
        ForEach(Array((row.movable + row.held.map(\.build)).enumerated()), id: \.element.id) { index, build in
            Button("Show \(hide.masksNow ? "folder \(index + 1)" : build.name) in Finder") { reveal(build.url) }
        }
    }

    private func reveal(_ url: URL) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
}
#endif
