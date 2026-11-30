import SwiftUI

/// Disk Map before there is a map: the shape of one, drawn as planned walls, with one line on how to read it. It
/// names no folder and sizes nothing.
struct RoomDiskMapPlan: View {
    /// Unit rectangles: one large room, then smaller ones, as a map lays out its folders.
    static let rooms: [CGRect] = [
        CGRect(x: 0, y: 0, width: 0.34, height: 1),
        CGRect(x: 0.34, y: 0, width: 0.40, height: 0.55),
        CGRect(x: 0.34, y: 0.55, width: 0.40, height: 0.45),
        CGRect(x: 0.74, y: 0, width: 0.26, height: 0.68),
        CGRect(x: 0.74, y: 0.68, width: 0.26, height: 0.32),
    ]

    var body: some View {
        GeometryReader { geometry in
            let gap = RoomTokens.Screen2.planGap
            ZStack(alignment: .topLeading) {
                ForEach(Self.rooms.indices, id: \.self) { index in
                    let unit = Self.rooms[index]
                    RoomScanOutline(cornerRadius: RoomTokens.Screen2.planRadius, reading: false, done: false)
                        .overlay {
                            if index == 0 {
                                Text("Each folder becomes a room, sized by what it holds")
                                    .font(RoomTokens.Typography.caption)
                                    .foregroundStyle(RoomTokens.Ink.secondary)
                                    .multilineTextAlignment(.center)
                                    .padding(RoomTokens.Screen2.planPad)
                            }
                        }
                        .frame(width: max(0, unit.width * (geometry.size.width + gap) - gap),
                               height: max(0, unit.height * (geometry.size.height + gap) - gap))
                        .offset(x: unit.minX * (geometry.size.width + gap), y: unit.minY * (geometry.size.height + gap))
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}
