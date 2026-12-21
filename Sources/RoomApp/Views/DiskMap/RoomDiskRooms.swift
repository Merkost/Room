import AppKit
import RoomCore
import SwiftUI

/// The room map's layout. Pure, so the frames (and the zoom origins taken from them) are tested.
nonisolated enum RoomDiskRoomsLayout {
    static let maxRooms = 9
    /// Rooms under this share of the level fold into Other once there are more than `foldAfter` rooms, so no
    /// room gets so small that its name has to be cut.
    static let foldShare = 0.025
    static let foldAfter = 5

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

    /// Rooms as large as what they hold, in the order given.
    static func frames(_ bytes: [Int64], in size: CGSize, gap: CGFloat, hidden: Bool = false) -> [CGRect] {
        let rooms = RoomCleanUpStage.frames(bytes.enumerated().map { RoomWeighted(id: $0.offset, bytes: $0.element) },
                                            in: size, gap: gap, hidden: hidden)
        return bytes.indices.compactMap { rooms[$0] }
    }

    /// Every dot on a level stands for the same amount: as many for each room as fills the map on the whole.
    @MainActor static func dots(_ bytes: [Int64], in frames: [CGRect]) -> [Int] {
        let pad = RoomTokens.Space.row
        let places = frames.reduce(0) { total, frame in
            let height = frame.height - RoomTokens.Screen2.planDotsTop - pad
            guard height > RoomTokens.Space.group else { return total }
            let grid = RoomCleanUpStage.grid(CGSize(width: frame.width - pad * 2, height: height), pitch: RoomTokens.Screen2.planPitch)
            return total + grid.columns * grid.rows
        }
        let each = Double(max(1, bytes.reduce(0, +))) / Double(max(1, places))
        return bytes.map { max(1, Int((Double($0) / each).rounded())) }
    }

    static let other = "\u{0}other"

    /// How much of each room `things` make up. What has no room of its own is in Other.
    static func shares(_ things: [RoomMapSelection.Room], in rooms: [String]) -> [String: Int64] {
        things.reduce(into: [:]) { found, thing in
            guard let room = rooms.first(where: { thing.path == $0 || thing.path.hasPrefix($0 + "/") })
                ?? rooms.first(where: { $0.hasSuffix(other) }) else { return }
            found[room, default: 0] += thing.bytes
        }
    }

    /// How much of each room is lit: what is ticked, or what the list is about while nothing is; and what is pointed at.
    static func lit(going: [String: Int64], about: [String: Int64], pointedAt thing: RoomMapSelection.Room?,
                    selection: RoomMapSelection, in rooms: [String]) -> [String: Int64] {
        guard let thing, !selection.contains(thing.path), !selection.isCovered(thing.path) else {
            return selection.isEmpty ? about : going
        }
        return going.merging(shares([thing], in: rooms), uniquingKeysWith: +)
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

/// The row under the pointer in the list. Only the map reads it, so moving down the list redraws nothing else.
@Observable @MainActor
final class RoomDiskGlance {
    var thing: RoomMapSelection.Room?
}

/// One room on the map, as the view needs it.
struct RoomDiskRoom: Identifiable, Equatable {
    let room: RoomMapSelection.Room
    let kind: StorageKind?
    let canStepInside: Bool
    let isOther: Bool
    var preview: [RoomDiskPreview.Part] = []
    var id: String { room.path }
}

/// The Disk Map evidence: rooms for the current level. Click to look, click again (or Open) to go one level in;
/// a tick on each room, or ⌘-click, selects several. Protected rooms have no tick.
/// With the keyboard: Tab to the map, arrows move between rooms (looking at each), Return steps inside, Space ticks.
struct RoomDiskRoomsView: View {
    /// The level on screen. Only the rooms take its identity and its transition, so keyboard focus survives a step.
    let level: String
    let transition: AnyTransition
    let rooms: [RoomDiskRoom]
    let picked: String?
    /// A list result can point to a tile without changing which one a click opens.
    var spotlight: String?
    let selection: RoomMapSelection
    /// How much of each room is ticked, where something inside it is.
    let going: [String: Int64]
    /// What the list beside the map is about, lit until something is ticked.
    var about: [String: Int64] = [:]
    let glance: RoomDiskGlance
    /// With the list tucked away, a folder opens immediately and a leaf reveals its details.
    var revealList: (() -> Void)? = nil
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
            let dots = RoomDiskRoomsLayout.dots(rooms.map(\.room.bytes), in: frames)
            let lit = lit
            ZStack(alignment: .topLeading) {
                ForEach(Array(rooms.enumerated()), id: \.element.id) { index, room in
                    if frames.indices.contains(index) {
                        tile(room, small: frames[index].height < RoomTokens.Screen2.planDotsTop + RoomTokens.Space.group,
                             dots: hide.masksNow ? nil : dots[index],
                             lit: lit[room.id], anchor: RoomDiskRoomsLayout.anchor(of: frames[index], in: geometry.size))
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
                                   gap: RoomTokens.Screen2.planGap, hidden: hide.masksNow)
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
            if room.canStepInside {
                stepInside(room.id, frames.indices.contains(index)
                           ? RoomDiskRoomsLayout.anchor(of: frames[index], in: size) : .center)
            } else {
                pick(room.id)
                revealList?()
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

    private func tile(_ room: RoomDiskRoom, small: Bool, dots: Int?, lit: Int64?, anchor: UnitPoint) -> some View {
        let isPicked = picked == room.id
        let isTicked = selection.contains(room.id)
        let atKeyboard = focused && showsRing && cursorID == room.id
        let showsTick = ticksAvailable && room.room.protection == nil && !room.isOther
            && (hovered == room.id || atKeyboard || isTicked)
        let shape = RoundedRectangle(cornerRadius: RoomTokens.Screen2.mapTileRadius)
        let color = Self.color(room)
        return ZStack(alignment: .topLeading) {
            // A room too low for dots says it with its colour.
            shape.fill(color.opacity(small && lit != nil && !hide.masksNow ? RoomTokens.CleanUp.washHover : RoomTokens.CleanUp.wash))
            // A folder lights up while it is pointed at, looked at or ticked; what is ticked or pointed at inside it lights its own share.
            if !small {
                let active = isTicked || isPicked || hovered == room.id
                Group {
                    if !hide.masksNow, !room.preview.isEmpty, lit == nil || isTicked {
                        RoomDiskPreview(parts: room.preview, color: color, active: active)
                    } else {
                        RoomPlanDots(color: color, count: dots,
                                     bright: bright(room, of: dots, lit: lit, whole: active), dims: true)
                    }
                }
                .padding(.top, RoomTokens.Screen2.planDotsTop)
                .padding([.horizontal, .bottom], RoomTokens.Space.row)
            }
            if isTicked {
                shape.strokeBorder(accent.text, lineWidth: 2)
            } else if isPicked || spotlight == room.id {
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
               hovered == room.id || atKeyboard {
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
        .keyframeAnimator(initialValue: CGFloat.zero, trigger: refusals[room.id] ?? 0) { [full = motion.isFull] tile, x in
            tile.offset(x: full ? x : 0)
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
            if room.canStepInside { Button("Open") { stepInside(room.id, anchor) } }
            if ticksAvailable, room.room.protection == nil, !room.isOther {
                Button(isTicked ? "Untick" : "Tick") { toggle(room) }
            }
        }
    }

    private var lit: [String: Int64] {
        RoomDiskRoomsLayout.lit(going: going, about: about, pointedAt: glance.thing, selection: selection, in: rooms.map(\.id))
    }

    private func bright(_ room: RoomDiskRoom, of dots: Int?, lit: Int64?, whole: Bool) -> Int {
        guard !selection.contains(room.id), let dots, let lit else { return whole ? .max : 0 }
        return max(1, Int((Double(dots) * Double(lit) / Double(max(1, room.room.bytes))).rounded()))
    }

    private func press(_ room: RoomDiskRoom) {
        if room.room.protection != nil { refusals[room.id, default: 0] += 1 }
        toggle(room)
    }

    private func tap(_ room: RoomDiskRoom, anchor: UnitPoint) {
        cursor = room.id
        showsRing = false
        if ticksAvailable, NSEvent.modifierFlags.contains(.command) {
            press(room)
        } else if room.canStepInside, revealList != nil || picked == room.id {
            stepInside(room.id, anchor)
        } else {
            pick(room.id)
            revealList?()
        }
    }

    private func spokenName(_ room: RoomDiskRoom) -> String { hide.masksNow ? "Room, name hidden" : room.room.name }

    private static func color(_ room: RoomDiskRoom) -> Color {
        room.kind.flatMap { RoomTokens.Kind(rawValue: $0.rawValue) }?.mark ?? RoomTokens.Ink.secondary
    }

    @ViewBuilder private func label(_ room: RoomDiskRoom, small: Bool) -> some View {
        let glyph = room.kind.map { RoomOverviewFloorPlan.glyph($0.rawValue) } ?? .folder
        let name = HStack(spacing: 6) {
            RoomGlyphView(glyph: glyph, size: 14, weight: 1.5).foregroundStyle(Self.color(room))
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
            // One line when it fits ("Other 8 GB"), then two, and in a room too low for that the name alone.
            ViewThatFits {
                HStack(alignment: .firstTextBaseline, spacing: 6) { name; size }
                VStack(alignment: .leading, spacing: 2) { name; size }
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
