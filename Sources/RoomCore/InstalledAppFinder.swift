#if !ROOM_APP_STORE
import AppKit
import CoreServices
import Darwin
import Foundation

/// The reviewed identity of an app. Only the finder can issue this offer.
public struct InstalledAppOffer: Equatable, Sendable {
    public let url: URL
    public let bundleIdentifier: String
    fileprivate let identity: AppFileIdentity
    fileprivate let location: InstalledAppLocation

    fileprivate init(url: URL, bundleIdentifier: String, identity: AppFileIdentity, location: InstalledAppLocation) {
        self.url = url
        self.bundleIdentifier = bundleIdentifier
        self.identity = identity
        self.location = location
    }
}

struct InstalledAppReceipt: Codable, Equatable, Sendable {
    let url: URL
    let bundleIdentifier: String
    let identity: AppFileIdentity
    let location: InstalledAppLocation

    init(_ offer: InstalledAppOffer) {
        url = offer.url
        bundleIdentifier = offer.bundleIdentifier
        identity = offer.identity
        location = offer.location
    }

    var offer: InstalledAppOffer {
        InstalledAppOffer(url: url, bundleIdentifier: bundleIdentifier, identity: identity, location: location)
    }
}

/// The reviewed identity of one exact bundle-identifier match in the person's Library.
public struct InstalledAppDataOffer: Equatable, Sendable {
    fileprivate let app: InstalledAppOffer
    fileprivate let url: URL
    fileprivate let identity: AppFileIdentity
}

public struct UnusedAppData: Identifiable, Equatable, Sendable {
    public var id: String { url.path }
    public var url: URL { offer.url }
    public var name: String { url.lastPathComponent }
    public let allocatedBytes: Int64
    fileprivate let offer: InstalledAppDataOffer

    public func trashRequest(accepted: Set<FolderCaution> = []) -> FolderTrashRequest {
        FolderTrashRequest(url: url, bytes: allocatedBytes, device: offer.identity.device, inode: offer.identity.inode,
                           accepted: accepted, offer: .appData(offer))
    }
}

public struct UnusedApp: Identifiable, Equatable, Sendable {
    public var id: String { url.path }
    public var url: URL { offer.url }
    public var bundleIdentifier: String { offer.bundleIdentifier }
    public let name: String
    public let version: String?
    public let allocatedBytes: Int64
    /// Nil means macOS has no record of the app being opened.
    public let lastOpened: Date?
    public let dateAdded: Date?
    public let data: [UnusedAppData]
    public var totalAllocatedBytes: Int64 { allocatedBytes + data.reduce(0) { $0 + $1.allocatedBytes } }
    fileprivate let offer: InstalledAppOffer

    public func trashRequest(accepted: Set<FolderCaution> = []) -> FolderTrashRequest {
        FolderTrashRequest(url: url, bytes: allocatedBytes, device: offer.identity.device, inode: offer.identity.inode,
                           accepted: accepted, offer: .app(offer))
    }
}

/// Finds unused, third-party apps in the Applications folders and one folder below them.
public struct InstalledAppFinder: Sendable {
    public static let minimumAge: TimeInterval = 180 * 86_400
    public static let minimumAllocatedBytes: Int64 = 100_000_000

    private static let ownIdentifiers = ["app.room.storage", "com.merkost.room"]
    private static let inventoryLimit = 10_000
    private static let sections = [
        "Application Support", "Caches", "Preferences", "Containers", "Logs", "Saved Application State", "HTTPStorages", "WebKit"
    ]
    private let home: URL
    private let roots: [URL]
    private let lastOpened: @Sendable (URL) -> Date?
    private let dateAdded: @Sendable (URL) -> Date?
    private let isRunning: @Sendable (URL, String) -> Bool
    private let registeredApps: @Sendable (String) -> [URL]

    public init(home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        let home = home.resolvingSymlinksInPath()
        self.init(home: home, roots: InstalledApp.standardFolders(home: home), lastOpened: Self.spotlightLastOpened,
                  dateAdded: Self.addedToDirectory, isRunning: Self.running,
                  registeredApps: { NSWorkspace.shared.urlsForApplications(withBundleIdentifier: $0) })
    }

