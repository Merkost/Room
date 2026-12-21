import AppKit
import RoomCore
import SwiftUI

@main
struct RoomApp: App {
    @NSApplicationDelegateAdaptor(RoomApplicationDelegate.self) private var delegate
    @State private var model: RoomViewModel
    @State private var insights = RoomInsightsModel(readsEverything: {
        #if ROOM_APP_STORE
        false
        #else
        RoomFullDiskAccess.reading().status == .granted
        #endif
    }, volumeHistory: .shared, pressureWriter: .shared, activityCenter: .shared,
        mapDescriptions: RoomDescribeModel(library: .shared, automatic: false))
    @State private var navigation = RoomWindowNavigation()
    @State private var memoryActions = MemoryActionsModel()
    @State private var rooms: RoomRoomsModel
    #if !ROOM_APP_STORE
    @State private var agentWork: AgentWorkModel
    #endif
    @AppStorage("RoomMenuBarEnabled") private var menuBarEnabled = true
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    init() {
        RoomDisplayFont.register()   // Fraunces before the first frame: the welcome's titles and its one big number
        #if ROOM_APP_STORE
        let home = RoomStoreEnvironment.userHome ?? FileManager.default.homeDirectoryForCurrentUser
        #else
        let home = FileManager.default.homeDirectoryForCurrentUser
        #endif
        let activity = RoomActivityCenter.shared
        let ledger = RoomMakeRoomStore(home: home)
        ledger.didObserveGain = { entry in
            activity.post(.made(.init(id: entry.id,
                sentence: RoomMakeRoomCopy.headline(entry, format: RoomFormat.gb),
                canRestore: entry.stillInTrashBytes > 0)), from: .makeRoom)
        }
        #if DEBUG
        let fixtureRoot = ProcessInfo.processInfo.environment["ROOM_MAIN_MENU_TEST_OUTPUT"].map {
            URL(fileURLWithPath: $0).deletingLastPathComponent()
        }
        let fixtureFolders = fixtureRoot.map { RoomFolderTrashModel(home: $0, directory: $0.appendingPathComponent("Folder receipts")) }
        let fixtureEngine = fixtureRoot.map { fixture in
            CacheEngine(configuration: CacheConfiguration(roots: [], homeDirectory: fixture),
                               activityDirectory: fixture.appendingPathComponent("Activity", isDirectory: true))
        }
        #else
        let fixtureEngine: CacheEngine? = nil
        let fixtureFolders: RoomFolderTrashModel? = nil
        #endif
        let cacheModel = RoomViewModel(engine: fixtureEngine, cachesCheckStore: RoomCachesCheckStore(writer: .shared),
            makeRoomStore: ledger, activityCenter: activity, ignoreStore: RoomIgnoreStore(), mapStore: .shared,
            sortKeeps: RoomFolderTrashModel.isAvailable ? .shared : nil,
            descriptions: RoomDescribeModel(library: .shared, most: RoomDescribeModel.everyFolder),
            findInstallers: Self.installerFinder(isFixture: fixtureEngine != nil), folderTrash: fixtureFolders)
        _model = State(initialValue: cacheModel)
        #if ROOM_APP_STORE
        _rooms = State(initialValue: RoomRoomsModel(isWorking: { cacheModel.isWorking }))
        #else
        let agentModel = AgentWorkModel()
        _agentWork = State(initialValue: agentModel)
        _rooms = State(initialValue: RoomRoomsModel(isWorking: { cacheModel.isWorking || agentModel.isWorking }))
        RoomUpdater.shared.start(isBusy: { cacheModel.isWorking || agentModel.isWorking })
        #endif
    }

    /// Direct only: the App Store edition has no access to Downloads unless a folder is chosen.
    private static func installerFinder(isFixture: Bool) -> (@Sendable () -> [OldInstaller])? {
        #if ROOM_APP_STORE
        return nil
        #else
        guard !isFixture, let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        else { return nil }
        return { OldInstallerFinder.find(in: [downloads], now: Date()) }
        #endif
    }

    private var isWorking: Bool {
        #if ROOM_APP_STORE
        model.isWorking
        #else
        model.isWorking || agentWork.isWorking
        #endif
    }

    private func openMainWindow() {
        openWindow(id: "room")
        NSApp.activate()
    }

