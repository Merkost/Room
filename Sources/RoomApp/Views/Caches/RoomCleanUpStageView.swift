import AppKit
import RoomCore
import SwiftUI

/// What the pointer or the keyboard is on. Read only by the line under the picture, so moving across it redraws one line.
@Observable @MainActor
final class RoomCleanUpPointer {
    var hovered: RoomCleanUpItem?
    var focused: RoomCleanUpItem?
    var item: RoomCleanUpItem? { hovered ?? focused }
}

/// Everything that could go, as rooms of dots. A ticked room is lit, and its dots are counted in the selection.
struct RoomCleanUpStageView: View {
    let items: [RoomCleanUpItem]
    let mode: RoomCleanUpStage.Mode
    let pointer: RoomCleanUpPointer
    let enabled: Bool
    /// Places a running scan has still to read. Nil once it is done.
    var left: Int? = nil
    let toggle: (RoomCleanUpItem) -> Void
    /// Where this edition ticks what it can't tick here. `inside` opens the folder itself.
    let showOnMap: (URL, _ inside: Bool) -> Void
    let showList: (Set<String>) -> Void

    @Environment(\.roomHide) private var hide
    @Environment(\.roomMotion) private var motion
    @Environment(\.roomAccent) private var accent
    @FocusState private var focused: String?
    @State private var size = CGSize.zero
    @State private var stage = RoomCleanUpStage()
    @State private var flight: Flight?
    @State private var hovered: String?

    /// Dots on their way: where each one was when the picture last changed.
    private struct Flight: Equatable {
        let from: [String: [RoomCleanUpStage.Dot]]
        let start: Date
        let length: TimeInterval
    }

    private struct Key: Equatable {
        let items: [RoomCleanUpItem]
        let mode: RoomCleanUpStage.Mode
        let size: CGSize
        let hidden: Bool
    }

