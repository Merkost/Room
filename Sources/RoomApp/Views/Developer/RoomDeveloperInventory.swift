import RoomCore
import SwiftUI

/// The first scan starts from a list of scopes, with no imagined storage amounts.
struct RoomDeveloperChecklist: View {
    let tiles: [RoomScanTile]
    var comparesAssets = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if tiles.isEmpty {
                    ForEach(RoomDeveloperPage.scanKinds, id: \.self) { kind in
                        let detail = kind == .worktrees && !comparesAssets ? "Git checkouts" : kind.promise
                        line(kind.title, kind.glyph, kind.color, detail, tile: nil)
                    }
                } else {
                    ForEach(tiles) { tile in
                        let kind = RoomDeveloperPage.scanKinds.first { $0.title == tile.title }
                        line(tile.title, tile.glyph, kind?.color ?? RoomTokens.Kind.developer.mark, tile.detail, tile: tile)
                    }
                }
            }
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    private func line(_ title: String, _ glyph: RoomGlyph, _ color: Color, _ detail: String, tile: RoomScanTile?) -> some View {
        HStack(spacing: RoomTokens.Space.group) {
            RoomGlyphView(glyph: glyph, size: RoomTokens.Nav.tile, filled: true)
                .foregroundStyle(color)
            Text(title).font(RoomTokens.Screen2.figure).frame(width: 184, alignment: .leading)
            if tile?.state == .done, let value = tile?.value {
                RoomMaskable(value).font(RoomTokens.Screen2.listValue)
            } else {
                Text(detail).font(RoomTokens.Typography.body).foregroundStyle(RoomTokens.Ink.secondary)
            }
            Spacer()
            if tile?.isReading == true {
                ProgressView().controlSize(.small)
            } else if tile?.state == .done {
                Image(systemName: "checkmark").foregroundStyle(color).accessibilityLabel("Checked")
            }
        }
        .frame(minHeight: 62)
        .overlay(alignment: .bottom) { Divider() }
        .accessibilityElement(children: .combine)
    }
}

/// Read the distribution as one strip, then choose a category to inspect its files.
struct RoomDeveloperCategories: View {
    let page: RoomDeveloperPage
    let shown: RoomDeveloperPage.Kind
    let choose: (RoomDeveloperPage.Kind) -> Void
    @Environment(\.roomHide) private var hide
    @Environment(\.roomMotion) private var motion

    var body: some View {
        VStack(alignment: .leading, spacing: RoomTokens.Space.row) {
            GeometryReader { area in
                let parts = page.parts
                let available = max(0, area.size.width - CGFloat(max(0, parts.count - 1)) * 2)
                HStack(spacing: 2) {
                    ForEach(parts) { part in
                        let fraction = hide.masksNow ? 1 / CGFloat(parts.count) : CGFloat(part.bytes) / CGFloat(max(1, page.total))
                        RoundedRectangle(cornerRadius: RoomTokens.Radius.scanSegment, style: .continuous)
                            .fill(part.kind.color)
                            .frame(width: max(0, available * fraction))
                            .onTapGesture { choose(part.kind) }
                    }
                }
            }
            .frame(height: RoomTokens.Space.inner)
            .accessibilityHidden(true)

            GeometryReader { area in
                let stacked = area.size.width < CGFloat(page.rooms.count) * 194
                categories(stacked: stacked)
            }
            .frame(height: 46)
            .animation(motion.animation(RoomTokens.Motion.ui, fallback: nil), value: shown)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Developer files")
    }

    private func categories(stacked: Bool) -> some View {
        HStack(spacing: RoomTokens.Space.tight) {
            ForEach(page.rooms) { part in
                let selected = shown == part.kind
                Button { choose(part.kind) } label: {
                    HStack(spacing: RoomTokens.Space.row) {
                        RoomGlyphView(glyph: part.kind.glyph, filled: selected).foregroundStyle(part.kind.color)
                        if stacked {
                            VStack(alignment: .leading, spacing: 2) { name(part); amount(part) }
                        } else {
                            name(part)
                            amount(part)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, RoomTokens.Space.row)
                    .frame(maxWidth: .infinity, minHeight: 46, alignment: .leading)
                    .background {
                        if selected {
                            RoundedRectangle(cornerRadius: RoomTokens.Radius.row, style: .continuous)
                                .fill(part.kind.color.opacity(RoomTokens.OverviewPlan.dimmedKind))
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(RoomHoverButtonStyle(cornerRadius: RoomTokens.Radius.row))
                .accessibilityLabel(part.kind.title)
                .accessibilityValue(hide.masksNow ? "Size hidden" : RoomFormat.gb(part.bytes))
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("RoomDeveloperCategory-\(part.kind.rawValue)")
            }
        }
    }

    private func name(_ part: RoomDeveloperPage.Part) -> some View {
        Text(part.kind.title).font(RoomTokens.Typography.bodyStrong).lineLimit(1).minimumScaleFactor(0.84)
    }

    @ViewBuilder private func amount(_ part: RoomDeveloperPage.Part) -> some View {
        if part.bytes > 0 {
            RoomMaskable(RoomFormat.gb(part.bytes)).font(RoomTokens.Typography.captionNumeric)
                .foregroundStyle(RoomTokens.Ink.secondary).fixedSize()
        }
    }
}

#if !ROOM_APP_STORE
struct RoomDeveloperSharingAction: View {
    let assets: RoomDeveloperAssets
    let review: (RoomDeveloperAssets.Opportunity) -> Void

    var body: some View {
        HStack(spacing: RoomTokens.Space.inner) {
            VStack(alignment: .trailing, spacing: 2) {
                Text("Save up to \(RoomFormat.planFree(assets.bytes))")
                    .font(RoomTokens.Screen2.listValue)
                Text(assets.copies == 1 ? "1 identical copy" : "\(assets.copies.formatted()) identical copies")
                    .font(RoomTokens.Typography.caption).foregroundStyle(RoomTokens.Ink.secondary)
            }
            if assets.opportunities.count == 1, let only = assets.opportunities.first {
                Button("Share space…") { review(only) }
                    .roomSecondary()
                    .accessibilityIdentifier("RoomDeveloperShare")
            } else {
                Menu("Share space…") {
                    ForEach(assets.opportunities) { item in
                        Button("\(item.location.title) · \(RoomFormat.planFree(item.bytes))") { review(item) }
                            .help(item.location.url.path)
                    }
                }
                .fixedSize()
                .accessibilityIdentifier("RoomDeveloperShare")
            }
        }
        .help("Review identical worktree assets. Keep every copy independently editable.")
    }
}
#endif
