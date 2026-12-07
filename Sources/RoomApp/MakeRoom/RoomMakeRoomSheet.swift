import SwiftUI

struct RoomMakeRoomSheet: View {
    enum Status: Equatable {
        case needsScan(chooseFolder: Bool), scanning, preparing, ready
    }

    @Binding var target: Int
    let status: Status
    let candidates: [RoomMakeRoomPlan.Candidate]
    let scanOrigin: RoomSpacePlanScan?
    let disk: RoomVolumeCapacity?
    let scan: () -> Void
    var sortThrough: (() -> Void)?
    let pick: (RoomMakeRoomPlan) -> Void
    let close: () -> Void

    @Environment(\.roomAccent) private var accent
    @Environment(\.roomHide) private var hide
    @State private var previewTarget: Int?

    var body: some View {
        let plan = RoomMakeRoomPlan.plan(from: candidates, target: Int64(previewTarget ?? target), freeNow: disk?.freeBytes,
                                         scan: scanOrigin)
        VStack(alignment: .leading, spacing: RoomTokens.Space.group) {
            RoomSheetHeading(title: "How much room do you need?", subtitle: lead)
                .lineLimit(1)
            if status == .ready {
                RoomGoalRulerView(value: $target, capacityBytes: disk?.capacityBytes ?? 0, forAmount: true,
                                  preview: { previewTarget = $0 })
                    .accessibilityIdentifier("RoomMakeRoomAmount")
                VStack(alignment: .leading, spacing: RoomTokens.Space.row) {
                    ForEach(plan.groups) { group in tierRow(group) }
                }
                breakdown(plan)
            }
            footer(plan)
        }
        .padding(.horizontal, RoomTokens.Screen2.sheetPad)
        .padding(.top, RoomTokens.Screen2.sheetPad)
        .padding(.bottom, RoomTokens.Screen2.sheetPadBottom)
        .frame(width: RoomTokens.SpacePlan.sheetWidth)
        .foregroundStyle(RoomTokens.Ink.graphite)
        .onExitCommand(perform: close)
        .onChange(of: status) { _, _ in previewTarget = nil }
        .accessibilityIdentifier("RoomMakeRoomSheet")
    }

    private var lead: String {
        switch status {
        case .needsScan(let chooseFolder):
            chooseFolder ? "Choose a folder to scan first." : "Scan first to see what could come back."
        case .scanning: "Scanning for things your apps and tools make again."
        case .preparing: "Getting the plan ready."
        case .ready: "Room starts with things you can get back."
        }
    }

