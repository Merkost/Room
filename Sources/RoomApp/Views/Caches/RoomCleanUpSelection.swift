import RoomCore
import SwiftUI

/// Only the part of each place selected for this review. A Finder-only item never enters the ring.
nonisolated struct RoomCleanUpSelection: Equatable, Sendable {
    struct Group: Identifiable, Equatable, Sendable {
        let part: RoomCleanUpItem.Part
        let items: [RoomCleanUpItem]
        let bytes: Int64
        var id: RoomCleanUpItem.Part { part }
    }

    let groups: [Group]
    let bytes: Int64
    let count: Int

    init(_ items: [RoomCleanUpItem]) {
        let chosen = items.filter { $0.tickable && $0.isTicked }
        let byKind = Dictionary(grouping: chosen, by: \.part)
        groups = RoomCleanUpItem.Part.allCases.compactMap { part in
            guard let rows = byKind[part] else { return nil }
            return Group(part: part, items: rows, bytes: RoomDeveloperBuildFolders.sum(rows.map(\.goingBytes)))
        }
        count = chosen.count
        bytes = RoomDeveloperBuildFolders.sum(groups.map(\.bytes))
    }
}

/// What fills the ring, clockwise from the top. With an amount set the whole circle is what is still needed. Without one
/// it is whatever is ticked.
nonisolated struct RoomCleanUpRing: Equatable, Sendable {
    enum Kind: Equatable, Sendable { case part(RoomCleanUpItem.Part), trash }

    struct Arc: Equatable, Sendable {
        let kind: Kind
        /// Shares of the circle.
        let start: Double
        let end: Double
    }

    let arcs: [Arc]

    /// `waiting` is what waits in this disk's Trash.
    init(_ selection: RoomCleanUpSelection, reading: RoomSpaceAmount.Reading?, waiting: Int64) {
        var pieces: [(kind: Kind, bytes: Int64)]
        let whole: Int64
        if let reading, !reading.isEnough {
            pieces = RoomCleanUpItem.Part.allCases.compactMap { part in reading.parts[part].map { (.part(part), $0) } }
            pieces.append((.trash, reading.waiting))
            whole = reading.needed
        } else {
            pieces = selection.groups.map { (.part($0.part), $0.bytes) }
            if pieces.isEmpty { pieces = [(.trash, waiting)] }
            whole = RoomCleanUpList.sum(pieces.lazy.map(\.bytes))
        }
        var arcs: [Arc] = []
        var filled: Int64 = 0
        for piece in pieces where piece.bytes > 0 && filled < whole {
            let end = min(whole, RoomCleanUpList.sum([filled, piece.bytes]))
            arcs.append(Arc(kind: piece.kind, start: Double(filled) / Double(whole), end: Double(end) / Double(whole)))
            filled = end
        }
        self.arcs = arcs
    }
}

private extension RoomCleanUpRing.Kind {
    var color: Color {
        switch self {
        case .part(let part): part.color
        case .trash: RoomTokens.Ink.tertiary
        }
    }
}

private extension RoomCleanUpItem.Part {
    var color: Color {
        switch self {
        case .caches: RoomTokens.Kind.developer.mark
        case .builds: RoomTokens.Kind.documents.mark
        case .untouched: RoomTokens.Kind.media.mark
        }
    }
}

/// Only show places with measured bytes. The scan never presents selectable rows.
struct RoomCleanUpScanList: View {
    let items: [RoomCleanUpItem]
    @Environment(\.roomHide) private var hide

    var body: some View {
        let largest = max(1, items.map(\.bytes).max() ?? 0)
        LazyVStack(alignment: .leading, spacing: RoomTokens.Space.inner) {
            ForEach(items) { item in
                HStack(spacing: RoomTokens.Space.group) {
                    RoomGlyphView(glyph: .caches).foregroundStyle(item.part.color)
                    RoomMaskable(item.name, kind: .name)
                        .font(RoomTokens.Screen2.listName)
                        .lineLimit(1).truncationMode(.middle)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if !hide.masksNow {
                        GeometryReader { bar in
                            Capsule().fill(item.part.color)
                                .frame(width: bar.size.width * CGFloat(item.bytes) / CGFloat(largest))
                        }
                        .frame(height: RoomTokens.Space.tight)
                        .accessibilityHidden(true)
                    }
                    RoomMaskable(RoomFormat.gb(item.bytes)).font(RoomTokens.Screen2.listValue)
                        .frame(minWidth: 78, alignment: .trailing)
                }
                .frame(minHeight: RoomTokens.Control.height)
                .accessibilityElement(children: .combine)
            }
        }
    }
}

/// The same ring starts as scan progress, then shows what is ticked.
struct RoomCleanUpRingView: View {
    let ring: RoomCleanUpRing
    let side: CGFloat
    let middle: RoomCleanUpPanelState.Middle
    /// Nil when Hide is on or there is nothing to say.
    var spoken: String?
    var progress: RoomDockProgress?
    @Environment(\.roomAccent) private var accent
    @Environment(\.roomHide) private var hide
    @Environment(\.roomMotion) private var motion

