import Foundation
import RoomCore
import SwiftUI

/// The free space a review works towards. It stays with the disk the person saw: later measurements can change what is
/// still missing, not what was asked for.
nonisolated struct RoomSpacePlanGoal: Equatable, Sendable {
    let volumeID: String
    let device: UInt64
    let freeTarget: Int64

    init?(disk: RoomVolumeCapacity?, freeTarget: Int64) {
        guard let disk, let volume = disk.volumeID, !volume.isEmpty, let device = disk.device else { return nil }
        volumeID = volume
        self.device = device
        self.freeTarget = freeTarget
    }

    enum Status: Equatable, Sendable {
        case unknown, short(Int64), projected, reached

        var text: String {
            switch self {
            case .unknown: "Savings unknown"
            case .short(let gap): "\(RoomFormat.planAmount(gap)) short"
            case .projected: "Within reach"
            case .reached: "Already enough space"
            }
        }
    }

    var line: String { "Target \(RoomFormat.planAmount(freeTarget)) free" }

    func matches(_ disk: RoomVolumeCapacity?) -> Bool {
        disk?.device == device && disk?.volumeID == volumeID
    }

    func status(disk: RoomVolumeCapacity?, reclaim: RoomReviewReclaim, hasSelection: Bool = true) -> Status? {
        guard let disk, matches(disk) else { return nil }
        guard disk.freeBytes < freeTarget else { return .reached }
        guard hasSelection else { return .short(freeTarget - disk.freeBytes) }
        guard reclaim.onDisk, let gain = reclaim.measuredGain,
              let after = disk.projectedFree(gaining: gain, from: device) else { return .unknown }
        return after < freeTarget ? .short(freeTarget - after) : .projected
    }

    func progress(on disk: RoomVolumeCapacity?) -> String? {
        guard let disk, matches(disk) else { return nil }
        let available = RoomFormat.planFree(disk.freeBytes)
        if disk.freeBytes >= freeTarget { return "\(available) free now. Target reached." }
        return "\(available) free now. \(RoomFormat.planAmount(freeTarget - disk.freeBytes)) still needed."
    }
}

/// Session-only. A move is not itself a reading of available space.
nonisolated struct RoomSpacePlanProgress: Equatable, Sendable {
    let goal: RoomSpacePlanGoal
    let receipts: Set<UUID>

    func line(in activity: [RoomActivity], disk: RoomVolumeCapacity?) -> String? {
        let records = activity.filter { receipts.contains($0.id) }
        guard !receipts.isEmpty, Set(records.map(\.id)) == receipts,
              records.allSatisfy({ $0.receiptDevice == goal.device && $0.restoredCount == 0 && $0.standing != .restored })
        else { return nil }
        return goal.progress(on: disk)
    }
}

extension RoomSpacePlanProgress {
    /// Nil unless a review with a goal moved something.
    init?(goal: RoomSpacePlanGoal?, folders: FolderTrashReceipt? = nil, caches: ActivityReceipt? = nil) {
        guard let goal else { return nil }
        var moved: Set<UUID> = []
        if let folders, folders.movedCount > 0 { moved.insert(folders.id) }
        if let caches, caches.trashedCount > 0 { moved.insert(caches.id) }
        guard !moved.isEmpty else { return nil }
        self.init(goal: goal, receipts: moved)
    }
}

struct RoomReviewTarget: View {
    let goal: RoomSpacePlanGoal
    let reclaim: RoomReviewReclaim
    let measuring: Bool
    var hasSelection = true

    @Environment(\.roomDisk) private var disk
    @Environment(\.roomHide) private var hide

    var body: some View {
        if !hide.masksNow, let status = goal.status(disk: disk, reclaim: reclaim, hasSelection: hasSelection) {
            HStack(spacing: RoomTokens.Space.inner) {
                Text(goal.line)
                Text(measuring ? "Checking…" : status.text)
                    .foregroundStyle(color(status))
                Spacer(minLength: 0)
            }
            .font(RoomTokens.Typography.captionNumeric)
            .padding(.top, RoomTokens.Space.tight)
            .accessibilityIdentifier("RoomPlanReviewTarget")
        }
    }

    private func color(_ status: RoomSpacePlanGoal.Status) -> Color {
        if !measuring, case .short = status { return RoomTokens.Status.elevated }
        return RoomTokens.Ink.secondary
    }
}
