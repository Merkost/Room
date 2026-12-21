import SwiftUI

/// A picture, and beside it the list that goes with it. The smallest window has space for both.
struct RoomPictureAndList<Picture: View, List: View>: View {
    var share = RoomTokens.ListPane.pictureShare
    var most = RoomTokens.ListPane.pictureMax
    @ViewBuilder let picture: () -> Picture
    /// Gets its own width, so its rows can decide what fits.
    @ViewBuilder let list: (CGFloat) -> List

    var body: some View {
        GeometryReader { area in
            let picture = min(most, area.size.width * share)
            HStack(alignment: .top, spacing: RoomTokens.Space.breath2) {
                self.picture().frame(width: picture)
                list(area.size.width - picture - RoomTokens.Space.breath2)
            }
        }
    }
}

struct RoomInventoryFilter: View {
    let title: String
    @Binding var query: String
    let identifier: String
    @Environment(\.roomAccent) private var accent
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: RoomTokens.Space.tight) {
            RoomGlyphView(glyph: .search).foregroundStyle(RoomTokens.Ink.secondary)
            TextField("Filter \(RoomScanTile.spoken(title))", text: $query)
                .textFieldStyle(.plain)
                .focused($focused)
                .accessibilityLabel("Filter \(title)")
                .accessibilityIdentifier(identifier)
            if !query.isEmpty {
                Button { query = ""; focused = true } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).foregroundStyle(RoomTokens.Ink.secondary)
                    .accessibilityLabel("Clear filter")
            }
        }
        .font(RoomTokens.Typography.body)
        .frame(maxWidth: 230, minHeight: RoomTokens.Control.height)
        .padding(.horizontal, RoomTokens.Space.row)
        .background(RoomTokens.Surface.group, in: RoundedRectangle(cornerRadius: RoomTokens.Radius.field))
        .overlay {
            if focused {
                RoundedRectangle(cornerRadius: RoomTokens.Radius.field)
                    .strokeBorder(accent.text, lineWidth: RoomTokens.OverviewPlan.focusWall)
                    .allowsHitTesting(false)
            }
        }
    }
}

/// One of several lists that share a place.
struct RoomListTab: Identifiable {
    let title: String
    let isOn: Bool
    let show: () -> Void
    var id: String { title }
}

/// A list with its name, the one thing that can be done with it, and rows that scroll under them.
struct RoomListPane<Trailing: View, Rows: View>: View {
    let title: String
    var heading: AnyView? = nil
    /// Stands in for the title where there is more than one list to choose from.
    var tabs: [RoomListTab] = []
    @ViewBuilder let trailing: () -> Trailing
    @ViewBuilder let rows: () -> Rows

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: RoomTokens.Space.row) {
                if let heading {
                    heading
                } else if tabs.isEmpty {
                    Text(title).font(RoomTokens.Screen2.figure).foregroundStyle(RoomTokens.Ink.graphite)
                        .accessibilityAddTraits(.isHeader)
                } else {
                    ForEach(tabs) { tab in
                        Button(tab.title, action: tab.show)
                            .buttonStyle(.plain)
                            .font(RoomTokens.Screen2.figure)
                            .foregroundStyle(tab.isOn ? RoomTokens.Ink.graphite : RoomTokens.Ink.tertiary)
                            .lineLimit(1)
                            .fixedSize()
                            .accessibilityAddTraits(tab.isOn ? .isSelected : [])
                            .padding(.trailing, RoomTokens.Space.tight)
                    }
                }
                Spacer(minLength: 0)
                trailing().font(RoomTokens.Typography.caption.weight(.medium)).foregroundStyle(RoomTokens.Ink.secondary)
            }
            .frame(minHeight: RoomTokens.Control.height)
            .padding(.bottom, RoomTokens.Space.tight)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2, content: rows)
                    // Room for the rows' own highlight, which reaches past their text.
                    .padding(.horizontal, RoomTokens.Space.row)
                    .padding(.bottom, RoomTokens.Space.group)
            }
            .roomScrollFade()
            .padding(.horizontal, -RoomTokens.Space.row)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// The name of a later part of a list.
struct RoomListPart: View {
    let title: String

    var body: some View {
        Text(title).font(RoomTokens.Typography.bodyStrong).foregroundStyle(RoomTokens.Ink.graphite)
            .accessibilityAddTraits(.isHeader)
    }
}

