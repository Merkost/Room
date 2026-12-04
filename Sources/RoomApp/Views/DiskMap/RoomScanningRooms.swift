import RoomCore
import SwiftUI

/// What a running (or stopped) scan has to show. Pure, so it is tested.
nonisolated struct RoomScanningPlan: Equatable, Sendable {
    struct Tile: Equatable, Identifiable, Sendable {
        let id: String
        var name: String
        var bytes: Int64
        var kind: String?
        /// From the last map: not read yet this time.
        var isEarlier = false
        /// Small rooms drawn as one.
        var folded = 0
    }

    var tiles: [Tile]
    /// Folders still to read that have no room yet. Nil while the walk has not counted them.
    var left: Int?
    /// How much of the width they wait in.
    var leftShare: Double

    static let leftRange = 0.16...0.28

    static func make(_ map: RoomBlueprint) -> RoomScanningPlan {
        let rooms = map.rooms.filter { $0.bytes > 0 }.sorted { $0.bytes != $1.bytes ? $0.bytes > $1.bytes : $0.name < $1.name }
        let kept = rooms.isEmpty ? 0 : RoomDiskRoomsLayout.kept(rooms.map(\.bytes))
        var tiles = rooms.prefix(kept).map { Tile(id: $0.name, name: $0.name, bytes: $0.bytes, kind: $0.kind, isEarlier: $0.isEarlier) }
        let rest = rooms.dropFirst(kept)
        if !rest.isEmpty {
            tiles.append(Tile(id: "\u{0}smaller", name: "\(rest.count) smaller", bytes: rest.reduce(0) { $0 + $1.bytes },
                              isEarlier: rest.allSatisfy(\.isEarlier), folded: rest.count))
        }
        // Where the last map's rooms stand in for what is left, nothing else has to.
        let left = map.earlierDate == nil ? map.topLevelTotal.map { max(0, $0 - map.measuredCount) } : 0
        let share: Double = switch left {
        case 0: 0
        case let left?: Double(left) / Double(max(1, map.topLevelTotal ?? left))
        case nil: leftRange.upperBound
        }
        return RoomScanningPlan(tiles: tiles, left: left,
                                leftShare: tiles.isEmpty ? 1 : share == 0 ? 0 : min(leftRange.upperBound, max(leftRange.lowerBound, share)))
    }
}

/// Disk Map while it scans, in the rooms the finished map will have: each folder arrives as a lit room once it is read,
/// and what is still to read waits in a dashed one. Only finished folders are drawn.
struct RoomScanningRooms: View, Equatable {
    let map: RoomBlueprint

    @Environment(\.roomMotion) private var motion
    @Environment(\.roomHide) private var hide

    /// Counters arrive far more often than rooms do.
    nonisolated static func == (a: Self, b: Self) -> Bool {
        a.map.id == b.map.id && a.map.lastReflow == b.map.lastReflow && a.map.phase == b.map.phase
            && a.map.topLevelTotal == b.map.topLevelTotal
    }

    var body: some View {
        let plan = RoomScanningPlan.make(map)
        GeometryReader { geometry in
            let gap = RoomTokens.Screen2.planGap, size = geometry.size
            let waiting = plan.leftShare >= 1 ? size.width : (size.width * plan.leftShare).rounded()
            let width = max(0, size.width - (waiting > 0 ? waiting + gap : 0))
            let frames = RoomDiskRoomsLayout.frames(plan.tiles.map(\.bytes), in: CGSize(width: width, height: size.height),
                                                    gap: gap, hidden: hide.masksNow)
            let dots = RoomDiskRoomsLayout.dots(plan.tiles.map(\.bytes), in: frames)
            ZStack(alignment: .topLeading) {
                ForEach(Array(plan.tiles.enumerated()), id: \.element.id) { index, tile in
                    if frames.indices.contains(index) {
                        room(tile, size: frames[index].size, dots: hide.masksNow ? nil : dots[index])
                            .offset(x: frames[index].minX, y: frames[index].minY)
                            .transition(motion.isFull ? .scale(scale: RoomTokens.Scan.roomFrom).combined(with: .opacity) : .opacity)
                    }
                }
                if waiting > 0 {
                    RoomScanRest(left: plan.left.map { $0 == 1 ? "1 folder" : "\($0) folders" },
                                 reading: map.phase == .scanning, cornerRadius: RoomTokens.Screen2.mapTileRadius)
                        .frame(width: waiting, height: size.height)
                        .offset(x: size.width - waiting)
                        .transition(.opacity)
                }
            }
            .animation(motion.animation(RoomTokens.Motion.room, fallback: RoomTokens.Motion.fade), value: plan)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Folders read so far")
    }

    private func room(_ tile: RoomScanningPlan.Tile, size: CGSize, dots: Int?) -> some View {
        RoomDotTile(name: tile.name, masksName: tile.folded == 0, value: RoomFormat.gb(tile.bytes),
                    glyph: tile.folded > 0 ? nil : tile.kind.map(RoomOverviewFloorPlan.glyph) ?? .folder,
                    color: tile.kind.flatMap(RoomTokens.Kind.init(rawValue:))?.mark ?? RoomTokens.Ink.secondary,
                    size: size, dots: dots, lit: !tile.isEarlier)
    }
}
