import SwiftUI

/// The scan animation. A room's walls trace while it is scanned, its dots light only as far as the engine has counted,
/// and the figure appears when it is done. Nothing moves once the scan ends.

/// Overview and Developer: the rooms of the start screen, lighting up as they are scanned.
struct RoomScanBoard: View {
    let tiles: [RoomScanTile]
    let color: (RoomScanTile) -> Color
    /// Nil where the rooms are parts of the screen they are on.
    var open: ((String) -> Void)?

    var body: some View {
        RoomPreviewRooms(parts: tiles.map { .init(title: $0.title, detail: $0.detail, glyph: $0.glyph, color: color($0), scan: $0) },
                         open: open)
            .accessibilityLabel("Scan progress")
    }
}

/// What a scan has not read yet: an empty room whose wall is traced while the scan runs, and a count of what is left.
struct RoomScanRest: View {
    var title: String? = nil
    /// "11 folders". Nil while nothing has been counted.
    let left: String?
    let reading: Bool
    var cornerRadius = RoomTokens.Screen2.planRadius

    var body: some View {
        ZStack(alignment: .topLeading) {
            RoomScanOutline(cornerRadius: cornerRadius, reading: reading, done: false)
            VStack(alignment: .leading, spacing: 2) {
                Text(title ?? (reading ? "Still to scan" : "Not scanned"))
                    .font(RoomTokens.Typography.bodyStrong).foregroundStyle(RoomTokens.Ink.graphite)
                if let left {
                    Text(left).font(RoomTokens.Typography.captionNumeric).foregroundStyle(RoomTokens.Ink.secondary)
                        .contentTransition(.numericText())
                }
            }
            .lineLimit(1)
            .padding(.horizontal, RoomTokens.Screen2.planPad)
            .padding(.top, RoomTokens.Space.row)
        }
        .accessibilityElement(children: .combine)
    }
}

/// A room's wall: a dash that laps it while it is read, a dashed plan before, a quiet line after.
struct RoomScanOutline: View {
    let cornerRadius: CGFloat
    let reading: Bool
    let done: Bool
    /// The room's own colour. Nil is the accent.
    var color: Color?

    @Environment(\.roomMotion) private var motion
    @Environment(\.roomAccent) private var accent

    private var ink: Color { color ?? accent.text }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius).inset(by: 1)
        Group {
            if reading, motion.isFull {
                TimelineView(.animation) { context in
                    let lap = RoomTokens.Motion.traceLap
                    let phase = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: lap) / lap
                    let end = phase + Double(RoomTokens.Motion.traceDashFraction)
                    ZStack {
                        shape.stroke(ink.opacity(0.25), lineWidth: 1.5)
                        shape.trim(from: phase, to: min(1, end)).stroke(ink, lineWidth: 2)
                        if end > 1 { shape.trim(from: 0, to: end - 1).stroke(ink, lineWidth: 2) }
                    }
                }
            } else if reading {
                shape.stroke(ink, lineWidth: 2)
            } else {
                shape.stroke(RoomTokens.Surface.line2, style: StrokeStyle(lineWidth: 1, dash: done ? [] : [4, 4]))
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// The finished room's check, drawn once.
struct RoomScanCheck: View {
    var color: Color
    @Environment(\.roomMotion) private var motion
    @State private var drawn = false

    var body: some View {
        RoomTickMark()
            .trim(from: 0, to: drawn || !motion.isFull ? 1 : 0)
            .stroke(color, style: StrokeStyle(lineWidth: RoomTokens.Screen2.tickStroke, lineCap: .round, lineJoin: .round))
            .frame(width: RoomTokens.Screen2.tick, height: RoomTokens.Screen2.tick)
            .onAppear { withAnimation(motion.animation(RoomTokens.Motion.success, fallback: nil)) { drawn = true } }
            .accessibilityHidden(true)
    }
}
