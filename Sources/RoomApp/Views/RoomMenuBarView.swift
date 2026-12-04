import AppKit
import RoomCore
import SwiftUI

struct RoomMenuBarView: View {
    @Bindable var insights: RoomInsightsModel
    @Bindable var cacheModel: RoomViewModel
    @Bindable var rooms: RoomRoomsModel
    let openRoom: () -> Void
    let showSettings: () -> Void
    @AppStorage(RoomMenuBarSettings.showSwapKey) private var showSwap = RoomMenuBarSettings.showSwapDefault
    @AppStorage(RoomMenuBarSettings.goalBytesKey) private var storedGoal = Int(RoomMenuBarSettings.defaultGoalBytes)
    @AppStorage(RoomMenuBarSettings.goalEnabledKey) private var goalEnabled = true
    @Environment(\.roomHide) private var hide
    @Environment(\.roomMotion) private var motion
    @Environment(\.roomAccent) private var accent

    private var presentation: RoomPopoverPresentation {
        // Reading the storage property also refreshes the card when Settings changes the goal.
        _ = storedGoal
        return RoomPopoverPresentation.make(
            input: RoomMenuBarSettings.makeInput(defaults: .standard, memoryReport: insights.memoryReport,
                diskCapacityBytes: insights.diskCapacityBytes, diskAvailableBytes: insights.diskAvailableBytes),
            diskCapacityBytes: insights.diskCapacityBytes,
            swapBytes: insights.memoryReport.flatMap(RoomMonitorPresentation.measuredSwap), showSwap: showSwap,
            caches: cacheModel.cachesCheckStore.check, room: rooms.state,
            format: RoomMenuBarFormat.live,
            formatSize: RoomFormat.gb)
    }

    var body: some View {
        let content = presentation
        VStack(alignment: .leading, spacing: RoomTokens.Space.group) {
            diskHero(content.disk)
            nextStep(content.action)
            VStack(spacing: 0) {
                memoryRow(content.memory)
                if let room = content.room {
                    Rectangle().fill(RoomTokens.Surface.line).frame(height: 0.5)
                    roomRow(room)
                }
            }
            .background(RoomTokens.Surface.group, in: RoundedRectangle(cornerRadius: RoomTokens.Radius.card))
            footer
        }
        .foregroundStyle(RoomTokens.Ink.graphite)
        .padding(14).frame(width: 320)
        .background(RoomTokens.Surface.canvas)
        .animation(motion.isFull ? RoomTokens.Motion.standard : nil, value: content.disk.value)
        .animation(motion.isFull ? RoomTokens.Motion.standard : nil, value: content.memory.value)
        .animation(motion.isFull ? RoomTokens.Motion.standard : nil, value: content.room?.accessory)
        .task {
            insights.scanMemory()
            rooms.measureIfNeeded()
        }
    }

    /// How much of the disk the caches on the button are.
    private var goingFraction: Double {
        guard let bytes = cacheModel.cachesCheckStore.check?.bytes, insights.diskCapacityBytes > 0 else { return 0 }
        return Double(bytes) / Double(insights.diskCapacityBytes)
    }

