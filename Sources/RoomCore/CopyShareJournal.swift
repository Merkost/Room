#if !ROOM_APP_STORE
import Darwin
import Foundation

/// Room's note of each private staging folder while a file is being shared. A share that a crash or power loss
/// interrupts leaves one hidden folder beside the file. The next launch clears it only when the file inside is
/// byte for byte the file at the reviewed path, so whichever copy remains is the same content. Anything else stays.
package struct CopyShareJournal: Sendable {
    package let file: URL
    private static let lock = NSLock()
    static let prefix = ".room-share-"

    struct Entry: Codable, Equatable {
        let staging: String
        let path: String
    }

    package init(records: URL) {
        file = records.appendingPathComponent("share-staging.json")
    }

    func add(staging: URL, path: URL) {
        update { $0.append(Entry(staging: staging.path, path: path.path)) }
    }

    func remove(staging: URL) {
        update { $0.removeAll { $0.staging == staging.path } }
    }

    var entries: [Entry] {
        Self.lock.withLock { read() }
    }

    /// Clears what interrupted shares left. Returns the staging folders it had to keep because their file differs
    /// from the one at the path, or could not be checked.
    @discardableResult package func sweep() -> [URL] {
        Self.lock.withLock {
            var kept: [Entry] = []
            for entry in read() where !clear(entry) { kept.append(entry) }
            write(kept)
            return kept.map { URL(fileURLWithPath: $0.staging, isDirectory: true) }
        }
    }

    // MARK: - Private

    private func update(_ change: (inout [Entry]) -> Void) {
        Self.lock.withLock {
            var all = read()
            change(&all)
            write(all)
        }
    }

    private func read() -> [Entry] {
        guard let data = try? Data(contentsOf: file) else { return [] }
        return (try? JSONDecoder().decode([Entry].self, from: data)) ?? []
    }

    private func write(_ all: [Entry]) {
        if all.isEmpty { try? FileManager.default.removeItem(at: file); return }
        guard let data = try? JSONEncoder().encode(all) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
    }

    /// True when nothing of this entry remains to look after.
    private func clear(_ entry: Entry) -> Bool {
        let staging = URL(fileURLWithPath: entry.staging, isDirectory: true).roomWithoutSystemAliases
        let target = URL(fileURLWithPath: entry.path).roomWithoutSystemAliases
        let name = target.lastPathComponent
        // Only a folder Room names, beside the file it was sharing.
        guard staging.lastPathComponent.hasPrefix(Self.prefix),
              staging.deletingLastPathComponent().path == target.deletingLastPathComponent().path else { return false }
        let parent = open(staging.deletingLastPathComponent().path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard parent >= 0 else { return errno == ENOENT }
        defer { close(parent) }
        var folder = stat()
        guard fstatat(parent, staging.lastPathComponent, &folder, AT_SYMLINK_NOFOLLOW) == 0 else { return errno == ENOENT }
        guard folder.st_mode & S_IFMT == S_IFDIR, folder.st_uid == geteuid() else { return false }
        let directory = openat(parent, staging.lastPathComponent, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard directory >= 0 else { return false }
        defer { close(directory) }
        guard let inside = try? FileManager.default.contentsOfDirectory(atPath: staging.path) else { return false }
        if inside == [name] {
            guard removeIfSame(name, in: directory, as: parent) else { return false }
        } else if !inside.isEmpty {
            return false
        }
        return unlinkat(parent, staging.lastPathComponent, AT_REMOVEDIR) == 0
    }

    private func removeIfSame(_ name: String, in directory: Int32, as parent: Int32) -> Bool {
        let flags = O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC
        let staged = openat(directory, name, flags)
        guard staged >= 0 else { return false }
        defer { close(staged) }
        let visible = openat(parent, name, flags)
        guard visible >= 0 else { return false }
        defer { close(visible) }
        var a = stat(), b = stat()
        guard fstat(staged, &a) == 0, fstat(visible, &b) == 0,
              a.st_mode & S_IFMT == S_IFREG, b.st_mode & S_IFMT == S_IFREG,
              a.st_nlink == 1, a.st_ino != b.st_ino, a.st_size == b.st_size,
              same(staged, visible, count: Int64(a.st_size)) else { return false }
        var now = stat()
        guard fstatat(directory, name, &now, AT_SYMLINK_NOFOLLOW) == 0, now.st_ino == a.st_ino, now.st_dev == a.st_dev
        else { return false }
        return unlinkat(directory, name, 0) == 0
    }

    private func same(_ lhs: Int32, _ rhs: Int32, count: Int64) -> Bool {
        let capacity = max(1, min(256 * 1024, Int(count)))
        var a = [UInt8](repeating: 0, count: capacity)
        var b = a
        var offset: Int64 = 0
        while offset < count {
            let amount = min(capacity, Int(count - offset))
            guard pread(lhs, &a, amount, offset) == amount, pread(rhs, &b, amount, offset) == amount,
                  memcmp(&a, &b, amount) == 0 else { return false }
            offset += Int64(amount)
        }
        return true
    }
}
#endif
