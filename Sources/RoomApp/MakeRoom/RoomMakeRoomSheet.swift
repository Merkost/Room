import SwiftUI
import RoomCore

struct RoomMakeRoomSheet: View {
    enum Action: Equatable {
        case scan(chooseFolder: Bool), review, refresh, done, waiting, checking
    }

    enum Status: Equatable {
        case needsScan(chooseFolder: Bool), scanning, preparing, ready

        func action(for plan: RoomMakeRoomPlan, changed: Bool = false, masked: Bool = false,
                    checking: Bool = false) -> Action {
            if checking { return .checking }
            let enough = !masked && plan.alreadyEnough && plan.reviewGoal != nil
            switch self {
            case .needsScan(let chooseFolder): return enough ? .done : .scan(chooseFolder: chooseFolder)
            case .scanning, .preparing: return .waiting
            case .ready:
                if changed || plan.reviewGoal == nil { return .refresh }
                return enough ? .done : .review
            }
        }
    }

    @Binding var target: Int
    @Binding var mode: RoomSpacePlanMode
    let status: Status
    let prepared: RoomMakeRoomPlan.Prepared?
    let scanOrigin: RoomSpacePlanScan?
    let disk: RoomVolumeCapacity?
    let scan: () -> Void
    var changed = false
    var checking = false
    var refresh: () -> Void = {}
    var largeFiles: (() -> [DiskMapItem])?
    var downloads: URL?
    var startsKeepingDependencies = false
    var sortThrough: (() -> Void)?
    var reviewTrash: (() -> Void)?
    var shareSpace: ShareOffer?
    /// iCloud Drive, where the Direct edition can list downloads for Finder's Remove Download.
    var cloudDrive: URL?
    let pick: (RoomMakeRoomPlan) -> Void
    let close: () -> Void

    @Environment(\.roomAccent) private var accent
    @Environment(\.roomHide) private var hide
    @State private var previewTarget: Int?
    @State private var showsLargeFiles = false
    @State private var cloud: CloudDownloadFinder.Result?
    @State private var showsCloud = false
    @State private var cloudRevision = 0
    @State private var openedFinder = false
    @State private var dependencyOverride: Bool?
    private var keepDependencies: Bool { dependencyOverride ?? startsKeepingDependencies }

    var body: some View {
        let amount = Int64(previewTarget ?? target)
        let plan = prepared?.plan(target: amount, disk: disk, scan: scanOrigin, keepDependencies: keepDependencies, mode: mode)
            ?? RoomMakeRoomPlan.plan(from: [], target: amount, disk: disk, mode: mode)
        let action = status.action(for: plan, changed: changed, masked: hide.masksNow, checking: checking)
        VStack(alignment: .leading, spacing: RoomTokens.Space.group) {
            RoomSheetHeading(title: "How much room do you need?", subtitle: lead(action, plan: plan))
                .lineLimit(1)
            if status != .preparing && status != .scanning {
                RoomGoalRulerView(value: $target, capacityBytes: disk?.capacityBytes ?? 0, forAmount: true,
                                  amountLabel: mode == .freeSpace ? "Free space needed" : "Space to free up",
                                  preview: { previewTarget = $0 })
                    .accessibilityIdentifier("RoomMakeRoomAmount")
                    .overlay(alignment: .topTrailing) {
                        Picker("One-time target", selection: $mode) {
                            Text("Free up").tag(RoomSpacePlanMode.additional)
                            Text("Have free").tag(RoomSpacePlanMode.freeSpace)
                        }
                        .pickerStyle(.segmented).labelsHidden().fixedSize()
                        .accessibilityIdentifier("RoomMakeRoomMode")
                    }
                    .disabled(checking)
                if status == .ready { preview(plan).disabled(checking) }
                else { beforeScan(plan, action: action) }
            }
            footer(plan, action: action)
        }
        .padding(.horizontal, RoomTokens.Screen2.sheetPad)
        .padding(.top, RoomTokens.Screen2.sheetPad)
        .padding(.bottom, RoomTokens.Screen2.sheetPadBottom)
        .frame(width: RoomTokens.SpacePlan.sheetWidth)
        .foregroundStyle(RoomTokens.Ink.graphite)
        .onExitCommand(perform: close)
        .onChange(of: status) { _, _ in previewTarget = nil }
        .task(id: cloudRequest(plan)) {
            showsCloud = false
            cloud = nil
            guard let request = cloudRequest(plan) else { return }
            let found = await CloudDownloadFinder.find(in: request.drive)
            if !Task.isCancelled, !RoomHideControl.shared.state.isOn { cloud = found }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if openedFinder {
                openedFinder = false
                cloudRevision += 1
            }
        }
        .accessibilityIdentifier("RoomMakeRoomSheet")
    }