    /// The first thing read: how much is free, on no card, the largest figure in the popup.
    private func diskHero(_ disk: RoomPopoverPresentation.Disk) -> some View {
        Button { open(.disk) } label: {
            VStack(alignment: .leading, spacing: RoomTokens.Space.tight) {
                HStack(alignment: .firstTextBaseline, spacing: RoomTokens.Space.tight) {
                    RoomMaskable(disk.value)
                        .font(RoomTokens.Screen2.headlineCompact)
                        .tracking(RoomTokens.Screen2.headlineTracking)
                        .monospacedDigit().contentTransition(.numericText()).lineLimit(1).fixedSize()
                    Spacer(minLength: 0)
                    maskedCaption(disk.caption)
                }
                if let used = disk.usedFraction {
                    RoomPopoverDiskDots(usedFraction: used, goingFraction: goingFraction, belowGoal: disk.belowGoal)
                        // The dots say the size, so Hide takes them away and keeps their room.
                        .opacity(hide.masksNow ? 0 : 1)
                        .accessibilityHidden(true)
                }
                if let goal = disk.goalCaption {
                    maskedCaption(goal)
                        .foregroundStyle(disk.belowGoal ? RoomTokens.Status.elevated : RoomTokens.Ink.secondary)
                }
            }
            .padding(.horizontal, 2)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityLabel(hide.masksNow ? "Free space, hidden" : disk.accessibilityLabel)
        .accessibilityIdentifier("RoomPopoverDiskCard")
    }

    /// The one filled button.
    private func nextStep(_ action: RoomPopoverPresentation.Action) -> some View {
        VStack(spacing: RoomTokens.Space.tight) {
            Button(action: openCaches) {
                RoomMaskable(action.title).font(RoomTokens.Typography.bodyStrong)
                    .contentTransition(.numericText())
                    .frame(maxWidth: .infinity)
            }
            .roomPrimary(accent)
            .accessibilityLabel(hide.masksNow ? "Caches, hidden" : action.accessibilityLabel)
            .accessibilityIdentifier("RoomPopoverCachesCard")
            maskedCaption(action.caption)
        }
    }

    private func memoryRow(_ memory: RoomPopoverPresentation.Memory) -> some View {
        Button { open(.memory) } label: {
            row {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        RoomMaskable(memory.value).font(RoomTokens.Typography.bodyStrong).monospacedDigit()
                            .contentTransition(.numericText())
                        maskedCaption(memory.caption)
                    }
                    if let status = memory.status {
                        HStack(spacing: 4) {
                            if let fill = memory.pocketFill {
                                RoomPopoverPocket(fill: fill).frame(width: 14, height: 14)
                                    .animation(motion.isFull ? RoomTokens.Motion.standard : nil, value: fill)
                            }
                            Text(status).font(RoomTokens.Typography.caption)
                        }
                        .foregroundStyle(pressureColor(memory.pressure))
                        .animation(motion.isFull ? RoomTokens.Motion.standard : nil, value: memory.pressure)
                    }
                    if let swap = memory.swapCaption { maskedCaption(swap).contentTransition(.numericText()) }
                }
                Spacer(minLength: RoomTokens.Space.row)
                RoomPopoverSparkline(values: insights.memorySamples.values).frame(width: 84, height: 24)
                    .accessibilityHidden(true)
            }
        }
        .buttonStyle(.plain).accessibilityLabel(memory.spoken(hidden: hide.masksNow))
        .accessibilityIdentifier("RoomPopoverMemoryCard")
    }

    private func roomRow(_ room: RoomPopoverPresentation.Card) -> some View {
        Button(action: openPinnedRoom) {
            row {
                VStack(alignment: .leading, spacing: 4) {
                    RoomMaskable(room.title, kind: .name).font(RoomTokens.Typography.bodyStrong)
                        .lineLimit(1).truncationMode(.middle)
                    maskedCaption(room.caption)
                        .foregroundStyle(isUnreadableRoom ? accent.text : RoomTokens.Ink.secondary)
                }
                Spacer(minLength: RoomTokens.Space.row)
                if let accessory = room.accessory {
                    RoomMaskable(accessory)
                        .font(RoomTokens.Typography.numeric)
                        .foregroundStyle(RoomTokens.Ink.graphite)
                        .contentTransition(.numericText()).fixedSize()
                }
            }
        }
        .buttonStyle(.plain).accessibilityLabel(hide.masksNow ? "Room, hidden" : room.accessibilityLabel)
        .accessibilityIdentifier("RoomPopoverRoomCard")
    }

    private var footer: some View {
        HStack(spacing: RoomTokens.Space.inner) {
            Button(action: openOverview) {
                Label {
                    Text(RoomPopoverPresentation.openRoomTitle)
                } icon: {
                    Image(nsImage: RoomPocketMark.image(fill: 0, pointSize: 14)).renderingMode(.template)
                }
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("RoomPopoverOpenRoom")
            Spacer(minLength: 0)
            footerIcon("gearshape", RoomPopoverPresentation.settingsTitle, "RoomPopoverSettings", openSettings)
            footerIcon("power", RoomPopoverPresentation.quitTitle, "RoomPopoverQuit") { NSApp.terminate(nil) }
        }
        .font(RoomTokens.Typography.body)
        .foregroundStyle(RoomTokens.Ink.secondary)
        .padding(.horizontal, 2)
    }

    private func footerIcon(_ symbol: String, _ title: String, _ identifier: String,
                            _ perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            Image(systemName: symbol).frame(width: 26, height: 26).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(title)
        .accessibilityLabel(title)
        .accessibilityIdentifier(identifier)
    }

    private var isUnreadableRoom: Bool { if case .unavailable = rooms.state { true } else { false } }

    private func row<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: RoomTokens.Space.row, content: content)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 10).padding(.horizontal, RoomTokens.Space.inner)
            .contentShape(Rectangle())
    }

    private func maskedCaption(_ text: String) -> some View {
        RoomMaskable(text).font(RoomTokens.Typography.caption).foregroundStyle(RoomTokens.Ink.secondary)
    }

    private func pressureColor(_ pressure: RoomMenuBarPressure) -> Color {
        switch pressure {
        case .normal: RoomTokens.Status.normal
        case .elevated: RoomTokens.Status.elevated
        case .critical: RoomTokens.Status.critical
        case .unknown: RoomTokens.Ink.secondary
        }
    }

    func open(_ destination: RoomInsightDestination) {
        insights.requestedDestination = destination
        openRoom()
    }

    func openCaches() { open(.clean) }

    func openOverview() { open(.overview) }

    func openSettings() {
        showSettings()
    }

    func openPinnedRoom() {
        guard let room = rooms.pinnedRoom, !isUnreadableRoom else {
            openRoom()
            rooms.chooseFolder()
            return
        }
        insights.requestedPinnedRoom = room.id
        openRoom()
    }
}

