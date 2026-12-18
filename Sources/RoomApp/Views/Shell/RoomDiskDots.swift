import SwiftUI

extension EnvironmentValues {
    /// The disk the home folder is on, for reviews that show what a move would give back.
    @Entry var roomDisk: RoomVolumeCapacity?
}

/// The disk as dots: what is used, the part of it that would go, then rings for what is free.
struct RoomDiskDots: View {
    let usedFraction: Double
    let goingFraction: Double
    var belowGoal = false
    @Environment(\.roomAccent) private var accent

    var body: some View {
        GeometryReader { area in
            let pitch = RoomTokens.Popover.pitch
            let columns = max(2, Int(area.size.width / pitch))
            let used = min(columns - 1, max(1, Int((usedFraction * Double(columns)).rounded())))
            let gap = pitch * (1 - RoomCleanUpStage.fill * 2)
            let width = (area.size.width + gap) / CGFloat(columns)
            let going = goingFraction > 0 ? min(used - 1, max(1, Int((goingFraction * Double(columns)).rounded()))) : 0
            HStack(spacing: gap) {
                RoomPlanDots(color: RoomTokens.Surface.used.opacity(going > 0 ? RoomTokens.CleanUp.staying : 1), pitch: pitch)
                    .frame(width: width * CGFloat(used - going) - gap)
                if going > 0 { RoomPlanDots(color: accent.text, pitch: pitch).frame(width: width * CGFloat(going) - gap) }
                RoomPlanDots(color: belowGoal ? RoomTokens.Status.elevated : RoomTokens.Ink.secondary, rings: true, pitch: pitch)
            }
        }
        .frame(height: RoomTokens.Popover.dots)
    }
}

/// What a move gives back: the disk with the chosen part lit, and free space now and once Trash is emptied.
struct RoomReviewGain: View {
    let disk: RoomVolumeCapacity
    let reclaim: RoomReviewReclaim
    var forPlan = false
    @Environment(\.roomAccent) private var accent
    @Environment(\.roomMotion) private var motion

    var body: some View {
        let used = disk.capacityBytes - disk.freeBytes
        let going = reclaim.bytes ?? 0
        VStack(spacing: RoomTokens.Space.tight) {
            RoomDiskDots(usedFraction: Double(used) / Double(disk.capacityBytes),
                         goingFraction: Double(min(going, used)) / Double(disk.capacityBytes))
            HStack {
                let current = forPlan ? RoomFormat.planFree(disk.freeBytes) : RoomReviewReclaim.freeFigure(disk.freeBytes)
                // What the disk says now is certain, so it leads. The gain is a best case until Trash is
                // emptied and local snapshots let go, so it stays quiet.
                Text("\(current) free now").fontWeight(.semibold).foregroundStyle(RoomTokens.Ink.graphite)
                Spacer(minLength: RoomTokens.Space.row)
                if let future = reclaim.afterTrash(freeBytes: disk.freeBytes, capacityBytes: disk.capacityBytes, forPlan: forPlan) {
                    Text(future).foregroundStyle(RoomTokens.Ink.secondary).contentTransition(.numericText())
                }
            }
            .font(RoomTokens.Typography.captionNumeric)
            .lineLimit(1)
        }
        .animation(motion.animation(RoomTokens.Motion.ui, fallback: nil), value: going)
        .accessibilityElement(children: .combine)
    }

    /// Nothing to draw with Hide on, with nothing chosen, or for things kept on another disk.
    nonisolated static func disk(_ disk: RoomVolumeCapacity?, bytes: Int64, hidden: Bool, onDisk: Bool) -> RoomVolumeCapacity? {
        !hidden && bytes > 0 && onDisk ? disk : nil
    }
}
