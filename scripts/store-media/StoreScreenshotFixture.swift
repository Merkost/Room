import AppKit
import CryptoKit
import Darwin
import Foundation
import ImageIO
@testable import RoomApp
@testable import RoomCore
import ScreenCaptureKit
import SwiftUI
import UniformTypeIdentifiers

@main
struct StoreScreenshotEntry {
    @MainActor static func main() {
        do {
            try run()
        } catch {
            FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
            exit(1)
        }
    }

    @MainActor private static func run() throws {
        guard let output = ProcessInfo.processInfo.environment["ROOM_MAIN_MENU_TEST_OUTPUT"] else {
            FileHandle.standardError.write(Data("Launch the fixture with launch-fixture.zsh to isolate app state.\n".utf8))
            exit(2)
        }
        let directory = URL(fileURLWithPath: output).deletingLastPathComponent()
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        _ = RoomDisplayFont.register()
        let fixture = try StoreScreenshotFixture(directory: directory)
        let frame = NSRect(origin: .zero, size: fixture.windowSize)
        let window = NSWindow(contentRect: frame,
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        window.title = "Room Screenshot Fixture"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.contentViewController = NSHostingController(rootView: fixture)
        window.setContentSize(fixture.windowSize)
        window.center()
        // A popover and a sheet have no window buttons of their own.
        if let scene = CommandLine.arguments.dropFirst().first, ["monitor", "space", "share"].contains(scene) {
            for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
                window.standardWindowButton(button)?.isHidden = true
            }
        }
        // `--capture <png>`: the window as macOS composites it, Liquid Glass included, then quit. An app may capture
        // its own windows without Screen Recording permission.
        let capture = StoreScreenshotFixture.option("--capture")
        // Wherever the pointer happens to be, a captured window shows no hover and no tooltip.
        window.ignoresMouseEvents = capture != nil
        if CommandLine.arguments.contains("--interactive") || capture != nil {
            DispatchQueue.main.async {
                window.makeKeyAndOrderFront(nil)
                app.activate()
            }
        } else {
            window.orderBack(nil)
        }
        try String(ProcessInfo.processInfo.processIdentifier).write(
            to: directory.appendingPathComponent("pid"), atomically: true, encoding: .utf8)
        // The share scene can also write the exact, unadorned PNG sent by the app.
        if let picture = StoreScreenshotFixture.option("--picture") {
            Task { @MainActor in
                do {
                    try await fixture.exportSharePicture(to: URL(fileURLWithPath: picture))
                    if capture == nil && StoreScreenshotFixture.option("--shot") == nil { exit(0) }
                } catch {
                    FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
                    exit(1)
                }
            }
        }
        if let capture {
            let wait = StoreScreenshotFixture.option("--wait").flatMap(Double.init) ?? 6
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(wait))
                // Glass and the window's controls are only drawn in full while the window is the key one.
                for _ in 0..<20 where !(app.isActive && window.isKeyWindow) {
                    app.activate(ignoringOtherApps: true)
                    window.makeKeyAndOrderFront(nil)
                    try? await Task.sleep(for: .milliseconds(200))
                }
                try? await Task.sleep(for: .seconds(1))
                // `--press` opens what the picture is about, such as a room or a popover, before it is taken.
                if StoreScreenshotFixture.option("--press") != nil {
                    act(in: window)
                    try? await Task.sleep(for: .seconds(2))
                }
                do {
                    try await write(window, to: URL(fileURLWithPath: capture))
                    exit(0)
                } catch {
                    FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
                    exit(1)
                }
            }
        }
        // `--shot <png>`: write the window's own pixels and quit, for Macs where screen capture is refused.
        if let shot = StoreScreenshotFixture.option("--shot") {
            let wait = StoreScreenshotFixture.option("--wait").flatMap(Double.init) ?? 6
            DispatchQueue.main.asyncAfter(deadline: .now() + wait) {
                if let view = window.contentView, CommandLine.arguments.contains("--bottom") {
                    var pending = [view]
                    while let next = pending.popLast() {
                        if let scroll = next as? NSScrollView, let document = scroll.documentView {
                            let end = document.isFlipped ? document.bounds.height - scroll.contentView.bounds.height : 0
                            scroll.contentView.scroll(to: NSPoint(x: 0, y: max(0, end)))
                            scroll.reflectScrolledClipView(scroll.contentView)
                        }
                        pending.append(contentsOf: next.subviews)
                    }
                    RunLoop.current.run(until: Date().addingTimeInterval(1))
                }
                act(in: window)
                // `--frames <count>`: what the press set off, as `<png>-0.png` and on, before the last picture.
                for frame in 0..<(StoreScreenshotFixture.option("--frames").flatMap(Int.init) ?? 0) {
                    save(window, to: shot.replacingOccurrences(of: ".png", with: "-\(frame).png"))
                    RunLoop.current.run(until: Date().addingTimeInterval(0.05))
                }
                // Later, so whatever the press set off has settled.
                DispatchQueue.main.asyncAfter(deadline: .now() + (StoreScreenshotFixture.option("--press") == nil ? 0 : 1.5)) {
                    save(window, to: shot)
                    exit(0)
                }
            }
        }
        withExtendedLifetime(window) { app.run() }
    }

    @MainActor private static func save(_ window: NSWindow, to path: String) {
        guard let view = window.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }

    /// `--press x,y`, in points from the window's top left. Only this window gets the event. Buttons answer it; tap
    /// gestures, such as a room on the Disk Map, do not.
    @MainActor private static func act(in window: NSWindow) {
        let parts = StoreScreenshotFixture.option("--press")?.split(separator: ",").compactMap { Double($0) } ?? []
        guard parts.count == 2, let height = window.contentView?.bounds.height else { return }
        let point = NSPoint(x: parts[0], y: height - parts[1])
        func send(_ type: NSEvent.EventType) {
            guard let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                                 timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                                 context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else { return }
            window.sendEvent(event)
        }
        send(.leftMouseDown)
        send(.leftMouseUp)
    }

    @MainActor private static func write(_ window: NSWindow, to url: URL) async throws {
        let content = try await SCShareableContent.currentProcess
        guard let own = content.windows.first(where: { $0.windowID == CGWindowID(window.windowNumber) }) else {
            throw CocoaError(.fileNoSuchFile)
        }
        let filter = SCContentFilter(desktopIndependentWindow: own)
        let configuration = SCStreamConfiguration()
        configuration.width = Int((filter.contentRect.width * CGFloat(filter.pointPixelScale)).rounded())
        configuration.height = Int((filter.contentRect.height * CGFloat(filter.pointPixelScale)).rounded())
        configuration.captureResolution = .best
        configuration.showsCursor = false
        configuration.ignoreShadowsSingleWindow = true
        configuration.shouldBeOpaque = false
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
    }
}

struct StoreScreenshotFixture: View {
    private enum Screen: String {
        case overview, diskMap = "disk-map", cachesReview = "caches-review", developer, aiTools = "ai-tools", memory, monitor
        case caches, history, onboarding, space, share, tools, part, sort, makeRoom = "makeroom"
        #if !ROOM_APP_STORE
        case apps
        #endif
    }
    /// `--light` captures the light appearance (the nav-v3 mockup frames are light).
    private static var light: Bool { CommandLine.arguments.contains("--light") }
    private static let sampleDevice: UInt64 = 1
    private static let reviewedFolders: [(name: String, size: Double, isDirectory: Bool)] = [
        ("Wedding export.mov", 12, false), ("Old laptop.dmg", 9, false), ("Spring raw photos", 6, true)
    ]
    private static let reviewedCaches: [(String, String, Double)] = [("xcode", "Xcode", 9), ("npm", "npm", 4)]

    private let screen: Screen
    private let navigation: RoomWindowNavigation
    private let insights: RoomInsightsModel
    private let caches: RoomViewModel
    private let activity: RoomActivityCenter
    private let rooms: RoomRoomsModel
    private let developer: RoomDeveloperModel
    private let workspace: URL
    private let approvalID: String?
    private let treeStore: RoomTreeStore
    private let folderTrash: RoomFolderTrashModel
    #if ROOM_APP_STORE
    private let memoryActions = MemoryActionsModel()
    #else
    private let memoryActions = StoreScreenshotFixture.sampleApps()
    #endif
    #if !ROOM_APP_STORE
    private let agentWork = AgentWorkModel()
    private let sortModel: RoomSortModel?
    private let sortHome: URL
    private let sortTrash: RoomFolderTrashModel
    @State private var showSort = true
    #endif
    /// nav-v3 media: rich sample data on every screen (Disk Map home, six caches, Developer rooms, receipts).
    /// `--sparse` keeps the old Store media set.
    static var rich: Bool { !CommandLine.arguments.contains("--sparse") }
    /// `--empty`: nothing has been scanned yet, as on a first run.
    static var empty: Bool { CommandLine.arguments.contains("--empty") }
    /// `--scanning` holds the scene's scan part-way; `--stopped` shows a stopped map.
    /// Everything that could go has gone, and waits in Trash.
    static var cleared: Bool { CommandLine.arguments.contains("--cleared") }
    /// The same, with the person's own big files still listed.
    private static var moved: Bool { cleared || CommandLine.arguments.contains("--moved") }
    static var scanning: Bool { CommandLine.arguments.contains("--scanning") }
    static var stopped: Bool { CommandLine.arguments.contains("--stopped") }
    private static var shortPlan: Bool { CommandLine.arguments.contains("--short") }
    /// Clean Up's panel: `--need <GB>` sets an amount, `--unticked` leaves some of what Room suggests to pick, and
    /// `--picked` lets it pick. `--short` adds what else could help, and `--trash <GB>` is one move that waits in Trash.
    private static var need: Double? { option("--need").flatMap(Double.init) }
    private static var inTrash: Double? { option("--trash").flatMap(Double.init) }
    static func option(_ name: String) -> String? {
        let arguments = CommandLine.arguments
        guard let index = arguments.firstIndex(of: name), index + 1 < arguments.count else { return nil }
        return arguments[index + 1]
    }
    @State private var ready = false
    @State private var showReview = false
    /// What the review showed when it opened, as the app passes it.
    @State private var reviewSnapshot: RoomCleanupReview.CacheSnapshot?

