import AppKit
import RoomCore
import SwiftUI

/// Copy for the "Room leaves these" group.
nonisolated enum RoomCachesLeftCopy {
    static let offer = "Describe these on this Mac from their names and sizes."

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

/// Folders Room measured and leaves where they are, each with what Room can say about it. Nothing here can be ticked.
struct RoomCachesLeft: View {
    let model: RoomViewModel
    /// Whether this is the first group on the page.
    var first = false

    @Environment(\.roomAccent) private var accent
    @Environment(\.roomHide) private var hide
    @State private var showsAll = false
    @State private var open: String?

    static let collapsedRows = 5

    private var descriptions: RoomDescribeModel { model.descriptions }

    var body: some View {
        let items = descriptions.items
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
                RoomCachesHead(title: "Room leaves these", bytes: descriptions.bytes,
                               atLeast: items.contains(where: \.isPartial),
                               hint: RoomCachesLeftCopy.hint(describing: descriptions.isDescribing,
                                                             done: descriptions.done, total: descriptions.total),
                               first: first)
                ForEach(showsAll ? items : Array(items.prefix(Self.collapsedRows))) { row($0) }
                if items.count > Self.collapsedRows {
                    Button(showsAll ? "Show fewer" : "and \(items.count - Self.collapsedRows) more") { showsAll.toggle() }
                        .roomLink(accent)
                        .font(RoomTokens.Typography.body)
                        .padding(.top, RoomTokens.Space.tight)
                        .accessibilityIdentifier("RoomCachesLeftMore")
                }
                footer
            }
            .onAppear { descriptions.isOnScreen = true }
            .onDisappear { descriptions.isOnScreen = false }
        }
    }

    private func row(_ item: RoomLeftItem) -> some View {
        let hidden = hide.masksNow
        let words = descriptions.state(of: item) == .describing ? "Describing…" : descriptions.description(of: item)?.line
        return Button {
            open = item.id
        } label: {
            RoomEvidenceRow(name: item.name, meta: hidden ? "Details hidden" : words, bytes: item.bytes,
                            dimmed: true, showsBar: false) {
                HStack(spacing: RoomTokens.Space.row) {
                    // Where the other groups have a tick, so names stay in one column.
                    Color.clear.frame(width: RoomTokens.Screen2.tick, height: RoomTokens.Screen2.tick)
                    RoomThingIcon(path: item.url.path, name: hidden ? nil : item.name, fallback: .box)
                }
            }
            .padding(.horizontal, RoomTokens.Space.row)
            .contentShape(Rectangle())
        }
        .buttonStyle(RoomHoverButtonStyle(cornerRadius: RoomTokens.Radius.row))
        .padding(.horizontal, -RoomTokens.Space.row)
        .accessibilityHint("Shows what Room knows about this folder. Room doesn’t remove it")
        .popover(isPresented: Binding(get: { open == item.id }, set: { if !$0 { open = nil } }), arrowEdge: .bottom) {
            details(item)
        }
        .contextMenu {
            Button("Show Details…") { open = item.id }
            Button("Show in Finder") { reveal(item) }
        }
    }

    private func details(_ item: RoomLeftItem) -> some View {
        RoomFolderDetails(item: item, description: descriptions.description(of: item),
                          described: descriptions.describedDate(of: item))
    }

    @ViewBuilder private var footer: some View {
        if !descriptions.isDescribing, descriptions.undescribed > 0 {
            VStack(alignment: .leading, spacing: RoomTokens.Space.tight) {
                if let note = descriptions.note { Text(note) }
                if descriptions.availability == .ready {
                    HStack(alignment: .firstTextBaseline, spacing: RoomTokens.Space.inner) {
                        Text(RoomCachesLeftCopy.offer).fixedSize(horizontal: false, vertical: true)
                        Button("Describe", action: descriptions.describe)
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
