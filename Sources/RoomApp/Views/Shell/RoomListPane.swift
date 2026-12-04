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
    /// Stands in for the title where there is more than one list to choose from.
    var tabs: [RoomListTab] = []
    @ViewBuilder let trailing: () -> Trailing
    @ViewBuilder let rows: () -> Rows

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: RoomTokens.Space.row) {
                if tabs.isEmpty {
                    Text(title).font(RoomTokens.Screen2.figure).foregroundStyle(RoomTokens.Ink.graphite)
                        .accessibilityAddTraits(.isHeader)
                } else {
                    ForEach(tabs) { tab in
                        Button(tab.title, action: tab.show)
                            .buttonStyle(.plain)
                            .font(RoomTokens.Screen2.figure)
                            .foregroundStyle(tab.isOn ? RoomTokens.Ink.graphite : RoomTokens.Ink.tertiary)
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

/// Before a first scan, the rooms it will fill. No figure stands in for a measurement.
struct RoomPreviewRooms: View {
    struct Part: Identifiable {
        let title: String
        let detail: String
        let glyph: RoomGlyph
        let color: Color
        var id: String { title }
    }

    let parts: [Part]
    /// The first scan is running: the rooms it will fill have their walls traced.
    var reading = false

    var body: some View {
        GeometryReader { area in
            // Narrower than a row of rooms, they wrap three to a row.
            let perRow = area.size.width >= CGFloat(parts.count) * RoomTokens.ListPane.previewMinWidth ? parts.count : 3
            VStack(spacing: RoomTokens.Screen2.planGap) {
                ForEach(Array(stride(from: 0, to: parts.count, by: perRow)), id: \.self) { start in
                    // A short last row shares the width rather than leaving a hole.
                    HStack(spacing: RoomTokens.Screen2.planGap) {
                        ForEach(parts[start..<min(start + perRow, parts.count)]) { room($0) }
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("What Room looks for")
    }

    private func room(_ part: Part) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                RoomGlyphView(glyph: part.glyph, size: 14, weight: 1.5).foregroundStyle(part.color)
                Text(part.title).font(RoomTokens.Typography.bodyStrong).foregroundStyle(RoomTokens.Ink.graphite)
            }
            Text(part.detail).font(RoomTokens.Typography.caption).foregroundStyle(RoomTokens.Ink.secondary)
            RoomPlanDots(color: part.color, dims: true).padding(.top, RoomTokens.Space.row)
        }
        .lineLimit(1)
        .padding(RoomTokens.Screen2.planPad)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(part.color.opacity(RoomTokens.CleanUp.wash), in: .rect(cornerRadius: RoomTokens.Screen2.mapTileRadius))
        .overlay { if reading { RoomScanOutline(cornerRadius: RoomTokens.Screen2.mapTileRadius, reading: true, done: false) } }
        .accessibilityElement(children: .combine)
    }
}
