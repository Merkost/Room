import Foundation
import SwiftUI

/// The one-time request is independent of the menu bar's ongoing goal.
nonisolated enum RoomSpacePlanMode: String, Sendable {
    case additional, freeSpace

    static let preferenceKey = "RoomLastSpacePlanMode"

    func needed(_ bytes: Int64, free: Int64?) -> Int64 {
        switch self {
        case .additional: max(0, bytes)
        case .freeSpace: free.map { max(0, max(0, bytes) - max(0, $0)) } ?? 0
        }
    }
}

/// An explicit free-space target is for this visit only. Both links and resumed reviews
/// keep their original total, even if the disk changes while another sheet is open.
nonisolated enum RoomSpacePlanRequest: Equatable, Sendable {
    case standard
    case free(Int64)
    case resume(RoomSpacePlanGoal)

    var previousGoal: RoomSpacePlanGoal? {
        if case .resume(let goal) = self { return goal }
        return nil
    }

    struct Opening: Equatable, Sendable {
        let amount: Int64
        let mode: RoomSpacePlanMode
    }

    func opening(on disk: RoomVolumeCapacity?, remembered: Int64, mode: RoomSpacePlanMode, goal: Int64?) -> Opening? {
        switch self {
        case .standard:
            let amount = RoomMakeRoomPlan.initialTarget(remembered: remembered, goal: goal, freeNow: disk?.freeBytes)
            return Opening(amount: amount, mode: mode)
        case .free(let total):
            return Opening(amount: max(0, total), mode: .freeSpace)
        case .resume(let previous):
            guard previous.matches(disk) else { return nil }
            return Opening(amount: previous.freeTarget, mode: .freeSpace)
        }
    }
}

/// Anchor the request to the disk the user saw. Later measurements can revise the
/// opportunity without changing what the person asked to have available.
nonisolated struct RoomSpacePlanGoal: Equatable, Sendable {
    let volumeID: String
    let device: UInt64
    let freeTarget: Int64
    let keepDependencies: Bool

    init?(disk: RoomVolumeCapacity?, mode: RoomSpacePlanMode, requestedBytes: Int64, keepDependencies: Bool) {
        guard let disk, let volume = disk.volumeID, !volume.isEmpty, let device = disk.device else { return nil }
        self.volumeID = volume
        self.device = device
        freeTarget = mode == .freeSpace ? requestedBytes : RoomDeveloperBuildFolders.sum([disk.freeBytes, requestedBytes])
        self.keepDependencies = keepDependencies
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

struct RoomReviewTarget: View {
    let goal: RoomSpacePlanGoal
    let reclaim: RoomReviewReclaim
    let measuring: Bool
    var hasSelection = true
    let adjust: (() -> Void)?

    @Environment(\.roomDisk) private var disk
    @Environment(\.roomHide) private var hide
    @Environment(\.roomAccent) private var accent

    var body: some View {
        if !hide.masksNow, let status = goal.status(disk: disk, reclaim: reclaim, hasSelection: hasSelection) {
            HStack(spacing: RoomTokens.Space.inner) {
                Text("Target \(RoomFormat.planAmount(goal.freeTarget)) free")
                Text(measuring ? "Checking…" : status.text)
                    .foregroundStyle(color(status))
                Spacer(minLength: 0)
                if let adjust {
                    Button("Adjust plan", action: adjust)
                        .roomLink(accent)
                        .accessibilityIdentifier("RoomAdjustPlan")
                }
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
