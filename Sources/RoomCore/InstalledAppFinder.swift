#if !ROOM_APP_STORE
import AppKit
import CoreServices
import Darwin
import Foundation

public struct UnusedApp: Identifiable, Equatable, Sendable {
    public var id: String { url.path }
    public let url: URL
    public let bundleIdentifier: String
    public let name: String
    public let allocatedBytes: Int64
    /// Nil means macOS has no record of the app being opened.
    public let lastOpened: Date?
    public let dateAdded: Date?
    public let iconData: Data?

    public init(url: URL, bundleIdentifier: String, name: String, allocatedBytes: Int64,
                lastOpened: Date?, dateAdded: Date?, iconData: Data? = nil) {
        self.url = url
        self.bundleIdentifier = bundleIdentifier
        self.name = name
        self.allocatedBytes = allocatedBytes
        self.lastOpened = lastOpened
        self.dateAdded = dateAdded
        self.iconData = iconData
    }
}

/// Reads installed app bundles one folder deep. All results are for inspection in Finder.
public struct InstalledAppFinder: Sendable {
    private static let minimumAge: TimeInterval = 180 * 86_400
    private static let minimumAllocatedBytes: Int64 = 100_000_000
    private static let inventoryLimit = 10_000
    private static let ownIdentifiers = ["app.room.storage", "com.merkost.room"]
    private let roots: [URL]
    private let lastOpened: @Sendable (URL) -> Date?
    private let dateAdded: @Sendable (URL) -> Date?
    private let running: @Sendable () -> RunningApps

    public init(home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.init(roots: InstalledApp.standardFolders(home: home), lastOpened: Self.spotlightLastOpened,
                  dateAdded: Self.addedToDirectory, running: RunningApps.current)
    }

    init(roots: [URL], lastOpened: @escaping @Sendable (URL) -> Date?,
         dateAdded: @escaping @Sendable (URL) -> Date?, running: @escaping @Sendable () -> RunningApps) {
        self.roots = roots
        self.lastOpened = lastOpened
        self.dateAdded = dateAdded
        self.running = running
    }

    @concurrent
    public func find(now: Date = Date()) async -> [UnusedApp] {
        guard !Task.isCancelled else { return [] }
        return AppFiles.withoutDownloading {
            let active = running()
            var found: [UnusedApp] = []
            var seen: Set<String> = []
            var remaining = Self.inventoryLimit

            func look(in folder: URL, on device: dev_t, oneLevelLeft: Bool) {
                guard !Task.isCancelled, let entries = FileManager.default.enumerator(
                    at: folder, includingPropertiesForKeys: nil, options: [.skipsSubdirectoryDescendants]
                ) else { return }
                for case let url as URL in entries {
                    guard !Task.isCancelled, remaining > 0 else { return }
                    remaining -= 1
                    guard let info = AppFiles.localDirectory(url, on: device) else { continue }
                    if url.pathExtension.lowercased() == "app" {
                        guard seen.insert(url.path).inserted, let app = read(url, info: info, now: now, active: active) else { continue }
                        found.append(app)
                    } else if oneLevelLeft, (try? url.resourceValues(forKeys: [.isAliasFileKey, .isPackageKey]))
                        .map({ $0.isAliasFile == false && $0.isPackage == false }) == true {
                        look(in: url, on: device, oneLevelLeft: false)
                    }
                }
            }

            for root in roots where !AppFiles.isSystemPath(root) {
                guard !Task.isCancelled else { return [] }
                guard let parent = AppFiles.metadata(root.deletingLastPathComponent()),
                      let info = AppFiles.localDirectory(root, on: parent.st_dev) else { continue }
                look(in: root, on: info.st_dev, oneLevelLeft: true)
            }

            guard !Task.isCancelled, !found.isEmpty else { return [] }
            let latest = running()
            guard !Task.isCancelled else { return [] }
            return found.filter { !latest.contains($0.url, identifier: $0.bundleIdentifier) }.sorted {
                $0.allocatedBytes == $1.allocatedBytes ? $0.id < $1.id : $0.allocatedBytes > $1.allocatedBytes
            }
        } ?? []
    }

