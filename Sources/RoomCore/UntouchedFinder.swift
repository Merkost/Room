import Foundation

/// A large file or folder of the person's own that nothing has changed in for months.
public struct UntouchedItem: Equatable, Sendable, Identifiable {
    public var id: String { url.path }
    public let url: URL
    public let bytes: Int64
    /// The latest change to it or to anything inside it.
    public let changedAt: Date
    public let isDirectory: Bool
    public let fileCount: Int
    /// The kind most of it is, as the home map counted it.
    public let kind: String?

    public init(url: URL, bytes: Int64, changedAt: Date, isDirectory: Bool, fileCount: Int = 1, kind: String? = nil) {
        self.url = url; self.bytes = bytes; self.changedAt = changedAt; self.isDirectory = isDirectory
        self.fileCount = fileCount; self.kind = kind
    }
}

/// Finds them in the saved home map, then reads dates on disk. It never opens a file and moves nothing.
///
/// "Untouched" means unchanged: macOS keeps no usable record of when most files were last opened.
public enum UntouchedFinder {
    /// Only where people keep their own files. Library, hidden folders and code live elsewhere and have their own rules.
    public static let places = ["Desktop", "Documents", "Downloads", "Movies", "Music", "Pictures"]
    public static let smallest: Int64 = 200_000_000
    public static let minimumAge: TimeInterval = 90 * 86_400
    public static let mostListed = 40

    private static let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .contentModificationDateKey,
                                                    .creationDateKey, .addedToDirectoryDateKey]
    /// Signs that a folder is someone's project: source code is never offered.
    private static let projectNames: Set<String> = [".git", "package.json", "package.swift", "cargo.toml", "pyproject.toml",
                                                    "build.gradle", "build.gradle.kts", "go.mod", "pubspec.yaml", "pom.xml"]
    private static let projectExtensions: Set<String> = ["xcodeproj", "xcworkspace", "sln"]
    private static let packageExtensions: Set<String> = ["app", "bundle", "framework", "plugin", "kext"]
    /// Written by Finder just from looking at a folder.
    private static let ignoredNames: Set<String> = [".ds_store", ".localized", "icon\r"]

    /// `excluding` holds paths already listed elsewhere, so nothing is offered twice. Largest first.
    public static func find(in tree: RoomTreeNode, root: URL, excluding: Set<String> = [], now: Date,
                            mostRead: Int = 50_000, smallest: Int64 = Self.smallest, mostListed: Int = Self.mostListed,
                            requireRealPaths: Bool = false) -> [UntouchedItem] {
        var found: [UntouchedItem] = []
        func visit(_ node: RoomTreeNode) {
            guard node.allocatedBytes >= smallest, !Task.isCancelled, !node.name.hasPrefix(".") else { return }
            let url = root.appendingPathComponent(node.relativePath, isDirectory: node.isDirectory)
            let path = url.path
            guard !isKept(node.name), !excluding.contains(where: { $0 == path || path.hasPrefix($0 + "/") }) else { return }
            if requireRealPaths, url.resolvingSymlinksInPath().path != path { return }
            let holdsListed = excluding.contains { $0.hasPrefix(path + "/") }
            switch look(at: url, now: now, mostRead: mostRead) {
            case .project: return
            case .untouched(let date) where !holdsListed && !node.isPartial:
                found.append(UntouchedItem(url: url, bytes: node.allocatedBytes, changedAt: date,
                                           isDirectory: node.isDirectory, fileCount: node.fileCount,
                                           kind: node.kindBytes.max { $0.value == $1.value ? $0.key > $1.key : $0.value < $1.value }?.key))
            case .untouched, .recent: node.children.forEach(visit)
            }
        }
        for name in places { tree.children.first { $0.name == name }?.children.forEach(visit) }
        return Array(found.sorted { $0.bytes == $1.bytes ? $0.id < $1.id : $0.bytes > $1.bytes }.prefix(mostListed))
    }

    /// Asked again just before it moves.
    public static func isStillUntouched(_ url: URL, now: Date) -> Bool {
        // A new URL, so nothing read at the search is answered from its cache.
        if isKept(url.lastPathComponent) { return false }
        if case .untouched = look(at: URL(fileURLWithPath: url.path), now: now, mostRead: 50_000) { return true }
        return false
    }

    private enum Look { case untouched(Date), recent, project }

    /// Media libraries and apps are one thing to the person, however many files they hold.
    private static func isKept(_ name: String) -> Bool {
        let ext = (name as NSString).pathExtension.lowercased()
        return FolderTrashEngine.libraryExtensions.contains(ext) || packageExtensions.contains(ext)
    }

    private static func look(at url: URL, now: Date, mostRead: Int) -> Look {
        guard let values = try? url.resourceValues(forKeys: keys), values.isSymbolicLink != true,
              var newest = [values.creationDate, values.addedToDirectoryDate,
                            values.isDirectory == true ? nil : values.contentModificationDate].compactMap({ $0 }).max()
        else { return .recent }
        guard values.isDirectory == true else { return isOld(newest, now) ? .untouched(newest) : .recent }
        let own = (try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []
        if own.contains(where: isProjectSign) { return .project }
        guard isOld(newest, now) else { return .recent }
        var unread = false
        guard let walker = FileManager.default.enumerator(at: url, includingPropertiesForKeys: Array(keys),
                                                          errorHandler: { _, _ in unread = true; return true })
        else { return .recent }
        var seen = 0
        for case let item as URL in walker {
            seen += 1
            let name = item.lastPathComponent
            // A library, an app or a project inside means the folder can't be judged as one thing.
            guard seen <= mostRead, !Task.isCancelled, !isProjectSign(name), !isKept(name) else { return .recent }
            if ignoredNames.contains(name.lowercased()) { continue }
            guard let inside = try? item.resourceValues(forKeys: keys) else { return .recent }
            // A folder's own date changes when Finder only looks at it, so the files inside speak for it.
            if inside.isDirectory == true { continue }
            guard let date = [inside.contentModificationDate, inside.creationDate].compactMap({ $0 }).max(),
                  isOld(date, now) else { return .recent }
            newest = max(newest, date)
        }
        return unread || seen == 0 ? .recent : .untouched(newest)
    }

    private static func isOld(_ date: Date, _ now: Date) -> Bool { now.timeIntervalSince(date) >= minimumAge }

    private static func isProjectSign(_ name: String) -> Bool {
        projectNames.contains(name.lowercased()) || projectExtensions.contains((name as NSString).pathExtension.lowercased())
    }
}
