import Foundation

/// What the free-space widget shows. Pure, so the widget and the tests agree.
/// Hide sizes reaches the widget through the App Group; when the widget can't tell, it shows nothing.
public enum Glance {
    /// The App Group the App Store edition shares with its widget. Team-prefixed, as macOS expects.
    public static let appGroup = "P47X2292CM.com.merkost.room"
    /// Mirrors Room's own Hide sizes switch.
    public static let hideKey = "RoomHideSizes"

    public enum Reading: Equatable, Sendable {
        /// Room has not told the widget about Hide sizes yet (it has not run since the update).
        case waiting
        case hidden
        case unreadable
        case measured(free: Int64, capacity: Int64)
    }

    /// `hidden` is nil when the shared setting can't be read or was never written.
    public static func reading(free: Int64?, capacity: Int64?, hidden: Bool?) -> Reading {
        guard let hidden else { return .waiting }
        if hidden { return .hidden }
        guard let free, let capacity, capacity > 0, free >= 0, free <= capacity else { return .unreadable }
        return .measured(free: free, capacity: capacity)
    }

    /// The share of the disk in use, 0...1. Only for a measured reading: a hidden one draws no bar.
    public static func usedFraction(_ reading: Reading) -> Double? {
        guard case .measured(let free, let capacity) = reading else { return nil }
        return Double(capacity - free) / Double(capacity)
    }

    /// Whole units, decimal like Finder: "64 GB", "480 MB", "1.2 TB".
    public static func size(_ bytes: Int64) -> String {
        let value = Double(max(0, bytes))
        if value >= 1e12 { return String(format: "%.1f TB", value / 1e12) }
        if value >= 1e9 { return "\(Int((value / 1e9).rounded())) GB" }
        if value >= 1e6 { return "\(Int((value / 1e6).rounded())) MB" }
        return "\(Int((value / 1e3).rounded())) KB"
    }

    /// The small line under the figure, or the whole message when there is no figure.
    public static func caption(_ reading: Reading) -> String {
        switch reading {
        case .waiting: "Open Room once to show free space."
        case .hidden: "Sizes are hidden in Room."
        case .unreadable: "Room can’t read free space right now."
        case .measured(_, let capacity): "free of \(size(capacity))"
        }
    }
}
