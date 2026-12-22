import AppKit
import Foundation
import RoomCore

/// An app that is open, enough to know whose folder must not move under it.
nonisolated struct RoomRunningApp: Equatable, Sendable {
    let bundleID: String
    let name: String

    static func current() -> [Self] {
        NSWorkspace.shared.runningApplications.compactMap { app in
            app.bundleIdentifier.map { Self(bundleID: $0, name: app.localizedName ?? $0) }
        }
    }
}

/// No paths or app names in these explanations. The popover also hides them under Hide.
nonisolated enum RoomFoundHold: Equatable, Sendable {
    case folder(FolderCategory.HoldReason)
    case containsPlace, protectedLocation, unavailable, changed, inUse, readOnly

    /// What the line answers.
    var title: String { self == .readOnly ? "If you don’t need it" : "Why it stays" }

    var line: String {
        switch self {
        case .folder(.partial): "Room couldn’t check the whole folder."
        case .folder(.project): "It contains project files or version history."
        case .folder(.personalFiles): "It may contain your own files."
        case .folder(.credentials): "It may contain sign-in details or keys."
        case .folder(.savedProgress): "It may contain a saved game or other saved work."
        case .folder(.backup): "It may contain a backup or database export."
        case .folder(.apps): "There’s an app inside."
        case .folder(.database): "A database here may hold work or history."
        case .folder(.models): "It may hold models you can’t download again."
        case .folder(.system): "Room leaves macOS service folders in place."
        case .folder(.appData): "It may hold app settings or saved work."
        case .folder(.unidentified): "Room couldn’t identify the contents."
        case .folder(.outsideLogs): "Room only offers logs from the Logs folder."
        case .folder(.uncertain): "Room can’t confirm these files can be rebuilt."
        case .containsPlace: "Room lists part of this folder separately."
        case .protectedLocation: "This overlaps a protected location."
        case .unavailable: "Room can’t move this folder to the Trash."
        case .changed: "It changed since the scan. Scan again to check it."
        case .inUse: "Quit the app using this folder to choose it."
        case .readOnly: "Pick it on the Disk Map to move it."
        }
    }
}

/// One folder Room has no cleanup rule for, as Clean Up lists it.
nonisolated struct RoomFoundRow: Identifiable, Equatable, Sendable {
    var id: String { item.id }
    let item: RoomLeftItem
    let category: FolderCategory
    let tickable: Bool
    /// The open app the folder belongs to, which has to be quit first.
    var openApp: String?
    var hold: RoomFoundHold?

    /// A new item at the same path is a new choice, even within the same group.
    struct Choice: Equatable, Sendable {
        let category: FolderCategory
        let place: FolderPlace
        let identity: FileIdentity?
        let stamp: FolderTrashStamp?
    }

    var choice: Choice {
        .init(category: category, place: item.place, identity: item.scannedIdentity, stamp: item.stamp)
    }
    var offer: FolderOffer { category == .installers ? .installer : .folder(item.place) }
}

nonisolated struct RoomFoundGroup: Identifiable, Equatable, Sendable {
    var id: String { category?.rawValue ?? "left" }
    /// Nil is what Room leaves: app data, the person's files, and whatever it can't place or won't offer.
    let category: FolderCategory?
    let rows: [RoomFoundRow]
    var bytes: Int64 { RoomCleanUpList.sum(rows.lazy.map(\.item.bytes)) }
}