    init(home: URL, roots: [URL], lastOpened: @escaping @Sendable (URL) -> Date?,
         dateAdded: @escaping @Sendable (URL) -> Date?, isRunning: @escaping @Sendable (URL, String) -> Bool,
         registeredApps: @escaping @Sendable (String) -> [URL]) {
        self.home = home
        self.roots = roots
        self.lastOpened = lastOpened
        self.dateAdded = dateAdded
        self.isRunning = isRunning
        self.registeredApps = registeredApps
    }

    @concurrent
    public func find(now: Date = Date()) async -> [UnusedApp] {
        (try? withoutDatalessMaterialization {
            let inventory = inventory()
            var found: [UnusedApp] = []
            for record in inventory.apps {
                guard !Task.isCancelled else { return [] }
                let offer = record.offer
                guard Self.isThirdParty(offer.bundleIdentifier),
                      !isRunning(offer.url, offer.bundleIdentifier),
                      let dates = unusedDates(offer.url, now: now),
                      let bytes = AppFiles.allocatedBytes(offer.url, identity: offer.identity) else { continue }
                let app = UnusedApp(name: record.name, version: record.version, allocatedBytes: bytes,
                                    lastOpened: dates.opened, dateAdded: dates.added,
                                    data: appData(for: offer, inventory: inventory), offer: offer)
                if app.totalAllocatedBytes >= Self.minimumAllocatedBytes { found.append(app) }
            }
            let stillClosed = found.filter { !Task.isCancelled && !isRunning($0.url, $0.bundleIdentifier) }
            return Task.isCancelled ? [] : stillClosed.sorted {
                $0.totalAllocatedBytes == $1.totalAllocatedBytes ? $0.id < $1.id : $0.totalAllocatedBytes > $1.totalAllocatedBytes
            }
        }) ?? []
    }

    func canMoveApp(_ request: FolderTrashRequest, offer: InstalledAppOffer, now: Date) -> Bool {
        (try? withoutDatalessMaterialization {
            guard request.url.isFileURL, request.url.host?.isEmpty != false, request.url.path == offer.url.path,
                  request.project == nil, request.expectedStamp == nil,
                  matches(request, identity: offer.identity),
                  stillUnused(offer, now: now), meetsMinimum(offer) else { return false }
            return stillUnused(offer, now: now)
        }) == true
    }

    func isAtOfferedLocation(_ offer: InstalledAppOffer) -> Bool {
        (try? withoutDatalessMaterialization {
            location(of: offer.url) == offer.location
                && AppFiles.localDirectory(offer.url, on: dev_t(offer.location.root.device)).map(AppFileIdentity.init) == offer.identity
        }) == true
    }

    func canMoveData(_ request: FolderTrashRequest, offer: InstalledAppDataOffer, items: [FolderTrashItem], now: Date) -> Bool {
        (try? withoutDatalessMaterialization {
            let app = offer.app
            guard request.url.path == offer.url.path, request.project == nil, matches(request, identity: offer.identity),
                  Self.isThirdParty(app.bundleIdentifier) else { return false }
            let inventory = inventory()
            guard inventory.complete, isDataMatch(offer.url, for: app, inventory: inventory),
                  AppFiles.allocatedBytes(offer.url, identity: offer.identity) != nil else { return false }
            let copies = inventory.copies(of: app.bundleIdentifier)
            let reviewedApp = items.first { $0.originalPath == app.url.path }
            if let reviewedApp {
                guard reviewedApp.status == .trashed, reviewedApp.appRestore?.offer == app, copies.isEmpty,
                      let trashPath = reviewedApp.trashPath,
                      AppFiles.metadata(URL(fileURLWithPath: trashPath)).map(AppFileIdentity.init) == app.identity,
                      AppFiles.metadata(app.url) == nil, errno == ENOENT else { return false }
            } else {
                guard copies == [app], meetsMinimum(app, inventory: inventory),
                      stillUnused(app, now: now) else { return false }
            }
            return !hasRegisteredCopy(of: app, excluding: reviewedApp?.trashPath)
                && !Task.isCancelled && !isRunning(app.url, app.bundleIdentifier)
                && dataIdentity(at: offer.url) == offer.identity
        }) == true
    }

