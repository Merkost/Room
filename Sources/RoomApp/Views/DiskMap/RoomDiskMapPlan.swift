import SwiftUI

/// One place the person can map from the empty Disk Map.
struct RoomStartPlace: Identifiable {
    let id: String
    let title: String
    let note: String
    let glyph: RoomGlyph
    let tint: Color
    /// The colour of the files this place mostly holds; nil for choosing a folder, which could be anything.
    var kind: RoomTokens.Kind?
    let action: () -> Void
}

/// Which places get a room before there is a map. Pure, so the choice is tested.
nonisolated enum RoomDiskStartLayout {
    static let maxPlaces = 6

    /// Unit rectangles for `count` rooms: one large room, then smaller ones, as a map lays out its folders.
    static func frames(count: Int) -> [CGRect] {
        func rect(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) -> CGRect {
            CGRect(x: x, y: y, width: width, height: height)
        }
        switch count {
        case ..<1: return []
        case 1: return [rect(0, 0, 0.46, 1)]
        case 2: return [rect(0, 0, 0.58, 1), rect(0.58, 0, 0.42, 1)]
        case 3: return [rect(0, 0, 0.5, 1), rect(0.5, 0, 0.5, 0.5), rect(0.5, 0.5, 0.5, 0.5)]
        case 4: return [rect(0, 0, 0.44, 1), rect(0.44, 0, 0.30, 0.5), rect(0.44, 0.5, 0.30, 0.5), rect(0.74, 0, 0.26, 1)]
        case 5: return [rect(0, 0, 0.40, 1), rect(0.40, 0, 0.31, 0.5), rect(0.40, 0.5, 0.31, 0.5),
                        rect(0.71, 0, 0.29, 0.5), rect(0.71, 0.5, 0.29, 0.5)]
        default: return [rect(0, 0, 0.40, 1), rect(0.40, 0, 0.30, 0.5), rect(0.40, 0.5, 0.30, 0.5),
                         rect(0.70, 0, 0.30, 0.34), rect(0.70, 0.34, 0.30, 0.33), rect(0.70, 0.67, 0.30, 0.33)]
        }
    }

    /// Rooms nobody can press, drawn beside a lone place so the screen still reads as a map.
    static let planned = [CGRect(x: 0.46, y: 0, width: 0.30, height: 0.56), CGRect(x: 0.46, y: 0.56, width: 0.30, height: 0.44),
                          CGRect(x: 0.76, y: 0, width: 0.24, height: 1)]

    /// Folders shown as rooms when `fixed` places are always there; the rest stay in a menu.
    static func shown(folders: Int, fixed: Int) -> Int { max(0, min(folders, maxPlaces - fixed)) }
}

/// Disk Map before there is a map: a map of the places that can be mapped. Each room starts its own scan; it names
/// no size, so nothing reads as measured.
struct RoomDiskStartMap: View {
    let places: [RoomStartPlace]

    @Environment(\.roomAccent) private var accent
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovered: String?

