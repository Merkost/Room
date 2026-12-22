import Foundation
import RoomCore

/// Go to (⌘K): places, actions and the big things the home scan found, in one list. Pure, so filtering and the highlight are tested.
nonisolated struct RoomCommandBar: Equatable, Sendable {
    // Settings first, so it is among what shows before anything is typed.
    enum Action: String, CaseIterable, Sendable {
        case settings, checkCaches, untouched, exactCopies, space, sharePicture, chooseFolder
        case openTrash, scanProjects, hideSizes
        #if !ROOM_APP_STORE
        case oneByOne, unusedApps
        #endif

        var title: String {
            switch self {
            case .settings: RoomPlacePlan.settingsTitle
            case .checkCaches: "Find caches"
            case .untouched: "Big untouched files"
            case .exactCopies: "Exact copies…"
            case .space: "Where is my space"
            case .sharePicture: "Share a picture"
            case .chooseFolder: "Choose a folder to scan…"
            case .openTrash: "Open Trash"
            case .scanProjects: "Scan Developer"
            case .hideSizes: "Hide sizes"
            #if !ROOM_APP_STORE
            case .oneByOne: "One by one"
            case .unusedApps: RoomUnusedAppsModel.title
            #endif
            }
        }

        /// What it was called before, for people who still type that.
        fileprivate var words: [String] {
            #if !ROOM_APP_STORE
            if self == .oneByOne { return ["sort through"] }
            #endif
            return []
        }
    }

    /// The screen buttons and Go to use the same conditions for opening a flow.
    struct Availability: Sendable {
        var canOpenFlows = true
        var overviewScanVisible = false
        var cleanUpScanning = false
        var canChooseFolder = true
        var hasCapacity = false
        var hide = RoomHideState.off
        var foundUnusedApps = false
        /// Anything Room is moving, from caches or from picked items.
        var isMoving = false

        /// When something outside Clean Up may show it with an amount or press Review there.
        var canShowCleanUp: Bool { canOpenFlows && !overviewScanVisible && !cleanUpScanning && !isMoving }

        func includes(_ action: Action) -> Bool {
            switch action {
            case .exactCopies: canOpenFlows && !overviewScanVisible && !cleanUpScanning && !isMoving && !hide.isOn
            case .sharePicture: canOpenFlows && !overviewScanVisible && hasCapacity && !hide.isOn
            case .chooseFolder: canOpenFlows && canChooseFolder
            #if !ROOM_APP_STORE
            case .oneByOne: canShowCleanUp
            case .unusedApps: canOpenFlows && !cleanUpScanning && foundUnusedApps
            #endif
            default: true
            }
        }
    }

    enum Target: Equatable, Hashable, Sendable {
        case place(RoomDestination)
        case action(Action)
        /// A file or folder, by its path in the home scan.
        case thing(String)
    }

    struct Item: Equatable, Identifiable, Sendable {
        let target: Target
        let title: String
        let glyph: RoomGlyph
        var value: RoomPlaceValue = .none
        /// The folder it is in, and where it is on disk, for a file or folder.
        var place: String?
        var url: URL?
        /// Other names people type for it. It still shows its own.
        var words: [String] = []
        var id: Target { target }
    }

    static let firstLook = 7
    static let maxResults = 8

    var query = ""
    private(set) var highlight = 0

    static func items(values: RoomPlaceValue.Input, availability: Availability = .init()) -> [Item] {
        var items = RoomPlacePlan.places.map { place in
            Item(target: .place(place), title: RoomPlacePlan.title(place), glyph: RoomPlacePlan.glyph(place),
                 value: RoomPlaceValue.make(place, values), words: place == .clean ? ["make room"] : [])
        }
        items += Action.allCases.filter(availability.includes).map { action in
            let (glyph, context): (RoomGlyph, String) = switch action {
            case .settings: (.settings, "Window")
            case .checkCaches: (.caches, "Action")
            case .untouched: (.film, "Disk Map")
            case .exactCopies: (.layers, "Clean Up")
            case .space: (.grid, "Overview")
            case .sharePicture: (.photo, "Overview")
            case .chooseFolder: (.folder, "Disk Map")
            case .openTrash: (.box, "Finder")
            case .scanProjects: (.developer, "Action")
            case .hideSizes: (.eye, "Action")
            #if !ROOM_APP_STORE
            case .oneByOne: (.film, "Clean Up")
            case .unusedApps: (.grid, "Clean Up")
            #endif
            }
            return Item(target: .action(action), title: action.title, glyph: glyph, value: .words(context), words: action.words)
        }
        return items
    }

    /// Empty query: the six places and Settings. Typed: up to eight titles containing the text, case- and accent-insensitive,
    /// then what has it in another name.
    /// What is left of the list goes to files and folders by that name, biggest first.
    /// While names are masked, no file or folder is offered, whatever the scan holds.
    func results(in items: [Item], home: RoomTreeNode? = nil, root: URL? = nil, hide: RoomHideState = .off) -> [Item] {
        let text = query.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return Array(items.prefix(Self.firstLook)) }
        let titled = items.filter { Self.matches($0.title, text) }
        let others = items.filter { !Self.matches($0.title, text) && $0.words.contains { Self.matches($0, text) } }
        let named = (titled + others).prefix(Self.maxResults)
        guard !hide.masksNow, let home, let root, text.count > 1 else { return Array(named) }
        return named + RoomMapSearch.quickMatches(text, in: home, root: root.path, limit: Self.maxResults - named.count).map { node in
            Item(target: .thing(node.relativePath), title: node.name, glyph: node.isDirectory ? .folder : .doc,
                 value: .size(RoomFormat.gb(node.allocatedBytes)), place: RoomDiskBiggest.place(of: node.relativePath, in: ""),
                 url: root.appendingPathComponent(node.relativePath))
        }
    }

    private static func matches(_ name: String, _ text: String) -> Bool {
        name.range(of: text, options: [.caseInsensitive, .diacriticInsensitive]) != nil
    }

    mutating func type(_ text: String) {
        query = text
        highlight = 0
    }

    mutating func move(_ delta: Int, count: Int) {
        guard count > 0 else { highlight = 0; return }
        highlight = min(count - 1, max(0, highlight + delta))
    }

    mutating func point(at index: Int, count: Int) {
        guard index >= 0, index < count else { return }
        highlight = index
    }

    func chosen(in results: [Item]) -> Item? { results.indices.contains(highlight) ? results[highlight] : nil }
}
