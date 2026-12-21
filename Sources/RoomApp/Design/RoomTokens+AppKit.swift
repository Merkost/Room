import AppKit
import SwiftUI

extension RoomTokens.Status {
    // Keep the NSColor-backed tokens dynamic when AppKit draws the status item.
    static let normalAppKit = NSColor(normal)
    static let elevatedAppKit = NSColor(elevated)
    static let criticalAppKit = NSColor(critical)
}

extension RoomTokens {
    /// The preview draws both appearances side by side, independent of the window.
    enum MenuBarPreview {
        static let lightSurface = NSColor(roomHex: 0xDCE3E7)
        static let darkSurface = NSColor(roomHex: 0x1E2224)
        static let lightInk = NSColor(roomHex: 0x222527)
        static let darkInk = NSColor(roomHex: 0xF3F5F6)
    }
}
