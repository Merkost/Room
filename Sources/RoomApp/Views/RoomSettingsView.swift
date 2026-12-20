import AppKit
import SwiftUI

nonisolated enum RoomSettingsTab: String, CaseIterable, Sendable {
    case general, alerts, menubar, folders, about
}

@MainActor
struct RoomSettingsView: View {
    @Bindable var model: RoomViewModel
    @Bindable var insights: RoomInsightsModel
    @Bindable var rooms: RoomRoomsModel
    var isWorking: () -> Bool
    @SceneStorage("RoomSettingsTab") private var selectedTab = RoomSettingsTab.general.rawValue
    @AppStorage("RoomAppearance") private var appearance = "dark"
    @AppStorage("RoomMenuBarEnabled") private var menuBarEnabled = true
    @Environment(\.roomMotion) private var motion

    private var colorScheme: ColorScheme? {
        switch appearance { case "light": .light; case "dark": .dark; default: nil }
    }

    var body: some View {
        TabView(selection: $selectedTab) {
            VStack {
                if selectedTab == RoomSettingsTab.general.rawValue { RoomGeneralSettingsView(model: model, insights: insights, rooms: rooms, isWorking: isWorking).transition(.opacity) }
            }
            .tabItem { Label("General", systemImage: "gearshape") }
            .tag(RoomSettingsTab.general.rawValue)

            VStack {
                if selectedTab == RoomSettingsTab.alerts.rawValue { RoomAlertSettingsView().transition(.opacity) }
            }
            .tabItem { Label("Alerts", systemImage: "bell") }
            .tag(RoomSettingsTab.alerts.rawValue)

            VStack {
                if selectedTab == RoomSettingsTab.menubar.rawValue {
                    RoomMenuBarSettingsControls(insights: insights, rooms: rooms, enabled: $menuBarEnabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .transition(.opacity)
                }
            }
            .tabItem { Label("Menu Bar", systemImage: "menubar.rectangle") }
            .tag(RoomSettingsTab.menubar.rawValue)

            VStack {
                if selectedTab == RoomSettingsTab.folders.rawValue {
                    RoomFolderAccessSettingsView(insights: insights, rooms: rooms, isWorking: isWorking).transition(.opacity)
                }
            }
            .tabItem { Label("Folder Access", systemImage: "folder.badge.gearshape") }
            .tag(RoomSettingsTab.folders.rawValue)

            VStack {
                if selectedTab == RoomSettingsTab.about.rawValue {
                    RoomAboutSettingsView(model: model, insights: insights).transition(.opacity)
                }
            }
            .tabItem { Label("About", systemImage: "info.circle") }
            .tag(RoomSettingsTab.about.rawValue)
        }
        .frame(width: RoomTokens.Settings.width)
        .fixedSize(horizontal: false, vertical: true)
        // A tab's content fades in as the window settles to its height (240 ms, no travel); Reduce Motion: 150 ms fade.
        .animation(motion.animation(RoomTokens.Motion.standard), value: selectedTab)
        .preferredColorScheme(colorScheme)
        .onAppear {
            if RoomSettingsTab(rawValue: selectedTab) == nil { selectedTab = RoomSettingsTab.general.rawValue }
        }
        .onChange(of: insights.requestedSettingsTab, initial: true) { _, requested in
            guard let requested else { return }
            selectedTab = requested.rawValue
            insights.requestedSettingsTab = nil
        }
    }
}

@MainActor
private struct RoomGeneralSettingsView: View {
    @AppStorage(RoomDevUnreferenced.preferenceKey) private var unpinnedFlagDays = RoomDevUnreferenced.defaultThreshold
    let model: RoomViewModel
    let insights: RoomInsightsModel
    let rooms: RoomRoomsModel
    let isWorking: () -> Bool
    @State private var isForgettingHistory = false
    @State private var hasDamagedHistory = false
    private let confirmation = RoomInlineConfirmCenter.shared
    private let forgetID = "settings:forget-history"
    @AppStorage("RoomAppearance") private var appearance = "dark"
    @AppStorage("RoomOpenOn") private var openOn = RoomOpenOn.last.rawValue
    @AppStorage("RoomMotionEnabled") private var motionEnabled = true
    private let hideControl = RoomHideControl.shared
    @State private var loginItem = RoomLoginItemModel()
    @Environment(\.controlActiveState) private var controlActiveState
    @Environment(\.roomMotion) private var motion
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Form {
            Section {
                Picker("Appearance", selection: $appearance) {
                    Text("System").tag("system")
                    Text("Light").tag("light")
                    Text("Dark").tag("dark")
                }
                .pickerStyle(.segmented)
                Picker("Open on", selection: $openOn) {
                    Text("Overview").tag(RoomOpenOn.overview.rawValue)
                    Text("Last place I was").tag(RoomOpenOn.last.rawValue)
                }
                .pickerStyle(.segmented)
                Toggle(isOn: Binding(get: { loginItem.enabled }, set: { loginItem.setEnabled($0) })) {
                    Text("Open Room at login")
                    if let line = loginItem.errorMessage ?? loginItem.approvalHint { Text(line) }
                }
                if loginItem.approvalHint != nil {
                    Button("Open Login Items…") { RoomLoginItemModel.openLoginItems() }
                }
            }

            Section {
                Toggle(isOn: Binding(
                    get: { hideControl.state.isOn }, set: { if $0 != hideControl.state.isOn { hideControl.toggle() } })) {
                    Text("Hide sizes and names")
                    Text("For screen sharing.")
                }
                .accessibilityIdentifier("RoomSettingsHide")
                // Spec 13 §3.1: disabled and off while Reduce Motion is on, with the sentence below.
                Toggle(isOn: reduceMotion ? .constant(false) : $motionEnabled) {
                    Text("Gentle motion")
                    if reduceMotion { Text("Off while Reduce Motion is on in System Settings.") }
                }
                .disabled(reduceMotion)
            }

            Section("Scans") {
                Toggle(isOn: Binding(get: { model.descriptions.isOn }, set: { model.descriptions.setOn($0) })) {
                    Text("Describe unknown folders")
                    Text(RoomDescribeModel.settingHint(model.descriptions.availability))
                }
                .disabled(model.descriptions.availability != .ready && !model.descriptions.isOn)
                .accessibilityIdentifier("RoomSettingsDescribeFolders")
                Picker("Flag unused tool versions after", selection: $unpinnedFlagDays) {
                    ForEach(RoomDevUnreferenced.thresholdChoices, id: \.self) { days in
                        Text("\(days) days").tag(days)
                    }
                }
            }

            Section {
                if confirmation.stagedLines(prefix: forgetID).isEmpty {
                    LabeledContent {
                        RoomInlineConfirmButton(id: forgetID,
                            title: String(localized: "settings.general.forget", defaultValue: "Forget history…", bundle: RoomCopy.bundle),
                            confirmTitle: String(localized: "confirm.forgetHistory", defaultValue: "Forget saved history?", bundle: RoomCopy.bundle),
                            doneLine: String(localized: "confirm.forgetHistory.done", defaultValue: "Saved history forgotten.", bundle: RoomCopy.bundle),
                            isAllowed: !isWorking() && !isForgettingHistory,
                            stage: { suspendHistory(true) }, commit: commitForgetHistory, undo: { suspendHistory(false) })
                    } label: {
                        Text("Saved history")
                        Text("settings.general.forget.help", bundle: RoomCopy.bundle)
                    }
                }
                RoomInlineUndoRows(prefix: forgetID)
                if hasDamagedHistory {
                    LabeledContent {
                        Button {
                            let directory = RoomStateStore.defaultDirectory.appendingPathComponent("Damaged", isDirectory: true)
                            NSWorkspace.shared.activateFileViewerSelecting([directory])
                        } label: {
                            Text("state.damaged.reveal", bundle: RoomCopy.bundle)
                        }
                    } label: {
                        Text("state.damaged", bundle: RoomCopy.bundle)
                    }
                }
            } footer: {
                Text("settings.general.privacy", bundle: RoomCopy.bundle)
                    .font(RoomTokens.Typography.caption).foregroundStyle(RoomTokens.Ink.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .formStyle(.grouped).scrollDisabled(true)
        .fixedSize(horizontal: false, vertical: true)
        .animation(motion.animation(RoomTokens.Motion.standard), value: loginItem.approvalHint)
        .onAppear { loginItem.refreshStatus() }
        .task { await model.descriptions.refreshAvailability() }
        .task {
            await insights.volumeHistory.waitForLoad()
            await model.cachesCheckStore.waitForLoad()
            hasDamagedHistory = await !RoomStateStore.shared.damagedFileNames.isEmpty
        }
        .onDisappear { confirmation.finish(forgetID) }
        .onChange(of: controlActiveState) { _, state in
            if state == .key {
                loginItem.refreshStatus()
                Task { await model.descriptions.refreshAvailability() }
            }
        }
    }

    private func suspendHistory(_ value: Bool) {
        #if !ROOM_APP_STORE
        RoomWeeklyCheckScheduler.shared.suspendHistory(value)
        #endif
        insights.volumeHistory.suspendHistory(value)
        model.cachesCheckStore.suspendHistory(value)
        rooms.suspendSizeHistory(value)
        insights.suspendSavedHistory(value)
    }

    private func commitForgetHistory() {
        isForgettingHistory = true
        RoomStateWriter.shared.forgetHistory(preparing: {
            await insights.treeStore.flush()
            await rooms.waitForStateLoad()
            await insights.volumeHistory.waitForLoad()
            await model.cachesCheckStore.waitForLoad()
        }) { _ in
            Task { @MainActor in
                await insights.clearDiskHistory()
                insights.clearPressureHistory()
                insights.volumeHistory.clearInMemory()
                model.cachesCheckStore.clearInMemory()
                model.descriptions.forget()
                RoomRegrowthStore.shared.forget()
                RoomBuildNeedStore.shared.forget()
                #if !ROOM_APP_STORE
                RoomGrowthScheduler.shared.forget()
                #endif
                rooms.clearSizeHistory()
                NotificationCenter.default.post(name: .roomSavedHistoryForgotten, object: nil)
                suspendHistory(false)
                isForgettingHistory = false
            }
        }
    }
}

/// When Room speaks up: free space under a goal, a disk that is filling, caches that grow.
@MainActor
struct RoomAlertSettingsView: View {
    @AppStorage(RoomMenuBarSettings.goalBytesKey) private var storedGoal = Int(RoomMenuBarSettings.defaultGoalBytes)
    @AppStorage(RoomMenuBarSettings.goalEnabledKey) private var goalEnabled = true
    #if !ROOM_APP_STORE
    private let weeklyCheck = RoomWeeklyCheckScheduler.shared
    private let growth = RoomGrowthScheduler.shared
    #endif
    @Environment(\.roomMotion) private var motion

    private var goalBytes: Int64 { RoomMenuBarSettings.clampGoalBytes(Int64(storedGoal)) }

    var body: some View {
        Form {
            Section {
                Toggle(isOn: $goalEnabled) {
                    Text("Keep some space free")
                    Text("Below this, Overview gets an amber dot.")
                }
                .accessibilityIdentifier("RoomSettingsGoalEnabled")
                if goalEnabled {
                    LabeledContent("Goal") {
                        HStack(spacing: RoomTokens.Space.row) {
                            Text(RoomFormat.gb(goalBytes)).monospacedDigit()
                                .contentTransition(.numericText(value: Double(goalBytes)))
                                .animation(motion.animation(RoomTokens.Motion.standard, fallback: nil), value: goalBytes)
                            Stepper("Goal", onIncrement: incrementGoal, onDecrement: decrementGoal).labelsHidden()
                                .accessibilityValue(RoomFormat.gb(goalBytes))
                        }
                    }
                    .accessibilityIdentifier("RoomSettingsFreeSpaceGoal")
                }
            }
            #if !ROOM_APP_STORE
            Section {
                Toggle(isOn: Binding(get: { growth.enabled || growth.permissionPending }, set: { growth.setEnabled($0) })) {
                    Text("Tell me when the disk is filling")
                    Text("And what grew, or when a measured build may not fit. Once a day at most, while Room is open.")
                }
                .disabled(growth.permissionPending)
                .accessibilityIdentifier("RoomGrowthAlerts")
            }
            Section {
                Toggle("Cache growth", isOn: weeklySwitch(.caches))
                    .accessibilityIdentifier("RoomWeeklyCachesCheck")
                Toggle("Free space lost", isOn: weeklySwitch(.space))
                    .accessibilityIdentifier("RoomWeeklyFreeSpaceCheck")
                if weeklyCheck.enabled {
                    LabeledContent("At least") {
                        Stepper(value: Binding(get: { weeklyCheck.thresholdGB }, set: { weeklyCheck.thresholdGB = $0 }),
                                in: RoomWeeklyCheck.thresholdRangeGB) {
                            Text(RoomFormat.gb(Int64(weeklyCheck.thresholdGB) * 1_000_000_000)).monospacedDigit()
                        }
                    }
                }
            } header: {
                Text("Weekly while Room is open")
            } footer: {
                Text(growth.permissionDenied || weeklyCheck.permissionDenied
                     ? "Notifications are off for Room in System Settings." : "Room only tells you. It never moves anything by itself.")
                    .font(RoomTokens.Typography.caption).foregroundStyle(RoomTokens.Ink.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .disabled(weeklyCheck.permissionPending)
            #endif
        }
        .formStyle(.grouped).scrollDisabled(true)
        .fixedSize(horizontal: false, vertical: true)
        .animation(motion.animation(RoomTokens.Motion.standard, fallback: nil), value: goalEnabled)
    }

    #if !ROOM_APP_STORE
    private func weeklySwitch(_ topic: RoomWeeklyCheckScheduler.Topic) -> Binding<Bool> {
        Binding(get: { weeklyCheck.isOn(topic) }, set: { weeklyCheck.setEnabled($0, for: topic) })
    }
    #endif

    private var incrementGoal: (() -> Void)? {
        guard goalBytes < RoomMenuBarSettings.maximumGoalBytes else { return nil }
        return { RoomMenuBarSettings.setGoalBytes(RoomMenuBarSettings.steppedGoalBytes(from: goalBytes, by: 1), in: .standard) }
    }

    private var decrementGoal: (() -> Void)? {
        guard goalBytes > RoomMenuBarSettings.minimumGoalBytes else { return nil }
        return { RoomMenuBarSettings.setGoalBytes(RoomMenuBarSettings.steppedGoalBytes(from: goalBytes, by: -1), in: .standard) }
    }
}