    var body: some View {
        GeometryReader { geometry in
            let gap = RoomTokens.Screen2.planGap
            let frames = RoomDiskStartLayout.frames(count: places.count)
            ZStack(alignment: .topLeading) {
                ForEach(Array(zip(places, frames).enumerated()), id: \.element.0.id) { index, pair in
                    place(room(pair.0, lead: index == 0, shade: index), in: pair.1, size: geometry.size, gap: gap)
                        .roomEnter(index)
                }
                if places.count == 1 {
                    ForEach(RoomDiskStartLayout.planned.indices, id: \.self) { index in
                        place(planned(caption: index == 0), in: RoomDiskStartLayout.planned[index], size: geometry.size, gap: gap)
                            .roomEnter(index + 1)
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("RoomDiskStartMap")
    }

    private func place(_ content: some View, in unit: CGRect, size: CGSize, gap: CGFloat) -> some View {
        content
            .frame(width: max(0, unit.width * (size.width + gap) - gap), height: max(0, unit.height * (size.height + gap) - gap))
            .offset(x: unit.minX * (size.width + gap), y: unit.minY * (size.height + gap))
    }

    private func room(_ place: RoomStartPlace, lead: Bool, shade: Int) -> some View {
        let shape = RoundedRectangle(cornerRadius: RoomTokens.Screen2.mapTileRadius)
        let active = hovered == place.id && isEnabled
        let ink = max(0.07, 0.16 - Double(shade) * 0.02)
        return Button(action: place.action) {
            ZStack(alignment: .bottomLeading) {
                shape.fill(RoomTokens.Ink.graphite.opacity(active ? ink + 0.05 : ink))
                if lead {
                    RoomStartDots(kinds: RoomStartDots.mixed, lit: active)
                } else if let kind = place.kind {
                    RoomStartDots(kinds: [(kind, 1)], lit: active)
                } else {
                    Image(systemName: "plus")
                        .font(RoomTokens.Map.startPlus)
                        .foregroundStyle(active ? accent.text : RoomTokens.Ink.tertiary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .padding(.top, 44)
                        .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 4) {
                    RoomGlyphView(glyph: place.glyph, size: lead ? 22 : 16, weight: 1.5)
                        .foregroundStyle(place.tint)
                        .padding(.bottom, lead ? 6 : 2)
                    Text(place.title)
                        .font(lead ? RoomTokens.Typography.lead.weight(.semibold) : RoomTokens.Typography.bodyStrong)
                        .foregroundStyle(RoomTokens.Ink.graphite)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    Text(place.note)
                        .font(RoomTokens.Typography.caption)
                        .foregroundStyle(RoomTokens.Ink.secondary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
                .padding(lead ? 18 : 12)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                Text(verbatim: "Map ›")
                    .font(RoomTokens.Typography.bodyStrong)
                    .foregroundStyle(accent.text)
                    .padding(lead ? 18 : 12)
                    .opacity(active || lead ? 1 : 0)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .accessibilityHidden(true)
            }
            .overlay { shape.strokeBorder(accent.text, lineWidth: active ? 1.5 : 0) }
            .clipShape(shape)
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { inside in hovered = inside ? place.id : (hovered == place.id ? nil : hovered) }
        .animation(RoomTokens.Motion.quick, value: active)
        .accessibilityLabel("Map \(place.title). \(place.note)")
    }

    private func planned(caption: Bool) -> some View {
        RoundedRectangle(cornerRadius: RoomTokens.Screen2.mapTileRadius)
            .fill(RoomTokens.Ink.graphite.opacity(RoomTokens.Map.plannedFill))
            .overlay {
                if caption {
                    Text("Each folder becomes a room, sized by what it holds")
                        .font(RoomTokens.Typography.caption)
                        .foregroundStyle(RoomTokens.Ink.secondary)
                        .multilineTextAlignment(.center)
                        .padding(RoomTokens.Screen2.planPad)
                }
            }
    }
}

/// The dots of Overview, waiting in a room: columns in the colours files are sorted into. Decoration only.
private struct RoomStartDots: View {
    static let mixed: [(RoomTokens.Kind, CGFloat)] = [(.developer, 0.30), (.documents, 0.25), (.apps, 0.20),
                                                       (.media, 0.15), (.archives, 0.10)]
    let kinds: [(RoomTokens.Kind, CGFloat)]
    let lit: Bool

    var body: some View {
        Canvas { context, size in
            let pitch: CGFloat = 13, diameter: CGFloat = 5.2, inset: CGFloat = 18
            let columns = Int((size.width - inset * 2 + pitch - diameter) / pitch)
            // The words sit above; "Map ›" and the room's edge below.
            let top = max(92, size.height * 0.52), bottom = size.height - 50
            guard columns > 4, bottom > top else { return }
            var edges: [Int] = []
            var sum: CGFloat = 0
            for (_, share) in kinds {
                sum += share
                edges.append(Int((sum * CGFloat(columns)).rounded()))
            }
            for column in 0..<columns {
                let kind = kinds[edges.firstIndex { column < $0 } ?? kinds.count - 1].0
                for y in stride(from: top, through: bottom, by: pitch) {
                    let dot = CGRect(x: inset + CGFloat(column) * pitch, y: y, width: diameter, height: diameter)
                    context.fill(Path(ellipseIn: dot), with: .color(kind.mark))
                }
            }
        }
        .opacity(lit ? 0.75 : 0.3)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
