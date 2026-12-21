import Foundation

/// The popover's text, accessibility labels and geometry, shared by the view and its fixtures.
nonisolated struct RoomPopoverPresentation: Equatable, Sendable {
    nonisolated struct Disk: Equatable, Sendable {
        let value: String
        let caption: String
        let goalCaption: String?
        let usedFraction: Double?
        let belowGoal: Bool
        let accessibilityLabel: String
        /// What free space did lately, when it moved enough to say: a fast fall first, else the change since Monday.
        var change: Change? = nil
    }

    nonisolated struct Change: Equatable, Sendable {
        let text: String
        /// A fall that is still happening reads as a warning.
        let urgent: Bool
    }

    nonisolated struct Memory: Equatable, Sendable {
        let value: String
        let caption: String
        let status: String?
        let pocketFill: Double?
        let pressure: RoomMenuBarPressure
        let swapCaption: String?
        let accessibilityLabel: String

        /// With Hide on, VoiceOver gets no figure.
        func spoken(hidden: Bool) -> String { hidden ? "Memory, hidden. Open Memory." : accessibilityLabel }
    }

    nonisolated struct Card: Equatable, Sendable {
        let title: String
        let caption: String
        let accessory: String?
        let accessibilityLabel: String
    }

    /// A live selection can go to review. A saved measurement can only open Clean Up.
    nonisolated struct Action: Equatable, Sendable {
        let title: String
        let caption: String
        let accessibilityLabel: String
    }

    static let settingsTitle = "Settings"
    static let openRoomTitle = "Open Room"
    static let quitTitle = "Quit"

    let disk: Disk
    let action: Action
    let memory: Memory
    /// The pinned folder. Without one there is no row for it; the Disk Map offers pinning.
    let room: Card?

    /// What the popup says, in the order it is read: free space, the next step, memory, the folder, the footer.
    var strings: [String] {
        var strings = [disk.value, disk.caption]
        if let goal = disk.goalCaption { strings.append(goal) }
        if let change = disk.change { strings.append(change.text) }
        strings += [action.title, action.caption, memory.value, memory.caption]
        if let status = memory.status { strings.append(status) }
        if let swap = memory.swapCaption { strings.append(swap) }
        if let room { strings += [room.title, room.caption, room.accessory].compactMap { $0 } }
        return strings + [Self.openRoomTitle, Self.settingsTitle, Self.quitTitle]
    }

    static func make(input: RoomMenuBarInput, diskCapacityBytes: Int64,
                     swapBytes: Int64? = nil, showSwap: Bool = false,
                     caches: RoomCachesCheck? = nil, invalidatedAt: Date? = nil, selectedCacheBytes: Int64? = nil,
                     room: RoomRoomsModel.State = .empty,
                     now: Date = Date(), calendar: Calendar = .current,
                     drop: RoomFreeSpaceTrend.Drop? = nil, weekChange: RoomVolumeChange = .tracking,
                     format: RoomMenuBarFormat, formatSize: (Int64) -> String) -> Self {
        var card = disk(input: input, capacity: diskCapacityBytes, format: format.disk)
        if card.usedFraction != nil, let line = change(drop: drop, week: weekChange, format: formatSize) {
            card = Disk(value: card.value, caption: card.caption, goalCaption: card.goalCaption, usedFraction: card.usedFraction,
                        belowGoal: card.belowGoal, accessibilityLabel: "\(card.accessibilityLabel) \(line.text).", change: line)
        }
        return Self(disk: card,
             action: action(caches, invalidatedAt: invalidatedAt, selected: selectedCacheBytes,
                            now: now, calendar: calendar, format: formatSize),
             memory: memory(input: input, swapBytes: swapBytes, showSwap: showSwap, format: format.memory),
             room: roomCard(room, now: now, calendar: calendar, format: formatSize))
    }

    /// One quiet line under the free space. A fall that is still happening beats the change since Monday; under a
    /// gigabyte of movement nothing is said.
    static func change(drop: RoomFreeSpaceTrend.Drop?, week: RoomVolumeChange, format: (Int64) -> String) -> Change? {
        if let drop { return Change(text: drop.line(hidden: false), urgent: true) }
        guard case .since(let label, let used) = week, abs(used) >= 1_000_000_000 else { return nil }
        let text = used < 0 ? "\(format(-used)) more free than \(label)" : "\(format(used)) less free than \(label)"
        return Change(text: text, urgent: false)
    }

    private static func action(_ check: RoomCachesCheck?, invalidatedAt: Date?, selected: Int64?,
                               now: Date, calendar: Calendar, format: (Int64) -> String) -> Action {
        guard let check else {
            return Action(title: "Find space to free", caption: "Not scanned yet",
                          accessibilityLabel: "Find space to free, not scanned yet. Opens Clean Up.")
        }
        guard check.isCurrent(at: now, invalidatedAt: invalidatedAt) else {
            return Action(title: "Open Clean Up", caption: "Scan again for current sizes",
                          accessibilityLabel: "Open Clean Up. Scan again for current sizes.")
        }
        let when = check.caption(now: now, calendar: calendar)
        if !check.partial, let selected, selected > 0 {
            let title = "Review \(format(selected)) of caches"
            return Action(title: title, caption: when,
                          accessibilityLabel: "\(spoken(title)), \(lowercasingFirst(when)). Opens the selected caches for review.")
        }
        let summary: String
        if check.bytes > 0 {
            summary = "\(check.partial ? "≥ " : "")\(format(check.bytes)) found"
        } else {
            summary = check.partial ? "Partial scan" : "Nothing to clear"
        }
        let said = summary.replacingOccurrences(of: "≥ ", with: "At least ")
        return Action(title: "Open Clean Up", caption: "\(summary) · \(lowercasingFirst(when))",
                      accessibilityLabel: "Open Clean Up. \(spoken(said)), \(lowercasingFirst(when)).")
    }

    private static func disk(input: RoomMenuBarInput, capacity: Int64, format: (Int64) -> String) -> Disk {
        let hasGoal = input.goalBytes > 0
        let short = input.diskFreeBytes.map { input.goalBytes - max(0, $0) } ?? 0
        let goalCaption: String? = !hasGoal ? nil
            : short > 0 ? "\(format(short)) under your \(format(input.goalBytes)) goal"
            : "Goal: keep \(format(input.goalBytes)) free"
        guard capacity > 0, let measuredFree = input.diskFreeBytes else {
            return Disk(value: "—", caption: "Free space unavailable", goalCaption: goalCaption,
                        usedFraction: nil, belowGoal: false,
                        accessibilityLabel: "Free space unavailable. Open Disk Map.")
        }
        let free = max(0, min(capacity, measuredFree))
        let goalSpoken = hasGoal ? ", goal \(number(in: format(input.goalBytes)))" : ""
        return Disk(value: "\(format(free)) free", caption: "of \(format(capacity))", goalCaption: goalCaption,
                    usedFraction: max(0, min(1, 1 - Double(free) / Double(capacity))),
                    belowGoal: hasGoal && free < input.goalBytes,
                    accessibilityLabel: "Free space, \(spoken(format(free))) of \(number(in: format(capacity)))\(goalSpoken). Open Disk Map.")
    }

    private static func memory(input: RoomMenuBarInput, swapBytes: Int64?, showSwap: Bool,
                               format: (Int64) -> String) -> Memory {
        guard let total = input.memoryTotalBytes, total > 0, let measuredUsed = input.memoryUsedBytes else {
            return Memory(value: "—", caption: "Memory measurement unavailable", status: nil,
                          pocketFill: nil, pressure: .unknown, swapCaption: nil,
                          accessibilityLabel: "Memory measurement unavailable. Open Memory.")
        }
        let used = max(0, min(total, measuredUsed))
        let status: String
        let fill: Double?
        switch input.pressure {
        case .normal: status = "Normal"; fill = 0
        case .elevated: status = "Elevated"; fill = 0.5
        case .critical: status = "Critical"; fill = 1
        case .unknown: status = "—"; fill = nil
        }
        let swapCaption = showSwap ? swapBytes.map { "\(format(max(0, $0))) swap used" } : nil
        var detail = input.pressure == .unknown ? "pressure unavailable" : "\(status) pressure"
        if let swapCaption { detail += ", \(spoken(swapCaption))" }
        return Memory(value: format(used), caption: "of \(format(total)) memory", status: status,
                      pocketFill: fill, pressure: input.pressure, swapCaption: swapCaption,
                      accessibilityLabel: "Memory, \(spoken(format(used))) of \(number(in: format(total))), \(detail). Open Memory.")
    }

    private static func roomCard(_ state: RoomRoomsModel.State, now: Date, calendar: Calendar,
                                 format: (Int64) -> String) -> Card? {
        switch state {
        case .empty:
            return nil
        case let .measuring(room):
            return measuring(room)
        case .unavailable:
            return Card(title: "Room can't read this folder", caption: "Pin it again", accessory: nil,
                        accessibilityLabel: "Room can't read this folder. Pin it again.")
        case let .measured(room, log):
            guard let latest = log.latest else { return measuring(room) }
            let partial = latest.partial || log.change(now: now, calendar: calendar) == .partial
            let size = partial ? "≥ \(format(latest.bytes))" : log.sizeText(format: format)
            // A partial baseline also makes the card incomplete; the frozen log stays unchanged.
            let caption = partial ? "Some folders could not be read"
                : log.caption(now: now, calendar: calendar, format: format)
            return Card(title: room.name, caption: caption, accessory: size,
                        accessibilityLabel: "\(room.name), \(spoken(size)), \(lowercasingFirst(spoken(caption))). Open in Disk Map.")
        }
    }

    private static func measuring(_ room: RoomPinnedRoom) -> Card {
        Card(title: room.name, caption: "Measuring…", accessory: "—",
             accessibilityLabel: "\(room.name), measuring. Open in Disk Map.")
    }

    private static func number(in amount: String) -> String {
        guard let separator = amount.lastIndex(where: \.isWhitespace) else { return amount }
        return String(amount[..<separator])
    }

    private static func lowercasingFirst(_ text: String) -> String {
        guard let first = text.first else { return text }
        return first.lowercased() + text.dropFirst()
    }

    private static func spoken(_ text: String) -> String {
        var text = text.replacingOccurrences(of: "\u{00A0}", with: " ")
            .replacingOccurrences(of: "\u{202F}", with: " ")
        if text.hasPrefix("≥ ") { text = "at least " + text.dropFirst(2) }
        if text.hasPrefix("+") { text = "plus " + text.dropFirst() }
        if text.hasPrefix("−") { text = "minus " + text.dropFirst() }
        for (unit, name) in [("KB", "kilobytes"), ("MB", "megabytes"), ("GB", "gigabytes"),
                             ("TB", "terabytes"), ("PB", "petabytes"), ("EB", "exabytes"), ("B", "bytes")] {
            text = text.replacingOccurrences(of: " \(unit)", with: " \(name)")
        }
        return text
    }
}
