import Foundation
import RoomCore

/// One thing that could go, whichever part of Room found it.
nonisolated struct RoomCleanUpItem: Identifiable, Equatable, Sendable {
    /// The three ways to get space back, in the order they are offered.
    enum Part: String, CaseIterable, Sendable {
        case caches, builds, untouched

        var title: String {
            switch self {
            case .caches: "Caches"
            case .builds: "Old builds"
            case .untouched: "Big and untouched"
            }
        }
    }

    let id: String
    let part: Part
    let name: String
    /// What happens if it goes, in one plain line.
    let note: String
    let url: URL?
    let bytes: Int64
    /// How much of it is ticked. Less than `bytes` when only some of a place's items are.
    var goingBytes: Int64 = 0
    let kind: StorageKind
    var changedAt: Date?
    /// False where this edition ticks it on the Disk Map instead.
    var tickable = true
    /// Whether the list already shows it among the folders Clean Up sorted.
    var isFound = false
    var scannedDevice: UInt64?
    /// Known to be made or downloaded again. False for the person's own files and wherever Room can't tell.
    var comesBack = false
    /// The day a current keep of it ends.
    var keptUntil: Date?
    /// How One by one shows it. Only the person's own files and old installers have one.
    var card: RoomSortItem?

    var isTicked: Bool { goingBytes > 0 }
    var isPartial: Bool { isTicked && goingBytes < bytes }

    /// Review and VoiceOver keep the full source name.
    var chartName: String {
        if part == .caches && id == "npm-downloads" { return "npm downloads" }
        return name
    }

    /// The chart separates neighbours, so give the actual date on hover and focus.
    func detail(showDate: Bool) -> String {
        guard showDate, let changedAt else { return note }
        let date = changedAt.formatted(date: .abbreviated, time: .omitted)
        return note.isEmpty ? date : "\(date) · \(note)"
    }
}

nonisolated enum RoomCleanUpList {
    /// Largest first, so the biggest wins are never below the fold.
    static func sorted(_ items: [RoomCleanUpItem]) -> [RoomCleanUpItem] {
        items.filter { $0.bytes > 0 }.sorted { $0.bytes == $1.bytes ? $0.id < $1.id : $0.bytes > $1.bytes }
    }

    static let firstShown = 40

    /// The first of a long list, and past them whatever is ticked or `staying`. `items` come largest first.
    static func drawn(_ items: [RoomCleanUpItem], all: Bool,
                      staying: Set<String>) -> (rows: [RoomCleanUpItem], hidden: Int) {
        let rows = all ? items : items.enumerated()
            .filter { $0.offset < firstShown || $0.element.isTicked || staying.contains($0.element.id) }.map(\.element)
        return (rows, items.count - rows.count)
    }

    /// Day and month only: a keep lasts half a year.
    static func keptNote(_ until: Date, locale: Locale = .current) -> String {
        "Kept until \(until.formatted(.dateTime.day().month(.wide).locale(locale)))"
    }

    static func sum(_ bytes: some Sequence<Int64>) -> Int64 {
        bytes.reduce(0) { total, next in
            let result = total.addingReportingOverflow(max(0, next))
            return result.overflow ? .max : result.partialValue
        }
    }

    static func bytes(_ items: [RoomCleanUpItem]) -> Int64 { sum(items.lazy.map(\.bytes)) }
    static func goingBytes(_ items: [RoomCleanUpItem]) -> Int64 { sum(items.lazy.map(\.goingBytes)) }

    /// What can be ticked in Clean Up, and what this edition ticks on the Disk Map.
    struct Destinations: Equatable, Sendable {
        let here: Int64
        let map: Int64

        var mapOnly: Bool { here == 0 && map > 0 }
        var selectionHint: String {
            if mapOnly { return "Arrows open the Disk Map." }
            if map > 0 { return "Circles select. Arrows open the Disk Map." }
            return "Click to select or deselect."
        }

        /// Overview's figure: everything there is to look at, said as work to review rather than space already won.
        var reviewTitle: String {
            String(localized: "overview.more.review", defaultValue: "\(RoomFormat.gb(here + map)) to review")
        }
        var reviewAccessibility: String {
            String(localized: "overview.more.review.a11y",
                   defaultValue: "\(RoomFormat.gb(here + map)) to review in Clean Up. Not free yet.")
        }
    }

    static func destinations(_ items: [RoomCleanUpItem]) -> Destinations {
        Destinations(here: RoomDeveloperBuildFolders.sum(items.filter(\.tickable).map(\.bytes)),
                     map: RoomDeveloperBuildFolders.sum(items.filter { !$0.tickable }.map(\.bytes)))
    }

    static func commonDevice(_ devices: some Sequence<UInt64?>) -> UInt64? {
        var iterator = devices.makeIterator()
        guard let device = iterator.next() ?? nil else { return nil }
        while let next = iterator.next() {
            guard next == device else { return nil }
        }
        return device
    }

    static func untouchedNote(_ item: UntouchedItem, home: URL, now: Date) -> String {
        let inside = item.url.deletingLastPathComponent().standardizedFileURL.pathComponents
            .dropFirst(home.standardizedFileURL.pathComponents.count)
        let place = inside.first.map { "In \($0), " } ?? ""
        let files = item.isDirectory && item.fileCount > 1 ? "\(item.fileCount.formatted()) files, " : ""
        let line = place + files + RoomCacheRow.unchangedNote(newest: item.changedAt, now: now)
        return line.prefix(1).uppercased() + line.dropFirst() + ". This may be your only copy."
    }

    static func buildNote(_ project: DeveloperFoundProject, now: Date, folders: [DeveloperBuildFolder]? = nil) -> String {
        let age = RoomDeveloperBuildFolders.age(project.lastChanged, now: now).map { " Project last changed \($0)." } ?? ""
        let fetches = (folders ?? project.buildFolders).contains { !$0.content.canRebuildOffline }
        return (fetches ? "May need to download dependencies again." : "Your tools make it again.") + age
    }
}

nonisolated extension RoomCleanUpList {
    /// The size of what is chosen, before the review measures what may come back.
    static func headline(going: Int64, found: Int64) -> RoomHeadline {
        going > 0 ? RoomHeadline(figure: RoomFormat.gb(going), words: "chosen")
            : RoomHeadline(figure: RoomFormat.gb(found), words: "could go")
    }

    /// Something is ticked, and all of it is made or downloaded again.
    static func allComesBack(_ items: [RoomCleanUpItem]) -> Bool {
        let ticked = items.lazy.filter(\.isTicked)
        return !ticked.isEmpty && ticked.allSatisfy(\.comesBack)
    }

    static func beforeMove(freeBytes: Int64, freeAfter: Int64) -> String {
        let current = RoomReviewReclaim.freeFigure(freeBytes)
        let future = RoomReviewReclaim.afterTrash(freeBytes: freeBytes, gaining: freeAfter - freeBytes, capacityBytes: freeAfter)
        return "\(current) free now. \(future)"
    }

    static func supporting(going: Int64, freeBytes: Int64?) -> String {
        guard going > 0 else { return "Pick what you no longer need" }
        guard let freeBytes else { return "Space may return after you empty Trash" }
        return beforeMove(freeBytes: freeBytes, freeAfter: RoomDeveloperBuildFolders.sum([freeBytes, going]))
    }
}
