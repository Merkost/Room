import Foundation

/// How much each volume of the startup disk takes, as `diskutil apfs list -plist` reports it.
public struct VolumeSpace: Equatable, Sendable {
    public var system: Int64
    public var preboot: Int64
    public var recovery: Int64
    public var vm: Int64
    public var data: Int64

    public init(system: Int64, preboot: Int64, recovery: Int64, vm: Int64, data: Int64) {
        self.system = system
        self.preboot = preboot
        self.recovery = recovery
        self.vm = vm
        self.data = data
    }

    public static func parse(_ plist: Data, container: String) -> VolumeSpace? {
        guard let root = try? PropertyListSerialization.propertyList(from: plist, format: nil) as? [String: Any],
              let containers = root["Containers"] as? [[String: Any]],
              let found = containers.first(where: { $0["ContainerReference"] as? String == container }),
              let volumes = found["Volumes"] as? [[String: Any]] else { return nil }
        func used(_ role: String) -> Int64 {
            volumes.filter { ($0["Roles"] as? [String])?.contains(role) == true }
                .reduce(0) { $0 + (($1["CapacityInUse"] as? NSNumber)?.int64Value ?? 0) }
        }
        let data = used("Data")
        guard data > 0 else { return nil }
        return VolumeSpace(system: used("System"), preboot: used("Preboot"), recovery: used("Recovery"), vm: used("VM"),
                           data: data)
    }
}

/// A folder outside the home folder that Room measured on its own.
public struct SpacePlace: Equatable, Sendable {
    public let id: String
    public let title: String
    public let note: String
    public let bytes: Int64
    public let atLeast: Bool
    /// Whether macOS usually counts it as System Data.
    public let isSystemData: Bool
    /// The folders inside that take the most, by name. Names are the person's.
    public var largest: String?

    public init(id: String, title: String, note: String, bytes: Int64, atLeast: Bool = false, isSystemData: Bool = true,
                largest: String? = nil) {
        self.id = id
        self.title = title
        self.note = note
        self.bytes = bytes
        self.atLeast = atLeast
        self.isSystemData = isSystemData
        self.largest = largest
    }

    /// Smaller folders say nothing about where the space went.
    public static let namedBytes: Int64 = 100_000_000

    /// "Largest: a 6 GB · b 905 MB", up to three, or nil when none is large enough to name.
    public static func largestLine(_ sizes: [(name: String, bytes: Int64)], format: (Int64) -> String) -> String? {
        let named = sizes.filter { $0.bytes >= namedBytes }
            .sorted { $0.bytes == $1.bytes ? $0.name < $1.name : $0.bytes > $1.bytes }
            .prefix(3)
        guard !named.isEmpty else { return nil }
        return "Largest: " + named.map { "\($0.name) \(format($0.bytes))" }.joined(separator: " · ")
    }
}

public struct SpacePart: Identifiable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let note: String
    public let bytes: Int64
    public var atLeast = false
    /// Whether macOS usually counts it as System Data. Apple does not publish the rule, so this is "usually".
    public var isSystemData = false
    /// Whether it was measured by the scan of the home folder.
    public var isHome = false
    /// Named folders inside, for the places outside home that list them.
    public var largest: String?

    public init(id: String, title: String, note: String, bytes: Int64, atLeast: Bool = false, isSystemData: Bool = false,
                isHome: Bool = false) {
        self.id = id
        self.title = title
        self.note = note
        self.bytes = bytes
        self.atLeast = atLeast
        self.isSystemData = isSystemData
        self.isHome = isHome
    }
}

public struct SpaceReport: Equatable, Sendable {
    public static let unexplainedID = "unexplained"
    /// Parts for one of the person's own large folders start with this; the rest of the id is the folder's name.
    public static let folderPrefix = "folder:"
    private static let namedFolderBytes: Int64 = 10_000_000_000

    public let capacity: Int64
    public let free: Int64
    /// What macOS says it could clear when something needs the room. It is part of the used space, and some of it may
    /// sit inside the parts below, so it is not one of them.
    public let purgeable: Int64
    public let parts: [SpacePart]
    /// The parts add up to more than the used space: files that share their storage were counted once per copy.
    public let overlapped: Bool

    public var used: Int64 { max(0, capacity - free) }
    public var systemDataBytes: Int64 { parts.filter(\.isSystemData).reduce(0) { $0 + $1.bytes } }

