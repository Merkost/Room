import RoomCore
import SwiftUI

/// One big thing, as the list beside the map shows it.
struct RoomDiskThing: Identifiable, Equatable {
    let room: RoomMapSelection.Room
    let url: URL?
    /// How long nothing in it has changed, where Room knows, else the folder it is in.
    let note: String?
    let noteIsName: Bool
    let isFolder: Bool
    let canStepInside: Bool
    let tickable: Bool
    var id: String { room.path }
}

/// The biggest things in what the map shows. The person's own can be ticked right here, however deep they sit. Projects
/// and what apps keep come after, and open on the map.
struct RoomDiskList<Trailing: View>: View {
    let title: String
    var masksTitle = false
    var tabs: [RoomListTab] = []
    let things: [RoomDiskThing]
    /// False where this edition can only show them.
    let ticks: Bool
    let selection: RoomMapSelection
    let toggle: (RoomDiskThing) -> Void
    let open: (RoomDiskThing) -> Void
    let reveal: (RoomDiskThing) -> Void
    var pin: ((RoomDiskThing) -> Void)?
    let glance: RoomDiskGlance
    @ViewBuilder let trailing: () -> Trailing
    @Environment(\.roomHide) private var hide

    var body: some View {
        let own = ticks ? things.filter(\.tickable) : things, kept = ticks ? things.filter { !$0.tickable } : []
        RoomListPane(title: masksTitle && hide.masksNow ? "This folder" : title, tabs: tabs, trailing: trailing) {
            if things.isEmpty {
                Text("Nothing here stands out.").font(RoomTokens.Typography.body).foregroundStyle(RoomTokens.Ink.secondary)
                    .padding(.top, RoomTokens.Space.row)
            }
            ForEach(own) { row($0) }
            if !kept.isEmpty {
                RoomListPart(title: "Projects and app data").padding(.top, own.isEmpty ? RoomTokens.Space.tight : RoomTokens.Space.group)
                ForEach(kept) { row($0) }
            }
        }
    }

    private func row(_ thing: RoomDiskThing) -> some View {
        RoomDiskListRow(thing: thing, on: selection.contains(thing.id) || selection.isCovered(thing.id),
                        covered: selection.isCovered(thing.id),
                        toggle: { toggle(thing) }, open: { open(thing) }, reveal: { reveal(thing) },
                        pin: pin.map { pin in { pin(thing) } })
            .onHover { inside in
                if inside { glance.thing = thing.room } else if glance.thing == thing.room { glance.thing = nil }
            }
    }
}

private struct RoomDiskListRow: View {
    let thing: RoomDiskThing
    let on: Bool
    /// It goes with a folder that is ticked, so it has no tick of its own.
    let covered: Bool
    let toggle: () -> Void
    let open: () -> Void
    let reveal: () -> Void
    let pin: (() -> Void)?
    @Environment(\.roomHide) private var hide
    @State private var hovering = false
    @State private var cloud: CloudDownloadStatus?
    @FocusState private var previewFocused: Bool

    /// iCloud status is text, so it reads the same without color and with VoiceOver.
    private var meta: String? { cloud?.words ?? thing.note }
    private var metaMask: RoomMaskKind? { cloud == nil && thing.noteIsName ? .name : nil }

    var body: some View {
        let url = thing.isFolder ? nil : thing.url
        ZStack(alignment: .trailing) {
            Button(action: act) {
                RoomEvidenceRow(name: thing.room.name, meta: meta, metaMask: metaMask,
                                bytes: thing.room.bytes, showsBar: false) {
                    HStack(spacing: RoomTokens.Space.row) {
                        if thing.tickable {
                            RoomTick(on: on)
                        }
                        RoomThumbnail(url: url, fallback: thing.isFolder ? .folder : .doc)
                    }
                }
                .padding(.horizontal, RoomTokens.Space.row)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focused($previewFocused)
            .disabled(covered)
            .accessibilityLabel(hide.masksNow ? ["Item, name hidden", cloud?.words].compactMap { $0 }.joined(separator: ", ")
                                              : [thing.room.name, meta].compactMap { $0 }.joined(separator: ", "))
            .accessibilityValue(hide.masksNow ? "size hidden" : RoomFormat.gb(thing.room.bytes))
            .accessibilityAddTraits(on ? [.isSelected] : [])
            .accessibilityHint(thing.tickable ? "" : thing.canStepInside ? "Opens it on the map" : "Shows it in Finder")
            Button(action: reveal) {
                Image(systemName: "magnifyingglass").font(RoomTokens.Typography.caption).foregroundStyle(RoomTokens.Ink.secondary)
                    .frame(width: RoomTokens.Control.height, height: RoomTokens.Control.height)
                    .background(RoomTokens.Surface.hover, in: .circle)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.trailing, RoomTokens.ListPane.besideSize)
            .opacity(hovering && !hide.masksNow ? 1 : 0)
            .disabled(hide.masksNow)
            .help("Show in Finder")
            .accessibilityLabel("Show in Finder")
        }
        .background(RoomTokens.Surface.hover.opacity(hovering ? 1 : 0), in: .rect(cornerRadius: RoomTokens.Radius.row))
        .padding(.horizontal, -RoomTokens.Space.row)
        .onHover { hovering = $0 }
        .help(hide.masksNow ? "" : thing.url.map { ($0.path as NSString).abbreviatingWithTildeInPath } ?? "")
        .roomQuickLook(url, focusedRow: { $previewFocused.wrappedValue }) {
            if thing.canStepInside { Button("Open", action: open) }
            Button("Show in Finder", action: reveal).disabled(hide.masksNow)
            if cloud == .removable {
                Button("Remove Download in Finder…", action: reveal)
                    .disabled(hide.masksNow)
                    .help("Finder shows the file. Control-click it and choose Remove Download. It stays in iCloud.")
            }
            if let pin, thing.canStepInside { Button("Pin", action: pin) }
        }
        .task(id: url) {
            guard let url else { cloud = nil; return }
            let status = await CloudDownloadStatus.read(url)
            if !Task.isCancelled { cloud = status }
        }
    }

    private func act() {
        if thing.tickable { toggle() } else if thing.canStepInside { open() } else { reveal() }
    }
}