    init(directory: URL) throws {
        let scene = CommandLine.arguments.dropFirst().first ?? "overview"
        screen = Screen(rawValue: scene) ?? .overview
        #if !ROOM_APP_STORE
        let sample = screen == .apps && !Self.empty ? Self.sampleUnusedApps() : []
        let hold = screen == .apps && Self.scanning
        RoomUnusedAppsModel.debugInjected = RoomUnusedAppsModel(find: {
            if hold { try? await Task.sleep(for: .seconds(60)) }
            return sample
        }, reveal: { _ in })
        RoomUnusedAppsModel.debugShowsSheet = screen == .apps
        #endif
        let defaults = UserDefaults.standard
        defaults.set(false, forKey: RoomOverviewPreferences.roomsChapterKey)
        defaults.set(RoomOnboardingFlow.version, forKey: "RoomOnboardingVersion")
        defaults.set(Self.light ? "light" : "dark", forKey: "RoomAppearance")
        defaults.set("teal", forKey: "RoomAccent")
        if screen == .makeRoom {
            defaults.set(Self.gb(Self.shortPlan ? 20 : 28), forKey: RoomMakeRoomPlan.preferenceKey)
        }

        let sampleHome = directory.appendingPathComponent("Sample Home", isDirectory: true)
        #if ROOM_APP_STORE
        if screen == .sort { throw CocoaError(.featureUnsupported) }
        #else
        sortHome = sampleHome
        sortTrash = RoomFolderTrashModel(home: sampleHome, directory: directory.appendingPathComponent("Sort receipts"),
                                        trash: { _ in throw CocoaError(.fileWriteNoPermission) })
        sortModel = screen == .sort ? try Self.sampleSort(home: sampleHome, state: RoomStateStore(directory: directory)) : nil
        #endif
        workspace = sampleHome.appendingPathComponent("Studio Projects", isDirectory: true)
        try FileManager.default.createDirectory(at: workspace.appendingPathComponent("Mobile Studio", isDirectory: true),
            withIntermediateDirectories: true)
        // Named by a path, so the throwaway suite stays out of ~/Library/Preferences.
        let sampleDefaults = UserDefaults(suiteName: directory.appendingPathComponent("settings-\(UUID())").path)!
        sampleDefaults.set(RoomOnboardingFlow.version, forKey: "RoomOnboardingVersion")
        let access = RoomFileAccess(defaults: sampleDefaults)
        // `--no-folders`: a first run before any folder is approved.
        if !CommandLine.arguments.contains("--no-folders") { _ = try? access.remember(workspace) }
        approvalID = access.folders.first?.id
        if let approvalID,
           let role = try? JSONSerialization.data(withJSONObject: [["role": "project", "folderID": approvalID]]) {
            sampleDefaults.set(role, forKey: "RoomDeveloperFolderRoles")
        }

        let state = RoomStateStore(directory: directory)
        treeStore = RoomTreeStore(state: state)
        activity = RoomActivityCenter()
        let pressureStore = RoomPressureHistoryStore(directory: directory)
        pressureStore.save(Self.pressureHistory())
        #if ROOM_APP_STORE
        let smallCacheReview = screen == .cachesReview
        #else
        let smallCacheReview = screen == .cachesReview && !Self.rich
        #endif
        insights = RoomInsightsModel(access: access, treeStore: treeStore,
            capacityReader: {
                RoomVolumeCapacity(capacityBytes: Self.rich ? 494_000_000_000 : 500_000_000_000,
                    freeBytes: smallCacheReview ? 64_950_000_000 : Self.rich ? 64_000_000_000 : 120_000_000_000,
                    volumeID: "sample-volume", volumeName: "Macintosh HD", device: Self.sampleDevice)
            },
            pressureStore: pressureStore, activityCenter: activity, readMemory: { Self.memoryReport() },
            homeDirectory: sampleHome)
        rooms = RoomRoomsModel(store: RoomRoomsStore(directory: directory), access: access)

        navigation = RoomWindowNavigation(defaults: sampleDefaults)
        switch screen {
        case .overview, .monitor, .makeRoom: navigation.select(.overview)
        case .diskMap: navigation.select(.disk)
        case .cachesReview: navigation.select(.clean)
        case .developer, .aiTools: navigation.select(.developer)
        case .memory: navigation.select(.memory)
        case .caches, .sort: navigation.select(.clean)
        #if !ROOM_APP_STORE
        case .apps: navigation.select(.clean)
        #endif
        case .history: navigation.select(.history)
        case .onboarding, .space, .share, .tools, .part: navigation.select(.overview)
        }
        let approvedCaches: [URL]
        if screen == .cachesReview || screen == .caches {
            let npm = try Self.sampleNPM(in: sampleHome)
            approvedCaches = [npm]
        } else {
            approvedCaches = []
        }
        let engine = CacheEngine(
            configuration: .store(approvedFolders: approvedCaches, userHome: sampleHome),
            activityDirectory: directory.appendingPathComponent("Activity"),
            processProvider: { [] }, fixtureTrashDirectory: sampleHome.appendingPathComponent(".Trash"),
            trashProvider: { _ in throw CocoaError(.fileWriteNoPermission) })
        let sampleInstallers: [OldInstaller]
        if screen == .makeRoom && !Self.shortPlan && RoomFolderTrashModel.isAvailable {
            let url = workspace.appendingPathComponent("Downloads/Studio Tools.dmg", isDirectory: false)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data([0]).write(to: url)
            let source = try PropertyListSerialization.data(fromPropertyList: ["https://example.com/studio-tools.dmg"],
                                                            format: .binary, options: 0)
            let written = source.withUnsafeBytes {
                setxattr(url.path, "com.apple.metadata:kMDItemWhereFroms", $0.baseAddress, $0.count, 0, 0)
            }
            guard written == 0 else { throw CocoaError(.fileWriteUnknown) }
            var installer = OldInstaller(url: url, bytes: Self.gb(3), changedAt: Date().addingTimeInterval(-60 * 86_400))
            installer.scannedDevice = Self.sampleDevice
            sampleInstallers = [installer]
        } else {
            sampleInstallers = []
        }
        // Never the receipts of whoever takes the pictures.
        folderTrash = RoomFolderTrashModel(home: workspace, directory: directory.appendingPathComponent("Folder receipts"),
                                           trash: { _ in throw CocoaError(.fileWriteNoPermission) })
        caches = RoomViewModel(engine: engine, cachesCheckStore: RoomCachesCheckStore(defaults: sampleDefaults), activityCenter: activity,
                               ignoreStore: RoomIgnoreStore(state: state), findInstallers: { sampleInstallers }, folderTrash: folderTrash)
        if Self.scanning, screen == .overview { RoomScanEverything.debugInjected = Self.heldBoard() }
        let developerEngine = DeveloperResourcesEngine()
        developer = RoomDeveloperModel(access: access, defaults: sampleDefaults,
            unreferencedStore: .init(directory: directory), home: sampleHome,
            // Copies that can share space are offered only where Room may look for projects.
            discovery: screen == .caches && Self.shortPlan ? .init(projects: { _, _ in .init(projects: [], partial: false) }) : nil,
            scanner: { request, progress in
                if request.scope == .aiTools { return await developerEngine.scan(request: request, progress: progress) }
                return Self.developerReport(workspace: sampleHome.appendingPathComponent("Studio Projects"))
            })
        if Self.scanning || screen == .makeRoom { RoomDeveloperModel.debugInjected = developer }
        if Self.rich, !Self.empty {
            // A scan stopped early has only read the devices.
            let stopped = Self.stopped && screen == .developer
            developer.debugInstall(review: stopped ? nil : Self.richReview(workspace: workspace), devices: Self.richDevices(home: sampleHome),
                                   storage: stopped ? nil : Self.richStorage(home: sampleHome), aiTools: stopped ? nil : Self.richAI(home: sampleHome))
            if !Self.moved, !stopped, screen != .cachesReview {
                developer.debugInstall(projects: Self.richBuildFolders(workspace: workspace))
            }
            developer.debugRemember(workspace, role: .project)
            RoomDeveloperModel.debugInjected = developer
            let cleanUp = RoomCleanUpModel()
            if !Self.cleared { cleanUp.debugInstall(Self.richUntouched(home: workspace)) }
            RoomCleanUpModel.debugInjected = cleanUp
            let receipts = Self.richReceipts()
            caches.debugActivity = Self.need == nil && Self.inTrash == nil ? receipts
                : (Self.inTrash.map { [Self.receipt(0.1, "Xcode, Gradle and 3 more", $0, "caches")] } ?? []) + receipts.filter { $0.waitingBytes == 0 }
            insights.debugSeedMemory(Self.memoryCurve())
            #if !ROOM_APP_STORE
            // `--unchecked` adds worktrees only the older sheet knows, and long names.
            let unchecked = CommandLine.arguments.contains("--unchecked")
            agentWork.debugInstall(Self.richWorktrees(home: sampleHome, unchecked: unchecked))
            developer.debugInstall(worktreeScan: Self.richWorktreeBuilds(home: sampleHome))
            // `--worktrees` opens that list as Clean Up's link does; `--ticked` ticks a whole row and a partly held one.
            if CommandLine.arguments.contains("--worktrees") { developer.requestedKind = .worktrees }
            if CommandLine.arguments.contains("--ticked") {
                for row in developer.worktreeRows.ready.prefix(2) { developer.toggleWorktree(row.id) }
            }
            #endif
        }
        if screen == .aiTools {
            for (role, path, samples): (RoomDeveloperFolderRole, String, [(String, Int)]) in [
                (.codex, ".codex", [("cache/download.bin", 18), ("sessions/sample.jsonl", 12), ("worktrees/Example/.build/output.bin", 48)]),
                (.claudeCode, ".claude", [("cache/model-catalog/sample.bin", 3), ("projects/Example/history.jsonl", 20)]),
                (.ollama, ".ollama", [("models/blobs/sample.bin", 80)]),
            ] {
                let root = sampleHome.appendingPathComponent(path, isDirectory: true)
                for (name, megabytes) in samples {
                    let file = root.appendingPathComponent(name)
                    try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try Data(repeating: 0x45, count: megabytes * 1_048_576).write(to: file)
                }
                let approved = try access.remember(root)
                if let record = access.folders.first(where: { $0.url == approved }) {
                    developer.attach(role: role, to: record.id)
                }
            }
        }
    }