    func restoreApp(_ offer: InstalledAppOffer, item: FolderTrashItem, from source: URL, to destination: URL,
                    trashDirectory: URL?) -> Bool {
        (try? withoutDatalessMaterialization {
            let trash = trashDirectory ?? (try? FileManager.default.url(
                for: .trashDirectory, in: .userDomainMask, appropriateFor: destination.deletingLastPathComponent(), create: false))
            guard !Task.isCancelled, destination.path == offer.url.path, Self.isThirdParty(offer.bundleIdentifier),
                  item.device == offer.identity.device, item.inode == offer.identity.inode,
                  location(of: destination) == offer.location,
                  let trash, AppFiles.isRealPath(trash), source.deletingLastPathComponent().path == trash.path,
                  AppFiles.isRealPath(source),
                  let sourceInfo = AppFiles.metadata(source), sourceInfo.st_mode & S_IFMT == S_IFDIR,
                  AppFileIdentity(sourceInfo) == offer.identity,
                  AppFiles.bundleInfo(source, matching: sourceInfo)?["CFBundleIdentifier"] as? String == offer.bundleIdentifier
            else { return false }

            let trashParent = open(trash.path, O_SEARCH | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard trashParent >= 0 else { return false }
            defer { close(trashParent) }
            let parent = open(destination.deletingLastPathComponent().path, O_SEARCH | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard parent >= 0 else { return false }
            defer { close(parent) }
            var info = stat()
            guard fstat(parent, &info) == 0, AppFileIdentity(info) == offer.location.parent,
                  location(of: destination) == offer.location,
                  fstatat(trashParent, source.lastPathComponent, &info, AT_SYMLINK_NOFOLLOW) == 0,
                  AppFileIdentity(info) == offer.identity, !Task.isCancelled else { return false }
            // Same-volume, exclusive rename also refuses a dangling symlink or a destination created during Restore.
            return renameatx_np(trashParent, source.lastPathComponent, parent, destination.lastPathComponent, UInt32(RENAME_EXCL)) == 0
        }) == true
    }

    private func meetsMinimum(_ app: InstalledAppOffer, inventory: Inventory? = nil) -> Bool {
        guard let bytes = AppFiles.allocatedBytes(app.url, identity: app.identity) else { return false }
        if bytes >= Self.minimumAllocatedBytes { return true }
        return bytes + appData(for: app, inventory: inventory ?? self.inventory()).reduce(0) { $0 + $1.allocatedBytes }
            >= Self.minimumAllocatedBytes
    }

    private func stillUnused(_ offer: InstalledAppOffer, now: Date) -> Bool {
        guard !Task.isCancelled, Self.isThirdParty(offer.bundleIdentifier),
              unusedDates(offer.url, now: now) != nil,
              let record = try? record(at: offer.url), record.offer == offer,
              !isRunning(offer.url, offer.bundleIdentifier) else { return false }
        return !Task.isCancelled && location(of: offer.url) == offer.location
            && AppFiles.metadata(offer.url).map(AppFileIdentity.init) == offer.identity
    }

    private func matches(_ request: FolderTrashRequest, identity: AppFileIdentity) -> Bool {
        request.device == identity.device && request.inode == identity.inode
    }

    private func unusedDates(_ url: URL, now: Date) -> (opened: Date?, added: Date?)? {
        let opened = lastOpened(url)
        let added = dateAdded(url)
        guard let known = opened ?? added, now.timeIntervalSince(known) >= Self.minimumAge else { return nil }
        return (opened, added)
    }

    private static func spotlightLastOpened(_ url: URL) -> Date? {
        guard let item = MDItemCreateWithURL(kCFAllocatorDefault, url as CFURL) else { return nil }
        return MDItemCopyAttribute(item, kMDItemLastUsedDate) as? Date
    }

    private static func addedToDirectory(_ url: URL) -> Date? {
        try? URL(fileURLWithPath: url.path).resourceValues(forKeys: [.addedToDirectoryDateKey]).addedToDirectoryDate
    }

    private static func running(_ url: URL, _ identifier: String) -> Bool {
        NSWorkspace.shared.runningApplications.contains {
            $0.bundleIdentifier?.caseInsensitiveCompare(identifier) == .orderedSame || $0.bundleURL?.path == url.path
        }
    }

    private static func isThirdParty(_ identifier: String) -> Bool {
        let lower = identifier.lowercased()
        return !lower.hasPrefix("com.apple.") && !ownIdentifiers.contains(lower)
    }

    private struct AppRecord {
        let offer: InstalledAppOffer
        let name: String
        let version: String?
    }

    private enum InventoryError: Error { case unreadableBundle }

    private struct Inventory {
        var apps: [AppRecord] = []
        var complete = true

        func copies(of identifier: String) -> [InstalledAppOffer] {
            apps.map(\.offer).filter { $0.bundleIdentifier.caseInsensitiveCompare(identifier) == .orderedSame }
        }
    }

    private func inventory() -> Inventory {
        var found = Inventory()
        var paths: Set<String> = []
        var remaining = Self.inventoryLimit
        func look(in folder: URL, on device: dev_t, oneLevelLeft: Bool) {
            var unread = false
            guard let items = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil,
                options: [.skipsSubdirectoryDescendants], errorHandler: { _, _ in unread = true; return false })
            else { found.complete = false; return }
            for case let url as URL in items {
                guard remaining > 0, !Task.isCancelled else { found.complete = false; return }
                remaining -= 1
                guard let info = AppFiles.metadata(url) else { found.complete = false; continue }
                guard info.st_mode & S_IFMT == S_IFDIR, info.st_dev == device else { continue }
                guard AppFiles.isLocal(info, on: device) else { found.complete = false; continue }
                if url.pathExtension.lowercased() == "app" {
                    guard paths.insert(url.path).inserted else { continue }
                    do {
                        if let app = try record(at: url) { found.apps.append(app) }
                    } catch {
                        found.complete = false
                    }
                } else if oneLevelLeft {
                    guard let plain = AppFiles.plainDirectory(url, on: device) else { found.complete = false; continue }
                    if plain { look(in: url, on: device, oneLevelLeft: false) }
                }
            }
            if unread { found.complete = false }
        }
        for root in roots where !AppFiles.isSystemPath(root) {
            guard let info = rootInfo(root) else {
                if AppFiles.metadata(root) != nil || errno != ENOENT { found.complete = false }
                continue
            }
            look(in: root, on: info.st_dev, oneLevelLeft: true)
        }
        return found
    }

    private func rootInfo(_ root: URL) -> stat? {
        guard let parent = AppFiles.metadata(root.deletingLastPathComponent()) else { return nil }
        return AppFiles.localDirectory(root, on: parent.st_dev)
    }

    /// Only a direct child or a child of one ordinary directory below a configured root.
    /// Also works when the bundle is in Trash and its original path is vacant.
    private func location(of url: URL) -> InstalledAppLocation? {
        guard url.isFileURL, url.pathExtension.lowercased() == "app", !AppFiles.isSystemPath(url),
              url.path == url.roomLexicallyNormalized.path else { return nil }
        let parent = url.deletingLastPathComponent()
        for root in roots where parent.path == root.path || parent.deletingLastPathComponent().path == root.path {
            guard let rootInfo = rootInfo(root), let parentInfo = AppFiles.localDirectory(parent, on: rootInfo.st_dev),
                  parent.path == root.path || AppFiles.plainDirectory(parent, on: rootInfo.st_dev) == true else { continue }
            return InstalledAppLocation(root: AppFileIdentity(rootInfo), parent: AppFileIdentity(parentInfo))
        }
        return nil
    }

    private func record(at url: URL) throws -> AppRecord? {
        guard let location = location(of: url),
              let info = AppFiles.localDirectory(url, on: dev_t(location.root.device)),
              let values = try? url.resourceValues(forKeys: [.isAliasFileKey]), let alias = values.isAliasFile else {
            throw InventoryError.unreadableBundle
        }
        guard !alias else { return nil }
        guard let plist = AppFiles.bundleInfo(url, matching: info) else { throw InventoryError.unreadableBundle }
        guard let identifier = plist["CFBundleIdentifier"] as? String, Self.validIdentifier(identifier),
              (plist["CFBundlePackageType"] as? String).map({ $0 == "APPL" }) ?? true else { return nil }
        let name = (plist["CFBundleDisplayName"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            ?? (plist["CFBundleName"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            ?? url.deletingPathExtension().lastPathComponent
        let offer = InstalledAppOffer(url: url, bundleIdentifier: identifier, identity: AppFileIdentity(info), location: location)
        return AppRecord(offer: offer, name: name, version: plist["CFBundleShortVersionString"] as? String ?? plist["CFBundleVersion"] as? String)
    }

    private static func validIdentifier(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count <= 240
            && value.split(separator: ".", omittingEmptySubsequences: false).allSatisfy { !$0.isEmpty }
            && value.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "-" || $0 == "_") }
    }

    private func appData(for app: InstalledAppOffer, inventory: Inventory) -> [UnusedAppData] {
        guard inventory.complete, inventory.copies(of: app.bundleIdentifier) == [app],
              !hasRegisteredCopy(of: app) else { return [] }
        return Self.sections.flatMap { section in
            let parent = home.appendingPathComponent("Library/\(section)", isDirectory: true)
            return dataNames(for: app.bundleIdentifier, in: section).compactMap { name -> UnusedAppData? in
                let url = parent.appendingPathComponent(name)
                guard !Task.isCancelled, isDataMatch(url, for: app, inventory: inventory),
                      let identity = dataIdentity(at: url),
                      let bytes = AppFiles.allocatedBytes(url, identity: identity) else { return nil }
                let mode = AppFiles.metadata(url)?.st_mode ?? 0
                let dataURL = URL(fileURLWithPath: url.path, isDirectory: mode & S_IFMT == S_IFDIR)
                return UnusedAppData(allocatedBytes: bytes, offer: .init(app: app, url: dataURL, identity: identity))
            }
        }
    }

    private func hasRegisteredCopy(of app: InstalledAppOffer, excluding trashPath: String? = nil) -> Bool {
        registeredApps(app.bundleIdentifier).contains { $0.path != app.url.path && $0.path != trashPath }
    }

    private func isDataMatch(_ url: URL, for app: InstalledAppOffer, inventory: Inventory) -> Bool {
        let parent = url.deletingLastPathComponent()
        let section = parent.lastPathComponent
        let name = url.lastPathComponent
        guard Self.sections.contains(section),
              parent.path == home.appendingPathComponent("Library/\(section)", isDirectory: true).path,
              dataNames(for: app.bundleIdentifier, in: section).contains(name),
              name == app.bundleIdentifier || inventory.copies(of: name).isEmpty,
              let homeInfo = AppFiles.metadata(home), AppFiles.localDirectory(parent, on: homeInfo.st_dev) != nil,
              let entries = FileManager.default.enumerator(at: parent, includingPropertiesForKeys: nil,
                                                           options: [.skipsSubdirectoryDescendants]) else { return false }
        // Look at the actual directory entry. A lookup using different case can succeed on APFS.
        for (index, entry) in entries.enumerated() {
            guard index < Self.inventoryLimit, !Task.isCancelled else { return false }
            if (entry as? URL)?.lastPathComponent == name { return true }
        }
        return false
    }

    private func dataNames(for identifier: String, in section: String) -> [String] {
        switch section {
        case "Preferences": [identifier, identifier + ".plist"]
        case "Saved Application State": [identifier, identifier + ".savedState"]
        default: [identifier]
        }
    }

    private func dataIdentity(at url: URL) -> AppFileIdentity? {
        guard let homeInfo = AppFiles.metadata(home), let data = AppFiles.metadata(url),
              AppFiles.isLocal(data, on: homeInfo.st_dev), AppFiles.isRealPath(url),
              (data.st_mode & S_IFMT == S_IFDIR || data.st_mode & S_IFMT == S_IFREG),
              (try? url.resourceValues(forKeys: [.isAliasFileKey]).isAliasFile) == false else { return nil }
        return AppFileIdentity(data)
    }
}
#endif
