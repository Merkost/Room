import AppKit
import SwiftUI
import Testing
@testable import RoomApp

/// A tick is a thin ring until it is on, so a click in its middle must still reach it.
@MainActor @Suite(.serialized) struct RoomTickHitTests {
    @Test(.enabled(if: RoomTickHitTests.screenIsUsable)) func clickingTheMiddleOfAnEmptyTickTicksIt() async throws {
        _ = NSApplication.shared
        var clicks = 0
        let side: CGFloat = 60
        let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: side, height: side), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: Button { clicks += 1 } label: { RoomTick(on: false) }
            .buttonStyle(.plain)
            .frame(width: side, height: side))
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(400))
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            window.sendEvent(try #require(NSEvent.mouseEvent(with: type, location: NSPoint(x: side / 2, y: side / 2),
                modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)))
            try await Task.sleep(for: .milliseconds(80))
        }
        try await Task.sleep(for: .milliseconds(300))
        #expect(clicks == 1)
    }

    /// A locked or windowless session delivers no clicks.
    nonisolated static var screenIsUsable: Bool {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        return session["CGSSessionScreenIsLocked"] as? Bool != true
    }
}