    var windowSize: CGSize {
        if let raw = Self.option("--size"), case let parts = raw.split(separator: "x").compactMap({ Double($0) }), parts.count == 2 {
            return CGSize(width: parts[0], height: parts[1])
        }
        if screen == .monitor { return CGSize(width: 340, height: 440) }
        if screen == .space { return CGSize(width: RoomTokens.SpaceSheet.width, height: 620) }
        if screen == .share { return CGSize(width: RoomTokens.SharePicture.sheetWidth, height: 620) }
        if screen == .tools { return CGSize(width: 560, height: 620) }
        if screen == .part { return CGSize(width: 760, height: 640) }
        if screen == .onboarding { return CGSize(width: RoomTokens.Onboarding.width, height: RoomTokens.Onboarding.height) }
        return CGSize(width: 1_180, height: 720)
    }

    var body: some View {
        fixtureContent
            .modifier(RoomMotionRoot())
            .modifier(RoomAccentRoot())
            .environment(\.roomActivityCenter, activity)
            // A view's own bitmap cannot composite translucent surfaces over the window.
            .environment(\.roomSolidBars, Self.option("--shot") != nil)
            .preferredColorScheme(Self.light ? .light : .dark)
            .task { await prepare() }
            .roomSheetOverlay(isPresented: showReview, animated: CommandLine.arguments.contains("--tour")) {
                RoomCleanupReviewSheet(model: caches, cacheSnapshot: reviewSnapshot, close: { showReview = false })
                    .background {
                        if Self.option("--shot") != nil {
                            RoundedRectangle(cornerRadius: RoomTokens.Screen2.sheetRadius, style: .continuous)
                                .fill(RoomTokens.Surface.canvas)
                        }
                    }
            }
            .environment(\.roomDisk, insights.volumeCapacity)
            .environment(\.roomReviewFixtureMeasurement, reviewMeasurement)
            .modifier(RoomHideRoot())
    }

    private var reviewMeasurement: RoomReviewReclaim? {
        if screen == .cachesReview {
            let bytes = caches.selectedBytes
            let estimate = ReclaimEstimate(allocated: bytes, comesBackNow: bytes / 3, complete: true)
            return .init([estimate], snapshots: nil, scannedBytes: bytes, onDisk: true)
        }
        guard screen == .part, Self.option("--part") == "review" else { return nil }
        let estimates = Self.reviewedFolders.enumerated().map { index, folder in
            let bytes = Self.gb(folder.size)
            return ReclaimEstimate(allocated: bytes, comesBackNow: index == 0 ? bytes / 3 : bytes, complete: true)
        } + Self.reviewedCaches.map { _, _, size in
            ReclaimEstimate(allocated: Self.gb(size), comesBackNow: Self.gb(size), complete: true)
        }
        let notes = RoomReclaimWords.note(estimates[0], snapshots: 0, hidden: false).map {
            [RoomReviewReclaim.RowID.folder(0): $0]
        } ?? [:]
        return .init(estimates, snapshots: 0, scannedBytes: estimates.reduce(0) { $0 + $1.allocated },
                     onDisk: true, rowNotes: notes)
    }

    @ViewBuilder private var fixtureContent: some View {
        #if !ROOM_APP_STORE
        if let sortModel, showSort {
            RoomShellView(navigation: navigation, insights: insights) {
                RoomScreenScaffold(title: "Sort through", subtitle: nil, scrolls: false, chip: AnyView(
                    Text("Sample files").font(RoomTokens.Typography.caption).foregroundStyle(RoomTokens.Ink.secondary)
                )) {
                    RoomSortView(model: sortModel, home: sortHome, folderTrash: sortTrash, close: { showSort = false })
                }
            }
        } else {
            otherContent
        }
        #else
        otherContent
        #endif
    }

    @ViewBuilder private var otherContent: some View {
        if screen == .onboarding {
            RoomOnboardingView(capacity: insights.volumeCapacity, isWorking: false, needsPicker: true,
                               onFinish: { _ in false }, debugStep: Self.option("--step").flatMap(Int.init)
                                .flatMap(RoomOnboardingStep.init(rawValue:)))
        } else if screen == .monitor {
            RoomMenuBarView(insights: insights, cacheModel: caches, rooms: rooms, openRoom: {}, showSettings: {})
        } else if (screen == .developer || screen == .aiTools) && !Self.rich {
            RoomShellView(navigation: navigation, insights: insights,
                          dockValues: .init(freeBytes: 120_000_000_000, mappedBytes: 7_000_000_000,
                                            developerBytes: developer.totalBytes)) {
                RoomScreenScaffold(title: "Developer", subtitle: nil, scrolls: false) {
                    #if ROOM_APP_STORE
                    RoomDeveloperView(model: developer)
                    #else
                    RoomDeveloperView(model: developer, agentWork: agentWork)
                    #endif
                }
            }
            .toolbar {
                ToolbarItem(placement: .principal) { RoomActivityPill() }.sharedBackgroundVisibility(.hidden)
            }
        } else if screen == .space {
            RoomSpaceSheet(insights: insights, space: Self.sampleSpace(), navigate: { _ in }, openTrash: {})
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(RoomTokens.Surface.canvas)
        } else if screen == .share {
            if let picture = Self.sampleSharePicture {
                RoomSharePictureSheet(picture: picture, date: Self.shareDate)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(RoomTokens.Surface.canvas)
            }
        } else if screen == .part {
            part.frame(maxWidth: .infinity, maxHeight: .infinity).background(RoomTokens.Surface.canvas)
        } else if screen == .tools {
            #if !ROOM_APP_STORE
            RoomToolHandoffSheet(model: Self.sampleTools())
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(RoomTokens.Surface.canvas)
            #endif
        } else {
            #if ROOM_APP_STORE
            RoomRootView(model: caches, insights: insights, memoryActions: memoryActions, rooms: rooms, navigation: navigation)
            #else
            RoomRootView(model: caches, insights: insights, memoryActions: memoryActions, rooms: rooms, navigation: navigation,
                         agentWork: agentWork)
            #endif
        }
    }

    /// `part --part <name>`: one sheet or overlay on its own.
    @ViewBuilder private var part: some View {
        switch Self.option("--part") {
        case "general": RoomSettingsView(model: caches, insights: insights, rooms: rooms, isWorking: { false })
        case "alerts": RoomAlertSettingsView().frame(width: RoomTokens.Settings.width)
        case "menubar": RoomMenuBarSettingsControls(insights: insights, rooms: rooms, enabled: .constant(true)).frame(width: RoomTokens.Settings.width)
        case "folders": RoomFolderAccessSettingsView(insights: insights, rooms: rooms, isWorking: { false }).frame(width: RoomTokens.Settings.width)
        case "about": RoomAboutSettingsView(model: caches, insights: insights).frame(width: RoomTokens.Settings.width)
        case "review":
            RoomFolderReviewSheet(review: .init(requests: Self.reviewedFolders.map { name, size, isDirectory in
                FolderTrashRequest(url: workspace.appendingPathComponent(name, isDirectory: isDirectory),
                                   bytes: Self.gb(size), device: 0, inode: 0)
            }, names: Self.reviewedFolders.map(\.name), origin: RoomFolderTrashModel.Review.cleanUp), model: folderTrash,
                                  caches: .init(rows: Self.reviewedCaches.map { id, name, size in
                .init(id: id, name: name, url: nil, bytes: Self.gb(size), candidates: [])
            }, move: { _ in nil })) { _, _ in }
        case "source":
            if let source = caches.sources.first { RoomSourceSheet(source: source, model: caches) }
        case "issues":
            RoomScanIssuesSheet(issues: ["Mail", "Messages"].map {
                .init(place: URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/" + $0),
                      reason: "This folder could not be read: Operation not permitted.")
            }, offersAccess: true)
        case "hidden":
            RoomWhatStaysSheet(model: caches).task {
                guard !CommandLine.arguments.contains("--empty") else { return }
                let home = URL(fileURLWithPath: NSHomeDirectory())
                _ = try? await caches.ignoreStore?.add([(home.appendingPathComponent("Library/Caches/Figma"), nil),
                                                        (home.appendingPathComponent("Developer/web-shop"), nil)])
            }
        case "find": RoomCommandBarView(items: RoomCommandBar.items(values: .init()), close: {}, run: { _, _ in },
                                        home: Self.homeMap().tree, root: workspace, bar: Self.asking("old"))
        case "goto": RoomCommandBarView(items: RoomCommandBar.items(values: .init(freeBytes: Self.gb(64), capacityBytes: Self.gb(494),
            mappedBytes: Self.gb(184), cachesChecked: true, cachesReclaimableBytes: Self.gb(22), developerBytes: Self.gb(250),
            memoryUsedBytes: 9_400_000_000, receipts: 6)), close: {}, run: { _, _ in })
        case "toast": RoomMadeToast(state: .init(receiptID: UUID(), bytes: Self.gb(33)), canRestore: true, restore: {})
        #if !ROOM_APP_STORE
        case "quit":
            MemoryQuitReviewSheet(review: .init(id: UUID(), applications: memoryActions.applications, scannedAt: .now),
                                  isApplying: false, cancel: {}, request: {})
                .onAppear { memoryActions.refresh(from: Self.memoryReport()) }
        case "worktrees": RoomAgentWorkView(model: agentWork, memoryReport: nil).padding(24)
        #endif
        default: EmptyView()
        }
    }

    private func presentReview() {
        reviewSnapshot = caches.cacheReviewSnapshot
        showReview = true
    }

