import RoomCore
import SwiftUI

struct RoomDiskFindField: View {
    @Bindable var find: RoomMapFindState
    let covered: Bool
    let close: () -> Void
    let open: (RoomMapSearch.Item) -> Void

    var body: some View {
        RoomFindField(title: find.scope.isEmpty ? "Find in Disk Map" : "Find in this folder",
                      prefix: "RoomDiskMap", text: $find.query.text, covered: covered, close: close,
                      move: find.move, submit: { if let item = find.chosen { open(item) } })
    }
}

/// The dots show the share of each room that matches. A tile narrows the
/// list without touching the selection in the map behind Find.
struct RoomDiskFindResults: View {
    @Bindable var find: RoomMapFindState
    let level: RoomTreeNode
    let rooms: [RoomDiskRoom]
    let covered: Bool
    let open: (RoomMapSearch.Item) -> Void
    let reveal: ((RoomMapSearch.Item) -> Void)?
    @Environment(\.roomAccent) private var accent
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var glance = RoomDiskGlance()
    @State private var hovered: RoomMapSearch.Item?

    var body: some View {
        let request = find.request(tiles: rooms.map(\.id))
        GeometryReader { area in
            let gap = RoomTokens.Space.breath2
            let width = max(RoomTokens.ListPane.mapListMin, area.size.width * (1 - RoomTokens.ListPane.mapShare) - gap)
            HStack(alignment: .top, spacing: gap) {
                RoomDiskRoomsView(level: level.relativePath, transition: .identity, rooms: rooms,
                                  picked: find.query.tile, spotlight: hovered?.tile ?? find.chosen?.tile,
                                  selection: RoomMapSelection(), going: [:], about: find.shown?.shares ?? [:],
                                  glance: glance, ticksAvailable: false, pick: find.pickTile, toggle: { _ in },
                                  stepInside: { path, _ in find.search(in: path) })
                VStack(alignment: .leading, spacing: RoomTokens.Space.row) {
                    tools
                    if let result = find.shown {
                        if result.items.isEmpty { empty }
                        else { list(result.items) }
                    }
                }
                .frame(width: width, alignment: .leading)
            }
        }
        .disabled(covered)
        .task(id: request) {
            hovered = nil
            await find.update(request, level: level)
        }
    }

    private var count: String {
        guard let count = find.shown?.items.count else { return "Searching…" }
        return Self.words(count)
    }

    private static func words(_ count: Int) -> String {
        if count == 0 { return "No matches" }
        return count == 1 ? "1 match" : "\(count.formatted()) matches"
    }

    private var filterLabel: String {
        let query = find.query
        if query.minimum == .any { return query.content.rawValue }
        if query.content == .all { return query.minimum.title }
        return query.content.rawValue + " · " + query.minimum.title
    }

    private var tools: some View {
        VStack(alignment: .leading, spacing: RoomTokens.Space.row) {
            HStack(spacing: RoomTokens.Space.row) {
                Text(count).font(RoomTokens.Screen2.figure)
                    .lineLimit(1)
                    .accessibilityAddTraits(.updatesFrequently)
                    .accessibilityIdentifier("RoomDiskMapFindCount")
                    // Focus stays in the field while typing, so say what the search found.
                    .onChange(of: find.results?.items.count) { _, found in
                        if let found { AccessibilityNotification.Announcement(Self.words(found)).post() }
                    }
                Spacer(minLength: 0)
                Menu {
                    Picker("Show", selection: $find.query.content) {
                        ForEach(RoomMapSearch.Content.allCases, id: \.self) { choice in
                            Text(choice.rawValue).tag(choice)
                        }
                    }
                    .pickerStyle(.inline)
                    Divider()
                    Picker("Minimum size", selection: $find.query.minimum) {
                        ForEach(RoomMapSearch.Minimum.allCases, id: \.self) { size in
                            Text(size.title).tag(size)
                        }
                    }
                    .pickerStyle(.inline)
                    if find.query.narrowed {
                        Divider()
                        Button("Clear filters", action: find.clearFilters)
                    }
                } label: { Text(filterLabel) }
                .roomDropdown()
                .fixedSize()
                .accessibilityLabel("Filter matches")
                .accessibilityValue(filterLabel)
                .accessibilityIdentifier("RoomDiskMapFindFilter")
            }
            if let tile = rooms.first(where: { $0.id == find.query.tile }) {
                Button { find.pickTile(tile.id) } label: {
                    HStack(spacing: RoomTokens.Space.tight) {
                        Text(tile.room.name).lineLimit(1).truncationMode(.middle)
                        Image(systemName: "xmark.circle.fill")
                    }
                }
                .roomLink(accent)
                .accessibilityLabel("Remove filter for \(tile.room.name)")
                .accessibilityIdentifier("RoomDiskMapFindRemoveTile")
            }
        }
    }

