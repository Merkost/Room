#if DEBUG
import AppKit
import Testing
@testable import RoomApp

@Suite("Native Room menu") @MainActor
struct RoomMainMenuTests {
    /// The test launches the app and needs it frontmost, which a locked screen never allows.
    nonisolated private static var screenIsUsable: Bool {
        let session = CGSessionCopyCurrentDictionary() as? [String: Any]
        return session != nil && session?["CGSSessionScreenIsLocked"] as? Bool != true
    }

    @Test(.enabled(if: RoomMainMenuTests.screenIsUsable, "The screen is locked, so the app can't become active."))
    func realMenuContainsBuiltCommands() async throws {
        let files = FileManager.default
        let fixture = files.temporaryDirectory.appendingPathComponent("RoomMainMenuTests-\(UUID())")
        defer { try? files.removeItem(at: fixture) }
        Self.removeEarlierSettings()
        let bundle = try await Self.prepareApp(at: fixture)

        let output = fixture.appendingPathComponent("menu.json")
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        configuration.activates = true
        configuration.arguments = ["-RoomOnboardingVersion", String(RoomOnboardingFlow.version),
                                   "-RoomOpenOn", "overview", "-RoomMenuBarEnabled", "NO",
                                   "-RoomWeeklyCheckEnabled", "NO", "-AppleLanguages", "(en-US)"]
        let activationTimeout = ProcessInfo.processInfo.environment["ROOM_MAIN_MENU_ACTIVATION_TIMEOUT"]
            .flatMap(Int.init) ?? 60
        configuration.environment = ["ROOM_MAIN_MENU_TEST_OUTPUT": output.path,
                                     "ROOM_MAIN_MENU_ACTIVATION_TIMEOUT": String(activationTimeout)]
        let application = try await NSWorkspace.shared.openApplication(at: bundle, configuration: configuration)
        // A polite terminate() can be ignored (a stuck launch, an open sheet), which leaked one running Room per failed
        // run. Ask once, then force-quit, and block until the process is really gone before the temp copy is deleted.
        defer {
            if !application.isTerminated {
                application.terminate()
                let grace = ContinuousClock.now + .seconds(3)
                while !application.isTerminated, ContinuousClock.now < grace { usleep(50_000) }
                if !application.isTerminated {
                    application.forceTerminate()
                    let hard = ContinuousClock.now + .seconds(3)
                    while !application.isTerminated, ContinuousClock.now < hard { usleep(50_000) }
                }
            }
        }

        application.activate(options: [.activateAllWindows, .activateIgnoringOtherApps])
        let deadline = ContinuousClock.now + .seconds(activationTimeout + 15)
        while !files.fileExists(atPath: output.path), !application.isTerminated, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        let menus = try JSONDecoder().decode([RoomDebugMainMenuProbe.Menu].self, from: Data(contentsOf: output))
        let allRows = menus.flatMap(\.rows)
        func menu(_ title: String) throws -> [RoomDebugMainMenuProbe.Row] {
            try #require(menus.first { $0.title == title }?.rows)
        }

        let appMenu = try #require(menus.first { $0.rows.contains { $0.title == "Show Monitor" } }?.rows)
        #expect(appMenu.contains { $0.title == "About Room" })
        #if !ROOM_APP_STORE
        #expect(appMenu.contains { $0.title == "Check for Updates…" })
        #endif
        #expect(appMenu.contains { $0.title == "Settings…" && $0.key == "," })
        #expect(appMenu.contains { $0.title == "Show Monitor" && !$0.enabled })
        #expect(appMenu.contains { $0.title == "Quit Room" && $0.key == "q" && !$0.alternate })

        let file = try menu("File")
        #expect(file.filter { ["Pin a Folder…", "Open Trash", "Close"].contains($0.title) }.map(\.title)
            == ["Pin a Folder…", "Open Trash", "Close"])
        #expect(file.contains { $0.title == "Close" && $0.key == "w" && !$0.alternate })
        let edit = try menu("Edit")
        #expect(edit.contains { $0.title == "Copy" && $0.key == "c" })
        let view = try menu("View")
        let context = (try? String(contentsOf: output.appendingPathExtension("state"), encoding: .utf8)) ?? "No window context recorded"
        #expect(view.contains { $0.title == "Refresh Free Space" && $0.key == "r" && $0.enabled }, Comment(rawValue: context))
        #expect(view.contains { $0.title.contains("Full Screen") })
        #expect(view.contains { $0.title == "Customise Overview…" && $0.key == "c" && $0.enabled })