    private func prepare() async {
        guard !ready else { return }
        ready = true
        if screen == .sort {
            if CommandLine.arguments.contains("--hide") != RoomHideControl.shared.state.isOn { RoomHideControl.shared.toggle() }
            return
        }
        insights.refreshDiskCapacity()
        if screen == .share {
            if CommandLine.arguments.contains("--hide") != RoomHideControl.shared.state.isOn { RoomHideControl.shared.toggle() }
            return
        }
        if screen == .makeRoom {
            await prepareSpacePlan()
            return
        }
        if Self.scanning || Self.stopped {
            await prepareScanning()
            return
        }
        if Self.empty {
            activity.setIdle(freeBytes: 120_000_000_000)
            return
        }
        if Self.rich {
            await prepareRich()
            return
        }
        activity.setIdle(freeBytes: Self.rich ? 64_000_000_000 : 120_000_000_000)
        let map = Self.storageMap()
        switch screen {
        case .overview:
            if let approvalID {
                await treeStore.setApprovals([approvalID: workspace])
                await treeStore.record(map, location: RoomTreeLocation(approvalID: approvalID, relativePath: ""), isHome: true)
                await insights.refreshHomeMap()
            }
            insights.diskMap.install(map, url: workspace)
        case .diskMap:
            if let approvalID {
                await treeStore.setApprovals([approvalID: workspace])
                await treeStore.record(map, location: RoomTreeLocation(approvalID: approvalID, relativePath: ""), isHome: false)
                await insights.restoreDiskMap()
            }
            if insights.diskMap.current == nil { insights.diskMap.install(map, url: workspace) }
            insights.diskMap.select("Mobile Studio")
        case .cachesReview:
            caches.scan()
            while caches.isScanning, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(30)) }
            caches.selectRecommended()
            if caches.canReviewCleanup {
                presentReview()
                #if ROOM_APP_STORE
                await caches.prepareStoreCleanupReview()
                #endif
            }
        case .developer, .aiTools:
            developer.scan()
        case .caches:
            caches.scan()
            while caches.isScanning, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(30)) }
            caches.selectRecommended()
        case .history, .onboarding, .space, .share, .tools, .part, .sort, .makeRoom:
            break
        #if !ROOM_APP_STORE
        case .apps:
            break
        #endif
        case .memory, .monitor:
            if screen == .monitor {
                caches.cachesCheckStore.save(.init(at: Date().addingTimeInterval(-2_400), bytes: 156_000_000, partial: false))
            }
            insights.scanMemory()
        }
    }

    private func prepareSpacePlan() async {
        if CommandLine.arguments.contains("--hide") != RoomHideControl.shared.state.isOn { RoomHideControl.shared.toggle() }
        if !Self.empty {
            let old = Date().addingTimeInterval(-60 * 86_400)
            #if ROOM_APP_STORE
            let places = [("store-npm-sha512-0a-1f", "npm downloads", 15)]
            #else
            let places = [("ccache", "Compiler cache", 10), ("npm", "npm downloads", Self.shortPlan ? 5 : 7)]
            #endif
            let groups = places.map { id, name, size in
                let root = workspace.appendingPathComponent(id)
                let entry = CacheEntry(id: UUID(), url: root.appendingPathComponent("Build archive"), name: name,
                                       byteCount: Self.gb(Double(size)), modifiedAt: old, eligibility: .eligible, fileCount: 120,
                                       scannedDevice: Self.sampleDevice)
                return CacheGroup(id: id, title: name, subtitle: "", symbol: "shippingbox", category: "developer",
                                  rootURL: root, consequence: "", entries: [entry], issues: [])
            }
            caches.debugInstall(Self.sampleReport(home: workspace, groups: groups))
            await caches.refreshInstallers()
            let project = workspace.appendingPathComponent("Sample Studio")
            var folder = DeveloperBuildFolder(url: project.appendingPathComponent("node_modules"), name: "node_modules",
                                              kind: .node, bytes: Self.gb(10), partial: false, sharesFiles: false)
            folder.scannedDevice = Self.sampleDevice
            let sample = DeveloperFoundProject(url: project, kinds: [.node], buildFolders: [folder], lastChanged: old)
            developer.debugInstall(projects: .init(projects: Self.shortPlan ? [] : [sample], partial: false))
            RoomDeveloperModel.debugInjected = developer
        }
        insights.requestedSpacePlan = .standard
    }

    private func prepareScanning() async {
        activity.setIdle(freeBytes: 64_000_000_000)
        switch screen {
        case .overview:
            RoomScanEverything.debugInjected?.start()
        case .caches:
            caches.debugInstall(Self.richCaches(home: workspace))
            caches.debugScanning(done: 7, total: 18)
        case .diskMap:
            let rooms = [("Library", 41_000_000_000, "apps"), ("Studio Projects", 22_000_000_000, "developer"),
                         ("Movies", 14_000_000_000, "media"), ("Documents", 9_000_000_000, "documents")]
                .map { DiskTopLevelRoom(name: $0.0, bytes: Int64($0.1), files: 4_000, kindBytes: [$0.2: Int64($0.1)], isPartial: false) }
            let update = DiskScanProgress(visitedFiles: 48_213, allocatedBytes: 86_000_000_000,
                currentName: "Downloads", topLevelTotal: 11, currentTopLevel: "Downloads", completedTopLevel: rooms)
            insights.debugMapping(url: workspace, update: update, stopped: Self.stopped)
            // Finished rooms are drawn in batches, a second apart.
            if !Self.stopped {
                try? await Task.sleep(for: .milliseconds(1_200))
                insights.diskMap.accept(.init(visitedFiles: 48_213, allocatedBytes: 86_000_000_000,
                    currentName: "Downloads", topLevelTotal: 11, currentTopLevel: "Downloads"))
            } else {
                insights.diskMap.install(Self.homeMap(), url: workspace)
            }
        case .developer:
            developer.debugScanning()
        default:
            break
        }
    }

    private static func heldBoard() -> RoomScanEverything {
        let board = RoomScanEverything()
        let readings: [RoomScanEverything.Part: RoomScanEverything.Reading] = [
            .caches: .init(finished: true, figure: "25 GB could go"),
            .disk: .init(running: true, fraction: 0.45, detail: "5 of 11 folders"),
            .developer: .init(running: true, fraction: 0.25, detail: "Scanning devices"),
            .memory: .init(finished: true, figure: "9 GB in use"),
        ]
        for (part, reading) in readings {
            board.sources[part] = .init(unavailable: { nil }, start: {}, stop: {}, read: { _ in reading })
        }
        return board
    }

    private func prepareRich() async {
        // Hide persists in the fixture's defaults: set it to exactly what this scene asks for.
        if CommandLine.arguments.contains("--hide") != RoomHideControl.shared.state.isOn { RoomHideControl.shared.toggle() }
        activity.setIdle(freeBytes: 64_000_000_000)
        let map = screen == .space ? Self.spaceHomeMap() : Self.homeMap()
        if let approvalID {
            await treeStore.setApprovals([approvalID: workspace])
            await treeStore.record(map, location: RoomTreeLocation(approvalID: approvalID, relativePath: ""), isHome: true)
            await insights.refreshHomeMap()
        }
        if screen == .diskMap { Self.standIns(for: map.tree, in: workspace) }
        insights.diskMap.install(map, url: workspace, isHome: true)
        caches.debugInstall(Self.moved ? Self.sampleReport(home: workspace, groups: []) : Self.richCaches(home: workspace))
        insights.scanMemory()
        await caches.refreshHistory()
        if screen == .monitor {
            caches.cachesCheckStore.save(.init(at: Date().addingTimeInterval(-2_400),
                bytes: Self.richCaches(home: workspace).groups.prefix(Self.checkedGroups).flatMap(\.entries).reduce(0) { $0 + $1.byteCount },
                partial: false))
        }
        if CommandLine.arguments.contains("--tour") { await tour() }
        switch screen {
        case .diskMap:
            if let inside = Self.option("--inside") { _ = insights.diskMap.go(to: inside) }
            if let picked = Self.option("--pick") { insights.diskMap.select(picked) }
        case .caches:
            await prepareAmount()
        case .cachesReview:
            #if ROOM_APP_STORE
            // The Store review asks for write access to folders the engine found itself, so check the sample npm cache.
            caches.scan()
            while caches.isScanning, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(30)) }
            caches.selectRecommended()
            #endif
            presentReview()
        default: break
        }
    }

    private func prepareAmount() async {
        guard let cleanUp = RoomCleanUpModel.debugInjected else { return }
        if CommandLine.arguments.contains("--unticked") {
            caches.untick(["npm", "gradle", "homebrew"])
            developer.untick(developer.buildSelection.filter { $0.hasSuffix("photo-lab") })
        }
        #if !ROOM_APP_STORE
        if Self.shortPlan {
            let share = Self.sampleShare(in: workspace)
            let sharing = RoomDeveloperSharing(folders: sortTrash) { _, _, _, _ in share }
            developer.attachSharing(sharing)
            sharing.reset(scheduled: true)
            await sharing.scan(projects: [], protecting: developer.sharingProtections) { _ in }
            var downloads = CloudDownloadFinder.Result()
            downloads.files = [.init(url: workspace.appendingPathComponent("Course videos.zip"), bytes: Self.gb(3.1))]
            downloads.bytes = Self.gb(3.1)
            RoomCloudSearch.debugFound = downloads
        }
        #endif
        guard let need = Self.need else { return }
        let disk = insights.volumeCapacity
        cleanUp.setAmount(Self.gb(need), disk: disk)
        if CommandLine.arguments.contains("--picked") {
            await cleanUp.pick(cache: caches, developer: developer, folderTrash: folderTrash, home: insights.suggestedHome,
                               disk: { disk }, keeps: { [] }, waiting: { Self.gb(Self.inTrash ?? 0) })
        }
    }

    #if !ROOM_APP_STORE
    /// Identical worktree files that could share 6 GB.
    private static func sampleShare(in home: URL) -> RoomDeveloperAssets {
        let tree = home.appendingPathComponent("atlas-worktrees", isDirectory: true)
        func file(_ name: String) -> ExactCopyFile { .init(tree.appendingPathComponent(name), stat()) }
        let plan = CopySharePlan(root: tree, pairs: [.init(source: file("one/model.bin"), file: file("two/model.bin"), bytes: gb(6))])
        return RoomDeveloperAssets(opportunities: [.init(location: .init(title: "Codex worktrees", url: tree),
                                                         review: .make(plan: plan, root: tree))])
    }
    #endif

    /// `--tour`: drives the window through the pointer motions on a fixed clock so a recording can be checked frame by
    /// frame (pill slide and arrival, Disk Map zoom in and out, the review card in and out).
    private func tour() async {
        let motion = RoomMotionPolicy(gentleMotion: true, reduceMotion: false)
        func wait(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds)) }
        func go(_ place: RoomDestination) {
            withAnimation(RoomDock.selectionAnimation(origin: .pointer, motion: motion)) {
                navigation.select(.screen(place), origin: .pointer)
            }
        }
        Task { @MainActor in
            await wait(2); go(.clean)
            await wait(2); go(.disk)
            await wait(2); withAnimation(RoomTokens.Motion.zoom) { _ = insights.diskMap.go(to: "Developer") }
            await wait(2); withAnimation(RoomTokens.Motion.zoom) { _ = insights.diskMap.go(to: "") }
            await wait(2); go(.clean)
            await wait(1.5); withAnimation(motion.animation(RoomTokens.Motion.glass, fallback: RoomTokens.Motion.fade)) { presentReview() }
            await wait(2); withAnimation(motion.animation(RoomTokens.Motion.glass, fallback: RoomTokens.Motion.fade)) { showReview = false }
        }
    }

    private static func gb(_ value: Double) -> Int64 { Int64((value * 1e9).rounded()) }

    private static let shareDate = Date(timeIntervalSince1970: 1_797_249_600)

    private static var sampleSharePicture: RoomSharePicture? {
        let capacity = RoomVolumeCapacity(capacityBytes: gb(494), freeBytes: gb(128))
        let kinds: [(String, Double)] = [("developer", 100), ("media", 72), ("documents", 58), ("apps", 46),
                                         ("archives", 22), ("system", 11), ("hidden", 8)]
        let home = RoomHomeKinds(kinds: kinds, mappedBytes: gb(317), notMappedBytes: gb(49), mappedAt: shareDate)
        return RoomSharePicture.overview(capacity: capacity, homeKinds: home)
    }

    func exportSharePicture(to url: URL) async throws {
        guard screen == .share, !CommandLine.arguments.contains("--hide"), let picture = Self.sampleSharePicture else {
            throw CocoaError(.featureUnsupported)
        }
        let artwork = RoomSharePictureArtwork(picture: picture, date: Self.shareDate, scheme: Self.light ? .light : .dark)
        guard let image = artwork.rasterize(),
              let png = await RoomSharePicturePNG.encode(image) else { throw CocoaError(.fileWriteUnknown) }
        try png.data.write(to: url, options: .atomic)
    }

    #if !ROOM_APP_STORE
    private static func sampleUnusedApps() -> [UnusedApp] {
        let examples: [(String, Double, Int?, Color, String)] = [
            ("Lark Studio", 5.8, 3, .blue, "waveform"),
            ("Terrain Atlas", 3.2, 1, .green, "mountain.2.fill"),
            ("Glasshouse", 1.9, nil, .purple, "camera.aperture"),
            ("Northstar Notes", 1.3, 2, .indigo, "sparkle"),
            ("Paper Mill", 0.64, nil, .orange, "book.closed.fill")
        ]
        return examples.enumerated().map { index, example in
            let (name, size, month, tint, symbol) = example
            let renderer = ImageRenderer(content:
                Image(systemName: symbol)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 30, height: 30)
                    .background(tint.gradient, in: RoundedRectangle(cornerRadius: 7))
                    .frame(width: 32, height: 32))
            renderer.scale = 2
            let icon = renderer.cgImage.flatMap {
                NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:])
            }
            let opened = month.flatMap {
                Calendar(identifier: .gregorian).date(from: DateComponents(year: 2026, month: $0, day: 15))
            }
            return UnusedApp(url: URL(fileURLWithPath: "/Sample/Applications/\(name).app"),
                             bundleIdentifier: "com.example.sample-\(index)", name: name,
                             allocatedBytes: gb(size), lastOpened: opened, dateAdded: .distantPast, iconData: icon)
        }
    }

    private static func sampleSort(home: URL, state: RoomStateStore) throws -> RoomSortModel {
        let pictures = home.appendingPathComponent("Pictures", isDirectory: true)
        let folderCard = CommandLine.arguments.contains("--folder")
        let current = pictures.appendingPathComponent(folderCard ? "Field studies" : "North coast panorama.png",
                                                     isDirectory: folderCard)
        try FileManager.default.createDirectory(at: folderCard ? current : pictures, withIntermediateDirectories: true)
        if folderCard {
            for index in 0..<6 {
                try sampleCoast(at: current.appendingPathComponent("Study \(index + 1).png"), phase: Double(index))
            }
        } else {
            try sampleCoast(at: current, phase: 0)
        }
        let changed = Date().addingTimeInterval(-420 * 86_400)
        let kinds: [StorageKind] = [.media, .archives, .documents]
        let items = (0..<48).map { index in
            let stamp = FolderTrashStamp(device: 1, inode: UInt64(index + 1), modifiedAt: .init(seconds: 1),
                                         changedAt: .init(seconds: 1), isDirectory: folderCard && index == 11)
            return RoomSortItem(url: index == 11 ? current : pictures.appendingPathComponent("Archive \(index + 1).zip"),
                                bytes: gb(3.5 - Double(index) * 0.065),
                                changedAt: changed, fileCount: stamp.isDirectory ? 214 : 1,
                                kind: kinds[index % kinds.count], installer: false, stamp: stamp)
        }
        var session = RoomSortSession(items)
        for _ in 0..<9 { session.choose(.trash) }
        session.choose(.keep)
        session.choose(.later)
        if CommandLine.arguments.contains("--done") {
            while session.current != nil { session.choose(.keep) }
        }
        let model = RoomSortModel(store: RoomSortStore(writer: RoomStateWriter(store: state)))
        model.debugInstall(session)
        return model
    }

    /// A made-up coastal survey image. Each study uses a different stretch of the same coast.
    private static func sampleCoast(at url: URL, phase: Double) throws {
        let width = 960, height = 640
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let image = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                              bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        let sea = [CGColor(red: 0.06, green: 0.24, blue: 0.30, alpha: 1),
                   CGColor(red: 0.22, green: 0.54, blue: 0.57, alpha: 1)]
        image.drawLinearGradient(CGGradient(colorsSpace: space, colors: sea as CFArray, locations: nil)!,
                                 start: .zero, end: CGPoint(x: width, y: height), options: [])
        func coast(_ x: Double) -> Double {
            225 + 0.18 * x + 60 * sin(x / 175 + phase) + 24 * sin(x / 51 + phase)
        }
        let land = CGMutablePath()
        land.move(to: CGPoint(x: 0, y: 0))
        for x in 0...width { land.addLine(to: CGPoint(x: Double(x), y: coast(Double(x)))) }
        land.addLine(to: CGPoint(x: width, y: 0))
        land.closeSubpath()
        image.saveGState()
        image.addPath(land)
        image.clip()
        let dunes = [CGColor(red: 0.22, green: 0.34, blue: 0.28, alpha: 1),
                     CGColor(red: 0.87, green: 0.73, blue: 0.50, alpha: 1)]
        image.drawLinearGradient(CGGradient(colorsSpace: space, colors: dunes as CFArray, locations: nil)!,
                                 start: .zero, end: CGPoint(x: width / 2, y: height / 2), options: [.drawsAfterEndLocation])
        image.restoreGState()
        for layer in 0..<16 {
            let offset = Double(layer) * 5
            let line = CGMutablePath()
            line.move(to: CGPoint(x: 0, y: coast(0) + offset))
            for x in stride(from: 2, through: width, by: 2) {
                let x = Double(x)
                let wave = sin(x / 95 + Double(layer) / 3) * offset / 5
                line.addLine(to: CGPoint(x: x, y: coast(x) + offset + wave))
            }
            image.addPath(line)
            image.setStrokeColor(CGColor(red: 0.83, green: 0.95, blue: 0.89, alpha: 0.66 / Double(layer + 1)))
            image.setLineWidth(layer == 0 ? 4 : 2)
            image.strokePath()
        }
        image.setBlendMode(.softLight)
        for index in 0..<11_000 {
            let x = (index * 2_591) % width
            let y = (index * 6_481 + index / width * 11) % height
            image.setFillColor(CGColor(gray: index % 2 == 0 ? 0 : 1, alpha: 0.2))
            image.fill(CGRect(x: x, y: y, width: 2, height: 2).intersection(bounds))
        }
        guard let rendered = image.makeImage(),
              let output = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
        else { throw CocoaError(.fileWriteUnknown) }
        CGImageDestinationAddImage(output, rendered, nil)
        guard CGImageDestinationFinalize(output) else { throw CocoaError(.fileWriteUnknown) }
    }
    #endif

    /// Made-up volume and folder sizes that fit the sample disk of 494 GB with 64 GB free.
    private static func sampleSpace() -> RoomSpaceModel {
        let reading = RoomSpaceReading(
            volumes: VolumeSpace(system: gb(14), preboot: gb(11), recovery: gb(2), vm: gb(3), data: gb(400)),
            places: [SpacePlace(id: "applications", title: "Applications", note: "Apps in the Applications folder.",
                                bytes: gb(38), isSystemData: false),
                     SpacePlace(id: "assets", title: "macOS downloads",
                                note: "Voices, dictionaries and language models macOS fetched.", bytes: gb(21), atLeast: true),
                     SpacePlace(id: "temporary", title: "Temporary files",
                                note: "macOS clears these itself, often after a restart.", bytes: gb(9), atLeast: true)],
            snapshots: 4, importantFree: gb(91))
        return RoomSpaceModel { publish in await publish(reading) }
    }

    #if ROOM_APP_STORE
    private static let checkedGroups = 3

    /// The Store edition moves verified npm downloads only, so its sample data holds nothing else that could go.
    private static func richCaches(home: URL) -> ScanReport {
        let old = Date().addingTimeInterval(-45 * 86_400)
        let groups = [("0a", "1f", 0.25), ("5c", "e2", 0.15), ("b7", "04", 0.103)].map { first, second, size in
            let root = home.appendingPathComponent(".npm/_cacache/content-v2/sha512/\(first)/\(second)", isDirectory: true)
            try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            return CacheGroup(id: "store-npm-sha512-\(first)-\(second)", title: "npm downloads · \(first)/\(second)",
                subtitle: root.path, symbol: "shippingbox", category: "developer", rootURL: root,
                consequence: NPMContentPolicy.consequence, entries: [
                    CacheEntry(id: UUID(), url: root.appendingPathComponent("a"), name: "npm download", byteCount: gb(size),
                               modifiedAt: old, eligibility: .eligible, fileCount: 800, scannedDevice: sampleDevice)], issues: [])
        }
        return sampleReport(home: home, groups: groups)
    }
    #else
    private static let checkedGroups = 6

    /// Mockup `CA`: six places that can go, 22 GB, and 8 GB kept safe in three places.
    private static func richCaches(home: URL) -> ScanReport {
        let places: [(String, String, String, Double, String)] = [
            ("xcode-derived", "Xcode DerivedData", "builds again on next run", 9, "Library/Developer/Xcode/DerivedData"),
            ("npm", "npm cache", "downloads again", 4, ".npm/_cacache"),
            ("gradle", "Gradle caches", "downloads again", 3, ".gradle/caches"),
            ("homebrew", "Homebrew downloads", "installers", 2, "Library/Caches/Homebrew"),
            ("chrome", "Browser caches", "4 browsers", 2, "Library/Caches/Browsers"),
            ("simulator-caches", "Simulator caches", "rebuilds", 2, "Library/Developer/CoreSimulator/Caches")]
        let old = Date().addingTimeInterval(-40 * 86_400)
        let groups = places.map { id, title, subtitle, size, path in
            let root = home.appendingPathComponent(path, isDirectory: true)
            try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            return CacheGroup(id: id, title: title, subtitle: subtitle, symbol: "shippingbox", category: "developer",
                rootURL: root, consequence: "Rebuilds on next use.", entries: [
                    CacheEntry(id: UUID(), url: root.appendingPathComponent("a"), name: title, byteCount: gb(size * 0.7),
                               modifiedAt: old, eligibility: .eligible, fileCount: 1200, scannedDevice: sampleDevice),
                    CacheEntry(id: UUID(), url: root.appendingPathComponent("b"), name: title, byteCount: gb(size * 0.3),
                               modifiedAt: old, eligibility: .eligible, fileCount: 300, scannedDevice: sampleDevice)], issues: [])
        }
        // One group used this week and one whose app is open, so all three sections show.
        let waiting: [(String, String, String, Double, String, Eligibility)] = [
            ("yarn", "Yarn cache", "downloads again", 3, "Library/Caches/Yarn", .recent("Used within the last 7 days.")),
            ("jetbrains-sample", "JetBrains caches", "rebuilds", 2, "Library/Caches/JetBrains", .inUse("Android Studio is running."))]
        let later = waiting.map { id, title, subtitle, size, path, eligibility in
            let root = home.appendingPathComponent(path, isDirectory: true)
            try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            return CacheGroup(id: id, title: title, subtitle: subtitle, symbol: "shippingbox", category: "developer",
                rootURL: root, consequence: "Rebuilds on next use.", entries: [
                    CacheEntry(id: UUID(), url: root.appendingPathComponent("a"), name: title, byteCount: gb(size),
                               modifiedAt: Date().addingTimeInterval(-2 * 86_400), eligibility: eligibility, fileCount: 400,
                               scannedDevice: sampleDevice)],
                issues: [])
        }
        return sampleReport(home: home, groups: groups + later)
    }
    #endif

    private static func sampleReport(home: URL, groups: [CacheGroup]) -> ScanReport {
        let kept: [(String, Double)] = [("Photos caches", 4), ("Mail downloads", 3), ("iCloud Drive cache", 1)]
        return ScanReport(id: UUID(), scannedAt: Date(), groups: groups,
            protectedData: kept.map { ProtectedData(id: $0.0, title: $0.0, url: home.appendingPathComponent($0.0),
                byteCount: gb($0.1), reason: "Room never moves this", isPartial: false) },
            issues: [], volume: VolumeInfo(totalBytes: 494_000_000_000, availableBytes: 64_000_000_000), cancelled: false)
    }

    /// Mockup home: seven rooms and their insides.
    /// A home folder that leaves room on the sample disk for macOS, apps and what Room can't explain.
    #if !ROOM_APP_STORE
    @MainActor private static func sampleTools() -> RoomHandoffModel {
        let model = RoomHandoffModel(home: URL(fileURLWithPath: "/nonexistent"))
        let sizes: [String: Int64] = ["simulators": 18_400_000_000, "homebrew": 6_100_000_000, "uv": 3_800_000_000,
                                      "huggingface": 12_700_000_000]
        model.show(sample: ToolHandoff.all.compactMap { tool in
            sizes[tool.id].map { RoomHandoffRow(tool: tool, bytes: $0) } ?? (tool.id == "docker" ? RoomHandoffRow(tool: tool) : nil)
        })
        return model
    }
    #endif

    private static func spaceHomeMap() -> RoomStoredTree {
        func folder(_ name: String, path: String, _ parts: [(String, Double)]) -> RoomTreeNode {
            directory(name, path: path, children: parts.map {
                leaf($0.0, path: path + "/" + $0.0, size: Int64($0.1), kind: .developer, directory: true)
            })
        }
        var map = homeMap()
        map.tree = directory("Home", path: "", children: [
            folder("Documents", path: "Documents", [("Work", 12), ("Scans", 6)]),
            folder("Downloads", path: "Downloads", [("Installers", 9), ("Archives", 5)]),
            folder("Movies", path: "Movies", [("Final Cut", 30)]),
            folder("Studio Projects", path: "Studio Projects", [("atlas", 38), ("sketchbook", 21)]),
            folder(".gradle", path: ".gradle", [("caches", 27)]),
            folder(".Trash", path: ".Trash", [("old", 4)]),
            folder("Library", path: "Library", [("Developer", 62), ("Application Support", 31), ("Caches", 18), ("Mail", 3)])])
        return map
    }

    private static func asking(_ text: String) -> RoomCommandBar {
        var bar = RoomCommandBar()
        bar.type(text)
        return bar
    }

    private static func homeMap() -> RoomStoredTree {
        func file(_ path: String, _ size: Int64, _ kind: StorageKind) -> RoomTreeNode {
            leaf((path as NSString).lastPathComponent, path: path, size: size, kind: kind)
        }
        // Big files a few folders down, so the list has something to find.
        let deep = [
            directory("Trips", path: "Movies/Trips", children: [
                directory("Iceland", path: "Movies/Trips/Iceland", children: [
                    file("Movies/Trips/Iceland/Drone master.mov", 16, .media), leaf("Clips", path: "Movies/Trips/Iceland/Clips", size: 4, kind: .media, directory: true)])]),
            file("Movies/Wedding export.mov", 12, .media), file("Downloads/Old laptop.dmg", 9, .archives),
        ]
        func room(_ name: String, _ kind: StorageKind, _ parts: [(String, Double)], extra: [String: Double] = [:]) -> RoomTreeNode {
            let kids = parts.map { leaf($0.0, path: name + "/" + $0.0, size: Int64($0.1), kind: kind, directory: true) }
            var node = directory(name, path: name, children: kids + deep.filter { $0.relativePath.hasPrefix(name + "/") })
            if !extra.isEmpty {
                node.kindBytes = extra.mapValues { gb($0) }
            }
            return node
        }
        let tree = directory("Home", path: "", children: [
            room("Developer", .developer, [("atlas", 38), ("sketchbook", 21), ("lantern", 17), ("studio-site", 16), ("chess-club", 14), ("recipes-app", 14)]),
            room("Library", .apps, [("Application Support", 41), ("Caches", 22), ("Containers", 19), ("Preferences", 14)]),
            room("Movies", .media, [("Screen recordings", 24), ("Old renders", 32)]),
            room("Documents", .documents, [("Work", 40), ("Scans", 20), ("Letters", 12), ("Thesis scans", 2)]),
            room("Pictures", .documents, [("Photos Library.photoslibrary", 24), ("Spring raw photos", 6)]),
            room("Downloads", .archives, [("Course videos", 4), ("Archives", 1)]),
            room("Desktop", .documents, [("Screenshots", 5)]),
            room("Music", .media, [("Logic", 3)])])
        return RoomStoredTree(rootID: "sample-home", displayPath: "~", scannedAt: Date().addingTimeInterval(-3 * 86_400),
            cancelled: false, volumeUUID: "sample-volume", issueCount: 0, tree: tree)
    }

    /// Empty files and folders where the sample map says they are, so each has its own icon and can be ticked.
    private static func standIns(for node: RoomTreeNode, in root: URL) {
        for child in node.children {
            let url = root.appendingPathComponent(child.relativePath)
            if child.isDirectory { try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
            else { FileManager.default.createFile(atPath: url.path, contents: nil) }
            standIns(for: child, in: root)
        }
    }

    /// Thirteen minutes of memory between 9 and 12 GB, so the curve has a shape.
    private static func memoryCurve() -> [Int64] {
        let shape: [Double] = [9, 9, 10, 10, 9, 9, 10, 11, 11, 10, 10, 9, 10, 10, 11, 12, 12, 11, 10, 10, 9, 9, 10, 10, 11,
                               10, 10, 9, 10, 9, 11, 10, 10, 12, 11, 10, 9, 10, 11, 10]
        return shape.map { gb($0 + 0.2) }
    }

    /// Mockup History: recent receipts, dated back from now so none is ever in the future.
    private static func richReceipts() -> [RoomActivity] {
        #if ROOM_APP_STORE
        let rows: [(Double, String, Double, String)] = [
            (0.1, "npm downloads", 0.5, "caches"), (6, "npm downloads", 0.38, "caches"),
            (19, "npm downloads", 0.24, "caches"), (34, "npm downloads", 0.46, "caches")]
        #else
        let rows: [(Double, String, Double, String)] = [
            (0.1, "Xcode, Gradle and 3 more", 14, "caches"), (3, "Old laptop.dmg", 8, "diskMap"), (12, "npm and Yarn", 6, "caches"),
            (27, "Wedding export.mov", 18, "diskMap"), (39, "Xcode", 11, "caches")]
        #endif
        return rows.map(receipt)
    }

    private static func receipt(_ daysAgo: Double, _ title: String, _ size: Double, _ source: String) -> RoomActivity {
        RoomActivity(id: UUID(), date: Date().addingTimeInterval(-daysAgo * 86_400), bytes: gb(size), itemCount: 4,
            restoredCount: 0, errorCount: 0, canRestore: true,
            seen: RoomTrashObservation(presentBytes: daysAgo > 20 ? 0 : gb(size), goneBytes: daysAgo > 20 ? gb(size) : 0,
                                       restoredBytes: 0, canObserve: true),
            title: title, namesFiles: source == "diskMap",
            details: [RoomActivityItem(name: title, path: "/", message: "", isRestored: false,
                canRestore: true, bytes: gb(size), source: source, device: Self.sampleDevice,
                restoreState: daysAgo > 20 ? .unavailable : .ready)])
    }

    private static func richReview(workspace: URL) -> DeveloperResourcesReport {
        let names: [(String, Double, Bool)] = [("atlas", 31, true), ("sketchbook", 16, false), ("lantern", 12, false),
                                                ("studio-site", 6, false), ("chess-club", 5, true)]
        let projects = names.map { name, _, android in
            DeveloperProject(root: workspace.appendingPathComponent(name).path, name: name,
                gradle: android ? ("8.10", "bin") : nil, agp: android ? "8.6.1" : nil, kotlin: android ? "2.0.21" : nil,
                multiplatform: android, appleNativeTargets: true, ndk: android ? "27.1.12297006" : nil, hasXcodeProject: true)
        }
        var toolchains = names.map { name, size, _ in
            DeveloperToolchainResource(path: workspace.appendingPathComponent(name).path + "/Builds", kind: .derivedData,
                version: name + "-Release", workspacePath: workspace.appendingPathComponent(name).path,
                workspacePresent: true, bytes: gb(size), partial: false)
        }
        toolchains += [
            .init(path: workspace.path + "/Tools/ndk/27", kind: .ndk, version: "27.1.12297006", bytes: gb(9.5), partial: false),
            .init(path: workspace.path + "/Tools/ndk/26", kind: .ndk, version: "26.3.11579264", bytes: gb(8.2), partial: false),
            .init(path: workspace.path + "/Tools/konan/2.0", kind: .kotlinNative, version: "2.0.21", bytes: gb(4.2), partial: false),
            .init(path: workspace.path + "/Tools/konan/1.9", kind: .kotlinNative, version: "1.9.24", bytes: gb(3.8), partial: false),
            .init(path: workspace.path + "/Tools/gradle/8.10", kind: .gradle, version: "8.10-bin", gradleType: "bin",
                  bytes: gb(1.9), partial: false),
            .init(path: workspace.path + "/Tools/gradle/8.7", kind: .gradle, version: "8.7-bin", gradleType: "bin",
                  bytes: gb(1.6), partial: false)]
        return DeveloperResourcesReport(id: UUID(), scannedAt: Date(), androidDevices: [], gradleResources: [],
            projectWrappers: [], projects: projects, toolchains: toolchains, issues: [], cancelled: false, isPartial: false)
    }

    /// Big things of the person's own that nothing has changed in for months.
    private static func richUntouched(home: URL) -> [UntouchedItem] {
        let samples: [(String, Double, Double, Bool, Int, String)] = [
            ("Movies/Wedding export.mov", 12.4, 14, false, 1, "media"),
            ("Downloads/Old laptop.dmg", 8.6, 24, false, 1, "archives"),
            ("Pictures/Spring raw photos", 6.1, 8, true, 212, "media"),
            ("Downloads/Course videos", 4.2, 11, true, 38, "media"),
            ("Documents/Thesis scans", 1.8, 19, true, 640, "documents")]
        return samples.map { path, size, months, directory, files, kind in
            var item = UntouchedItem(url: home.appendingPathComponent(path), bytes: gb(size),
                                     changedAt: Date().addingTimeInterval(-months * 30.4 * 86_400), isDirectory: directory,
                                     fileCount: files, kind: kind)
            item.scannedDevice = sampleDevice
            return item
        }
    }

    /// Sample projects of several kinds and their build folders; some untouched for months, some from this week.
    private static func richBuildFolders(workspace: URL) -> DeveloperProjectScan {
        let day: TimeInterval = 86_400
        let samples: [(String, [DeveloperProjectKind], [(String, Double)], Double)] = [
            ("web-shop", [.node], [("node_modules", 2.4), (".next", 0.9)], 120),
            ("photo-lab", [.rust], [("target", 6.1)], 75),
            ("notes-api", [.python], [(".venv", 1.2), (".mypy_cache", 0.2)], 40),
            ("recipes-app", [.flutter], [("build", 1.8), (".dart_tool", 0.4)], 3),
            ("sketchbook", [.swiftPackage, .xcode], [(".build", 3.2)], 0),
            ("dashboard", [.node], [("node_modules", 1.1), (".turbo", 0.3)], 9),
        ]
        let projects = samples.map { name, kinds, folders, age in
            let url = workspace.appendingPathComponent(name, isDirectory: true)
            return DeveloperFoundProject(url: url, kinds: kinds, buildFolders: folders.map { folder, size in
                var build = DeveloperBuildFolder(url: url.appendingPathComponent(folder, isDirectory: true), name: folder,
                                                 kind: kinds[0], bytes: gb(size), partial: false, sharesFiles: false)
                build.scannedDevice = sampleDevice
                return build
            }, lastChanged: Date(timeIntervalSinceNow: -age * day))
        }
        return DeveloperProjectScan(projects: projects, partial: false)
    }

    private static func richDevices(home: URL) -> DeveloperResourcesReport {
        let quiet = DeveloperResourceActivity(state: .notObserved, processIDs: [], indicators: [], sampledAt: Date())
        let android = [("Pixel 9", "36", 5.2), ("Pixel Tablet", "35", 3.9)].map { name, api, size in
            AndroidVirtualDeviceResource(url: home.appendingPathComponent(".android/avd/\(name).avd"), name: name,
                displayName: name, apiLevel: api, abi: "arm64-v8a", device: name, allocatedBytes: gb(size),
                logicalBytes: gb(size), isPartial: false, lastUsedAt: nil, lastUseNote: "", evidence: [], activity: quiet)
        }
        let simulators = [("iPhone 17 Pro", "iOS 26.1", 9.1), ("iPad Air", "iPadOS 26.1", 6.3), ("Apple Watch Ultra 3", "watchOS 26.1", 2.4)]
            .map { name, runtime, size in
                SimulatorDeviceResource(url: home.appendingPathComponent("Library/Developer/CoreSimulator/Devices/\(name)"),
                    displayName: name, runtimeIdentifier: runtime, deviceTypeIdentifier: name, allocatedBytes: gb(size), isPartial: false)
            }
        return DeveloperResourcesReport(id: UUID(), scannedAt: Date(), androidDevices: android, gradleResources: [],
            projectWrappers: [], simulatorDevices: simulators, issues: [], cancelled: false, isPartial: false)
    }

    private static func richStorage(home: URL) -> DeveloperResourcesReport {
        let base = home.appendingPathComponent("Library/Developer")
        let resources: [DeveloperStorageResource] = [
            .init(kind: .simulatorRuntimeImage, url: base.appendingPathComponent("Runtimes/iOS 26.1"), allocatedBytes: gb(31),
                  isPartial: false, runtime: .init(name: "iOS 26.1", build: "23B80")),
            .init(kind: .androidSystemImages, url: home.appendingPathComponent("Library/Android/sdk/system-images"),
                  allocatedBytes: gb(22), isPartial: false),
            .init(kind: .simulatorRuntimeImage, url: base.appendingPathComponent("Runtimes/iOS 18.6"), allocatedBytes: gb(14),
                  isPartial: false, runtime: .init(name: "iOS 18.6", build: "22G84")),
            .init(kind: .gradleJDKs, url: home.appendingPathComponent(".gradle/jdks"), allocatedBytes: gb(3.1), isPartial: false),
            .init(kind: .gradleDaemon, url: home.appendingPathComponent(".gradle/daemon"), allocatedBytes: gb(1.2), isPartial: false)]
        return DeveloperResourcesReport(id: UUID(), scannedAt: Date(), androidDevices: [], gradleResources: [],
            projectWrappers: [], storageResources: resources, issues: [], cancelled: false, isPartial: false)
    }

    private static func richAI(home: URL) -> DeveloperResourcesReport {
        let rows: [(DeveloperAITool, String, String, Double, DeveloperAIStorageCategory)] = [
            (.ollama, "Local models", ".ollama/models", 18, .runtime),
            (.claudeCode, "Sessions", ".claude/projects", 4.1, .history),
            (.claudeCode, "Caches", ".claude/cache", 1.9, .cache),
            (.codex, "Worktrees", ".codex/worktrees", 2.2, .worktrees),
            (.codex, "Sessions", ".codex/sessions", 0.9, .history),
            (.cursor, "Caches", "Library/Application Support/Cursor/Cache", 1.4, .cache)]
        let resources = rows.map { tool, title, path, size, category in
            DeveloperAIStorageResource(tool: tool, title: title, url: home.appendingPathComponent(path),
                                       allocatedBytes: gb(size), isPartial: false, category: category)
        }
        return DeveloperResourcesReport(id: UUID(), scannedAt: Date(), androidDevices: [], gradleResources: [],
            projectWrappers: [], aiStorageResources: resources, issues: [], cancelled: false, isPartial: false)
    }

    #if !ROOM_APP_STORE
    private static func richWorktrees(home: URL, unchecked: Bool) -> AgentWorkReport {
        let rows: [(String, String, AgentWorkOwner, Double, Int)] = [
            ("atlas-offline", "release/2.0.0", .claude, 4.2, 3), ("sketchbook-sync", "release/redesign", .codex, 1.3, 0),
            ("lantern-ui", "merged", .codex, 0.8, 0)]
            + (unchecked ? [("release-notes-review", "docs/notes", .codex, 1.9, 0),
                            ("spike-renderer", "spike", .codex, 0.6, 0)] : [])
        let items = rows.map { name, branch, owner, size, changed in
            AgentWorkItem(id: name, url: home.appendingPathComponent(".codex/worktrees/" + name), title: name, owner: owner,
                repositoryURL: unchecked ? home.appendingPathComponent("Studio Projects/atlas") : nil,
                gitAdminURL: nil, gitCommonURL: nil, branch: branch, head: nil,
                lastActivityAt: Date().addingTimeInterval(-86_400 * 3), allocatedBytes: gb(size), isPartial: false,
                changedCount: changed, untrackedCount: 0, ignoredCount: 0, processIDs: [], isLinkedWorktree: true,
                isLocked: false, isPrunable: false, heldReasons: [], pushVerification: .notChecked)
        }
        return AgentWorkReport(id: UUID(), scannedAt: Date(), items: items, processAssociations: [], issues: [],
                               cancelled: false, isPartial: false)
    }

    /// The same three worktrees as `richWorktrees`, two more with builds and one without. `--no-builds` leaves every
    /// one of them without, and `--unchecked` adds one with a long name and one with a long project.
    private static func richWorktreeBuilds(home: URL) -> WorktreeBuildScan {
        typealias Folder = (name: String, size: Double, kind: DeveloperProjectKind, hold: WorktreeBuildHold?)
        let now = Date()
        func tree(_ name: String, _ project: String, hoursAgo: Double, other: Double,
                  _ folders: [Folder]) -> WorktreeBuilds {
            let tree = home.appendingPathComponent(".codex/worktrees/" + name, isDirectory: true)
            let kept = CommandLine.arguments.contains("--no-builds") ? [] : folders
            return WorktreeBuilds(tree: tree, repository: home.appendingPathComponent("Studio Projects/" + project),
                branch: "work/" + name, tool: "Codex",
                builds: kept.map {
                    WorktreeBuild(url: tree.appendingPathComponent($0.name, isDirectory: true), name: $0.name,
                                  proof: .rule($0.kind), bytes: gb($0.size), device: 1, inode: 1, hold: $0.hold)
                },
                otherBytes: gb(other), partial: false, lastChanged: now.addingTimeInterval(-hoursAgo * 3_600), inUse: false)
        }
        let long = CommandLine.arguments.contains("--unchecked")
            ? [tree("rebuild-the-onboarding-flow-with-offline-sync-and-retries", "atlas",
                    hoursAgo: 14, other: 0.9, [("node_modules", 4.6, .node, nil)]),
               tree("ios-fix", "customer-workspace-mobile-and-web-monorepo",
                    hoursAgo: 14, other: 0.5, [("node_modules", 4.1, .node, nil)])] : []
        return WorktreeBuildScan(worktrees: long + [
            tree("atlas-offline", "atlas", hoursAgo: 14, other: 1.4,
                 [("node_modules", 2.9, .node, nil), (".next", 0.8, .node, nil)]),
            tree("sketchbook-sync", "sketchbook", hoursAgo: 26, other: 0.7,
                 [("node_modules", 2.2, .node, nil), ("target", 1.1, .rust, .written(now.addingTimeInterval(-25 * 60)))]),
            tree("lantern-ui", "lantern", hoursAgo: 0, other: 0.6, [("node_modules", 3.4, .node, .inUse)]),
            tree("new-icons", "notes", hoursAgo: 0.2, other: 0.2,
                 [(".next", 0.9, .node, .written(now.addingTimeInterval(-12 * 60)))]),
            tree("docs-pass", "notes", hoursAgo: 90, other: 0.1, []),
        ], unchecked: 0, scannedAt: now)
    }
    #endif

    private static func sampleNPM(in home: URL) throws -> URL {
        let npm = home.appendingPathComponent(".npm", isDirectory: true)
        let objectDirectory = npm.appendingPathComponent("_cacache/content-v2/sha512", isDirectory: true)
        // Near the Store edition's read limits (64 MB a file, 512 MB a check): 503 MB in all, as the other screens say.
        #if ROOM_APP_STORE
        let sizes = Array(repeating: 60, count: 8)
        #else
        let sizes = (1...4).map { 29 + 4 * $0 }
        #endif
        for (index, megabytes) in zip(1..., sizes) {
            let data = Data(repeating: UInt8(40 + index), count: megabytes * 1_048_576)
            let digest = SHA512.hash(data: data).map { String(format: "%02x", $0) }.joined()
            let parent = objectDirectory.appendingPathComponent(String(digest.prefix(2)), isDirectory: true)
                .appendingPathComponent(String(digest.dropFirst(2).prefix(2)), isDirectory: true)
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
            let object = parent.appendingPathComponent(String(digest.dropFirst(4)))
            try data.write(to: object)
            try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-45 * 86_400)], ofItemAtPath: object.path)
        }
        return npm
    }

    private static func pressureHistory() -> RoomPressureHistory {
        var history = RoomPressureHistory()
        let now = Date()
        for index in 0..<96 where !(22...28).contains(index) {
            let elevated = (53...57).contains(index) || (73...79).contains(index)
            let baseline = Int64((8.5 + 1.3 * sin(Double(index) / 7.0)) * 1e9)
            history.record(pressureRaw: elevated ? "elevated" : "normal",
                usedBytes: baseline + (elevated ? 2_100_000_000 : 0),
                swapBytes: elevated ? 384_000_000 : 0, at: now.addingTimeInterval(Double(index - 95) * 900))
        }
        return history
    }

    #if !ROOM_APP_STORE
    /// Sample apps, so a render never lists what is really running on this Mac.
    private static func sampleApps() -> MemoryActionsModel {
        let apps = [(101, "Xcode"), (102, "Safari"), (103, "Simulator")].map { pid, name in
            MemoryRunningApplication(pid: Int32(pid), name: name, bundleIdentifier: "sample.\(name)",
                bundleURL: URL(fileURLWithPath: "/Applications/\(name).app"), launchDate: .distantPast,
                bundleIdentity: MemoryBundleIdentity(device: 1, inode: UInt64(pid), modifiedSeconds: 0,
                    modifiedNanoseconds: 0, changedSeconds: 0, changedNanoseconds: 0),
                isRegular: true, isTerminated: false, icon: nil)
        }
        return MemoryActionsModel(applicationProvider: { apps }, quitRequester: { _ in .refused })
    }
    #endif

    private static func memoryReport() -> MemoryReport {
        MemoryReport(id: UUID(), scannedAt: .now, totalBytes: 17_179_869_184, usedBytes: 9_400_000_000,
            availableBytes: 5_200_000_000, compressedBytes: 1_220_000_000, swapUsedBytes: 391_000_000,
            pressure: .normal, processes: [
                .init(id: 101, name: "Xcode", residentBytes: 3_100_000_000),
                .init(id: 102, name: "Safari", residentBytes: 2_200_000_000),
                .init(id: 103, name: "Simulator", residentBytes: 1_300_000_000),
                .init(id: 201, name: "java", residentBytes: 1_100_000_000),
                .init(id: 202, name: "WindowServer", residentBytes: 600_000_000),
                .init(id: 104, name: "Finder", residentBytes: 350_000_000),
                .init(id: 203, name: "node", residentBytes: 300_000_000)
            ], recommendations: [], issues: [], wiredBytes: 2_570_000_000)
    }

    private nonisolated static func developerReport(workspace: URL) -> DeveloperResourcesReport {
        let atlas = workspace.appendingPathComponent("Atlas").path
        let sketchbook = workspace.appendingPathComponent("Sketchbook").path
        let fieldNotes = workspace.appendingPathComponent("Field Notes").path
        let projects = [
            DeveloperProject(root: atlas, name: "Atlas",
                gradle: ("8.10", "bin"), agp: "8.6.1", kotlin: "2.0.21",
                multiplatform: true, appleNativeTargets: true, ndk: "27.1.12297006", hasXcodeProject: true),
            DeveloperProject(root: sketchbook, name: "Sketchbook", hasXcodeProject: true),
            DeveloperProject(root: fieldNotes, name: "Field Notes",
                gradle: ("8.10", "bin"), agp: "8.6.1", kotlin: "2.0.21")
        ]
        return DeveloperResourcesReport(id: UUID(), scannedAt: .now, androidDevices: [], gradleResources: [],
            projectWrappers: [], projects: projects, toolchains: [
                .init(path: atlas + "/Builds", kind: .derivedData, version: "Atlas-Release",
                    workspacePath: atlas, workspacePresent: true, bytes: 13_900_000_000, partial: false),
                .init(path: sketchbook + "/Builds", kind: .derivedData, version: "Sketchbook-Release",
                    workspacePath: sketchbook, workspacePresent: true, bytes: 8_300_000_000, partial: false),
                .init(path: workspace.path + "/Tools/27", kind: .ndk, version: "27.1.12297006",
                    bytes: 9_500_000_000, partial: false),
                .init(path: workspace.path + "/Tools/konan", kind: .kotlinNative, version: "2.0.21",
                    bytes: 4_200_000_000, partial: false),
                .init(path: workspace.path + "/Tools/8.10", kind: .gradle, version: "8.10-bin", gradleType: "bin",
                    bytes: 1_900_000_000, partial: false)
            ], issues: [], cancelled: false, isPartial: false)
    }

    private static func storageMap() -> RoomStoredTree {
        let tree = directory("Studio Projects", path: "", children: [
            directory("Mobile Studio", path: "Mobile Studio", children: [
                leaf("Atlas", path: "Mobile Studio/Atlas", size: 48, kind: .developer, directory: true),
                leaf("Sketchbook", path: "Mobile Studio/Sketchbook", size: 31, kind: .developer, directory: true),
                leaf("Field Notes", path: "Mobile Studio/Field Notes", size: 21, kind: .developer, directory: true),
                leaf("Resources", path: "Mobile Studio/Resources", size: 13, kind: .documents, directory: true)
            ]),
            directory("Image Library", path: "Image Library", children: [
                leaf("Raw photos", path: "Image Library/Raw photos", size: 49, kind: .media, directory: true),
                leaf("Film scans", path: "Image Library/Film scans", size: 26, kind: .media, directory: true),
                leaf("Exports", path: "Image Library/Exports", size: 12, kind: .media, directory: true)
            ]),
            directory("Archive", path: "Archive", children: [
                leaf("Project backups", path: "Archive/Project backups", size: 37, kind: .archives, directory: true),
                leaf("Assets.zip", path: "Archive/Assets.zip", size: 13, kind: .archives),
                leaf("References", path: "Archive/References", size: 6, kind: .documents, directory: true)
            ]),
            leaf("Films", path: "Films", size: 49, kind: .media, directory: true),
            leaf("Reference", path: "Reference", size: 40, kind: .documents, directory: true),
            leaf("Build caches", path: "Build caches", size: 24, kind: .developer, directory: true),
            leaf(".local", path: ".local", size: 11, kind: .hidden, directory: true)
        ])
        return RoomStoredTree(rootID: "sample-studio", displayPath: "~/Studio Projects", scannedAt: .now,
            cancelled: false, volumeUUID: "sample-volume", issueCount: 0, tree: tree)
    }

    private static func leaf(_ name: String, path: String, size: Int64, kind: StorageKind,
                             directory: Bool = false) -> RoomTreeNode {
        let bytes = size * 1_000_000_000
        return RoomTreeNode(name: name, relativePath: path, allocatedBytes: bytes, fileCount: directory ? 43 : 1,
            kindBytes: [kind.rawValue: bytes], isPartial: false, isDirectory: directory, children: [], other: nil)
    }

    private static func directory(_ name: String, path: String, children: [RoomTreeNode]) -> RoomTreeNode {
        let sorted = children.sorted { $0.allocatedBytes > $1.allocatedBytes }
        let kinds = sorted.reduce(into: [String: Int64]()) { total, item in
            total.merge(item.kindBytes, uniquingKeysWith: +)
        }
        return RoomTreeNode(name: name, relativePath: path, allocatedBytes: sorted.reduce(0) { $0 + $1.allocatedBytes },
            fileCount: sorted.reduce(0) { $0 + $1.fileCount }, kindBytes: kinds,
            isPartial: false, isDirectory: true, children: sorted, other: nil)
    }
}