/// The disk as dots: what is used, the part of it the button would clear, then rings for what is free.
private struct RoomPopoverDiskDots: View {
    let usedFraction: Double
    let goingFraction: Double
    let belowGoal: Bool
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
                RoomPlanDots(color: RoomTokens.Surface.used, pitch: pitch).frame(width: width * CGFloat(used - going) - gap)
                if going > 0 { RoomPlanDots(color: accent.text, pitch: pitch).frame(width: width * CGFloat(going) - gap) }
                RoomPlanDots(color: belowGoal ? RoomTokens.Status.elevated : RoomTokens.Ink.secondary, rings: true, pitch: pitch)
            }
        }
        .frame(height: RoomTokens.Popover.dots)
    }
}

private struct RoomPopoverSparkline: View {
    let values: [Int64]
    @Environment(\.roomAccent) private var accent

    var body: some View {
        GeometryReader { geometry in
            let points = RoomSparkline.points(values, width: Double(geometry.size.width), height: Double(geometry.size.height))
            if let first = points.first {
                Path { path in
                    path.move(to: CGPoint(x: CGFloat(first.x), y: CGFloat(first.y)))
                    for point in points.dropFirst() { path.addLine(to: CGPoint(x: CGFloat(point.x), y: CGFloat(point.y))) }
                }.stroke(accent.text, lineWidth: 1.5)
            } else {
                // Too few readings for a line: the same planned baseline as the Memory curve holds its place.
                Path { path in
                    path.move(to: CGPoint(x: 0, y: geometry.size.height - 1))
                    path.addLine(to: CGPoint(x: geometry.size.width, y: geometry.size.height - 1))
                }.stroke(RoomTokens.Surface.line2,
                         style: StrokeStyle(lineWidth: 1, dash: RoomTokens.OverviewPlan.dashedWall.dash))
            }
        }
    }
}

/// Re-renders the same pocket geometry at intermediate fills during Motion.standard.
private struct RoomPopoverPocket: View, Animatable {
    nonisolated var fill: Double
    nonisolated var animatableData: Double {
        get { fill }
        set { fill = newValue }
    }
    var body: some View {
        Image(nsImage: RoomPocketMark.image(fill: fill, pointSize: 14)).renderingMode(.template)
    }
}