/// Before a first scan, the rooms it will fill; while it runs, the same rooms lighting up. No figure stands in for a
/// measurement.
struct RoomPreviewRooms: View {
    struct Part: Identifiable {
        let title: String
        let detail: String
        let glyph: RoomGlyph
        let color: Color
        /// How far this room's own part of a scan has come.
        var scan: RoomScanTile?
        var id: String { scan?.id ?? title }
    }

    let parts: [Part]
    /// The first scan is running and has not said which room it is in: all of their walls are traced.
    var reading = false
    var open: ((String) -> Void)?

    @Environment(\.roomMotion) private var motion
    @Environment(\.roomHide) private var hide

    var body: some View {
        GeometryReader { area in
            // Narrower than a row of rooms, they wrap three to a row.
            let perRow = area.size.width >= CGFloat(parts.count) * RoomTokens.ListPane.previewMinWidth ? parts.count : parts.count == 4 ? 2 : 3
            VStack(spacing: RoomTokens.Screen2.planGap) {
                ForEach(Array(stride(from: 0, to: parts.count, by: perRow)), id: \.self) { start in
                    // A short last row shares the width rather than leaving a hole.
                    HStack(spacing: RoomTokens.Screen2.planGap) {
                        ForEach(parts[start..<min(start + perRow, parts.count)]) { part in
                            if let open { Button { open(part.id) } label: { room(part) }.buttonStyle(RoomPressStyle()) } else { room(part) }
                        }
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("What Room looks for")
    }

    private func room(_ part: Part) -> some View {
        let scan = part.scan
        let done = scan?.state == .done
        let isReading = reading || scan?.isReading == true
        let skipped = scan.map { $0.state == .skipped || $0.state == .stopped } ?? false
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                RoomGlyphView(glyph: part.glyph, size: 14, weight: 1.5).foregroundStyle(skipped ? RoomTokens.Ink.tertiary : part.color)
                Text(part.title).font(RoomTokens.Typography.bodyStrong).foregroundStyle(RoomTokens.Ink.graphite)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .trailing) { if done { RoomScanCheck(color: part.color) } }
            Group {
                if done, let value = scan?.value { RoomMaskable(value) } else { Text(part.detail) }
            }
            .font(RoomTokens.Typography.captionNumeric)
            .foregroundStyle(RoomTokens.Ink.secondary)
            .contentTransition(.numericText())
            dots(part, skipped: skipped).padding(.top, RoomTokens.Space.row)
        }
        .lineLimit(1)
        .padding(RoomTokens.Screen2.planPad)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(skipped ? Color.clear : part.color.opacity(RoomTokens.CleanUp.wash), in: .rect(cornerRadius: RoomTokens.Screen2.mapTileRadius))
        .overlay {
            if isReading || skipped {
                RoomScanOutline(cornerRadius: RoomTokens.Screen2.mapTileRadius, reading: isReading, done: false, color: part.color)
            }
        }
        .contentShape(.rect(cornerRadius: RoomTokens.Screen2.mapTileRadius))
        .animation(motion.animation(RoomTokens.Motion.room, fallback: RoomTokens.Motion.fade), value: scan)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(part.title)
        .accessibilityValue(spoken(part))
        .accessibilityAddTraits(open == nil ? [] : .isButton)
        .accessibilityHint(open == nil ? "" : "Opens its screen")
    }

    /// Whole rows light from the top, rounded down, so a room never reads fuller than the count or cuts a dot in half.
    @ViewBuilder private func dots(_ part: Part, skipped: Bool) -> some View {
        if skipped {
            Spacer(minLength: 0)
        } else {
            RoomPlanDots(color: part.color, dims: true)
                .overlay {
                    if let fill = part.scan?.fill {
                        GeometryReader { area in
                            let pitch = RoomTokens.Screen2.planPitch
                            let rows = RoomCleanUpStage.grid(area.size, pitch: pitch).rows
                            RoomPlanDots(color: part.color)
                                .mask(alignment: .top) { Rectangle().frame(height: (Double(rows) * fill).rounded(.down) * pitch) }
                        }
                    }
                }
        }
    }

    private func spoken(_ part: Part) -> String {
        guard part.scan?.state == .done, let value = part.scan?.value else { return part.detail }
        return hide.masksNow ? "done, size hidden" : "done, \(value)"
    }
}