    private var empty: some View {
        VStack(alignment: .leading, spacing: RoomTokens.Space.row) {
            if find.query.narrowed {
                Button("Clear filters", action: find.clearFilters).roomLink(accent)
            } else if !find.scope.isEmpty {
                Button("Search whole map") { find.search(in: "") }.roomLink(accent)
            } else if !find.query.text.isEmpty {
                Button("Clear search") { find.query.text = "" }.roomLink(accent)
            } else {
                Text("No individual names in this scan.")
                    .font(RoomTokens.Typography.body)
                    .foregroundStyle(RoomTokens.Ink.secondary)
            }
        }
        .accessibilityIdentifier("RoomDiskMapFindEmpty")
    }

    private func list(_ items: [RoomMapSearch.Item]) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(items) { item in
                        row(item)
                            .id(item.id)
                    }
                }
            }
            .onChange(of: find.highlight, initial: true) { _, id in
                if let id { proxy.scrollTo(id) }
            }
            // Arrow keys move the highlight without moving VoiceOver, so say what Return would open.
            .onChange(of: find.cursor) { _, id in
                guard let id, let item = find.results?.items.first(where: { $0.id == id }) else { return }
                let size = RoomFormat.gb(item.bytes, partial: item.partial)
                AccessibilityNotification.Announcement("\(item.name), \(item.parent), \(size)").post()
            }
        }
    }

    private func row(_ item: RoomMapSearch.Item) -> some View {
        let size = RoomFormat.gb(item.bytes, partial: item.partial)
        let selected = find.highlight == item.id
        let glyph = item.isDirectory ? RoomGlyph.folder : item.kind.map { RoomOverviewFloorPlan.glyph($0.rawValue) } ?? .doc
        let color = item.kind.flatMap { RoomTokens.Kind(rawValue: $0.rawValue) }?.mark ?? RoomTokens.Ink.secondary
        return HStack(spacing: RoomTokens.Space.row) {
            Button { open(item) } label: {
                HStack(spacing: RoomTokens.Space.row) {
                    RoomGlyphView(glyph: glyph, size: 16, weight: 1.5).foregroundStyle(color)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: item.name)
                            .font(RoomTokens.Screen2.listName)
                            .foregroundStyle(RoomTokens.Ink.graphite)
                        Text(verbatim: item.parent)
                            .font(RoomTokens.Screen2.listMeta)
                            .foregroundStyle(RoomTokens.Ink.secondary)
                    }
                    .lineLimit(1)
                    .truncationMode(.middle)
                    Spacer(minLength: 0)
                    Text(size)
                        .font(RoomTokens.Screen2.listValue)
                        .fixedSize()
                }
                .contentShape(Rectangle())
            }
            .accessibilityLabel("\(item.name), \(item.parent), \(size)")
            .accessibilityHint(item.opens ? "Open folder on the map" : "Select on the map")
            .accessibilityAddTraits(selected ? .isSelected : [])
            .help(item.id)
            if let reveal {
                Button { reveal(item) } label: {
                    Image(systemName: "arrow.up.forward")
                        .frame(width: RoomTokens.Control.height, height: RoomTokens.Control.height)
                        .contentShape(Rectangle())
                }
                .foregroundStyle(RoomTokens.Ink.secondary)
                .accessibilityLabel("Show \(item.name) in Finder")
                .help("Show in Finder")
            }
        }
        .buttonStyle(.plain)
        .padding(.vertical, RoomTokens.Space.row)
        .padding(.horizontal, RoomTokens.Space.row)
        .background(selected ? RoomTokens.Surface.group : RoomTokens.Surface.hover.opacity(hovered?.id == item.id ? 1 : 0),
                    in: RoundedRectangle(cornerRadius: RoomTokens.Radius.row))
        .overlay {
            if selected && contrast == .increased {
                RoundedRectangle(cornerRadius: RoomTokens.Radius.row).strokeBorder(RoomTokens.Ink.secondary, lineWidth: 2)
            }
        }
        .onHover { inside in
            if inside { hovered = item }
            else if hovered?.id == item.id { hovered = nil }
        }
        .accessibilityElement(children: .contain)
    }
}