    private func read(_ url: URL, info: stat, now: Date, active: RunningApps) -> UnusedApp? {
        guard (try? url.resourceValues(forKeys: [.isAliasFileKey]).isAliasFile) == false,
              let plist = AppFiles.bundleInfo(url, matching: info),
              let identifier = plist["CFBundleIdentifier"] as? String, Self.isThirdParty(identifier),
              AppFiles.isForegroundApplication(plist),
              !active.contains(url, identifier: identifier), !Task.isCancelled else { return nil }
        let opened = lastOpened(url)
        let added = dateAdded(url)
        guard let known = opened ?? added, now.timeIntervalSince(known) >= Self.minimumAge,
              let bytes = AppFiles.allocatedBytes(url, identity: AppFileIdentity(info)),
              bytes >= Self.minimumAllocatedBytes else { return nil }
        let name = (plist["CFBundleDisplayName"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            ?? (plist["CFBundleName"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            ?? url.deletingPathExtension().lastPathComponent
        let icon = (plist["CFBundleIconFile"] as? String).flatMap { AppFiles.iconData($0, in: url, matching: info) }
        return UnusedApp(url: url, bundleIdentifier: identifier, name: name, allocatedBytes: bytes,
                         lastOpened: opened, dateAdded: added, iconData: icon)
    }

    private static func isThirdParty(_ identifier: String) -> Bool {
        let lower = identifier.lowercased()
        return !lower.hasPrefix("com.apple.") && !ownIdentifiers.contains(lower)
            && !identifier.isEmpty && identifier.utf8.count <= 240
            && identifier.split(separator: ".", omittingEmptySubsequences: false).allSatisfy { !$0.isEmpty }
            && identifier.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "-" || $0 == "_") }
    }

    private static func spotlightLastOpened(_ url: URL) -> Date? {
        guard let item = MDItemCreateWithURL(kCFAllocatorDefault, url as CFURL) else { return nil }
        return MDItemCopyAttribute(item, kMDItemLastUsedDate) as? Date
    }

    private static func addedToDirectory(_ url: URL) -> Date? {
        try? URL(fileURLWithPath: url.path).resourceValues(forKeys: [.addedToDirectoryDateKey]).addedToDirectoryDate
    }

    /// XPC services and command-line helpers may have no running application
    /// registration. Resolve them by the actual host directory during review.
    package static func activeOwners(for subjects: [FolderSubject]) -> [(id: String, name: String)] {
        activeOwners(for: subjects, running: RunningApps.current)
    }

    static func activeOwners(for subjects: [FolderSubject], running: () -> RunningApps) -> [(id: String, name: String)] {
        guard subjects.contains(where: { !$0.activityHosts.isEmpty }) else { return [] }
        let current = running()
        var active: Set<InstalledFolderOwners.App> = []
        for subject in subjects {
            for (identity, host) in subject.activityHosts where current.identities.contains(identity) {
                active.insert(host)
            }
        }
        return active.sorted { $0.id < $1.id }.map { ($0.id, $0.title) }
    }

    struct RunningApps: Sendable {
        private let identifiers: Set<String>
        private let paths: Set<String>
        fileprivate let identities: Set<AppFileIdentity>

        init(bundleIdentifiers: [String] = [], bundleURLs: [URL] = [], executableURLs: [URL] = []) {
            identifiers = Set(bundleIdentifiers.map { $0.lowercased() })
            var bundles = Set(bundleURLs)
            for executable in executableURLs {
                var parent = executable.standardizedFileURL.deletingLastPathComponent()
                while parent.pathComponents.count > 1 {
                    if parent.pathExtension.lowercased() == "app" { bundles.insert(parent) }
                    parent.deleteLastPathComponent()
                }
            }
            paths = Set(bundles.map { $0.standardizedFileURL.path })
            // A process may report a different spelling or a different path into the same APFS volume.
            identities = Set(bundles.compactMap { AppFiles.metadata($0).map(AppFileIdentity.init) })
        }

        func contains(_ url: URL, identifier: String) -> Bool {
            identifiers.contains(identifier.lowercased()) || paths.contains(url.path)
                || AppFiles.metadata(url).map { identities.contains(AppFileIdentity($0)) } == true
        }

        static func current() -> Self {
            let apps = NSWorkspace.shared.runningApplications
            var executables = apps.compactMap(\.executableURL)
            let estimate = proc_listallpids(nil, 0)
            if estimate > 0 {
                var pids = [pid_t](repeating: 0, count: Int(estimate) * 2)
                let count = pids.withUnsafeMutableBytes { proc_listallpids($0.baseAddress, Int32($0.count)) }
                // libproc's PROC_PIDPATHINFO_MAXSIZE is four times MAXPATHLEN.
                var path = [UInt8](repeating: 0, count: Int(MAXPATHLEN) * 4)
                for pid in pids.prefix(max(0, Int(count))) where pid > 0 {
                    if Task.isCancelled { break }
                    let len = path.withUnsafeMutableBytes { proc_pidpath(pid, $0.baseAddress, UInt32($0.count)) }
                    if len > 0, path.first == UInt8(ascii: "/") {
                        let executable = String(decoding: path.prefix { $0 != 0 }, as: UTF8.self)
                        if executable.lowercased().contains(".app/") {
                            executables.append(URL(fileURLWithPath: executable, isDirectory: false))
                        }
                    }
                }
            }
            return Self(bundleIdentifiers: apps.compactMap(\.bundleIdentifier),
                        bundleURLs: apps.compactMap(\.bundleURL), executableURLs: executables)
        }
    }
}
#endif