    private func isOnboardingBusy() -> Bool {
        isWorking || RoomNativeFolderPicker.shared.isPresenting
    }

    private func enableOnboardingMonitor() {
        menuBarEnabled = true
        delegate.statusMonitor?.setEnabled(true)
    }

    @ViewBuilder private var rootView: some View {
        #if ROOM_APP_STORE
        RoomRootView(model: model, insights: insights, memoryActions: memoryActions, rooms: rooms, navigation: navigation,
                     windowContext: delegate.commandWindow,
                     isOnboardingBusy: isOnboardingBusy, enableOnboardingMonitor: enableOnboardingMonitor,
                     showOnboardingMonitor: { delegate.statusMonitor?.showMonitor() }, folderDelivery: delegate.folderDelivery)
        #else
        RoomRootView(model: model, insights: insights, memoryActions: memoryActions, rooms: rooms,
                     navigation: navigation, agentWork: agentWork, windowContext: delegate.commandWindow, isOnboardingBusy: isOnboardingBusy,
                     enableOnboardingMonitor: enableOnboardingMonitor,
                     showOnboardingMonitor: { delegate.statusMonitor?.showMonitor() }, folderDelivery: delegate.folderDelivery)
        #endif
    }

    var body: some Scene {
        Window("Room", id: "room") {
            rootView
                .environment(\.roomActivityCenter, model.activityCenter)
                .modifier(RoomMotionRoot())
                .modifier(RoomAccentRoot())
                .modifier(RoomHideRoot())
                #if ROOM_APP_STORE
                .modifier(RoomReviewAskRoot(movedReceiptID: model.movedReceiptID, movedBytes: model.movedReceipt?.bytes ?? 0))
                #endif
                .background(RoomWindowConfigurator())
                .onAppear {
                    delegate.model = model
                    delegate.insights = insights
                    delegate.configureOpenEvents(showWindow: openMainWindow) { route in
                        switch route {
                        case .open(let destination):
                            navigation.select(destination)
                        case .makeRoom(let freeBytes):
                            insights.requestedSpacePlan = freeBytes.map(RoomSpacePlanRequest.free) ?? .standard
                        }
                    }
                    insights.recordCapacityOnLaunch()
                    #if !ROOM_APP_STORE
                    delegate.agentWork = agentWork
                    RoomWeeklyCheckScheduler.shared.configure(source: {
                        guard !isWorking, !model.isScanning else { return nil }
                        return await model.weeklyQuickCheck()
                    }, openCaches: {
                        navigation.select(.clean)
                        openMainWindow()
                    }, openOverview: {
                        navigation.select(.overview)
                        insights.requestedSpace = true
                        openMainWindow()
                    })
                    insights.onFreeSpaceSample = RoomGrowthScheduler.shared.observedFreeSpace
                    RoomGrowthScheduler.shared.configure(open: {
                        navigation.select(.overview)
                        insights.requestedSpace = true
                        openMainWindow()
                    }, openBuild: { wanted in
                        navigation.select(.overview)
                        insights.requestedSpacePlan = wanted.map(RoomSpacePlanRequest.free) ?? .standard
                        openMainWindow()
                    })
                    #endif
                    delegate.configureMonitor(insights: insights, cacheModel: model, rooms: rooms, enabled: menuBarEnabled, openRoom: {
                        openWindow(id: "room")
                        NSApp.activate()
                    }, openSettings: { openSettings() })
                }
                .onChange(of: model.lastScanned) { _, date in
                    if date != nil { insights.recordCapacityAfterScan() }
                }
                .onChange(of: menuBarEnabled, initial: true) { _, enabled in
                    delegate.statusMonitor?.setEnabled(enabled)
                }
                .task {
                    await insights.updateTreeApprovals()
                    if insights.diskCapacitySampledAt == nil { insights.refreshDiskCapacity() }
                    await model.ignoreStore?.load()
                    await model.refreshHistory()
                    await model.makeRoomStore?.checkNow()
                }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                    Task { await model.makeRoomStore?.checkNow() }
                }
                .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { notification in
                    guard (notification.object as? NSWindow)?.identifier == RoomApplicationDelegate.primaryWindowID else { return }
                    Task { await model.makeRoomStore?.checkNow() }
                }
                .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)) { _ in
                    Task { await model.makeRoomStore?.checkNow() }
                }
                .onChange(of: insights.volumeCapacity, initial: true) { _, capacity in
                    model.activityCenter?.setIdle(freeBytes: capacity?.freeBytes)
                }
        }
        .defaultSize(width: 1000, height: 760)
        .windowStyle(.hiddenTitleBar)
        .windowToolbarStyle(.unified)
        .windowBackgroundDragBehavior(.enabled)
        .commands {
            RoomCommands(windowContext: delegate.commandWindow, menuBarEnabled: menuBarEnabled, isWorking: { isWorking },
                         rooms: rooms, navigation: navigation, showMonitor: { delegate.statusMonitor?.showMonitor() },
                         openTrash: model.openTrash, showWelcome: {
                insights.requestedWelcome = true
                openMainWindow()
            }, navigate: { destination in
                navigation.select(.screen(destination), origin: .keyboard)
                openMainWindow()
            }, canOpenPinnedRooms: { insights.canChooseDiskLocation }, navigateToRoom: { id in
                navigation.select(.room(id), origin: .keyboard)
                openMainWindow()
            })
            #if DEBUG
            RoomDebugMenuCommands(windowContext: delegate.commandWindow, enabled: menuBarEnabled,
                monitor: { delegate.statusMonitor },
                simulateTrash: {
                    guard !model.isWorking else { return }
                    Task { await model.makeRoomStore?.simulateTrash() }
                }, resetTrash: {
                    model.makeRoomStore?.resetSimulatedTrash()
                    model.activityCenter?.clear(.makeRoom)
                })
            #endif
        }
        Settings {
            RoomSettingsView(model: model, insights: insights, rooms: rooms, isWorking: { isWorking })
                .modifier(RoomMotionRoot())
                .modifier(RoomAccentRoot())
                .modifier(RoomHideRoot())
        }
        .windowResizability(.contentSize)

    }
}