nonisolated enum RoomFoundList {
    struct Input: Sendable {
        let items: [RoomLeftItem]
        let words: [String: FolderDescription]
        let subjects: [String: FolderSubject]
        let installers: [RoomLeftItem]
        let protected: [String]
        let trashed: Set<String>
        let running: [RoomRunningApp]
        let folderTrash: RoomFolderTrashModel?

        func groups(helpers: [RoomRunningApp] = []) -> [RoomFoundGroup] {
            // What was moved from here is gone until it is put back.
            func present(_ item: RoomLeftItem) -> Bool {
                !Task.isCancelled && (!trashed.contains(item.url.standardizedFileURL.path)
                    || FileManager.default.fileExists(atPath: item.url.path))
            }
            return RoomFoundList.make(items: items.filter(present), words: { words[$0.id] },
                                      subject: { subjects[$0.id] }, installers: installers.filter(present),
                                      protected: protected, running: helpers + running,
                                      canMove: folderTrash != nil && RoomFolderTrashModel.isAvailable,
                                      movable: { !Task.isCancelled && folderTrash?.protection(for: $0) == nil })
        }

        @concurrent func readGroups() async -> [RoomFoundGroup] {
            #if ROOM_APP_STORE
            return groups()
            #else
            let active = InstalledAppFinder.activeOwners(for: Array(subjects.values))
            return groups(helpers: active.map { RoomRunningApp(bundleID: $0.id, name: $0.name) })
            #endif
        }
    }

    /// Sorts the leftovers into the junk groups, in a fixed order, and what Room leaves last. `canMove` is false in the
    /// App Store edition, which names the groups and leaves the ticks to the Disk Map. `movable` says whether the Trash
    /// would take it.
    static func make(items: [RoomLeftItem], words: (RoomLeftItem) -> FolderDescription?,
                     subject: (RoomLeftItem) -> FolderSubject?, installers: [RoomLeftItem] = [], protected: [String],
                     running: [RoomRunningApp],
                     canMove: Bool, movable: (URL) -> Bool = { _ in true }) -> [RoomFoundGroup] {
        var junk: [FolderCategory: [RoomFoundRow]] = [:]
        let protections = protected.map(RoomProtectionPath.init)
        func locationHold(_ item: RoomLeftItem) -> RoomFoundHold? {
            if item.isPartial { return .folder(.partial) }
            if item.holdsOtherPlaces { return .containsPlace }
            if !protections.isEmpty {
                let location = RoomProtectionPath(item.id)
                if protections.contains(where: { $0.overlaps(location) }) { return .protectedLocation }
            }
            return nil
        }
        let reachable = installers.filter { locationHold($0) == nil && (!canMove || movable($0.url)) }
        if !reachable.isEmpty {
            junk[.installers] = reachable.map {
                RoomFoundRow(item: $0, category: .installers, tickable: canMove, hold: canMove ? nil : .readOnly)
            }
        }
        let active = InstalledFolderOwners.Running(running.map { (id: $0.bundleID, name: $0.name) })
        var left: [RoomFoundRow] = []
        for item in items.sorted(by: { $0.bytes == $1.bytes ? $0.id < $1.id : $0.bytes > $1.bytes }) {
            let said = words(item)
            let evidence = subject(item)
            let category = FolderCategory.of(said)
            let hold = locationHold(item) ?? folderHold(item, said, evidence)
                ?? (canMove && !movable(item.url) ? .unavailable : nil)
            if let hold {
                left.append(RoomFoundRow(item: item, category: category, tickable: false, hold: hold))
                continue
            }
            let open = evidence.flatMap(active.owner)
                ?? active.owner(of: item.url.lastPathComponent)
                ?? active.owner(of: item.name)
                ?? said?.owner.flatMap(active.owner)
            let barrier: RoomFoundHold? = !canMove ? .readOnly : open != nil ? .inUse : nil
            junk[category, default: []].append(RoomFoundRow(item: item, category: category, tickable: barrier == nil,
                                                            openApp: open, hold: barrier))
        }
        var groups = FolderCategory.allCases.compactMap { category in
            junk[category].map { RoomFoundGroup(category: category, rows: $0) }
        }
        if !left.isEmpty { groups.append(RoomFoundGroup(category: nil, rows: left)) }
        return groups
    }

    private static func folderHold(_ item: RoomLeftItem, _ words: FolderDescription?,
                                   _ subject: FolderSubject?) -> RoomFoundHold? {
        guard let subject else { return .folder(.unidentified) }
        if let seen = subject.observedIdentity, let scanned = item.scannedIdentity, seen != scanned { return .changed }
        return FolderCategory.holdReason(words, subject).map(RoomFoundHold.folder)
    }

    static func stillTickable(_ requests: [FolderTrashRequest], in groups: [RoomFoundGroup]) -> Bool {
        let rows = Dictionary(grouping: groups.flatMap(\.rows), by: \.item.url)
        return requests.allSatisfy { request in
            guard let matches = rows[request.url], matches.count == 1, let row = matches.first else { return false }
            guard row.tickable, row.offer == request.offer, row.category == request.chosenCategory,
                  row.item.stamp == request.expectedStamp else { return false }
            if let stamp = row.item.stamp {
                return stamp.device == request.device && stamp.inode == request.inode
            }
            return row.item.scannedIdentity == request.scannedIdentity
        }
    }

    /// Whether every one of these may still be ticked, asked again just before they move.
    static func stillTickable(_ urls: [URL], in groups: [RoomFoundGroup]) -> Bool {
        let tickable = Set(groups.flatMap(\.rows).filter(\.tickable).map(\.item.url))
        return urls.allSatisfy(tickable.contains)
    }
}