        let go = try menu("Go")
        #expect(go.map(\.title) == ["Back", "Forward", "Overview", "Disk Map", "Clean Up", "Developer", "Memory", "History", "Show History", "Go to…", "Enclosing Folder"])
        #expect(go.dropFirst(2).prefix(6).map(\.key) == ["1", "2", "3", "4", "5", "6"])
        #expect(go.contains { $0.title == "Show History" && $0.key == "y" && $0.enabled })
        #expect(go.first { $0.title == "Enclosing Folder" }?.enabled == false)
        #expect(go.first { $0.title == "Back" }?.key == "[")
        #expect(go.first { $0.title == "Forward" }?.key == "]")
        #expect(go.first { $0.title == "Forward" }?.enabled == false)
        #expect(!view.contains { $0.title.contains("Sidebar") })
        let window = try menu("Window")
        #expect(window.contains { $0.title == "Minimize" && $0.key == "m" })
        #expect(!window.contains { $0.title == "Close" && !$0.alternate })
        let help = try menu("Help")
        #expect(help.filter { ["Show Welcome", "Room Support", "Privacy"].contains($0.title) }.map(\.title)
            == ["Show Welcome", "Room Support", "Privacy"])
        let debug = try menu("Debug")
        #expect(debug.contains { $0.title == "Menu bar state" && !$0.enabled })
        #expect(debug.contains { $0.title == "Simulate Trash Emptied" && $0.enabled })
        #expect(debug.contains { $0.title == "Reset Simulated Trash" && $0.enabled })

        let command = NSEvent.ModifierFlags.command.rawValue
        let shiftCommand = NSEvent.ModifierFlags([.shift, .command]).rawValue
        #expect(allRows.filter { $0.key == "w" && $0.modifiers == command }.count == 1)
        #expect(allRows.filter { $0.key == "r" && $0.modifiers == command }.count == 1)
        #expect(!allRows.contains { $0.key.lowercased() == "r" && $0.modifiers == shiftCommand })
        let deferred = ["Scan Caches", "Stop Cache Scan", "Show Inspector",
                        "Toggle Sidebar"]
        #expect(allRows.allSatisfy { !deferred.contains($0.title) })
    }

    /// Each launch needs an identifier of its own, or it starts from the last one's state. macOS writes that copy's
    /// settings file back after it quits, so the next run removes it and no more than one is ever left.
    private static func removeEarlierSettings() {
        let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Preferences")
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        for name in names where name.hasPrefix("app.room.tests.menu.") && name.hasSuffix(".plist") {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
        }
    }

    @concurrent
    private static func prepareApp(at fixture: URL) async throws -> URL {
        let files = FileManager.default
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let executable = try #require(executableProduct(), "Room executable beside the SwiftPM test bundle")
        let bundle = fixture.appendingPathComponent("Room.app")
        let contents = bundle.appendingPathComponent("Contents")
        let binaries = contents.appendingPathComponent("MacOS")
        try files.createDirectory(at: binaries, withIntermediateDirectories: true)
        try files.copyItem(at: executable, to: binaries.appendingPathComponent("Room"))
        // The direct edition links Sparkle, which the build leaves beside the executable.
        let sparkle = executable.deletingLastPathComponent().appendingPathComponent("Sparkle.framework")
        if files.fileExists(atPath: sparkle.path) {
            try files.copyItem(at: sparkle, to: binaries.appendingPathComponent(sparkle.lastPathComponent))
        }
        let packagedResources = executable.deletingLastPathComponent().appendingPathComponent("Room_RoomApp.bundle")
        if files.fileExists(atPath: packagedResources.path) {
            let resources = contents.appendingPathComponent("Resources")
            try files.createDirectory(at: resources, withIntermediateDirectories: true)
            try files.copyItem(at: packagedResources, to: resources.appendingPathComponent(packagedResources.lastPathComponent))
        }
        let data = try Data(contentsOf: root.appendingPathComponent("Resources/Info.plist"))
        var info = try #require(try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        info["CFBundleIdentifier"] = "app.room.tests.menu.\(UUID().uuidString.lowercased())"
        let infoData = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        try infoData.write(to: contents.appendingPathComponent("Info.plist"))

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let signer = Process()
            signer.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
            signer.arguments = ["--force", "--sign", "-", bundle.path]
            signer.terminationHandler = { process in
                if process.terminationStatus == 0 {
                    continuation.resume()
                } else {
                    continuation.resume(throwing: CocoaError(.fileWriteNoPermission))
                }
            }
            do { try signer.run() } catch { continuation.resume(throwing: error) }
        }
        return bundle
    }

    nonisolated private static func executableProduct() -> URL? {
        var directory = Bundle(for: RoomMainMenuTestBundleMarker.self).bundleURL
        while directory.path != "/" {
            let product = directory.appendingPathComponent("Room")
            if FileManager.default.isExecutableFile(atPath: product.path),
               (try? product.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
                return product
            }
            directory.deleteLastPathComponent()
        }
        return nil
    }
}

private final class RoomMainMenuTestBundleMarker: NSObject {}
#endif