final class RoomApplicationDelegate: NSObject, NSApplicationDelegate {
    static let primaryWindowID = NSUserInterfaceItemIdentifier("RoomPrimaryWindow")

    weak var model: RoomViewModel?
    weak var insights: RoomInsightsModel?
    private let appearanceRoot = RoomAppearanceRoot()
    private var waitingForStateWrites = false
    #if !ROOM_APP_STORE
    weak var agentWork: AgentWorkModel?
    #endif
    private var isAgentOperationWorking: Bool {
        #if ROOM_APP_STORE
        false
        #else
        agentWork?.isWorking == true
        #endif
    }
    private(set) var statusMonitor: RoomStatusMonitor?
    let commandWindow = RoomCommandWindowContext()
    let folderDelivery = RoomDockFolderDelivery()
    private var showWindow: (() -> Void)?
    private var openLink: ((RoomURLRoute) -> Void)?
    private var pendingLink: RoomURLRoute?
    private let quickLookKeys = RoomQuickLookKeys()

    func configureMonitor(insights: RoomInsightsModel, cacheModel: RoomViewModel,
                          rooms: RoomRoomsModel, enabled: Bool, openRoom: @escaping () -> Void,
                          openSettings: @escaping () -> Void) {
        self.insights = insights
        if let statusMonitor {
            statusMonitor.updateOpenRoom(openRoom)
            statusMonitor.updateOpenSettings(openSettings)
            statusMonitor.setEnabled(enabled)
        } else {
            let monitor = RoomStatusMonitor(insights: insights, cacheModel: cacheModel, rooms: rooms,
                openRoom: openRoom, openSettings: openSettings)
            statusMonitor = monitor
            monitor.setEnabled(enabled)
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        appearanceRoot.install()
        quickLookKeys.start()
        if let iconURL = Bundle.main.url(forResource: "Room", withExtension: "icns"),
           let icon = NSImage(contentsOf: iconURL) {
            NSApp.applicationIconImage = icon
        }
        NSApp.activate()
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification,
                     NSWindow.willBeginSheetNotification, NSWindow.didEndSheetNotification,
                     NSWindow.willCloseNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(commandWindowChanged), name: name, object: nil)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(finishWindowConfirmations),
                                               name: NSWindow.willCloseNotification, object: nil)
        commandWindow.update()
        #if DEBUG
        RoomDebugMainMenuProbe.start()
        #endif
    }

    @objc private func commandWindowChanged() {
        Task { @MainActor in commandWindow.update() }
    }

    @objc private func finishWindowConfirmations(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, !(window is NSPanel), window.sheetParent == nil else { return }
        let prefix = window.identifier == Self.primaryWindowID ? "sidebar:" : "settings:"
        RoomInlineConfirmCenter.shared.finishAll(prefix: prefix)
    }

    /// Start AppKit termination outside the caller's main-actor task. A pending
    /// save needs that actor to flush state and send the termination reply.
    static func requestQuit() {
        RunLoop.main.perform(inModes: [.common]) {
            MainActor.assumeIsolated { NSApp.terminate(nil) }
        }
    }

    var hasRunningFileOperation: Bool { model?.isWorking == true || isAgentOperationWorking }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // Closing a window must not interrupt a move or its recovery receipt.
        let monitorEnabled = UserDefaults.standard.object(forKey: "RoomMenuBarEnabled") as? Bool ?? true
        return !monitorEnabled && !hasRunningFileOperation
    }

    func applicationWillTerminate(_ notification: Notification) {
        quickLookKeys.stop()
        #if !ROOM_APP_STORE
        agentWork?.shutdown()
        RoomWeeklyCheckScheduler.shared.stop()
        RoomGrowthScheduler.shared.stop()
        #endif
        StorageAIEngine.shutdownOwnedWorkers()
        statusMonitor?.setEnabled(false)
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        #if !ROOM_APP_STORE
        RoomFullDiskAccess.shared.refresh()
        #endif
        insights?.recordCapacityOnActivation()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if hasRunningFileOperation {
            let alert = NSAlert()
            alert.messageText = "Room is finishing a file operation."
            alert.informativeText = "Keep Room open while its recovery record is saved. Files already moved remain in Trash."
            alert.addButton(withTitle: "Keep Room Open")
            alert.runModal()
            return .terminateCancel
        }
        if waitingForStateWrites { return .terminateLater }
        RoomInlineConfirmCenter.shared.finishAll()
        insights?.volumeHistory.prepareForTermination()
        insights?.savePressureHistory()
        let writer = RoomStateWriter.shared
        guard writer.hasPendingWrites else { return .terminateNow }
        waitingForStateWrites = true
        Task { @MainActor in
            await writer.flush(deadline: .milliseconds(500))
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func configureOpenEvents(showWindow: @escaping () -> Void, openLink: @escaping (RoomURLRoute) -> Void) {
        self.showWindow = showWindow
        self.openLink = openLink
        if let pendingLink {
            self.pendingLink = nil
            openLink(pendingLink)
        }
    }

    // Keep a single receiver. SwiftUI's onOpenURL splits Finder batches and can leave an empty
    // array for the app delegate after consuming a link. Neither case is a single folder drop.
    func application(_ application: NSApplication, open urls: [URL]) {
        guard !urls.isEmpty else { return }
        if urls.allSatisfy(\.isFileURL) {
            folderDelivery.receive(urls)
        } else {
            guard urls.count == 1, let url = urls.first, let route = RoomURLRoute(url: url) else {
                for url in urls where url.isFileURL { url.stopAccessingSecurityScopedResource() }
                return
            }
            if let openLink { openLink(route) } else { pendingLink = route }
        }
        showWindow?()
    }

    /// The same as a `room://` link: opens a place or a sheet, nothing more. Used by Shortcuts actions.
    func open(_ route: RoomURLRoute) {
        if let openLink { openLink(route) } else { pendingLink = route }
        showWindow?()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            sender.windows.first { $0.identifier == Self.primaryWindowID }?.makeKeyAndOrderFront(nil)
        }
        return true
    }
}

private struct RoomWindowConfigurator: NSViewRepresentable {
    func makeNSView(context: Context) -> RoomWindowBridge { RoomWindowBridge() }
    func updateNSView(_ nsView: RoomWindowBridge, context: Context) { }
}

private final class RoomWindowBridge: NSView {
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else { return }
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isOpaque = false
        window.backgroundColor = .clear
        window.identifier = RoomApplicationDelegate.primaryWindowID
        window.isReleasedWhenClosed = false
        window.setFrameAutosaveName("RoomPrimaryWindow")
    }
}
