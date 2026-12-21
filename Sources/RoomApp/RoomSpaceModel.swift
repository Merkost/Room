import Foundation
import Observation
import RoomCore

/// What the volumes and the folders outside home take, read when "Where is my space" is opened. Nothing is changed.
nonisolated struct RoomSpaceReading: Equatable, Sendable {
    var volumes: VolumeSpace?
    var places: [SpacePlace] = []
    var snapshots: Int?
    var importantFree: Int64?
}

nonisolated enum RoomSpaceReader {
    static func importantFree() -> Int64? {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return (try? home.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage
    }

    /// Local Time Machine snapshots, by name. macOS does not say what each takes.
    static func snapshots(read: () -> Data? = snapshotList) -> Int? {
        #if ROOM_APP_STORE
        return nil
        #else
        return read().map { data in
            String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline)
                .count(where: { $0.hasPrefix("com.apple.TimeMachine.") })
        }
        #endif
    }

    private static func snapshotList() -> Data? {
        #if ROOM_APP_STORE
        return nil
        #else
        return output("/usr/bin/tmutil", ["listlocalsnapshots", "/"])
        #endif
    }

    /// macOS's downloads, folder by folder: Apple Intelligence and Siri models, simulator runtimes and the rest.
    static func assets(at root: URL = URL(fileURLWithPath: "/System/Library/AssetsV2", isDirectory: true)) -> [SpacePlace] {
        let deadline = Date().addingTimeInterval(20)
        let children = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        var folders: [(name: String, bytes: Int64, complete: Bool)] = []
        for child in children {
            guard !Task.isCancelled else { return [] }
            let measured = FolderSizer.allocated(child, deadline: deadline, isCancelled: { Task.isCancelled })
            folders.append((child.lastPathComponent, measured.bytes, measured.complete))
        }
        return MacAssetKind.places(folders)
    }

    #if !ROOM_APP_STORE
    /// Folders outside home that commonly take space. `/Users/Shared` is the one people may have put files in.
    static let places: [(id: String, path: String, title: String, note: String)] = [
        ("applications", "/Applications", "Applications", "Apps in the Applications folder."),
        ("libraryDeveloper", "/Library/Developer", "Developer tools for all users", "Command line tools and simulator runtimes."),
        ("librarySupport", "/Library/Application Support", "App support for all users", "Kept by apps installed for everyone."),
        ("temporary", "/private/var/folders", "Temporary files", "macOS clears these itself, often after a restart."),
        ("sharedTemporary", "/private/tmp", "Shared temporary folder",
         "Work files tools and coding agents leave. macOS removes old ones; a tool still running may need its own."),
        ("homebrew", "/opt/homebrew", "Homebrew", "Installed packages. Remove them with Homebrew."),
        ("shared", "/Users/Shared", "Shared folder", "Files any user of this Mac can see."),
    ]

    static func volumes() -> VolumeSpace? {
        guard let list = output("/usr/sbin/diskutil", ["apfs", "list", "-plist"]),
              let info = output("/usr/sbin/diskutil", ["info", "-plist", "/"]),
              let root = try? PropertyListSerialization.propertyList(from: info, format: nil) as? [String: Any],
              let container = root["APFSContainerReference"] as? String else { return nil }
        return VolumeSpace.parse(list, container: container)
    }

    /// Places measured folder by folder, so the largest can be named.
    static let named: Set<String> = ["sharedTemporary"]

    static func place(_ entry: (id: String, path: String, title: String, note: String)) -> SpacePlace? {
        let url = URL(fileURLWithPath: entry.path, isDirectory: true)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let deadline = Date().addingTimeInterval(20)
        var bytes: Int64 = 0
        var complete = true
        var largest: String?
        if named.contains(entry.id) {
            var sizes: [(name: String, bytes: Int64)] = []
            let children = (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)) ?? []
            for child in children {
                guard !Task.isCancelled, Date() < deadline else { complete = false; break }
                let measured = FolderSizer.allocated(child, deadline: deadline, isCancelled: { Task.isCancelled })
                bytes += measured.bytes
                complete = complete && measured.complete
                sizes.append((child.lastPathComponent, measured.bytes))
            }
            largest = SpacePlace.largestLine(sizes) { RoomFormat.gb($0) }
        } else {
            let measured = FolderSizer.allocated(url, deadline: deadline, isCancelled: { Task.isCancelled })
            bytes = measured.bytes
            complete = measured.complete
        }
        guard bytes > 0 else { return nil }
        return SpacePlace(id: entry.id, title: entry.title, note: entry.note, bytes: bytes, atLeast: !complete,
                          isSystemData: !["applications", "shared", "homebrew"].contains(entry.id), largest: largest)
    }

    private static func output(_ tool: String, _ arguments: [String]) -> Data? {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return process.terminationStatus == 0 ? data : nil
    }
    #endif
}

@Observable @MainActor
final class RoomSpaceModel {
    private(set) var reading = RoomSpaceReading()
    private(set) var isReading = false
    @ObservationIgnored private let read: @Sendable (@Sendable (RoomSpaceReading) async -> Void) async -> Void
    @ObservationIgnored private var newest = 0

    init(read: @escaping @Sendable (@Sendable (RoomSpaceReading) async -> Void) async -> Void = RoomSpaceModel.readMac) {
        self.read = read
    }

    /// Reads afresh, filling in as each part is known. The newest request always runs: an earlier one may still be
    /// stopping, and what it reads from then on is dropped.
    func refresh() async {
        newest += 1
        let request = newest
        isReading = true
        defer { if request == newest { isReading = false } }
        await read { [weak self] reading in
            await self?.publish(reading, for: request)
        }
    }

    private func publish(_ reading: RoomSpaceReading, for request: Int) {
        guard request == newest, !Task.isCancelled else { return }
        self.reading = reading
    }

    @concurrent
    nonisolated static func readMac(_ publish: @Sendable (RoomSpaceReading) async -> Void) async {
        var reading = RoomSpaceReading(importantFree: RoomSpaceReader.importantFree())
        #if !ROOM_APP_STORE
        reading.volumes = RoomSpaceReader.volumes()
        reading.snapshots = RoomSpaceReader.snapshots()
        await publish(reading)
        for entry in RoomSpaceReader.places {
            if Task.isCancelled { return }
            let place = RoomSpaceReader.place(entry)
            // A walk cut off by cancelling has measured only part of its folder.
            if Task.isCancelled { return }
            if let place {
                reading.places.append(place)
                await publish(reading)
            }
        }
        #endif
        // Readable in both editions: a folder the sandbox refuses only counts as unmeasured.
        let assets = RoomSpaceReader.assets()
        if Task.isCancelled { return }
        reading.places += assets
        await publish(reading)
    }
}