/// What the person ticked among the found folders. It only ever starts empty.
nonisolated struct RoomFoundSelection: Equatable, Sendable {
    /// Each ticked folder with the group it was listed under when the person ticked it.
    private var ticks: [String: RoomFoundRow.Choice] = [:]

    var ticked: Set<String> { Set(ticks.keys) }
    /// Unticked by hand since the last finished check, so Room doesn't tick it again.
    private(set) var untickedByHand: Set<String> = []
    /// Moves on with each tick by hand.
    private(set) var handRevision = 0

    mutating func toggle(_ row: RoomFoundRow) {
        guard row.tickable else { return }
        if isTicked(row) {
            ticks[row.id] = nil
            untickedByHand.insert(row.id)
        } else {
            ticks[row.id] = row.choice
            untickedByHand.remove(row.id)
        }
        handRevision += 1
    }

    /// Room's own ticking and unticking, which says nothing about what the person wants.
    mutating func tick(_ rows: [RoomFoundRow]) {
        for row in rows where row.tickable { ticks[row.id] = row.choice }
    }

    mutating func untick(_ ids: Set<String>) { ticks = ticks.filter { !ids.contains($0.key) } }

    mutating func forgetHandUnticks() { untickedByHand = [] }

    mutating func clear() { ticks = [:] }

    /// Forgets ticks on anything that can no longer be ticked, so none comes back by itself.
    mutating func keep(_ tickable: Set<String>) { ticks = ticks.filter { tickable.contains($0.key) } }

    static func available(in groups: [RoomFoundGroup]) -> [String: RoomFoundRow.Choice] {
        Dictionary(groups.flatMap(\.rows).filter(\.tickable).map { ($0.id, $0.choice) }, uniquingKeysWith: { first, _ in first })
    }

    mutating func reconcile(_ available: [String: RoomFoundRow.Choice]) {
        ticks = ticks.filter { available[$0.key] == $0.value }
    }

    mutating func removeMoved(_ receipt: FolderTrashReceipt) {
        let paths = receipt.items.filter { $0.status == .trashed }.map(\.originalPath)
        ticks = ticks.filter { tick in
            !paths.contains { tick.key == $0 || tick.key.hasPrefix($0 + "/") }
        }
    }

    func isTicked(_ row: RoomFoundRow) -> Bool { row.tickable && ticks[row.id] == row.choice }

    /// The ticked rows that may still be ticked, still listed as what they were ticked as.
    func chosen(in groups: [RoomFoundGroup]) -> [RoomFoundRow] {
        groups.flatMap(\.rows).filter(isTicked)
    }
}
