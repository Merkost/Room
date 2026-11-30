import AppKit
import RoomCore
import SwiftUI

/// The room map's layout (nav-v3): the largest room gets the first column, the rest pair up in columns; widths and
/// heights follow bytes. Pure, so the frames (and the zoom origins taken from them) are tested.
nonisolated enum RoomDiskRoomsLayout {
    static let maxRooms = 9
    /// Rooms under this share of the level fold into Other once there are more than `foldAfter` rooms, so the last
    /// column never gets so narrow that a name has to be cut (mockup: seven rooms, "Other 8 GB").
    static let foldShare = 0.025
    static let foldAfter = 5
    /// The narrowest a room may be: a 14 pt glyph, a name like "Downloads" and the tile's padding.
    static let minimumTile = CGSize(width: 124, height: 34)

    /// How many of `bytes` (largest first) get a room of their own; the rest join Other.
    static func kept(_ bytes: [Int64], foldedBytes: Int64 = 0) -> Int {
        let total = Double(max(1, bytes.reduce(0, +) + foldedBytes))
        var count = 0
        for (index, value) in bytes.enumerated() {
            if index >= maxRooms - 1 && index < bytes.count - 1 { break }
            if index >= foldAfter && Double(value) / total < foldShare { break }
            count = index + 1
        }
        if count < bytes.count || foldedBytes > 0 { count = min(count, maxRooms - 1) }
        return max(1, count)
    }

    /// Column groups of indices, like the mockup's `cols()`.
    static func columns(count: Int) -> [[Int]] {
        guard count > 0 else { return [] }
        var columns: [[Int]] = [[0]]
        var index = 1
        while index < count {
            columns.append(Array(index..<min(index + 2, count)))
            index += 2
        }
        if columns.count > 3, columns.last?.count == 1, let last = columns.popLast() {
            columns[columns.count - 1].append(contentsOf: last)
        }
        return columns
    }

    /// Frames for `bytes` (largest first) in `size`, with `gap` between rooms and a floor so every room can hold a label.
    static func frames(_ bytes: [Int64], in size: CGSize, gap: CGFloat, minimum: CGSize) -> [CGRect] {
        let groups = columns(count: bytes.count)
        guard !groups.isEmpty, size.width > 0, size.height > 0 else { return [] }
        let weight = { (i: Int) in max(1, Double(bytes[i])) }
        let columnWeights = groups.map { $0.reduce(0) { $0 + weight($1) } }
        let usableWidth = max(0, size.width - gap * CGFloat(groups.count - 1))
        var widths = columnWeights.map { CGFloat($0 / columnWeights.reduce(0, +)) * usableWidth }
        let short = widths.indices.filter { widths[$0] < minimum.width }
        if !short.isEmpty, usableWidth > minimum.width * CGFloat(groups.count) {
            let deficit = short.reduce(CGFloat(0)) { $0 + minimum.width - widths[$1] }
            let others = widths.indices.filter { !short.contains($0) }
            let othersTotal = others.reduce(CGFloat(0)) { $0 + widths[$1] }
            for i in short { widths[i] = minimum.width }
            for i in others { widths[i] -= deficit * widths[i] / max(1, othersTotal) }
        }
        var frames = Array(repeating: CGRect.zero, count: bytes.count)
        var x: CGFloat = 0
        for (column, group) in groups.enumerated() {
            let usableHeight = max(0, size.height - gap * CGFloat(group.count - 1))
            let total = group.reduce(0) { $0 + weight($1) }
            var heights = group.map { CGFloat(weight($0) / total) * usableHeight }
            if group.count == 2 {
                if heights[1] < minimum.height { heights = [usableHeight - minimum.height, minimum.height] }
                else if heights[0] < minimum.height { heights = [minimum.height, usableHeight - minimum.height] }
            }
            var y: CGFloat = 0
            for (row, index) in group.enumerated() {
                frames[index] = CGRect(x: x, y: y, width: widths[column], height: heights[row])
                y += heights[row] + gap
            }
            x += widths[column] + gap
        }
        return frames
    }

    /// Where a step inside zooms from: the room's centre in the map's unit space.
    static func anchor(of frame: CGRect, in size: CGSize) -> UnitPoint {
        guard size.width > 0, size.height > 0 else { return .center }
        return UnitPoint(x: frame.midX / size.width, y: frame.midY / size.height)
    }

    nonisolated enum Direction: CaseIterable, Sendable { case left, right, up, down }

    /// Where an arrow key takes the focus ring: the nearest room that way which shares some of this room's side, and
    /// among equally near ones the one whose middle is closest. At an edge of the map it stays where it is.
    static func neighbour(of index: Int, in frames: [CGRect], toward direction: Direction) -> Int {
        guard frames.indices.contains(index) else { return index }
        let from = frames[index]
        let horizontal = direction == .left || direction == .right
        let candidates = frames.indices.compactMap { i -> (index: Int, distance: CGFloat, offset: CGFloat)? in
            let to = frames[i]
            let distance: CGFloat = switch direction {
            case .left: from.minX - to.maxX
            case .right: to.minX - from.maxX
            case .up: from.minY - to.maxY
            case .down: to.minY - from.maxY
            }
            let shared = horizontal ? min(from.maxY, to.maxY) - max(from.minY, to.minY)
                : min(from.maxX, to.maxX) - max(from.minX, to.minX)
            guard i != index, distance > -0.5, shared > 0.5 else { return nil }
            return (i, distance, abs(horizontal ? to.midY - from.midY : to.midX - from.midX))
        }
        return candidates.min { ($0.distance, $0.offset) < ($1.distance, $1.offset) }?.index ?? index
    }
}

