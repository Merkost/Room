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

    var countLabel: String { count == 1 ? "1 place" : "\(count.formatted()) places" }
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

/// The same ring starts as scan progress, then shows the size of each part of the selection.
struct RoomCleanUpSelectionView: View {
    let selection: RoomCleanUpSelection
    var preview = false
    var progress: RoomDockProgress?
    @Environment(\.roomAccent) private var accent
    @Environment(\.roomHide) private var hide
    @Environment(\.roomMotion) private var motion
    @State private var open: RoomCleanUpItem.Part?

    var body: some View {
        VStack(spacing: RoomTokens.Space.group) {
            ring
                .aspectRatio(1, contentMode: .fit)
                .frame(maxWidth: 216, maxHeight: 216)
            if !preview && progress == nil && selection.groups.isEmpty {
                Text("Tick a place to add it here.")
                    .font(RoomTokens.Typography.body)
                    .foregroundStyle(RoomTokens.Ink.secondary)
            } else if !preview && progress == nil {
                VStack(spacing: RoomTokens.Space.tight) {
                    ForEach(selection.groups) { group in
                        Button { open = group.part } label: {
                            HStack(spacing: RoomTokens.Space.row) {
                                Circle().fill(group.part.color).frame(width: 8, height: 8)
                                Text(group.part.title).font(RoomTokens.Typography.bodyStrong)
                                Spacer(minLength: 0)
                                RoomMaskable(RoomFormat.gb(group.bytes)).font(RoomTokens.Screen2.listValue)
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
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onChange(of: hide.masksNow) { if hide.masksNow { open = nil } }
    }

    private var ring: some View {
        ZStack {
            Canvas { context, size in
                let side = min(size.width, size.height)
                let stroke = side * 0.105
                let radius = max(0, (side - stroke) / 2)
                let center = CGPoint(x: size.width / 2, y: size.height / 2)
                let circle = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
                context.stroke(Path(ellipseIn: circle), with: .color(RoomTokens.Surface.track), lineWidth: stroke)
                if let progress {
                    guard let fraction = progress.fraction, fraction > 0 else { return }
                    var arc = Path()
                    arc.addArc(center: center, radius: radius, startAngle: .degrees(-90),
                               endAngle: .degrees(-90 + fraction * 360), clockwise: false)
                    context.stroke(arc, with: .color(accent.text), lineWidth: stroke)
                    return
                }
                guard !hide.masksNow, selection.bytes > 0 else { return }
                var start = -90.0
                for group in selection.groups {
                    let angle = 360 * Double(group.bytes) / Double(selection.bytes)
                    let gap = selection.groups.count > 1 ? min(1, angle / 5) : 0
                    var arc = Path()
                    arc.addArc(center: center, radius: radius, startAngle: .degrees(start + gap),
                               endAngle: .degrees(start + angle - gap), clockwise: false)
                    context.stroke(arc, with: .color(group.part.color), lineWidth: stroke)
                    start += angle
                }
            }
            .accessibilityHidden(true)
            if let progress {
                if let fraction = progress.fraction {
                    Text(fraction, format: .percent.precision(.fractionLength(0)).rounded(rule: .down))
                        .font(RoomTokens.Screen2.headlineCompact).monospacedDigit()
                        .accessibilityLabel("Scan progress")
                        .accessibilityValue(progress.words ?? "")
                } else {
                    ProgressView().accessibilityLabel("Scanning")
                }
            } else if hide.masksNow || selection.count == 0 {
                RoomGlyphView(glyph: .caches, size: 42).foregroundStyle(RoomTokens.Ink.secondary)
            } else {
                VStack(spacing: 0) {
                    Text(selection.count.formatted()).font(RoomTokens.Screen2.headlineCompact).monospacedDigit()
                        .contentTransition(.numericText())
                        .animation(motion.animation(RoomTokens.Motion.ui, fallback: nil), value: selection.count)
                    Text(selection.count == 1 ? "place" : "places")
                        .font(RoomTokens.Typography.bodyStrong).foregroundStyle(RoomTokens.Ink.secondary)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(selection.countLabel) chosen")
            }
        }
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

struct RoomCleanUpStart: View {
    let parts: [RoomPreviewRooms.Part]
    var body: some View {
        HStack(spacing: RoomTokens.Space.breath2) {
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
            .frame(maxWidth: .infinity, alignment: .leading)
            RoomCleanUpSelectionView(selection: .init([]), preview: true)
                .frame(maxWidth: 216, maxHeight: 216)
                .padding(.horizontal, RoomTokens.Space.breath1)
        }
    }
}
