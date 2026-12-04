import AppKit
import RoomCore
import SwiftUI

struct RoomMapCanvas: View {
    let level: RoomTreeNode
    let selection: String?
    let hidden: Bool
    var placedLayer: RoomMapLayer?
    var interactive = true
    var onHoverItem: (RoomMapItem?) -> Void = { _ in }
    var activate: (String, Bool, Bool) -> Void = { _, _, _ in }
    var preview: (String) -> Bool = { _ in false }
    var reveal: (String) -> Void = { _ in }

    var body: some View {
        GeometryReader { geometry in
            let layer = placedLayer ?? RoomMapLayer.make(level: level, size: geometry.size)
            RoomMapCanvasSurface(layer: layer, level: level, selection: selection, hidden: hidden,
                interactive: interactive,
                onHoverItem: onHoverItem, activate: activate, preview: preview, reveal: reveal)
        }
        .background(RoomTokens.Surface.canvas, in: RoundedRectangle(cornerRadius: RoomTokens.Radius.card))
        .accessibilityIdentifier("RoomDiskMapCanvas")
    }
}

/// Hover: the tile brightens a little and a 1 pt inset ring draws itself around it (120 ms). No scale, no shadow.
private struct RoomMapHoverRing: View {
    let outline: Path
    @Environment(\.roomMotion) private var motion
    @State private var drawn = false

    var body: some View {
        let shape = RoomPathShape(path: outline)
        ZStack {
            shape.fill(RoomTokens.Surface.hover)
            shape.trim(from: 0, to: drawn || !motion.isFull ? 1 : 0)
                .stroke(RoomTokens.Ink.graphite, lineWidth: RoomTokens.Map.hoverRing * 2)
                .clipShape(shape)
        }
        .onAppear {
            withAnimation(motion.animation(RoomTokens.Motion.quick, fallback: nil)) { drawn = true }
        }
    }
}

private nonisolated struct RoomPathShape: Shape {
    let path: Path
    func path(in rect: CGRect) -> Path { path }
}

private struct RoomMapCanvasSurface: View {
    @Environment(\.roomAccent) private var accent
    @Namespace private var rotor
    @FocusState private var hasFocus: Bool
    @State private var hovered: String?
    @State private var keyboardSelection: String?
    @State private var lastClickedTile: String?
    let layer: RoomMapLayer
    let level: RoomTreeNode
    let selection: String?
    let hidden: Bool
    let interactive: Bool
    let onHoverItem: (RoomMapItem?) -> Void
    let activate: (String, Bool, Bool) -> Void
    let preview: (String) -> Bool
    let reveal: (String) -> Void

    private var ordered: [RoomMapItem] {
        layer.items.sorted { lhs, rhs in lhs.bytes == rhs.bytes ? lhs.id < rhs.id : lhs.bytes > rhs.bytes }
    }

    var body: some View {
        ZStack {
            RoomMapArtwork(items: layer.items, hidden: hidden)
                .equatable()
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            if interactive {
                if let hovered, let tile = layer.items.first(where: { $0.id == hovered }) {
                    RoomMapHoverRing(outline: RoomMapArtwork.outline(tile))
                        .id(hovered)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
                interactiveCanvas
            } else if selection != nil {
                highlights
            }
        }
    }

    private var highlights: some View {
        let focus = interactive && hasFocus ? keyboardSelection ?? selection ?? ordered.first?.id : nil
        let hover = interactive ? hovered : nil
        var frame = RoomCanvasFrame()
        for tile in layer.items where tile.id == selection || tile.id == hover || tile.id == focus {
            let shape = RoomMapArtwork.outline(tile)
            let stroke = RoomTokens.Map.focusStroke
            if tile.id == selection {
                frame.stroke(shape, RoomTokens.Surface.group, lineWidth: stroke + 2)
            }
            if tile.id == selection {
                frame.stroke(shape, RoomTokens.Ink.graphite, lineWidth: stroke, clip: shape)
            }
            if tile.id == focus {
                frame.stroke(shape, accent.fill, lineWidth: stroke)
            }
        }
        return Canvas(renderer: frame.renderer)
    }

    private var interactiveCanvas: some View {
        highlights
        .contentShape(Rectangle())
        .onContinuousHover { phase in
            let item: RoomMapItem?
            switch phase {
            case .active(let point): item = layer.hit(point)?.item
            case .ended: item = nil
            }
            guard hovered != item?.id else { return }
            hovered = item?.id
            onHoverItem(item)
        }
        .onTapGesture(coordinateSpace: .local) { hit($0) }
        .focusable()
        // AppKit rasterizes the entire transformed focus ring during a zoom.
        .focusEffectDisabled()
        .focused($hasFocus)
        .onKeyPress(.leftArrow) { move(.left) }
        .onKeyPress(.rightArrow) { move(.right) }
        .onKeyPress(.upArrow) { move(.up) }
        .onKeyPress(.downArrow) { move(.down) }
        .onKeyPress(.return) {
            guard let item = keyboardSelection ?? selection ?? ordered.first?.id else { return .ignored }
            activate(item, true, false)
            return .handled
        }
        .onKeyPress(.space) {
            guard let selected = keyboardSelection ?? selection, preview(selected) else { return .ignored }
            return .handled
        }
        .onKeyPress(.escape) {
            keyboardSelection = nil
            return .handled
        }
        .onChange(of: level) { _, _ in
            hovered = nil
            keyboardSelection = nil
            lastClickedTile = nil
        }
        .accessibilityLabel("Disk Map")
        .accessibilityChildren {
            ForEach(ordered, id: \.id) { item in
                Button(spoken(item)) { activate(item.id, item.isOther, false) }
                    .accessibilityRotorEntry(id: item.id, in: rotor)
                    .accessibilityAddTraits(item.id == selection ? .isSelected : [])
                    .accessibilityActions {
                        if item.canStepInside {
                            Button("Open") { activate(item.id, true, false) }
                        }
                    }
                    .accessibilityAction(named: "Show in Finder") { reveal(item.id) }
            }
        }
        .accessibilityRotor("Largest items") {
            ForEach(ordered, id: \.id) { item in
                AccessibilityRotorEntry(Text(verbatim: spoken(item)), id: item.id, in: rotor)
            }
        }
    }

    private func spoken(_ tile: RoomMapItem) -> String {
        RoomMapSpeech.label(tile, parentName: level.name, parentBytes: level.allocatedBytes,
                            spoken: RoomFormat.gb, hidden: hidden)
    }

    private func hit(_ point: CGPoint) {
        guard let tile = layer.hit(point) else { lastClickedTile = nil; return }
        let click = NSApp.currentEvent
        let count = click?.type == .leftMouseUp ? click?.clickCount ?? 1 : 1
        let id = tile.item.id
        // A second click that lands on a newly opened level must not open another folder.
        guard count == 1 || (count == 2 && lastClickedTile == id) else { return }
        lastClickedTile = id
        keyboardSelection = nil
        activate(id, count == 2 || tile.isHeader, true)
    }

    private func move(_ direction: RoomMapDirection) -> KeyPress.Result {
        guard let first = ordered.first?.id else { return .ignored }
        if let from = keyboardSelection ?? selection {
            keyboardSelection = layer.neighbour(of: from, direction) ?? from
        } else {
            keyboardSelection = first
        }
        if let keyboardSelection { activate(keyboardSelection, false, false) }
        return .handled
    }
}

/// Layout changes redraw the artwork. Hover, focus and selection update only the outlines above it.
private struct RoomMapArtwork: View, Equatable {
    let items: [RoomMapItem]
    let hidden: Bool