/// One room on the map, as the view needs it.
struct RoomDiskRoom: Identifiable, Equatable {
    let room: RoomMapSelection.Room
    let kind: StorageKind?
    let canStepInside: Bool
    let isOther: Bool
    var id: String { room.path }
}

/// The Disk Map evidence: rooms for the current level. Click to look, click again (or Step inside) to go one level in;
/// a tick on each room, or ⌘-click, selects several. Protected rooms have no tick.
/// With the keyboard: Tab to the map, arrows move between rooms (looking at each), Return steps inside, Space ticks.
/// While rooms are ticked, Return does what a click does and ticks, so a step never drops the ticks.
struct RoomDiskRoomsView: View {
    /// The level on screen. Only the rooms take its identity and its transition, so keyboard focus survives a step.
    let level: String
    let transition: AnyTransition
    let rooms: [RoomDiskRoom]
    let picked: String?
    let selection: RoomMapSelection
    let ticksAvailable: Bool
    let pick: (String) -> Void
    let toggle: (RoomDiskRoom) -> Void
    let stepInside: (String, UnitPoint) -> Void

    @Environment(\.roomAccent) private var accent
    @Environment(\.roomHide) private var hide
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.roomMotion) private var motion
    @State private var hovered: String?
    /// Presses on rooms that stay: each one shakes its room once.
    @State private var refusals: [String: Int] = [:]
    @FocusState private var focused: Bool
    /// The room the keys act on; until one is chosen, the room being looked at.
    @State private var cursor: String?
    /// The ring is for the keyboard: a click can focus the map too, and shows none.
    @State private var showsRing = false
    @State private var size = CGSize.zero

    var body: some View {
        ZStack {
            map
                .id(level)
                .transition(transition)
        }
        .onGeometryChange(for: CGSize.self, of: { $0.size }, action: { size = $0 })
        .focusable()
        // The ring is drawn on the room itself.
        .focusEffectDisabled()
        .focused($focused)
        .onChange(of: focused) { _, now in showsRing = now && RoomSelectionOrigin.controlActivation == .keyboard }
        .onChange(of: level) { _, _ in
            cursor = nil
            hovered = nil
        }
        .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow, .return, .space], phases: [.down, .repeat],
                    action: { key($0) })
    }

    private var map: some View {
        GeometryReader { geometry in
            let frames = roomFrames(in: geometry.size)
            let total = max(1, rooms.reduce(Int64(0)) { $0 + $1.room.bytes })
            ZStack(alignment: .topLeading) {
                ForEach(Array(rooms.enumerated()), id: \.element.id) { index, room in
                    if frames.indices.contains(index) {
                        tile(room, index: index, small: Double(room.room.bytes) / Double(total) < 0.06,
                             anchor: RoomDiskRoomsLayout.anchor(of: frames[index], in: geometry.size))
                            .frame(width: frames[index].width, height: frames[index].height)
                            .offset(x: frames[index].minX, y: frames[index].minY)
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Rooms in this folder")
    }

    private func roomFrames(in size: CGSize) -> [CGRect] {
        RoomDiskRoomsLayout.frames(rooms.map(\.room.bytes), in: size,
                                   gap: RoomTokens.Screen2.planGap, minimum: RoomDiskRoomsLayout.minimumTile)
    }

    private var cursorID: String? {
        [cursor, picked].compactMap { $0 }.first { id in rooms.contains { $0.id == id } } ?? rooms.first?.id
    }

    /// Arrows, Return and Space without modifiers; anything held with them stays with the menus (⌘↑ among them).
    private func key(_ keyPress: KeyPress) -> KeyPress.Result {
        guard keyPress.modifiers.isDisjoint(with: [.command, .option, .control, .shift]),
              let index = rooms.firstIndex(where: { $0.id == cursorID }) else { return .ignored }
        let room = rooms[index]
        let frames = roomFrames(in: size)
        let direction: RoomDiskRoomsLayout.Direction
        switch keyPress.key {
        case .leftArrow: direction = .left
        case .rightArrow: direction = .right
        case .upArrow: direction = .up
        case .downArrow: direction = .down
        case .space:
            guard ticksAvailable else { return .ignored }
            showsRing = true
            cursor = room.id
            if keyPress.phase == .down { press(room) }
            return .handled
        case .return:
            showsRing = true
            cursor = room.id
            guard keyPress.phase == .down else { return .handled }
            if ticksAvailable && !selection.isEmpty {
                press(room)
            } else if room.canStepInside {
                stepInside(room.id, frames.indices.contains(index)
                           ? RoomDiskRoomsLayout.anchor(of: frames[index], in: size) : .center)
            } else {
                pick(room.id)
            }
            return .handled
        default:
            return .ignored
        }
        let next = rooms[RoomDiskRoomsLayout.neighbour(of: index, in: frames, toward: direction)].id
        showsRing = true
        cursor = next
        if next != room.id { pick(next) }
        return .handled
    }

    private func tile(_ room: RoomDiskRoom, index: Int, small: Bool, anchor: UnitPoint) -> some View {
        let isPicked = picked == room.id && selection.isEmpty
        let isTicked = selection.contains(room.id)
        let atKeyboard = focused && showsRing && cursorID == room.id
        let showsTick = ticksAvailable && room.room.protection == nil && !room.isOther
            && (hovered == room.id || atKeyboard || !selection.isEmpty || isTicked)
        let shape = RoundedRectangle(cornerRadius: RoomTokens.Screen2.mapTileRadius)
        let ink = max(4, 20 - Double(index) * 2.6) / 100
        return ZStack(alignment: .topLeading) {
            shape.fill(RoomTokens.Ink.graphite.opacity(hovered == room.id ? ink + 0.05 : ink))
            if isTicked {
                shape.strokeBorder(accent.text, lineWidth: 2)
            } else if isPicked {
                shape.strokeBorder(RoomTokens.Ink.secondary, lineWidth: contrast == .increased ? 2 : 1.5)
            }
            label(room, small: small)
                // The corner holds the tick or the lock, so a name never runs under it.
                .padding(.trailing, ticksAvailable && !room.isOther ? RoomTokens.Control.height - 8 : 0)
                .padding(.horizontal, RoomTokens.Space.row)
                .padding(.vertical, small ? 0 : 10)
                .frame(maxHeight: small ? .infinity : nil, alignment: .leading)
            // A room Room will not move says so where its tick would be; pressing it puts the reason under the map.
            if ticksAvailable, let protection = room.room.protection, !room.isOther,
               hovered == room.id || atKeyboard || !selection.isEmpty {
                let reason = protection.sentence(name: hide.masksNow ? "this folder" : room.room.name)
                Button { press(room) } label: {
                    Image(systemName: "lock.fill")
                        .font(RoomTokens.Typography.roomGlyph)
                        .foregroundStyle(RoomTokens.Ink.tertiary)
                        .frame(width: RoomTokens.Control.height, height: RoomTokens.Control.height)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                // Space on the map does this, so Tab does not stop on it.
                .focusable(false)
                .help(reason)
                .modifier(RoomTileCorner())
                .accessibilityLabel("\(spokenName(room)) stays. \(reason)")
            }
            if showsTick {
                Button {
                    cursor = room.id
                    showsRing = false
                    toggle(room)
                } label: {
                    RoomTick(on: isTicked)
                        .frame(width: RoomTokens.Control.height, height: RoomTokens.Control.height)
                        .contentShape(Rectangle())
                }
                    .buttonStyle(.plain)
                    .focusable(false)
                    .modifier(RoomTileCorner())
                    .accessibilityLabel(isTicked ? "Untick \(spokenName(room))" : "Tick \(spokenName(room))")
            }
        }
        .clipShape(shape)
        .contentShape(shape)
        // Outside the room, so it never reads as the tick's own border.
        .overlay {
            if atKeyboard {
                let outset = RoomTokens.OverviewPlan.focusOffset + RoomTokens.OverviewPlan.focusWall
                RoundedRectangle(cornerRadius: RoomTokens.Screen2.mapTileRadius + outset)
                    .strokeBorder(accent.text, lineWidth: RoomTokens.OverviewPlan.focusWall)
                    .padding(-outset)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        // A refused tick: one short shake. Reduce Motion keeps just the reason under the map.
        .keyframeAnimator(initialValue: CGFloat.zero, trigger: refusals[room.id] ?? 0) { tile, x in
            tile.offset(x: motion.isFull ? x : 0)
        } keyframes: { _ in
            KeyframeTrack {
                LinearKeyframe(-6, duration: 0.08)
                LinearKeyframe(5, duration: 0.1)
                LinearKeyframe(-2, duration: 0.08)
                LinearKeyframe(0, duration: 0.07)
            }
        }
        .onHover { inside in hovered = inside ? room.id : (hovered == room.id ? nil : hovered) }
        .onTapGesture(count: 2) { if room.canStepInside { stepInside(room.id, anchor) } }
        .onTapGesture { tap(room, anchor: anchor) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spokenName(room))
        .accessibilityValue(hide.masksNow ? "size hidden" : RoomFormat.gb(room.room.bytes))
        .accessibilityAddTraits(isTicked || isPicked ? [.isButton, .isSelected] : [.isButton])
        .accessibilityAction { tap(room, anchor: anchor) }
        .help(room.room.protection.map { room.isOther ? "" : $0.sentence(name: hide.masksNow ? "this folder" : room.room.name) } ?? "")
        .accessibilityActions {
            if room.canStepInside { Button("Step inside") { stepInside(room.id, anchor) } }
            if ticksAvailable, room.room.protection == nil, !room.isOther {
                Button(isTicked ? "Untick" : "Tick") { toggle(room) }
            }
        }
    }

    private func press(_ room: RoomDiskRoom) {
        if room.room.protection != nil { refusals[room.id, default: 0] += 1 }
        toggle(room)
    }

    private func tap(_ room: RoomDiskRoom, anchor: UnitPoint) {
        cursor = room.id
        showsRing = false
        let command = NSEvent.modifierFlags.contains(.command)
        if ticksAvailable && (command || !selection.isEmpty) {
            press(room)
        } else if picked == room.id, room.canStepInside {
            stepInside(room.id, anchor)
        } else {
            pick(room.id)
        }
    }

    private func spokenName(_ room: RoomDiskRoom) -> String { hide.masksNow ? "Room, name hidden" : room.room.name }

    @ViewBuilder private func label(_ room: RoomDiskRoom, small: Bool) -> some View {
        let glyph = room.kind.map { RoomOverviewFloorPlan.glyph($0.rawValue) } ?? .folder
        let color = room.kind.flatMap { RoomTokens.Kind(rawValue: $0.rawValue) }?.mark ?? RoomTokens.Ink.secondary
        let name = HStack(spacing: 6) {
            RoomGlyphView(glyph: glyph, size: 14, weight: 1.5).foregroundStyle(color)
            RoomMaskable(room.room.name, kind: .name)
                .font(RoomTokens.Typography.bodyStrong)
                .foregroundStyle(RoomTokens.Ink.graphite)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
        }
        .layoutPriority(1)
        let size = RoomMaskable(RoomFormat.gb(room.room.bytes))
            .font(RoomTokens.Typography.captionNumeric)
            .foregroundStyle(RoomTokens.Ink.secondary)
            .lineLimit(1)
        if small {
            // One line when it fits ("Other 8 GB"); otherwise the name keeps the room and the size gives way.
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 6) { name; size }
                name
            }
        } else {
            VStack(alignment: .leading, spacing: 2) { name; size }
        }
    }
}

/// Where a room's tick, or the lock that stands in for it, sits: its top-right corner, whatever the room's size.
private struct RoomTileCorner: ViewModifier {
    func body(content: Content) -> some View {
        content.padding(2).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
    }
}

/// The zoom when stepping inside (from the room's centre, slightly small) or back out (from the middle, slightly
/// large). Reduce Motion keeps only the fade; the keyboard never animates it.
struct RoomDiskZoom: ViewModifier {
    let scale: CGFloat
    let anchor: UnitPoint
    let opacity: Double
    let blur: CGFloat

    func body(content: Content) -> some View {
        content.scaleEffect(scale, anchor: anchor).opacity(opacity).blur(radius: blur)
    }

    static func transition(inward: Bool, anchor: UnitPoint, motion: RoomMotionPolicy) -> AnyTransition {
        guard motion.isFull else { return .opacity }
        return .asymmetric(
            insertion: .modifier(active: RoomDiskZoom(scale: inward ? 0.9 : 1.06, anchor: inward ? anchor : .center,
                                                     opacity: 0, blur: 4),
                                 identity: RoomDiskZoom(scale: 1, anchor: inward ? anchor : .center, opacity: 1, blur: 0)),
            removal: .identity)
    }
}
