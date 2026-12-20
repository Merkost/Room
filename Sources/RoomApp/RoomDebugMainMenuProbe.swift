#if DEBUG
import AppKit

/// A child process runs the real SwiftUI app so the test sees AppKit's assembled menu.
@MainActor
enum RoomDebugMainMenuProbe {
    nonisolated struct Row: Codable, Sendable {
        let title: String
        let key: String
        let modifiers: UInt
        let enabled: Bool
        let alternate: Bool
    }

    nonisolated struct Menu: Codable, Sendable {
        let title: String
        let rows: [Row]

        var hasFullScreen: Bool { rows.contains { $0.title.contains("Full Screen") } }
    }

    static let quitMarker = RoomStateFile(name: "main-menu-quit.json", schema: 1, maxBytes: 1_024, survivesForget: false)

    static func start() {
        guard let path = ProcessInfo.processInfo.environment["ROOM_MAIN_MENU_TEST_OUTPUT"] else { return }
        Task { @MainActor in
            let activationTimeout = ProcessInfo.processInfo.environment["ROOM_MAIN_MENU_ACTIVATION_TIMEOUT"]
                .flatMap(Int.init) ?? 60
            let deadline = ContinuousClock.now + .seconds(activationTimeout)
            var menus: [Menu] = []
            var attempts = 0
            repeat {
                try? await Task.sleep(for: .milliseconds(50))
                if NSApp.keyWindow?.identifier != RoomApplicationDelegate.primaryWindowID,
                   let window = NSApp.windows.first(where: { $0.identifier == RoomApplicationDelegate.primaryWindowID }) {
                    NSRunningApplication.current.activate(options: [.activateAllWindows])
                    NSApp.activate()
                    bringForward(window)
                }
                menus = readMainMenu()
                // Give the key window a run-loop turn to install its native commands. SwiftUI may
                // replace the entire menu during launch, so retry against the current submenu.
                if attempts < 3, NSApp.isActive, NSApp.keyWindow?.isMainWindow == true,
                   RoomCommandWindowContext.current == .main,
                   let index = menus.firstIndex(where: { $0.title == "View" }), !menus[index].hasFullScreen,
                   menus[index].rows.contains(where: { $0.title == "Customise Overview…" && $0.enabled }) {
                    attempts += 1
                    try? await Task.sleep(for: .milliseconds(250 * attempts))
                    if NSApp.isActive, RoomCommandWindowContext.current == .main,
                       let menu = NSApp.mainMenu?.items.first(where: { $0.title == "View" })?.submenu {
                        menus[index] = openAndRead(menu, title: menus[index].title)
                    }
                }
            } while !menus.contains(where: { menu in
                guard menu.title == "View" else { return false }
                let titles = menu.rows.map(\.title)
                return titles.contains("Refresh Free Space") && titles.contains("Customise Overview…")
                    && menu.hasFullScreen
            })
                && ContinuousClock.now < deadline

            let state = NSApp.windows.map { window in
                [window.identifier?.rawValue ?? "unidentified", "key=\(window.isKeyWindow)",
                 "visible=\(window.isVisible)", "sheet=\(window.attachedSheet != nil)"].joined(separator: " ")
            }.joined(separator: "\n")
            let diagnostic = "active=\(NSApp.isActive) context=\(RoomCommandWindowContext.current) openings=\(attempts)\n" + state
            try? diagnostic.write(to: URL(fileURLWithPath: path).appendingPathExtension("state"), atomically: true, encoding: .utf8)
            if let data = try? JSONEncoder().encode(menus) {
                try? data.write(to: URL(fileURLWithPath: path), options: .atomic)
            }
            // Leave one pending write in the test directory to exercise Quit's flush.
            RoomStateWriter.shared.submit(true, to: quitMarker)
            RoomApplicationDelegate.requestQuit()
        }
    }

    /// On screen first: `makeMain()` raises for a window that is not visible yet. Raised inside the probe's task, that
    /// exception is swallowed and leaves Swift's executor tracking dangling, so a later main-actor check crashes.
    static func bringForward(_ window: NSWindow) {
        window.makeKeyAndOrderFront(nil)
        if window.canBecomeMain { window.makeMain() }
    }

    /// Take the snapshot while AppKit is tracking. A later SwiftUI update can drop the native rows.
    private static func openAndRead(_ menu: NSMenu, title: String) -> Menu {
        var captured: Menu?
        let stop: @MainActor @Sendable () -> Void = {
            captured = snapshot(menu, title: title)
            menu.cancelTrackingWithoutAnimation()
        }
        let cancel = Timer(timeInterval: 0.025, repeats: false) { _ in
            MainActor.assumeIsolated { stop() }
        }
        RunLoop.main.add(cancel, forMode: .eventTracking)
        defer { cancel.invalidate() }
        menu.popUp(positioning: nil, at: .zero, in: NSApp.keyWindow?.contentView)
        if let captured, captured.hasFullScreen { return captured }
        return snapshot(menu, title: title)
    }

    private static func snapshot(_ submenu: NSMenu, title: String) -> Menu {
        let rows = submenu.items.filter { !$0.isSeparatorItem && !$0.isHidden }.map {
            Row(title: $0.title, key: $0.keyEquivalent, modifiers: $0.keyEquivalentModifierMask.rawValue,
                enabled: $0.isEnabled, alternate: $0.isAlternate)
        }
        return Menu(title: title, rows: rows)
    }

    private static func readMainMenu() -> [Menu] {
        guard let mainMenu = NSApp.mainMenu else { return [] }
        mainMenu.update()
        return mainMenu.items.compactMap { item in
            guard let submenu = item.submenu, !item.isHidden else { return nil }
            // SwiftUI builds dynamic rows on demand. update() alone only validates existing items.
            submenu.delegate?.menuNeedsUpdate?(submenu)
            submenu.update()
            return snapshot(submenu, title: item.title.isEmpty ? submenu.title : item.title)
        }
    }
}
#endif
