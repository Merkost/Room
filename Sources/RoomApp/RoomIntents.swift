import AppIntents
import AppKit
import Foundation

/// Words for the free-space answer, kept pure for tests. With Hide on, no size is said.
nonisolated enum RoomIntentWords {
    static func freeSpace(free: Int64?, capacity: Int64?, hidden: Bool, format: (Int64) -> String) -> String {
        if hidden { return "Sizes are hidden in Room." }
        guard let free, let capacity, capacity > 0 else { return "Room can’t read free space right now." }
        return "\(format(free)) free of \(format(capacity))."
    }
}

/// Reads free space the way Overview does. Nothing is scanned or changed.
struct RoomFreeSpaceIntent: AppIntent {
    static let title: LocalizedStringResource = "Get Free Space"
    static let description = IntentDescription("Says how much space is free on your Mac’s startup disk.")
    static let openAppWhenRun = false

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let values = try? URL(fileURLWithPath: NSHomeDirectory()).resourceValues(
            forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey])
        let line = RoomIntentWords.freeSpace(free: values?.volumeAvailableCapacityForImportantUsage,
                                             capacity: values?.volumeTotalCapacity.map(Int64.init),
                                             hidden: RoomHideControl.shared.state.isOn, format: RoomFormat.gb)
        return .result(value: line, dialog: IntentDialog(stringLiteral: line))
    }
}

/// Opens Clean Up, with the free space to end up with when asked. It ticks nothing: everything still goes through its review.
struct RoomMakeRoomIntent: AppIntent {
    static let title: LocalizedStringResource = "Make Room"
    static let description = IntentDescription("Opens Clean Up in Room. Nothing moves until you review it.")
    static let openAppWhenRun = true

    /// The same bounds as a `room://make-room?free=` link (`RoomURLRoute.maxFreeGigabytes`).
    @Parameter(title: "Free space to end with (GB)", inclusiveRange: (1, 100_000))
    var gigabytes: Int?

    static var parameterSummary: some ParameterSummary {
        Summary("Make room for \(\.$gigabytes) GB free")
    }

    var route: RoomURLRoute { .makeRoom(freeBytes: gigabytes.map { Int64($0) * RoomGoalRulerBridge.bytesPerGB }) }

    @MainActor func perform() async throws -> some IntentResult {
        (NSApp.delegate as? RoomApplicationDelegate)?.open(route)
        return .result()
    }
}

/// Opens one of Room's screens.
struct RoomOpenScreenIntent: AppIntent {
    static let title: LocalizedStringResource = "Open Room"
    static let description = IntentDescription("Opens a screen in Room.")
    static let openAppWhenRun = true

    @Parameter(title: "Screen", default: .overview)
    var screen: RoomIntentScreen

    @MainActor func perform() async throws -> some IntentResult {
        (NSApp.delegate as? RoomApplicationDelegate)?.open(.open(screen.destination))
        return .result()
    }
}

enum RoomIntentScreen: String, AppEnum {
    case overview, cleanUp, diskMap, memory, developer, history

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Screen"
    static let caseDisplayRepresentations: [RoomIntentScreen: DisplayRepresentation] = [
        .overview: "Overview", .cleanUp: "Clean Up", .diskMap: "Disk Map",
        .memory: "Memory", .developer: "Developer", .history: "History",
    ]

    var destination: RoomDestination {
        switch self {
        case .overview: .overview
        case .cleanUp: .clean
        case .diskMap: .disk
        case .memory: .memory
        case .developer: .developer
        case .history: .history
        }
    }
}

struct RoomShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: RoomFreeSpaceIntent(), phrases: ["How much space is free in \(.applicationName)"],
                    shortTitle: "Free Space", systemImageName: "internaldrive")
        AppShortcut(intent: RoomMakeRoomIntent(), phrases: ["Make room with \(.applicationName)"],
                    shortTitle: "Make Room", systemImageName: "sparkles")
    }
}
