import Darwin
import Foundation

/// An installer that has sat in Downloads for a while. Most can be fetched again; Room only lists them.
public struct OldInstaller: Equatable, Sendable {
    public let url: URL
    public let bytes: Int64
    public let fileCount: Int
    /// The latest of when it was made, changed or put in the folder.
    public let changedAt: Date

    public init(url: URL, bytes: Int64, changedAt: Date, fileCount: Int = 1) {
        self.url = url; self.bytes = bytes; self.changedAt = changedAt; self.fileCount = fileCount
    }
}

/// Finds installers by their kind, size and age. Reads names, dates and sizes, never contents, and moves nothing.
public enum OldInstallerFinder {
    // Not "iso" or "zip": those are as often someone's own backup or archive.
    public static let extensions: Set<String> = ["dmg", "pkg", "mpkg", "xip"]
    public static let smallest: Int64 = 10_000_000
    public static let minimumAge: TimeInterval = 30 * 86_400

    private static let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .contentModificationDateKey,
                                                 .creationDateKey, .addedToDirectoryDateKey, .totalFileAllocatedSizeKey]

    /// Looks in each folder and in the folders straight inside it. Largest first.
    public static func find(in folders: [URL], now: Date, mostLookedAt: Int = 4_000) -> [OldInstaller] {
        let found: [OldInstaller] = candidates(in: folders, mostLookedAt: mostLookedAt).compactMap { item in
            guard !Task.isCancelled, let values = try? item.resourceValues(forKeys: Set(keys)),
                  let changed = changed(values), now.timeIntervalSince(changed) >= minimumAge else { return nil }
            let (bytes, files) = values.isDirectory == true ? size(of: item) : (Int64(values.totalFileAllocatedSize ?? 0), 1)
            return bytes >= smallest ? OldInstaller(url: item, bytes: bytes, changedAt: changed, fileCount: files) : nil
        }
        return found.sorted { $0.bytes == $1.bytes ? $0.url.path < $1.url.path : $0.bytes > $1.bytes }
    }

    /// Bounded shallow discovery. Sort sizes packages separately with its shared observation budget.
    package static func candidates(in folders: [URL], mostLookedAt: Int = 4_000) -> [URL] {
        var found: [URL] = []
        var looked = 0
        func look(_ folder: URL, deeper: Bool) {
            var info = stat()
            var parent = stat()
            guard !Task.isCancelled, looked < mostLookedAt, lstat(folder.path, &info) == 0,
                  info.st_mode & S_IFMT == S_IFDIR, info.st_flags & UInt32(SF_DATALESS) == 0,
                  lstat(folder.deletingLastPathComponent().path, &parent) == 0, parent.st_dev == info.st_dev,
                  let items = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: keys,
                      options: [.skipsHiddenFiles, .skipsSubdirectoryDescendants]) else { return }
            // Everything right here is seen before any folder is entered, so a crowded one can't use up the budget.
            var inside: [URL] = []
            for case let item as URL in items {
                looked += 1
                guard looked <= mostLookedAt, !Task.isCancelled else { return }
                guard let values = try? item.resourceValues(forKeys: Set(keys)), values.isSymbolicLink != true else { continue }
                if extensions.contains(item.pathExtension.lowercased()) {
                    found.append(item)
                } else if deeper, values.isDirectory == true {
                    inside.append(item)
                }
            }
            for folder in inside { look(folder, deeper: false) }
        }
        for folder in folders { look(folder, deeper: true) }
        return found
    }

    /// Asked again just before it moves: whatever sits at this path now must itself have sat unchanged.
    public static func isStillOld(_ url: URL, now: Date) -> Bool {
        // A new URL, so nothing read at the check is answered from its cache.
        let fresh = URL(fileURLWithPath: url.path)
        guard extensions.contains(fresh.pathExtension.lowercased()),
              let values = try? fresh.resourceValues(forKeys: Set(keys)), values.isSymbolicLink != true,
              let changed = changed(values) else { return false }
        return now.timeIntervalSince(changed) >= minimumAge
    }

    private static func changed(_ values: URLResourceValues) -> Date? {
        [values.contentModificationDate, values.creationDate, values.addedToDirectoryDate].compactMap { $0 }.max()
    }

    /// An installer package can be a folder.
    private static func size(of folder: URL) -> (Int64, Int) {
        let keys: Set<URLResourceKey> = [.totalFileAllocatedSizeKey, .isRegularFileKey]
        guard let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: Array(keys))
        else { return (0, 0) }
        var total: Int64 = 0
        var files = 0
        for case let item as URL in walker {
            guard !Task.isCancelled else { return (0, 0) }
            guard let values = try? item.resourceValues(forKeys: keys) else { continue }
            total += Int64(values.totalFileAllocatedSize ?? 0)
            if values.isRegularFile == true { files += 1 }
        }
        return (total, files)
    }
}
