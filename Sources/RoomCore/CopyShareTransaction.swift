#if !ROOM_APP_STORE
import Darwin
import Foundation

/// The only place a reviewed path changes. All names used by *at calls are single
/// components under pinned directories. Nothing is ever unlinked at the user's path.
enum CopyShareTransaction {
    enum Outcome {
        case shared
        case skipped
        case recover(URL)
    }

    static func perform(_ pair: CopySharePlan.Pair, stop: DeveloperProjectScanner.StopFlag,
                        swap: (Int32, Int32, String) -> Bool = { from, to, name in
                            renameatx_np(from, name, to, name, UInt32(RENAME_SWAP)) == 0
                        },
                        journal: CopyShareJournal? = nil,
                        authorize: () -> Bool) -> Outcome {
        let source = pair.source
        let file = pair.file
        guard source.url != file.url, source.stamp.device == file.stamp.device,
              source.stamp.inode != file.stamp.inode, source.logicalBytes == file.logicalBytes,
              file.logicalBytes > 0, pair.bytes > 0, !stop.isStopped else { return .skipped }

        let parentURL = file.url.roomWithoutSystemAliases.deletingLastPathComponent()
        let name = file.url.lastPathComponent
        let parent = open(parentURL.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard parent >= 0 else { return .skipped }
        defer { close(parent) }
        guard let folder = status(parent), folder.st_uid == geteuid(), folder.st_mode & 0o022 == 0 else { return .skipped }

        let flags = O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC
        let input = open(source.url.roomWithoutSystemAliases.path, flags | O_SHLOCK)
        guard input >= 0 else { return .skipped }
        defer { close(input) }
        let original = openat(parent, name, flags | O_EXLOCK)
        guard original >= 0 else { return .skipped }
        defer { close(original) }

        func current() -> Bool {
            guard let first = status(input), source.sharingMatch(first),
                  let next = status(original), file.sharingMatch(next),
                  let visible = readSortStat(file.url.roomWithoutSystemAliases.path), file.sharingMatch(visible),
                  let kept = readSortStat(source.url.roomWithoutSystemAliases.path), source.sharingMatch(kept),
                  let directory = readSortStat(parentURL.path), sameID(folder, directory) else { return false }
            return at(parent, name, matches: next)
        }
        guard current(), let storage = CopyShareStorage(input),
              let target = CopyShareStorage(original), target.canReplace(file),
              target.privateBytes == pair.bytes, storage.cloneID != target.cloneID,
              let metadata = CopyShareMetadata(original), CopyShareMetadata(input) == metadata,
              let dates = CopyShareDates(original),
              equalBytes(input, original, count: file.logicalBytes, stop: stop),
              !stop.isStopped, current() else { return .skipped }

        // A process interruption leaves either the verified clone or the original at
        // the reviewed path. The other file remains in this private sibling folder.
        let stagingName = CopyShareJournal.prefix + UUID().uuidString
        let stagingURL = parentURL.appendingPathComponent(stagingName, isDirectory: true)
        // Noted before the folder exists, and dropped once it is gone, so a crash in between leaves a trail.
        if let journal, !journal.add(staging: stagingURL, path: parentURL.appendingPathComponent(name)) { return .skipped }
        defer {
            var left = stat()
            if fstatat(parent, stagingName, &left, AT_SYMLINK_NOFOLLOW) != 0 { journal?.remove(staging: stagingURL) }
        }
        guard mkdirat(parent, stagingName, 0o700) == 0 else { return .skipped }
        var directory = stat()
        guard fstatat(parent, stagingName, &directory, AT_SYMLINK_NOFOLLOW) == 0,
              directory.st_mode & S_IFMT == S_IFDIR, directory.st_uid == geteuid() else { return .skipped }
        defer {
            if at(parent, stagingName, matches: directory) { _ = unlinkat(parent, stagingName, AT_REMOVEDIR) }
        }
        let staging = openat(parent, stagingName, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard staging >= 0 else { return .skipped }
        defer { close(staging) }
        guard let opened = status(staging), sameID(directory, opened), opened.st_mode & 0o077 == 0 else { return .skipped }
        let fallback = parentURL.appendingPathComponent(stagingName, isDirectory: true).appendingPathComponent(name)
        guard fclonefileat(input, staging, name, UInt32(CLONE_ACL)) == 0 else { return .skipped }
        let clone = openat(staging, name, flags | O_EXLOCK)
        guard clone >= 0 else { return .recover(fallback) }
        defer { close(clone) }
        guard let created = status(clone), let previous = status(original),
              !sameID(created, previous), created.st_nlink == 1 else { return .recover(fallback) }

        func sharesStorage() -> Bool {
            guard let live = CopyShareStorage(clone), let kept = CopyShareStorage(input) else { return false }
            return live.references > 1 && live.privateBytes == 0 && live.cloneID == storage.cloneID
                && kept.cloneID == live.cloneID && kept.references > 1
        }
        func discardClone() -> Outcome {
            guard sharesStorage(), CopyShareMetadata(clone) == metadata,
                  at(staging, name, matches: created), unlinkat(staging, name, 0) == 0 else { return .recover(fallback) }
            return .skipped
        }
        func exchanged() -> Bool {
            guard let live = readSortStat(parentURL.path), sameID(live, folder),
                  at(parent, stagingName, matches: directory) else { return false }
            return at(parent, name, matches: created) && at(staging, name, matches: previous)
        }
        guard CopyShareMetadata(clone) == metadata, sharesStorage(),
              equalBytes(clone, original, count: file.logicalBytes, stop: stop),
              dates.apply(to: clone), !stop.isStopped, authorize(),
              CopyShareStorage(original) == target, sharesStorage(), dates.stillMatches(clone),
              at(staging, name, matches: created), at(parent, stagingName, matches: directory),
              // Last, so a save that lands at the path has the smallest window before the exchange.
              !stop.isStopped, current(), swap(staging, parent, name) else { return discardClone() }

        // rename changes ctime. Check the old and new descriptors, independent IDs,
        // original modification/creation dates and both data forks before retiring the old inode.
        guard exchanged(),
              let visible = readSortStat(file.url.roomWithoutSystemAliases.path), sameID(visible, created),
              let staged = status(original), staged.st_nlink == 1, staged.st_size == file.logicalBytes,
              visible.st_nlink == 1, visible.st_size == file.logicalBytes,
              let keeper = status(input), source.sharingMatch(keeper), sharesStorage(),
              CopyShareMetadata(clone) == metadata, CopyShareMetadata(original) == metadata,
              dates.stillMatches(clone), dates.stillMatches(original),
              equalBytes(clone, original, count: file.logicalBytes, stop: stop),
              let old = status(original), FileIdentity(old) == FileIdentity(staged), old.st_nlink == 1,
              let new = status(clone), FileIdentity(new) == FileIdentity(visible), new.st_nlink == 1,
              CopyShareStorage(original) == target, sharesStorage(), exchanged(),
              !stop.isStopped, unlinkat(staging, name, 0) == 0 else {
            // Never overwrite an unexpected replacement or discard a modified clone.
            guard dates.stillMatches(clone), sharesStorage(), CopyShareMetadata(clone) == metadata,
                  exchanged(), swap(staging, parent, name), at(parent, name, matches: previous)
            else { return .recover(fallback) }
            return discardClone()
        }
        return .shared
    }

    private static func status(_ fd: Int32) -> stat? {
        var info = stat()
        return fstat(fd, &info) == 0 ? info : nil
    }

    private static func sameID(_ lhs: stat, _ rhs: stat) -> Bool {
        lhs.st_ino == rhs.st_ino && lhs.st_dev == rhs.st_dev && lhs.st_mode & S_IFMT == rhs.st_mode & S_IFMT
    }

    private static func at(_ parent: Int32, _ name: String, matches expected: stat) -> Bool {
        var actual = stat()
        return fstatat(parent, name, &actual, AT_SYMLINK_NOFOLLOW) == 0 && sameID(actual, expected)
    }

    private static func equalBytes(_ lhs: Int32, _ rhs: Int32, count: Int64,
                                   stop: DeveloperProjectScanner.StopFlag) -> Bool {
        let capacity = min(256 * 1024, Int(count))
        var a = [UInt8](repeating: 0, count: capacity)
        var b = a
        var offset: Int64 = 0
        while offset < count {
            let amount = min(capacity, Int(count - offset))
            guard !stop.isStopped,
                  pread(lhs, &a, amount, offset) == amount, pread(rhs, &b, amount, offset) == amount,
                  memcmp(&a, &b, amount) == 0 else { return false }
            offset += Int64(amount)
        }
        return true
    }
}
#endif