    var body: some View {
        let byID = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        ZStack(alignment: .topLeading) {
            ForEach(stage.tiles) { tile in
                tileView(tile, item: byID[tile.id])
                    .frame(width: tile.buttonFrame.width, height: tile.buttonFrame.height)
                    .offset(x: tile.buttonFrame.minX, y: tile.buttonFrame.minY)
            }
            .animation(hide.masksNow ? nil : motion.animation(RoomTokens.Motion.ui, fallback: nil), value: stage.tiles.map(\.buttonFrame))
            if mode == .age { axis }
            bag
            TimelineView(.animation(paused: flight == nil)) { tick in
                Canvas { context, _ in draw(in: &context, at: tick.date, byID: byID) }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .frame(minHeight: RoomTokens.CleanUp.minHeight)
        .onGeometryChange(for: CGSize.self, of: { $0.size }, action: { size = $0 })
        .onChange(of: Key(items: items, mode: mode, size: size, hidden: hide.masksNow), initial: true) { old, new in
            lay(new, flies: motion.isFull && !stage.tiles.isEmpty && old.size == new.size && old.hidden == new.hidden)
        }
        .onChange(of: focused) { _, id in pointer.focused = id.flatMap { byID[$0] } }
        .onDisappear {
            pointer.hovered = nil
            pointer.focused = nil
        }
        .task(id: flight) {
            guard let flight else { return }
            do { try await Task.sleep(for: .seconds(flight.length)) } catch { return }
            self.flight = nil
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("What could go")
    }

    private func lay(_ key: Key, flies: Bool) {
        let now = Date()
        let from = Dictionary(stage.tiles.map { tile in
            (tile.id, tile.home.indices.map { position(of: $0, in: tile, at: now) })
        }, uniquingKeysWith: { first, _ in first })
        stage = .make(items: key.items, mode: key.mode, size: key.size, now: now, hidden: key.hidden, order: stage.order,
                      metrics: .init(labelWidth: RoomTokens.Screen2.planMinFreeWidth))
        guard flies else { return flight = nil }
        let most = stage.tiles.map(\.home.count).max() ?? 0
        flight = Flight(from: from, start: now,
                        length: RoomTokens.CleanUp.flight + Double(most) * RoomTokens.CleanUp.flightStep)
    }

    private func position(of index: Int, in tile: RoomCleanUpStage.Tile, at now: Date) -> RoomCleanUpStage.Dot {
        let to = tile.target(index)
        guard let flight, let dots = flight.from[tile.id], dots.indices.contains(index) else { return to }
        let from = dots[index]
        guard from != to else { return to }
        let elapsed = now.timeIntervalSince(flight.start) - Double(index) * RoomTokens.CleanUp.flightStep
        let part = CGFloat(RoomTokens.CleanUp.flightCurve.value(at: min(1, max(0, elapsed / RoomTokens.CleanUp.flight))))
        let lift = RoomTokens.CleanUp.flightLift + CGFloat(index % 7) * RoomTokens.CleanUp.flightLiftStep
        return .init(x: from.x + (to.x - from.x) * part, y: from.y + (to.y - from.y) * part - sin(.pi * part) * lift,
                     radius: from.radius + (to.radius - from.radius) * part)
    }

    private func draw(in context: inout GraphicsContext, at now: Date, byID: [String: RoomCleanUpItem]) {
        func fill(_ dot: RoomCleanUpStage.Dot, _ color: Color) {
            let box = CGRect(x: dot.x - dot.radius, y: dot.y - dot.radius, width: dot.radius * 2, height: dot.radius * 2)
            context.fill(Path(ellipseIn: box), with: .color(color))
        }
        let staying = RoomTokens.CleanUp.staying
        // What is going is lit where it lives, as everywhere else in Room. A running scan lights all it has found.
        for tile in stage.tiles {
            let color = color(byID[tile.id])
            let lit = left == nil ? tile.going : tile.home.count
            for (index, dot) in tile.home.enumerated() { fill(dot, index < lit ? color : color.opacity(staying)) }
        }
        // And counted again in the selection. A dot on its way home fades into its place.
        for tile in stage.tiles {
            let color = color(byID[tile.id])
            for (index, home) in tile.home.enumerated() {
                let dot = position(of: index, in: tile, at: now)
                let away = hypot(dot.x - home.x, dot.y - home.y)
                guard away > 0.5 else { continue }
                fill(dot, index < tile.going ? color : color.opacity(min(1, away / RoomTokens.CleanUp.fade)))
            }
        }
    }

    private func color(_ item: RoomCleanUpItem?) -> Color {
        item.map { (RoomTokens.Kind(rawValue: $0.kind.rawValue) ?? .system).mark } ?? RoomTokens.Ink.tertiary
    }

    @ViewBuilder private func tileView(_ tile: RoomCleanUpStage.Tile, item: RoomCleanUpItem?) -> some View {
        let shape = RoundedRectangle(cornerRadius: RoomTokens.Screen2.planRadius)
        let isCluster = stage.axisY != nil && item != nil
        let wash = item?.isTicked == true || left != nil ? RoomTokens.CleanUp.washTicked
            : hovered == tile.id ? RoomTokens.CleanUp.wash : RoomTokens.CleanUp.washIdle
        Button {
            guard let item else {
                if tile.id == RoomCleanUpStage.rest, !stage.extraIDs.isEmpty { showList(stage.extraIDs) }
                return
            }
            if item.tickable { toggle(item) } else if let url = item.url { showOnMap(url, item.part == .builds) }
        } label: {
            ZStack(alignment: isCluster ? .bottom : .topLeading) {
                if isCluster { Color.clear } else { shape.fill(color(item).opacity(wash)) }
                name(tile, item: item)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(shape)
        }
        .buttonStyle(RoomStillStyle())
        .disabled(item == nil ? left != nil : !enabled && item?.tickable == true)
        .focused($focused, equals: tile.id)
        .animation(motion.animation(RoomTokens.Motion.quick, fallback: nil), value: wash)
        .onHover { inside in
            hovered = inside ? tile.id : (hovered == tile.id ? nil : hovered)
            if inside { pointer.hovered = item } else if pointer.hovered == item { pointer.hovered = nil }
        }
        .contextMenu {
            if let url = item?.url { Button("Show in Finder") { reveal(url) } }
        }
        .accessibilityLabel(label(tile, item: item))
        .accessibilityValue(item.map { item in
            let size = hide.masksNow ? "size hidden" : RoomFormat.gb(item.bytes)
            let selection = item.isPartial && !hide.masksNow ? "partly chosen" : item.isTicked ? "chosen" : "not chosen"
            return item.tickable ? "\(size), \(selection)" : size
        } ?? (hide.masksNow ? "size hidden" : RoomFormat.gb(tile.bytes)))
        .accessibilityAddTraits(item?.isTicked == true ? .isSelected : [])
        .accessibilityHint(item.map { item in
            let action = item.tickable ? (item.isTicked ? "Deselect" : "Select for review") : "Show on the Disk Map"
            return hide.masksNow ? action : action + ". " + item.detail(showDate: mode == .age)
        } ?? "Shows the places in this group")
    }

    @ViewBuilder private func name(_ tile: RoomCleanUpStage.Tile, item: RoomCleanUpItem?) -> some View {
        let text = item?.chartName ?? "\(tile.count) smaller"
        if stage.axisY != nil, item == nil {
            HStack(spacing: RoomTokens.Space.tight) {
                Text(moreTitle(tile)).font(RoomTokens.Typography.caption).fontWeight(.medium)
                Image(systemName: "chevron.right").font(RoomTokens.Typography.micro)
            }
            .lineLimit(1)
            .foregroundStyle(accent.text)
            .frame(width: RoomCleanUpStage.extraLabelWidth, height: tile.frame.height)
        } else if stage.axisY != nil {
            // With Disk Map actions in the scan, even small clusters need a
            // caption. The arrow distinguishes opening from selecting.
            if !tile.isSmall {
                HStack(spacing: RoomTokens.Space.tight) {
                    if stage.showsActions, let item { indicator(item) }
                    RoomMaskable(text, kind: .name)
                        .font(RoomTokens.Typography.micro)
                        .foregroundStyle(item?.isTicked == true ? RoomTokens.Ink.graphite : RoomTokens.Ink.secondary)
                        .lineLimit(1).minimumScaleFactor(0.9).truncationMode(.middle)
                }
                .frame(width: tile.buttonFrame.width, height: tile.buttonFrame.height - tile.frame.height)
            }
        } else {
            VStack(alignment: .leading, spacing: 1) {
                Group { if item == nil { Text(text) } else { RoomMaskable(text, kind: .name) } }
                    .font(tile.isSmall ? RoomTokens.Typography.micro : RoomTokens.Typography.bodyStrong)
                    .foregroundStyle(RoomTokens.Ink.graphite)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                if !tile.isSmall {
                    RoomMaskable(RoomFormat.gb(tile.bytes)).font(RoomTokens.Typography.captionNumeric)
                        .foregroundStyle(RoomTokens.Ink.secondary).lineLimit(1)
                }
            }
            .padding(.trailing, item != nil && left == nil ? RoomTokens.CleanUp.tick + RoomTokens.Space.tight : 0)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .bottomTrailing) {
                if let item, left == nil { indicator(item) }
            }
            .padding(.horizontal, tile.isSmall ? RoomTokens.Space.row : RoomTokens.Screen2.planPad)
            .padding(.top, tile.isSmall ? RoomTokens.Space.tight : RoomTokens.Space.row)
        }
    }

    @ViewBuilder private func indicator(_ item: RoomCleanUpItem) -> some View {
        if item.tickable {
            RoomTick(on: item.isTicked, partial: !hide.masksNow && item.isPartial, size: RoomTokens.CleanUp.tick)
        } else {
            Image(systemName: "arrow.forward")
                .font(RoomTokens.Typography.caption)
                .foregroundStyle(RoomTokens.Ink.secondary)
                .accessibilityHidden(true)
        }
    }

    private func moreTitle(_ tile: RoomCleanUpStage.Tile) -> String {
        tile.count == stage.undatedCount ? "\(tile.count) undated" : "\(tile.count) more"
    }

    private func label(_ tile: RoomCleanUpStage.Tile, item: RoomCleanUpItem?) -> String {
        guard let item else {
            return stage.axisY == nil ? "\(tile.count) smaller things" : moreTitle(tile)
        }
        return hide.masksNow ? "Name hidden" : item.name
    }

    @ViewBuilder private var axis: some View {
        let area = CGRect(x: 0, y: 0, width: max(1, stage.bag.minX), height: size.height)
        if let axisY = stage.axisY {
            ForEach(RoomCleanUpStage.months, id: \.0) { months, title in
                Text(title).font(RoomTokens.Typography.micro).foregroundStyle(RoomTokens.Ink.tertiary)
                    .fixedSize()
                    .position(x: RoomCleanUpStage.x(months: Double(months), in: area, metrics: .init()), y: axisY)
            }
            .accessibilityHidden(true)
        } else if !stage.tiles.isEmpty {
            Text("No dates in this scan")
                .font(RoomTokens.Typography.caption).foregroundStyle(RoomTokens.Ink.secondary)
                .position(x: area.midX, y: size.height - RoomTokens.Space.row)
        }
    }

    @ViewBuilder private var bag: some View {
        if let left {
            RoomScanRest(left: left == 1 ? "1 place" : "\(left) places", reading: true)
                .frame(width: stage.bag.width, height: stage.bag.height)
                .offset(x: stage.bag.minX, y: stage.bag.minY)
                .allowsHitTesting(false)
        } else {
            chosen
        }
    }

    private var chosen: some View {
        let going = RoomCleanUpList.goingBytes(items)
        let mapOnly = RoomCleanUpList.destinations(items).mapOnly
        let shape = RoundedRectangle(cornerRadius: RoomTokens.Screen2.planRadius)
        return VStack(alignment: .leading, spacing: 1) {
            if going > 0 { RoomMaskable(RoomFormat.gb(going)).font(RoomTokens.Screen2.figure).foregroundStyle(accent.text) }
            if mapOnly {
                Label("Pick on the map", systemImage: "arrow.forward")
                    .font(RoomTokens.Typography.bodyStrong).foregroundStyle(accent.text)
                Text("Choose a tile to see it on the Disk Map.")
                    .font(RoomTokens.Typography.caption).foregroundStyle(RoomTokens.Ink.secondary)
                    .lineLimit(3)
            } else {
                Text(going > 0 ? "chosen" : "Nothing chosen yet").font(RoomTokens.Typography.caption).foregroundStyle(RoomTokens.Ink.secondary)
            }
        }
        .lineLimit(1)
        .padding(RoomTokens.Screen2.planPad)
        .frame(width: stage.bag.width, height: stage.bag.height, alignment: .topLeading)
        .background { shape.strokeBorder(RoomTokens.Ink.tertiary, style: StrokeStyle(lineWidth: 1.5, dash: RoomTokens.CleanUp.dash)) }
        .offset(x: stage.bag.minX, y: stage.bag.minY)
        .allowsHitTesting(false)
        .accessibilityElement(children: .combine)
    }

    private func reveal(_ url: URL) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
}

/// A room's dots are drawn over it, so it neither shrinks when pressed nor greys out while a scan runs.
private struct RoomStillStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { configuration.label }
}

/// Details for the room the pointer or keyboard is on.
struct RoomCleanUpReadout: View {
    let pointer: RoomCleanUpPointer
    let unit: Int64
    let selectionHint: String
    var scanning = false
    var showDate = false
    @Environment(\.roomHide) private var hide

    var body: some View {
        VStack(alignment: .leading, spacing: RoomTokens.Space.tight) {
            readout
                .accessibilityHidden(pointer.item != nil)
            if !hide.masksNow, let item = pointer.item, item.isFound || item.part == .untouched {
                RoomReclaimNote(url: item.url)
            }
        }
        .frame(maxWidth: .infinity, minHeight: RoomTokens.CleanUp.readout, alignment: .leading)
    }

    private var readout: some View {
        Group {
            if let item = pointer.item, !hide.masksNow {
                Text("\(Text(verbatim: item.name).foregroundStyle(RoomTokens.Ink.graphite).fontWeight(.medium))  \(Text(verbatim: item.detail(showDate: showDate)))")
            } else if scanning {
                Text("A scan only reads. Nothing moves.")
            } else {
                Text(hide.masksNow ? "Nothing moves without a review." : "\(selectionHint) Each dot is \(RoomFormat.gb(unit)).")
            }
        }
        .font(RoomTokens.Typography.body)
        .foregroundStyle(RoomTokens.Ink.secondary)
        .lineLimit(1)
        .truncationMode(.tail)
    }
}