    private func lead(_ action: Action, plan: RoomMakeRoomPlan) -> String {
        if action == .done { return "Total free space you need this time." }
        if changed { return "Plan changed. Refresh before you review." }
        if action == .refresh { return "Checking this disk. Refresh to try again." }
        if !hide.masksNow, plan.exceedsCapacity, let disk, status != .scanning, status != .preparing {
            return mode == .freeSpace
                ? "This disk holds \(RoomFormat.planFree(disk.capacityBytes)). Try a smaller target."
                : "This disk uses \(RoomFormat.planAmount(disk.capacityBytes - disk.freeBytes)). Try a smaller target."
        }
        return switch status {
        case .needsScan(let chooseFolder):
            chooseFolder ? "Choose a folder to check." : "Scan to see what you could free up."
        case .scanning: "Scanning for things your apps and tools make again."
        case .preparing: "Getting the plan ready."
        case .ready: mode == .freeSpace ? "Total free space you need this time." : "Free up space once. Your free-space goal stays the same."
        }
    }

    @ViewBuilder private func beforeScan(_ plan: RoomMakeRoomPlan, action: Action) -> some View {
        if action == .done { result(plan) }
        if let disk, plan.reviewGoal != nil, !hide.masksNow {
            HStack(spacing: RoomTokens.Space.row) {
                Text("\(RoomFormat.planFree(disk.freeBytes)) free now")
                if mode == .freeSpace, plan.target > 0 { Text("· \(RoomFormat.planAmount(plan.target)) more needed") }
                Spacer(minLength: 0)
                if action != .done { trashLink }
            }
            .font(RoomTokens.Typography.caption)
            .foregroundStyle(RoomTokens.Ink.secondary)
        }
    }