    public static func make(capacity: Int64, free: Int64, importantFree: Int64, volumes: VolumeSpace?,
                            home: RoomTreeNode?, places: [SpacePlace]) -> SpaceReport {
        var parts = home.map(homeParts) ?? []
        if let volumes {
            parts.append(SpacePart(id: "system", title: "macOS", note: "The system and what it needs to start. Not removable.",
                                   bytes: volumes.system + volumes.preboot + volumes.recovery))
            parts.append(SpacePart(id: "swap", title: "Swap and sleep files",
                                   note: "Memory macOS wrote to disk. Restarting usually shrinks it.",
                                   bytes: volumes.vm, isSystemData: true))
        }
        parts += places.map {
            var part = SpacePart(id: $0.id, title: $0.title, note: $0.note, bytes: $0.bytes, atLeast: $0.atLeast,
                                 isSystemData: $0.isSystemData)
            part.largest = $0.largest
            return part
        }
        parts = parts.filter { $0.bytes > 0 }.sorted { $0.bytes == $1.bytes ? $0.id < $1.id : $0.bytes > $1.bytes }

        let used = max(0, capacity - free)
        let shown = parts.reduce(Int64(0)) { $0 + $1.bytes }
        if used > shown {
            parts.append(SpacePart(id: unexplainedID, title: "Room can’t see",
                note: "Folders macOS protects, other people’s files, snapshots, locked Apple Intelligence models, and changes since the scan.",
                bytes: used - shown))
        }
        return SpaceReport(capacity: capacity, free: free, purgeable: max(0, min(used, importantFree - free)),
                           parts: parts, overlapped: shown > used)
    }

    /// The home scan's top folders, and Library's, under the names people use. Each byte lands in one part.
    private static func homeParts(_ home: RoomTreeNode) -> [SpacePart] {
        struct Group { let id, title, note: String; var system = false }
        let documents = Group(id: "documents", title: "Documents", note: "Your own files, the Desktop too.")
        let downloads = Group(id: "downloads", title: "Downloads", note: "Often holds installers and archives you no longer need.")
        let media = Group(id: "media", title: "Media",
                          note: "Your own libraries. With iCloud Photos, Photos can keep smaller copies here: Settings > iCloud > Optimize Mac Storage.")
        let trash = Group(id: "trash", title: "Trash", note: "Freed only when you empty it.")
        let caches = Group(id: "caches", title: "Caches", note: "Mostly made again when needed.", system: true)
        let hidden = Group(id: "hidden", title: "Developer tools", note: "Hidden folders such as .gradle and .npm.", system: true)
        let developer = Group(id: "developer", title: "Xcode data", note: "Build data, device support and simulator devices.", system: true)
        let appData = Group(id: "appData", title: "App data", note: "What apps keep to work. Remove it from inside the app.", system: true)
        let sandboxed = Group(id: "sandboxed", title: "Sandboxed apps’ data", note: "Each App Store app’s own storage.", system: true)
        let mail = Group(id: "mail", title: "Mail", note: "Delete in Mail. With a synced account, it leaves your other devices too.")
        let messages = Group(id: "messages", title: "Messages",
                             note: "Messages can keep them for less time (Settings > General). With iCloud, deleting reaches your other devices.")
        let backups = Group(id: "backups", title: "iPhone and iPad backups",
                            note: "Remove one in Finder: connect the device, then General > Manage Backups. A deleted backup can’t be recovered.")
        let cloud = Group(id: "cloud", title: "Cloud files kept on this Mac", note: "iCloud Drive and other cloud folders downloaded here.")

        let top: [String: Group] = ["documents": documents, "desktop": documents, "downloads": downloads,
                                    "pictures": media, "movies": media, "music": media, ".trash": trash, ".cache": caches]
        let library: [String: Group] = ["developer": developer, "caches": caches, "application support": appData,
                                        "containers": sandboxed, "group containers": sandboxed, "mail": mail,
                                        "messages": messages, "mobile documents": cloud, "cloudstorage": cloud]
        var sums: [String: (group: Group, bytes: Int64, partial: Bool)] = [:]
        func add(_ group: Group, _ node: RoomTreeNode) {
            let have = sums[group.id]
            sums[group.id] = (group, (have?.bytes ?? 0) + node.allocatedBytes, have?.partial == true || node.isPartial)
        }
        var otherHome = home.allocatedBytes
        var large: [RoomTreeNode] = []
        var otherLibrary: (bytes: Int64, partial: Bool) = (0, false)
        for child in home.children {
            let name = child.name.lowercased()
            if name == "library" {
                var rest = child.allocatedBytes
                for inside in child.children {
                    guard let group = library[inside.name.lowercased()] else { continue }
                    rest -= inside.allocatedBytes
                    // Device backups sit inside app support and are the part of it a person can act on.
                    if group.id == appData.id,
                       let sync = inside.children.first(where: { $0.name.lowercased() == "mobilesync" }) {
                        add(backups, sync)
                        var others = inside
                        others.allocatedBytes = max(0, inside.allocatedBytes - sync.allocatedBytes)
                        add(group, others)
                    } else {
                        add(group, inside)
                    }
                }
                otherLibrary = (max(0, rest), child.isPartial)
                otherHome -= child.allocatedBytes
            } else if let group = top[name] ?? (child.isDirectory && name.hasPrefix(".") ? hidden : nil) {
                add(group, child)
                otherHome -= child.allocatedBytes
            } else if child.isDirectory, child.allocatedBytes >= namedFolderBytes {
                large.append(child)
            }
        }
        var parts = sums.values.map {
            SpacePart(id: $0.group.id, title: $0.group.title, note: $0.group.note, bytes: $0.bytes, atLeast: $0.partial,
                      isSystemData: $0.group.system, isHome: true)
        }
        for folder in large.sorted(by: { $0.allocatedBytes > $1.allocatedBytes }).prefix(5) {
            parts.append(SpacePart(id: folderPrefix + folder.name, title: folder.name, note: "A folder in your home.",
                                   bytes: folder.allocatedBytes, atLeast: folder.isPartial, isHome: true))
            otherHome -= folder.allocatedBytes
        }
        parts.append(SpacePart(id: "otherLibrary", title: "Other Library data", note: "Settings, logs and app support files.",
                               bytes: otherLibrary.bytes, atLeast: otherLibrary.partial, isSystemData: true, isHome: true))
        parts.append(SpacePart(id: "otherHome", title: "Other folders in your home", note: "Open the Disk Map to see them.",
                               bytes: max(0, otherHome), atLeast: home.isPartial, isHome: true))
        return parts
    }
}