    var body: some View {
        var frame = RoomCanvasFrame()
        for tile in items { Self.draw(tile, in: &frame, hidden: hidden) }
        return Canvas(rendersAsynchronously: true, renderer: frame.renderer)
    }

    static func outline(_ tile: RoomMapItem) -> Path {
        Path(roundedRect: tile.drawRect,
             cornerRadius: tile.role == .group ? RoomTokens.Radius.field : RoomTokens.Radius.tile)
    }

    private static func paintName(_ tile: RoomMapItem, hidden: Bool) -> String {
        if hidden { return tile.isOther ? "Other" : "Hidden" }
        if tile.isOther && tile.otherCount > 0 { return "Other · \(tile.otherCount) small items" }
        return tile.name + (tile.canStepInside && tile.role != .group ? " ›" : "")
    }

    static func draw(_ tile: RoomMapItem, in canvas: inout RoomCanvasFrame, hidden: Bool) {
        guard tile.drawRect.width > 0, tile.drawRect.height > 0 else { return }
        let style = tile.kind.flatMap(RoomTokens.Kind.init(rawValue:))
        let shape = outline(tile)
        let fill = tile.role == .group ? RoomTokens.Surface.track : style?.fill ?? RoomTokens.Surface.track
        canvas.fill(shape, fill, opacity: 1)
        if tile.isPartial {
            canvas.stroke(hatch(in: tile.drawRect), RoomTokens.Surface.hatch,
                          lineWidth: RoomTokens.Map.hatchStroke, clip: shape)
        }
        guard tile.label != .none else { return }
        let labelBox = (tile.headerRect ?? tile.drawRect).insetBy(dx: RoomTokens.Map.labelPaddingX, dy: RoomTokens.Map.labelPaddingY)
        guard labelBox.width > 0, labelBox.height > 0 else { return }
        let size = hidden ? "Hidden" : (tile.isPartial ? "≥ " : "") + RoomFormat.gb(tile.bytes)
        let titleFont = tile.drawRect.width >= 140 && tile.drawRect.height >= 70
            ? RoomTokens.Typography.section : RoomTokens.Typography.caption.weight(.semibold)
        let grouped = tile.role == .group
        let name = RoomCanvasFrame.Line(value: paintName(tile, hidden: hidden),
            font: grouped ? RoomTokens.Typography.micro.weight(.semibold) : titleFont, ink: RoomTokens.Kind.tileInk)
        let figure = RoomCanvasFrame.Line(value: size,
            font: grouped ? RoomTokens.Typography.micro : RoomTokens.Typography.captionNumeric, ink: RoomTokens.Kind.tileInk2)
        canvas.lines(name, tile.label == .nameAndSize ? figure : nil,
                     in: labelBox, inline: grouped, opacity: 1)
    }

    private static func hatch(in rect: CGRect) -> Path {
        Path { path in
            for x in stride(from: rect.minX - rect.height, to: rect.maxX, by: RoomTokens.Map.hatchPitch) {
                path.move(to: CGPoint(x: x, y: rect.maxY))
                path.addLine(to: CGPoint(x: x + rect.height, y: rect.minY))
            }
        }
    }

}
