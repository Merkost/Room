import SwiftUI

/// One button in the dock's action slot, as the open screen describes it.
struct RoomDockAction: Equatable {
    var title: String
    /// The amount this step is about ("33 GB"), set in the headline's type. Nil while Hide is on.
    var figure: String? = nil
    var symbol: String? = nil
    /// Filled when it is the screen's real next step, plain otherwise.
    var filled = true
    var enabled = true
    /// Nothing is ticked yet: an empty outline that says what to do, until there is something to press.
    var waiting = false
    /// Stops the running work; its ring fills with `progress`.
    var stops = false
    var hint: String? = nil
    var identifier: String
    /// Whatever the closure captured by value (ticked rooms, a batch). A new stamp replaces the old closure.
    var stamp = ""
    /// What a running scan has counted, for Stop. Nil, or a total of zero, where the engine counts nothing.
    var progress: RoomDockProgress? = nil
    var perform: () -> Void

    /// Opens the review of everything ticked. Overview and Clean Up show the same button.
    static func review(_ bytes: Int64, hidden: Bool, enabled: Bool, identifier: String,
                       perform: @escaping () -> Void) -> RoomDockAction {
        RoomDockAction(title: "Review", figure: hidden ? nil : RoomFormat.gb(bytes), enabled: enabled,
                       hint: "Nothing moves before you confirm.", identifier: identifier, perform: perform)
    }

    /// The last step to the space: Room never empties Trash itself.
    static func trash(_ perform: @escaping () -> Void) -> RoomDockAction {
        RoomDockAction(title: "Open Trash", symbol: "trash",
                       hint: "Empty Trash in Finder to get the space. Finder can also do it after 30 days: Finder > Settings > Advanced.",
                       identifier: "RoomOpenTrash", perform: perform)
    }

    var spoken: String { figure.map { "\(title) \($0)" } ?? title }

    /// A screen preference may still carry its earlier amount when Hide changes.
    func displayed(for hide: RoomHideState) -> Self {
        var current = self
        if hide.masksNow { current.figure = nil }
        return current
    }

    static func == (a: Self, b: Self) -> Bool {
        a.title == b.title && a.figure == b.figure && a.symbol == b.symbol && a.filled == b.filled
            && a.enabled == b.enabled && a.waiting == b.waiting && a.stops == b.stops
            && a.hint == b.hint && a.identifier == b.identifier && a.stamp == b.stamp && a.progress == b.progress
    }
}

/// Parts finished over parts asked. Only counted work is ever drawn as progress.
struct RoomDockProgress: Equatable, Sendable {
    let done: Int
    let total: Int
    var fraction: Double? { total > 0 ? Double(min(max(0, done), total)) / Double(total) : nil }
    var words: String? { total > 0 ? "\(min(max(0, done), total)) of \(total)" : nil }
}

/// The screen's one main button and, at most, one small icon button beside it.
struct RoomDockActions: Equatable {
    var main: RoomDockAction?
    var side: RoomDockAction?
}

struct RoomDockActionKey: PreferenceKey {
    static var defaultValue: RoomDockActions? { nil }
    static func reduce(value: inout RoomDockActions?, nextValue: () -> RoomDockActions?) {
        value = nextValue() ?? value
    }
}

extension View {
    /// Puts this screen's next step in the dock.
    func roomDock(_ main: RoomDockAction?, side: RoomDockAction? = nil) -> some View {
        preference(key: RoomDockActionKey.self, value: RoomDockActions(main: main, side: side))
    }
}