/// What one of macOS's downloaded asset folders (`/System/Library/AssetsV2`) is for, by its name.
/// Apple does not document these names, so anything unrecognised stays "macOS downloads".
public enum MacAssetKind: String, CaseIterable, Sendable {
    case intelligence, simulators, other

    public static func of(folder name: String) -> MacAssetKind {
        if name.contains("SimulatorRuntime") { return .simulators }
        if name.hasPrefix("com_apple_MobileAsset_UAF_") { return .intelligence }
        return .other
    }

    public var placeID: String {
        switch self {
        case .intelligence: "intelligence"
        case .simulators: "simulators"
        case .other: "assets"
        }
    }

    public var title: String {
        switch self {
        case .intelligence: "Apple Intelligence and Siri"
        case .simulators: "Simulator runtimes"
        case .other: "macOS downloads"
        }
    }

    /// `locked` is how many of its folders macOS would not let Room read.
    public func note(locked: Int) -> String {
        switch self {
        case .intelligence:
            locked > 0 ? "Models macOS keeps for Apple Intelligence, Siri and dictation. macOS doesn’t let apps measure all of them, so they take more."
                : "Models macOS keeps for Apple Intelligence, Siri and dictation."
        case .simulators: "Downloaded by Xcode. Remove unused ones in Xcode > Settings > Components."
        case .other: "Voices, dictionaries, fonts and updates macOS fetched."
        }
    }

    /// Sums measured folders into one place per kind. A folder that could not be read whole makes its place "at least".
    public static func places(_ folders: [(name: String, bytes: Int64, complete: Bool)]) -> [SpacePlace] {
        allCases.compactMap { kind in
            let mine = folders.filter { of(folder: $0.name) == kind }
            let bytes = mine.reduce(Int64(0)) { $0 + $1.bytes }
            guard bytes > 0 else { return nil }
            let locked = mine.count(where: { !$0.complete })
            return SpacePlace(id: kind.placeID, title: kind.title, note: kind.note(locked: locked), bytes: bytes,
                              atLeast: locked > 0)
        }
    }
}
