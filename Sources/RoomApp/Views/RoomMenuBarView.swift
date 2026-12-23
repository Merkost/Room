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

    private func presentation(review: RoomCleanupReview.MenuTarget?) -> RoomPopoverPresentation {
        // Reading the storage property also refreshes the card when Settings changes the goal.
        _ = storedGoal
        _ = goalEnabled
        return RoomPopoverPresentation.make(
            input: RoomMenuBarSettings.makeInput(defaults: .standard, memoryReport: insights.memoryReport,
                diskCapacityBytes: insights.diskCapacityBytes, diskAvailableBytes: insights.diskAvailableBytes),
            diskCapacityBytes: insights.diskCapacityBytes,
            swapBytes: insights.memoryReport.flatMap(RoomMonitorPresentation.measuredSwap), showSwap: showSwap,
            caches: cacheModel.cachesCheckStore.check, invalidatedAt: cacheModel.cachesCheckStore.invalidatedAt,
            selectedCacheBytes: review?.bytes, room: rooms.state,
            drop: insights.freeSpaceTrend.drop(now: Date()),
            weekChange: insights.volumeHistory.log.change(now: Date(), calendar: .current),
            format: RoomMenuBarFormat.live,
            formatSize: RoomFormat.gb)
    }

    var body: some View {
        let review = hide.isOn ? nil : cacheModel.menuReviewTarget
        let content = presentation(review: review)
        VStack(alignment: .leading, spacing: RoomTokens.Space.group) {
            diskHero(content.disk, selection: review?.bytes)
            nextStep(content.action, belowGoal: content.disk.belowGoal, review: review)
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

    /// Only draw the part that can actually be reviewed.
    private func diskHero(_ disk: RoomPopoverPresentation.Disk, selection: Int64?) -> some View {
        let goingFraction = Double(selection ?? 0) / Double(max(1, insights.diskCapacityBytes))
        return Button { open(.disk) } label: {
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
                    RoomDiskDots(usedFraction: used, goingFraction: goingFraction, belowGoal: disk.belowGoal)
                        // The dots say the size, so Hide takes them away and keeps their room.
                        .opacity(hide.masksNow ? 0 : 1)
                        .accessibilityHidden(true)
                }
                if let goal = disk.goalCaption {
                    maskedCaption(goal)
                        .foregroundStyle(disk.belowGoal ? RoomTokens.Status.elevated : RoomTokens.Ink.secondary)
                }
                if let change = disk.change {
                    maskedCaption(change.text)
                        .foregroundStyle(change.urgent ? RoomTokens.Status.elevated : RoomTokens.Ink.secondary)
                        .contentTransition(.numericText())
                }
            }
            .padding(.horizontal, 2)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityLabel(hide.masksNow ? "Free space, hidden" : disk.accessibilityLabel)
        .accessibilityIdentifier("RoomPopoverDiskCard")
    }

    /// The one filled button.
    private func nextStep(_ action: RoomPopoverPresentation.Action, belowGoal: Bool,
                          review: RoomCleanupReview.MenuTarget?) -> some View {
        let title = belowGoal ? "Make room" : hide.masksNow ? "Open Clean Up" : action.title
        let spoken = belowGoal || hide.masksNow ? title : action.accessibilityLabel
        let goal = RoomMenuBarSettings.clampGoalBytes(Int64(storedGoal))
        return VStack(spacing: RoomTokens.Space.tight) {
            Button {
                if belowGoal { openMakeRoom(goal: goal) } else { openCaches(review) }
            } label: {
                Text(title).font(RoomTokens.Typography.bodyStrong)
                    .contentTransition(.numericText())
                    .frame(maxWidth: .infinity)
            }
            .roomPrimary(accent)
            .accessibilityLabel(spoken)
            .accessibilityHint(belowGoal ? "Opens Clean Up in Room" : "")
            .accessibilityIdentifier(belowGoal ? "RoomPopoverMakeRoom" : "RoomPopoverCachesCard")
            if !belowGoal { maskedCaption(action.caption) }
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
                            if memory.pressure != .unknown {
                                Circle().frame(width: RoomTokens.Nav.unseenDot, height: RoomTokens.Nav.unseenDot)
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
            footerIcon("power", RoomPopoverPresentation.quitTitle, "RoomPopoverQuit") { RoomApplicationDelegate.requestQuit() }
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

    func openCaches(_ target: RoomCleanupReview.MenuTarget? = nil) {
        if let target, target == cacheModel.menuReviewTarget {
            open(.reviewCaches(target))
        } else {
            open(.clean)
        }
    }

    func openMakeRoom(goal: Int64) {
        insights.requestedCleanUp = .amount(goal)
        openRoom()
    }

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
