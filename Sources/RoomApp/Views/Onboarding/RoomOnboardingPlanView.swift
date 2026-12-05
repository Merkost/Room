import SwiftUI

/// The person's own Mac (step 1), drawn the way Overview draws it before a scan: used space as dim dots, free space as
/// rings. The rings pop in once in a diagonal wave and swell under the pointer, then relax. Nothing moves at rest.
struct RoomOnboardingPlanView: View {
    let plan: RoomOverviewPlanInput
    let size: CGSize
    let hidden: Bool

    @Environment(\.roomMotion) private var motion
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var appeared = false
    @State private var pointer: CGPoint?

    private typealias Onboarding = RoomTokens.Onboarding

    var body: some View {
        let floor = RoomOverviewFloorPlan.make(kinds: nil, notMappedBytes: 0, freeBytes: plan.freeBytes, capacityBytes: plan.capacityBytes)
        let frames = RoomOverviewFloorPlan.frames(floor.rooms, in: size, gap: RoomTokens.Screen2.planGap, hidden: hidden)
        let pad = RoomTokens.Screen2.planPad
        let pitch = hidden ? RoomTokens.Screen2.planPitch : floor.rooms.compactMap { room in
            frames[room.id].map {
                RoomCleanUpStage.pitch(floor.dots(room.bytes), in: $0.insetBy(dx: pad, dy: pad).size, range: RoomCleanUpStage.Metrics().pitch)
            }
        }.min() ?? RoomTokens.Screen2.planPitch
        ZStack(alignment: .topLeading) {
            ForEach(floor.rooms) { room in
                let frame = frames[room.id] ?? .zero
                let count = hidden ? nil : floor.dots(room.bytes)
                Group {
                    if room.isFree { free(frame.insetBy(dx: pad, dy: pad), count: count, pitch: pitch) } else { used(count: count, pitch: pitch) }
                }
                .padding(pad)
                .frame(width: frame.width, height: frame.height, alignment: .topLeading)
                .background { wall(free: room.isFree) }
                .offset(x: frame.minX, y: frame.minY)
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .contentShape(Rectangle())
        .onContinuousHover(coordinateSpace: .local) { phase in
            guard motion.isFull else { return }
            switch phase {
            case .active(let location): pointer = location
            case .ended: pointer = nil
            }
        }
        .onAppear { Task { @MainActor in appeared = true } }
    }

    @ViewBuilder private func wall(free: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: RoomTokens.Screen2.planRadius)
        if free {
            shape.strokeBorder(contrast == .increased ? RoomTokens.Ink.secondary : RoomTokens.Surface.line2, lineWidth: 1)
        } else {
            shape.fill(RoomTokens.Ink.tertiary.opacity(RoomTokens.CleanUp.wash))
        }
    }

    /// Used space Room has not looked inside: one colour, never a guess.
    private func used(count: Int?, pitch: CGFloat) -> some View {
        RoomPlanDots(color: RoomTokens.Ink.tertiary, count: count, pitch: pitch, dims: true)
            .help(RoomOnboardingCopy.notMappedDetail(plan, hidden: hidden, format: RoomFormat.gb))
            .opacity(appeared ? 1 : 0)
            .animation(motion.isFull ? RoomTokens.Motion.standard.delay(RoomTokens.Motion.popSpread / 2) : RoomTokens.Motion.fade,
                       value: appeared)
    }

    /// On the lattice `RoomPlanDots` uses, one view a ring so each can move.
    private func free(_ area: CGRect, count: Int?, pitch: CGFloat) -> some View {
        let d = pitch * RoomCleanUpStage.fill * 2
        let (columns, rows) = RoomCleanUpStage.grid(area.size, pitch: pitch)
        let across = columns > 1 ? (area.width - d) / CGFloat(columns - 1) : pitch
        let total = min(count ?? .max, rows * columns)
        let span = Double(max(1, columns + rows - 2))
        return ZStack(alignment: .topLeading) {
            ForEach(0..<total, id: \.self) { index in
                let column = index % columns, row = index / columns
                let center = CGPoint(x: CGFloat(column) * across + d / 2, y: CGFloat(row) * pitch + d / 2)
                ring(at: center, in: area, diameter: d, delay: RoomTokens.Motion.popSpread * Double(column + row) / span)
            }
        }
        .frame(width: area.width, height: area.height, alignment: .topLeading)
    }

    private func ring(at center: CGPoint, in area: CGRect, diameter: CGFloat, delay: TimeInterval) -> some View {
        let swell = swell(at: CGPoint(x: area.minX + center.x, y: area.minY + center.y))
        return Circle()
            .strokeBorder(swell > 1.05 ? RoomTokens.Ink.graphite : RoomTokens.Ink.secondary.opacity(RoomContrast.ringOpacity(contrast)),
                          lineWidth: RoomTokens.Dots.freeRingStroke)
            .frame(width: diameter, height: diameter)
            .scaleEffect(swell)
            .animation(motion.isFull ? RoomTokens.Motion.swell : nil, value: swell)
            .scaleEffect(appeared || !motion.isFull ? 1 : Onboarding.ringPopFrom)
            .opacity(appeared ? 1 : 0)
            .animation(motion.isFull ? RoomTokens.Motion.pop.delay(delay) : RoomTokens.Motion.fade, value: appeared)
            .position(center)
    }

    /// 1 at rest; up to 1 + gain for the ring under the pointer, easing out over `swellReach`.
    private func swell(at center: CGPoint) -> CGFloat {
        guard let pointer, motion.isFull else { return 1 }
        let distance = hypot(center.x - pointer.x, center.y - pointer.y)
        let reach = max(0, 1 - distance / Onboarding.swellReach)
        return 1 + Onboarding.swellGain * reach * reach
    }
}

/// Unreadable capacity or a disk over 26 TB: no plan, no ring, no number; the mark in a dashed wall.
struct RoomOnboardingPlanUnavailable: View {
    let size: CGSize

    @Environment(\.roomMotion) private var motion
    @State private var appeared = false

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: RoomTokens.Radius.plan)
                .strokeBorder(RoomTokens.Surface.line2, style: StrokeStyle(lineWidth: 1, dash: RoomTokens.OverviewPlan.dashedWall.dash))
            RoomMark()
                .fill(RoomTokens.Ink.secondary.opacity(RoomTokens.Onboarding.markOpacity), style: FillStyle(eoFill: true))
                .frame(width: RoomTokens.Onboarding.markSize, height: RoomTokens.Onboarding.markSize)
                .scaleEffect(appeared || !motion.isFull ? 1 : RoomTokens.Onboarding.ringPopFrom)
                .opacity(appeared ? 1 : 0)
                .animation(motion.isFull ? RoomTokens.Motion.pop : RoomTokens.Motion.fade, value: appeared)
        }
        .frame(width: size.width, height: size.height)
        .onAppear { Task { @MainActor in appeared = true } }
        .allowsHitTesting(false)
    }
}