    var body: some View {
        ZStack {
            Canvas { context, size in
                let side = min(size.width, size.height)
                let stroke = side * RoomTokens.CleanUp.ringStroke
                let radius = max(0, (side - stroke) / 2)
                let center = CGPoint(x: size.width / 2, y: size.height / 2)
                let circle = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
                context.stroke(Path(ellipseIn: circle), with: .color(RoomTokens.Surface.track), lineWidth: stroke)
                func draw(_ start: Double, _ end: Double, _ color: Color) {
                    var arc = Path()
                    arc.addArc(center: center, radius: radius, startAngle: .degrees(start - 90), endAngle: .degrees(end - 90),
                               clockwise: false)
                    context.stroke(arc, with: .color(color), lineWidth: stroke)
                }
                if let progress {
                    if let fraction = progress.fraction, fraction > 0 { draw(0, fraction * 360, accent.text) }
                    return
                }
                guard !hide.masksNow else { return }
                for arc in ring.arcs {
                    let gap = ring.arcs.count > 1 ? min(1, (arc.end - arc.start) * 360 / 5) : 0
                    draw(arc.start * 360 + gap, arc.end * 360 - gap, arc.kind.color)
                }
            }
            .accessibilityHidden(true)
            if let progress {
                if let fraction = progress.fraction {
                    Text(fraction, format: .percent.precision(.fractionLength(0)).rounded(rule: .down))
                        .font(RoomTokens.Screen2.headlineCompact).monospacedDigit()
                        .minimumScaleFactor(0.5)
                        .accessibilityLabel("Scan progress")
                        .accessibilityValue(progress.words ?? "")
                } else {
                    ProgressView().accessibilityLabel("Scanning")
                }
            } else if let words {
                VStack(spacing: 0) {
                    Text(words.figure).font(RoomTokens.CleanUp.ringFigure(in: side)).monospacedDigit()
                        .contentTransition(.numericText())
                        .animation(motion.animation(RoomTokens.Motion.ui, fallback: nil), value: words.figure)
                    Text(words.caption)
                        .font(RoomTokens.CleanUp.ringCaption(in: side)).foregroundStyle(RoomTokens.Ink.secondary)
                }
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .frame(maxWidth: side * RoomTokens.CleanUp.ringWords)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(spoken ?? "")
            } else {
                RoomGlyphView(glyph: .caches, size: RoomTokens.CleanUp.ringMark).foregroundStyle(RoomTokens.Ink.secondary)
            }
        }
        .frame(width: side, height: side)
    }

    private var words: (figure: String, caption: String)? {
        switch middle {
        case .none: nil
        case .places(let count): (count.formatted(), count == 1 ? "place" : "places")
        case .chosen(let bytes, let needed): (RoomFormat.gigabytes(bytes), "of \(RoomFormat.gigabytes(needed)) GB")
        case .inTrash(let bytes): inTrash(RoomFormat.split(RoomFormat.tenths(bytes)))
        }
    }

    private func inTrash(_ size: (value: String, unit: String)) -> (figure: String, caption: String) {
        (size.value, "\(size.unit) in Trash")
    }
}

/// The size of each part of the selection. A row opens the chosen places in it.
struct RoomCleanUpLegend: View {
    let selection: RoomCleanUpSelection
    /// Figures that add up to the ring's own.
    var tenths = false
    @Environment(\.roomHide) private var hide
    @State private var open: RoomCleanUpItem.Part?

    var body: some View {
        VStack(spacing: RoomTokens.Space.tight) {
            ForEach(selection.groups) { group in
                Button { open = group.part } label: {
                    HStack(spacing: RoomTokens.Space.row) {
                        Circle().fill(group.part.color)
                            .frame(width: RoomTokens.CleanUp.legendDot, height: RoomTokens.CleanUp.legendDot)
                        Text(group.part.title).font(RoomTokens.Typography.bodyStrong)
                        Spacer(minLength: 0)
                        RoomMaskable(tenths ? RoomCleanUpPanelState.size(group.bytes) : RoomFormat.gb(group.bytes))
                            .font(RoomTokens.Screen2.listValue)
                        if !hide.masksNow {
                            Image(systemName: "chevron.right").font(RoomTokens.Typography.micro)
                                .foregroundStyle(RoomTokens.Ink.secondary)
                                .accessibilityHidden(true)
                        }
                    }
                    .padding(.horizontal, RoomTokens.Space.row)
                    .frame(minHeight: RoomTokens.Control.height)
                    .contentShape(Rectangle())
                }
                .buttonStyle(RoomHoverButtonStyle(cornerRadius: RoomTokens.Radius.row))
                .disabled(hide.masksNow)
                .accessibilityHint("Show chosen places")
                .popover(isPresented: Binding(get: { open == group.part && !hide.masksNow },
                                              set: { if !$0 { open = nil } })) {
                    if !hide.masksNow { chosen(group) }
                }
            }
        }
        .lineLimit(1)
        .onChange(of: hide.masksNow) { if hide.masksNow { open = nil } }
    }

    private func chosen(_ group: RoomCleanUpSelection.Group) -> some View {
        VStack(alignment: .leading, spacing: RoomTokens.Space.inner) {
            Text(group.part.title).font(RoomTokens.Typography.section)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: RoomTokens.Space.inner) {
                    ForEach(group.items) { item in
                        HStack {
                            RoomMaskable(item.name, kind: .name).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            RoomMaskable(RoomFormat.gb(item.goingBytes)).monospacedDigit()
                        }
                    }
                }
            }
            .frame(maxHeight: 260).fixedSize(horizontal: false, vertical: true)
        }
        .font(RoomTokens.Typography.body)
        .frame(width: 310)
        .padding(RoomTokens.Space.group)
    }
}

/// Before a first scan: the three kinds of things it can find.
struct RoomCleanUpStart: View {
    let parts: [RoomPreviewRooms.Part]
    var body: some View {
        VStack(alignment: .leading, spacing: RoomTokens.Space.breath1) {
            ForEach(parts) { part in
                HStack(spacing: RoomTokens.Space.group) {
                    RoomGlyphView(glyph: part.glyph, size: 32, filled: true).foregroundStyle(part.color)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(part.title).font(RoomTokens.Screen2.figure)
                        Text(part.detail).font(RoomTokens.Typography.body).foregroundStyle(RoomTokens.Ink.secondary)
                    }
                }
                .accessibilityElement(children: .combine)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }
}
