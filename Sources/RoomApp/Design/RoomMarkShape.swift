import SwiftUI

/// The mark as screens draw it: a room with one corner lifted out. Geometry is RoomMark.svg.
struct RoomMark: Shape {
    nonisolated func path(in rect: CGRect) -> Path {
        let side = min(rect.width, rect.height)
        let origin = CGPoint(x: rect.midX - side / 2, y: rect.midY - side / 2)
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: origin.x + side * x / 64, y: origin.y + side * y / 64)
        }
        var path = Path(RoomPocketMark.roomPath(point))
        path.addPath(Path(RoomPocketMark.tilePath(point)))
        return path
    }
}
