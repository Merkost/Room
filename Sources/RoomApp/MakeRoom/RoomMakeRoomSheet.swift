import SwiftUI
import RoomCore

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
    var changed = false
    var refresh: () -> Void = {}
    var largeFiles: (() -> [DiskMapItem])?
    var downloads: URL?
    var startsKeepingDependencies = false
    var sortThrough: (() -> Void)?
    let pick: (RoomMakeRoomPlan) -> Void
    let close: () -> Void

    @Environment(\.roomAccent) private var accent
    @Environment(\.roomHide) private var hide
    @State private var previewTarget: Int?
    @State private var showsLargeFiles = false
    @State private var dependencyOverride: Bool?
    private var keepDependencies: Bool { dependencyOverride ?? startsKeepingDependencies }

    var body: some View {
        let plan = RoomMakeRoomPlan.plan(from: disk?.device != nil && disk?.volumeID != nil ? candidates : [], target: Int64(previewTarget ?? target), disk: disk,
                                         scan: scanOrigin, keepDependencies: keepDependencies)
        VStack(alignment: .leading, spacing: RoomTokens.Space.group) {
            RoomSheetHeading(title: "How much room do you need?", subtitle: lead)
                .lineLimit(1)
            if status == .ready {
                RoomGoalRulerView(value: $target, capacityBytes: disk?.capacityBytes ?? 0, forAmount: true,
                                  preview: { previewTarget = $0 })
                    .accessibilityIdentifier("RoomMakeRoomAmount")
                HStack {
                    result(plan)
                    Spacer()
                    if candidates.contains(where: { $0.tier == .downloadsAgain || $0.buildFolders?.contains { !$0.content.canRebuildOffline } == true }) {
                        Toggle("Keep dependencies", isOn: Binding(get: { keepDependencies }, set: { dependencyOverride = $0 }))
                            .toggleStyle(.checkbox)
                            .font(RoomTokens.Typography.caption)
                            .help("Skip downloads and folders that may contain packages.")
                    }
                }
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
        if changed { return "Plan changed. Refresh before you review." }
        if status == .ready && (disk?.device == nil || disk?.volumeID == nil) { return "Checking this disk. Refresh to try again." }
        return switch status {
        case .needsScan(let chooseFolder):
            chooseFolder ? "Choose a folder to scan first." : "Scan first to see what could come back."
        case .scanning: "Scanning for things your apps and tools make again."
        case .preparing: "Getting the plan ready."
        case .ready: "Free up space once. Your free-space goal stays the same."
        }
    }

    private func tierRow(_ group: RoomMakeRoomPlan.Group) -> some View {
        let amount = group.bytes > 0 ? RoomFormat.gb(group.bytes) : "—"
        let spoken = hide.masksNow ? "Size hidden" : group.bytes > 0 ? amount : "None picked"
        return HStack(spacing: RoomTokens.Space.row) {
            Circle().fill(group.tier.mark)
                .frame(width: RoomTokens.SpacePlan.dotDiameter, height: RoomTokens.SpacePlan.dotDiameter)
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

    private func result(_ plan: RoomMakeRoomPlan) -> some View {
        Text(hide.masksNow ? "Sizes hidden" : plan.resultLine)
            .font(RoomTokens.Typography.madeRoom)
            .foregroundStyle(!hide.masksNow && plan.shortfall > 0 ? RoomTokens.Status.elevated : RoomTokens.Ink.graphite)
            .accessibilityLabel(plan.spokenBreakdown(hide: hide))
    }

    @ViewBuilder private func breakdown(_ plan: RoomMakeRoomPlan) -> some View {
        if let bar = plan.dotBar(hidden: hide.masksNow) {
            VStack(alignment: .leading, spacing: RoomTokens.Space.tight) {
                RoomSpacePlanDots(bar: bar)
                if let space = plan.spaceLine { RoomMaskable(space).accessibilityHidden(true) }
            }
            .font(RoomTokens.Typography.caption)
            .foregroundStyle(RoomTokens.Ink.secondary)
        }
    }

    private func footer(_ plan: RoomMakeRoomPlan) -> some View {
        HStack(spacing: RoomTokens.Space.row) {
            if status == .ready, plan.shortfall > 0, !hide.masksNow, let largeFiles,
               plan.total == 0 || sortThrough == nil {
                Button("Show large files") { showsLargeFiles = true }
                    .roomLink(accent)
                    .font(RoomTokens.Typography.caption)
                    .accessibilityIdentifier("RoomMakeRoomLargeFiles")
                    .popover(isPresented: $showsLargeFiles) {
                        largeFileReview(largeFiles(), gap: plan.shortfall)
                    }
            } else if status == .ready, plan.shortfall > 0, !hide.masksNow, let sortThrough {
                Button("Sort through my files", action: sortThrough)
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

    private func largeFileReview(_ files: [DiskMapItem], gap: Int64) -> some View {
        VStack(alignment: .leading, spacing: RoomTokens.Space.inner) {
            RoomMaskable("\(RoomFormat.gb(gap)) short").font(RoomTokens.Screen2.sheetTitle)
            if files.isEmpty {
                Text("No large files in the folders mapped so far.").font(RoomTokens.Typography.body)
                Button("Open Downloads in Finder") {
                    if let downloads = downloads ?? FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first {
                        NSWorkspace.shared.open(downloads)
                    }
                }.roomLink(accent)
            } else {
                Text("Show in Finder").font(RoomTokens.Typography.caption).foregroundStyle(RoomTokens.Ink.secondary)
                ScrollView {
                    LazyVStack(spacing: RoomTokens.Space.row) {
                        ForEach(files) { file in
                            Button { NSWorkspace.shared.activateFileViewerSelecting([file.url]) } label: {
                                HStack {
                                    RoomMaskable(file.name, kind: .name).lineLimit(1).truncationMode(.middle)
                                    Spacer()
                                    RoomMaskable(RoomFormat.gb(file.allocatedBytes)).font(RoomTokens.Typography.captionNumeric)
                                    Image(systemName: "arrow.up.forward")
                                }.contentShape(Rectangle())
                            }
                            .buttonStyle(.plain).help(hide.masksNow ? "" : file.url.path)
                        }
                    }
                }
                .frame(maxHeight: 300)
            }
        }
        .padding(RoomTokens.Space.group).frame(width: RoomTokens.SpacePlan.sheetWidth)
    }

    private func primaryAction(_ plan: RoomMakeRoomPlan) -> (
        title: String, perform: () -> Void, disabled: Bool, hint: String, identifier: String
    )? {
        if status == .ready && (changed || disk?.device == nil || disk?.volumeID == nil) {
            return ("Refresh", refresh, false, "Checks this disk and updates the plan", "RoomMakeRoomRefresh")
        }
        return switch status {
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
                    if index < bar.filledTiers.count {
                        context.fill(dot, with: .color(bar.filledTiers[index].mark))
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

private extension RoomMakeRoomPlan.Tier {
    @MainActor var mark: Color {
        switch self {
        case .rebuilds: RoomTokens.Kind.apps.mark
        case .downloadsAgain: RoomTokens.Kind.documents.mark
        case .oldInstallers: RoomTokens.Kind.archives.mark
        case .oldBuilds: RoomTokens.Kind.developer.mark
        }
    }
}