    @ViewBuilder private func preview(_ plan: RoomMakeRoomPlan) -> some View {
        HStack {
            result(plan)
            Spacer()
            if !plan.alreadyEnough, prepared?.hasDependencies == true {
                Toggle("Keep dependencies", isOn: Binding(get: { keepDependencies }, set: { dependencyOverride = $0 }))
                    .toggleStyle(.checkbox)
                    .font(RoomTokens.Typography.caption)
                    .help("Skip downloads and folders that may contain packages.")
            }
        }
        if !plan.alreadyEnough || previewTarget != nil || hide.masksNow {
            let tiers = VStack(alignment: .leading, spacing: RoomTokens.Space.row) {
                ForEach(plan.groups) { group in tierRow(group) }
            }
            // Keep the amount and actions in place on small windows.
            ViewThatFits(in: .vertical) {
                tiers.fixedSize(horizontal: false, vertical: true)
                ScrollView { tiers }
            }
            breakdown(plan)
        } else if let disk {
            RoomMaskable("\(RoomFormat.planFree(disk.freeBytes)) free now")
                .font(RoomTokens.Typography.caption)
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
                HStack(spacing: RoomTokens.Space.row) {
                    if let space = plan.spaceLine { RoomMaskable(space).accessibilityHidden(true) }
                    if !plan.alreadyEnough, !hide.masksNow {
                        Spacer(minLength: 0)
                        trashLink
                    }
                }
                cloudLine(plan)
            }
            .font(RoomTokens.Typography.caption)
            .foregroundStyle(RoomTokens.Ink.secondary)
        }
    }

    private struct CloudRequest: Equatable {
        var drive: URL
        var revision: Int
    }

    private func cloudRequest(_ plan: RoomMakeRoomPlan) -> CloudRequest? {
        guard let cloudDrive, status == .ready, !changed, !hide.isOn, plan.shortfall > 0 else { return nil }
        return CloudRequest(drive: cloudDrive, revision: cloudRevision)
    }

    /// Only when the plan falls short: Finder can drop local copies iCloud already holds.
    @ViewBuilder private func cloudLine(_ plan: RoomMakeRoomPlan) -> some View {
        if cloudRequest(plan) != nil, let cloud, !cloud.files.isEmpty {
            Button(RoomCloudDownloads.line(cloud) + "…") { showsCloud = true }
                .roomLink(accent)
                .help("These files stay in iCloud. Finder removes only the copy on this Mac.")
                .accessibilityIdentifier("RoomMakeRoomCloud")
                .popover(isPresented: $showsCloud) {
                    RoomCloudDownloads(result: cloud, reveal: { url in
                        showsCloud = false
                        openedFinder = true
                        NSWorkspace.shared.activateFileViewerSelecting([url])
                    }, refresh: { cloudRevision += 1 })
                }
        }
    }

    @ViewBuilder private var trashLink: some View {
        if let reviewTrash {
            Button("Review Trash", action: reviewTrash)
                .roomLink(accent).fixedSize()
                .accessibilityIdentifier("RoomMakeRoomReviewTrash")
        }
    }

    struct ShareOffer {
        let bytes: Int64
        let place: String
        let open: (RoomSpacePlanGoal) -> Void
    }

    private func footer(_ plan: RoomMakeRoomPlan, action: Action) -> some View {
        HStack(spacing: RoomTokens.Space.row) {
            if action == .review, !hide.masksNow, let shareSpace, let goal = plan.reviewGoal {
                let title = "Share space first · up to \(RoomFormat.planFree(shareSpace.bytes))"
                Button { shareSpace.open(goal) } label: {
                    Text(title)
                        .font(RoomTokens.Typography.caption)
                        .lineLimit(1)
                        .allowsTightening(true)
                        .frame(minHeight: RoomTokens.Control.height, alignment: .leading)
                        .contentShape(Rectangle())
                }
                    .roomLink(accent)
                    .accessibilityLabel(title)
                    .help("Identical copies in \(shareSpace.place) can share storage and stay separate files. Nothing goes to Trash. You confirm first.")
                    .accessibilityHint("Reviews identical copies, then comes back to this plan")
                    .accessibilityIdentifier("RoomMakeRoomShare")
            }
            if action == .review, plan.shortfall > 0, !hide.masksNow, let largeFiles,
               plan.total == 0 || sortThrough == nil {
                Button(shareSpace == nil ? "Show large files" : "Large files") { showsLargeFiles = true }
                    .roomLink(accent)
                    .font(RoomTokens.Typography.caption)
                    .fixedSize()
                    .accessibilityIdentifier("RoomMakeRoomLargeFiles")
                    .popover(isPresented: $showsLargeFiles) {
                        largeFileReview(largeFiles(), gap: plan.shortfall)
                    }
            } else if action == .review, plan.shortfall > 0, !hide.masksNow, let sortThrough {
                Button(shareSpace == nil ? "Sort through my files" : "Sort files", action: sortThrough)
                    .roomLink(accent)
                    .font(RoomTokens.Typography.caption)
                    .fixedSize()
                    .accessibilityIdentifier("RoomMakeRoomSort")
            }
            Spacer(minLength: 0)
            if action == .done {
                Button("Done", action: close).roomSecondary().keyboardShortcut(.defaultAction)
            } else if let action = primaryAction(action, plan: plan) {
                Button("Cancel", action: close).roomQuiet().keyboardShortcut(.cancelAction)
                Button(action.title, action: action.perform)
                    .roomPrimary(accent).keyboardShortcut(.defaultAction)
                    .disabled(action.disabled)
                    .accessibilityHint(action.hint)
                    .accessibilityIdentifier(action.identifier)
            } else {
                Button("Cancel", action: close).roomQuiet().keyboardShortcut(.cancelAction)
                ProgressView().controlSize(.small)
                    .accessibilityLabel(status == .scanning ? "Scanning" : "Preparing plan")
            }
        }
    }

    private func largeFileReview(_ files: [DiskMapItem], gap: Int64) -> some View {
        VStack(alignment: .leading, spacing: RoomTokens.Space.inner) {
            RoomMaskable("\(RoomFormat.planAmount(gap)) short").font(RoomTokens.Screen2.sheetTitle)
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

    private func primaryAction(_ action: Action, plan: RoomMakeRoomPlan) -> (
        title: String, perform: () -> Void, disabled: Bool, hint: String, identifier: String
    )? {
        switch action {
        case .refresh:
            ("Refresh", refresh, false, "Checks this disk and updates the plan", "RoomMakeRoomRefresh")
        case .review:
            ("Pick these", { pick(plan) }, plan.total <= 0 || hide.masksNow || previewTarget != nil,
             "Opens a review of the plan", "RoomMakeRoomPick")
        case .checking:
            ("Checking…", {}, true, "Rechecking the selection", "RoomMakeRoomChecking")
        case .scan(let chooseFolder):
            (chooseFolder ? "Choose a folder…" : "Scan", scan, false, "", "RoomMakeRoomScan")
        case .waiting, .done:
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
        case .growsBack: RoomTokens.Ink.secondary
        }
    }
}