    private func tierRow(_ group: RoomMakeRoomPlan.Group) -> some View {
        let amount = group.bytes > 0 ? RoomFormat.gb(group.bytes) : "—"
        let spoken = hide.masksNow ? "Size hidden" : group.bytes > 0 ? amount : "None picked"
        return HStack(alignment: .firstTextBaseline, spacing: RoomTokens.Space.row) {
            VStack(alignment: .leading, spacing: RoomTokens.Space.tight / 2) {
                Text(group.tier.title).font(RoomTokens.Typography.bodyStrong)
                Text(group.tier.meaning).font(RoomTokens.Typography.caption).foregroundStyle(RoomTokens.Ink.secondary)
            }
            Spacer(minLength: 0)
            RoomMaskable(hide.masksNow ? "0 GB" : amount)
                .font(RoomTokens.Typography.numeric)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(group.tier.title), \(spoken). \(group.tier.meaning)")
    }

    private func breakdown(_ plan: RoomMakeRoomPlan) -> some View {
        VStack(alignment: .leading, spacing: RoomTokens.Space.tight) {
            if let bar = plan.dotBar(hidden: hide.masksNow) {
                RoomSpacePlanDots(bar: bar)
                HStack(spacing: RoomTokens.Space.tight) {
                    if let short = plan.shortLine {
                        RoomMaskable(short).foregroundStyle(RoomTokens.Status.elevated)
                    }
                    Spacer(minLength: 0)
                    if let space = plan.spaceLine { RoomMaskable(space) }
                }
            } else {
                Text("Sizes hidden")
                    .frame(maxWidth: .infinity, minHeight: RoomTokens.SpacePlan.barHeight, alignment: .leading)
            }
        }
        .font(RoomTokens.Typography.caption)
        .foregroundStyle(RoomTokens.Ink.secondary)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(plan.spokenBreakdown(hide: hide))
    }

    private func footer(_ plan: RoomMakeRoomPlan) -> some View {
        HStack(spacing: RoomTokens.Space.row) {
            if status == .ready, plan.shortfall > 0, !hide.masksNow, let sortThrough {
                Button("Sort through your own files for the rest", action: sortThrough)
                    .roomLink(accent)
                    .font(RoomTokens.Typography.caption)
                    .accessibilityIdentifier("RoomMakeRoomSort")
            }
            Spacer(minLength: 0)
            Button("Cancel", action: close).roomQuiet().keyboardShortcut(.cancelAction)
            if let action = primaryAction(plan) {
                Button(action.title, action: action.perform)
                    .roomPrimary(accent).keyboardShortcut(.defaultAction)
                    .disabled(action.disabled)
                    .accessibilityHint(action.hint)
                    .accessibilityIdentifier(action.identifier)
            } else {
                ProgressView().controlSize(.small)
                    .accessibilityLabel(status == .scanning ? "Scanning" : "Preparing plan")
            }
        }
    }

    private func primaryAction(_ plan: RoomMakeRoomPlan) -> (
        title: String, perform: () -> Void, disabled: Bool, hint: String, identifier: String
    )? {
        switch status {
        case .ready:
            ("Pick these", { pick(plan) }, plan.total <= 0, "Opens a review of the plan", "RoomMakeRoomPick")
        case .needsScan(let chooseFolder):
            (chooseFolder ? "Choose a folder…" : "Scan", scan, false, "", "RoomMakeRoomScan")
        case .scanning, .preparing:
            nil
        }
    }
}

private struct RoomSpacePlanDots: View {
    let bar: RoomMakeRoomPlan.DotBar
    @Environment(\.roomAccent) private var accent

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Each dot is \(RoomFormat.gb(bar.unit))")
            Canvas { context, size in
                let diameter = RoomTokens.SpacePlan.dotDiameter
                let pitch = size.width / CGFloat(bar.count)
                let center = size.height - RoomTokens.SpacePlan.barHeight / 2
                for index in 0..<bar.count {
                    let x = (CGFloat(index) + 0.5) * pitch
                    let dot = Path(ellipseIn: CGRect(x: x - diameter / 2, y: center - diameter / 2, width: diameter, height: diameter))
                    if index < bar.lit {
                        context.fill(dot, with: .color(accent.text))
                    } else {
                        context.stroke(dot, with: .color(RoomTokens.Ink.tertiary), lineWidth: RoomTokens.Dots.freeRingStroke)
                    }
                }
                let stroke = RoomTokens.SpacePlan.goalStroke
                let x = min(size.width - stroke, max(stroke, pitch * CGFloat(bar.goal)))
                var line = Path()
                line.move(to: CGPoint(x: x, y: RoomTokens.SpacePlan.goalLabelHeight))
                line.addLine(to: CGPoint(x: x, y: size.height))
                context.stroke(line, with: .color(accent.text), lineWidth: stroke)
                let label = context.resolve(Text("Goal").font(RoomTokens.Typography.caption).foregroundColor(accent.text))
                let half = label.measure(in: size).width / 2
                context.draw(label, at: CGPoint(x: min(size.width - half, max(half, x)),
                                                y: RoomTokens.SpacePlan.goalLabelHeight / 2))
            }
            .frame(height: RoomTokens.SpacePlan.barHeight + RoomTokens.SpacePlan.goalLabelHeight)
        }
        .accessibilityHidden(true)
    }
}
