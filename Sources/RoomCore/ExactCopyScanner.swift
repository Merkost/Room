import CryptoKit
import Darwin
import Foundation

/// Session-only. File contents, hashes and keeper choices are never saved to the map or the scan log.
package struct ExactCopyFile: Identifiable, Equatable, Sendable {
    package var id: URL { url }
    package let url: URL
    package let stamp: FolderTrashStamp
    package let logicalBytes: Int64
    package let allocatedBytes: Int64
    package internal(set) var privateBytes: Int64?
    #if !ROOM_APP_STORE
    var checkout: CopyShareCheckout?
    #endif

    init(_ url: URL, _ info: stat) {
        self.url = url.standardizedFileURL
        logicalBytes = Int64(info.st_size)
        allocatedBytes = max(0, Int64(info.st_blocks)) * 512
        stamp = FolderTrashStamp(device: UInt64(UInt32(bitPattern: info.st_dev)), inode: UInt64(info.st_ino),
            modifiedAt: .init(seconds: info.st_mtimespec.tv_sec, nanoseconds: info.st_mtimespec.tv_nsec),
            changedAt: .init(seconds: info.st_ctimespec.tv_sec, nanoseconds: info.st_ctimespec.tv_nsec), isDirectory: false)
    }

    fileprivate var physicalURL: URL { url.roomWithoutSystemAliases }

    func matches(_ info: stat) -> Bool {
        ExactCopyScanner.isLocalFile(info) && info.st_size == logicalBytes && stamp == Self(url, info).stamp
    }
}

package struct ExactCopyGroup: Identifiable, Equatable, Sendable {
    package let files: [ExactCopyFile]
    package var id: URL { files[0].url }
    package var logicalBytes: Int64 { files[0].logicalBytes }

    #if !ROOM_APP_STORE
    package func requests(keeping keeper: URL?, selected: Set<URL>) -> [FolderTrashRequest] {
        guard !files.contains(where: { $0.checkout != nil }),
              let keeper, !selected.isEmpty, !selected.contains(keeper),
              let original = files.first(where: { $0.url == keeper }),
              selected.isSubset(of: Set(files.map(\.url))) else { return [] }
        return files.filter { selected.contains($0.url) }.map { item in
            var request = FolderTrashRequest(url: item.url, bytes: item.allocatedBytes, device: item.stamp.device,
                inode: item.stamp.inode, expectedStamp: item.stamp)
            request.copyKeeper = original
            return request
        }
    }
    #endif
}

package struct ExactCopyReport: Sendable {
    package internal(set) var groups: [ExactCopyGroup] = []
    package internal(set) var skipped = 0
    package internal(set) var incomplete = false
    package internal(set) var inspectedAssets = 0
}

/// Only a user-selected local folder. Size and hashes narrow the pairs. Even a hash match needs
/// equal bytes and unchanged identities at both ends of the read.
package enum ExactCopyScanner {
    private typealias Stop = DeveloperProjectScanner.StopFlag
    private static let chunk = 256 * 1024

    package static func scan(in root: URL, limit: Int = 100_000,
                             progress: (@Sendable (Int) -> Void)? = nil) async -> ExactCopyReport {
        let result = await DeveloperProjectScanner.offPool { stop in
            (try? withoutDatalessMaterialization {
                discover(in: root.standardizedFileURL, limit: limit, stop: stop, progress: progress)
            }) ?? ExactCopyReport(incomplete: true)
        }
        return Task.isCancelled ? ExactCopyReport(incomplete: true) : result
    }

    package static func isLocalFile(_ info: stat) -> Bool {
        info.st_mode & S_IFMT == S_IFREG && info.st_mode & S_IRUSR != 0 && info.st_uid == geteuid()
            && info.st_size > 0 && info.st_nlink == 1 && info.st_flags & UInt32(SF_DATALESS | UF_HIDDEN) == 0
    }

    private static func discover(in root: URL, limit: Int, stop: Stop, progress: (@Sendable (Int) -> Void)?) -> ExactCopyReport {
        let keys: Set<URLResourceKey> = [.isPackageKey, .isUbiquitousItemKey, .isAliasFileKey]
        guard !stop.isStopped, root.isFileURL, root.host?.isEmpty != false || root.host == "localhost",
              !FolderTrashEngine.insidePackage(root),
              let top = readSortStat(root.path), top.st_mode & S_IFMT == S_IFDIR,
              top.st_flags & UInt32(SF_DATALESS) == 0, root.resolvingSymlinksInPath().path == root.path,
              let values = try? root.resourceValues(forKeys: keys.union([.volumeIsLocalKey])),
              values.volumeIsLocal == true, values.isPackage != true, values.isUbiquitousItem != true
        else { return ExactCopyReport(incomplete: true) }

        var errors = 0
        guard let walk = FileManager.default.enumerator(at: root, includingPropertiesForKeys: Array(keys),
            options: [.skipsPackageDescendants, .skipsHiddenFiles],
            errorHandler: { _, _ in errors += 1; return !stop.isStopped && errors < 1_000 })
        else { return ExactCopyReport(incomplete: true) }

        var files: [Int64: [ExactCopyFile]] = [:]
        var report = ExactCopyReport()
        var visited = 0
        while let file = walk.nextObject() as? URL {
            guard !stop.isStopped else { return ExactCopyReport(incomplete: true) }
            guard visited < limit else { report.incomplete = true; break }
            visited += 1
            if visited.isMultiple(of: 128) { progress?(visited) }
            guard let info = readSortStat(file.path), info.st_dev == top.st_dev,
                  info.st_flags & UInt32(SF_DATALESS | UF_HIDDEN) == 0,
                  info.st_mode & S_IFMT != S_IFLNK,
                  info.st_mode & S_IFMT != S_IFDIR || !FolderTrashEngine.insidePackage(file),
                  let values = try? file.resourceValues(forKeys: keys),
                  values.isPackage != true, values.isUbiquitousItem != true, values.isAliasFile != true
            else {
                walk.skipDescendants()
                report.skipped += 1
                continue
            }
            if info.st_mode & S_IFMT == S_IFDIR { continue }
            guard isLocalFile(info) else { report.skipped += 1; continue }
            files[info.st_size, default: []].append(ExactCopyFile(file, info))
        }
        report.skipped += errors
        report.incomplete = report.incomplete || errors > 0
        progress?(visited)

        func byHash(_ input: [ExactCopyFile], sample: Bool) -> [[ExactCopyFile]] {
            var buckets: [SHA256.Digest: [ExactCopyFile]] = [:]
            for file in input {
                if stop.isStopped { break }
                if let digest = digest(file, sample: sample, stop: stop) {
                    buckets[digest, default: []].append(file)
                } else { report.skipped += 1 }
            }
            return buckets.values.filter { $0.count > 1 }
        }
        for size in files.keys.sorted(by: >) {
            guard !stop.isStopped else { return ExactCopyReport(incomplete: true) }
            guard let bucket = files[size], bucket.count > 1 else { continue }
            let sampled = size > chunk ? byHash(bucket, sample: true) : [bucket]
            for sample in sampled {
                for matches in byHash(sample, sample: false) {
                    guard !stop.isStopped else { return ExactCopyReport(incomplete: true) }
                    let ordered = matches.sorted { $0.url.path < $1.url.path }
                    guard let first = ordered.first else { continue }
                    var verified = [first]
                    for other in ordered.dropFirst() {
                        if identical(first, other, stop: stop) { verified.append(other) }
                        else { report.skipped += 1 }
                    }
                    guard verified.count > 1, !stop.isStopped else { continue }
                    let copies = verified.compactMap { item -> ExactCopyFile? in
                        guard !stop.isStopped, let now = readSortStat(item.url.path), item.matches(now) else { return nil }
                        var file = item
                        file.privateBytes = Reclaim.estimate(item.physicalURL, limit: 1, matching: now)?.comesBackNow
                        return file
                    }
                    if copies.count > 1 { report.groups.append(ExactCopyGroup(files: copies)) }
                }
            }
        }
        report.groups.sort {
            $0.logicalBytes == $1.logicalBytes ? $0.id.path < $1.id.path : $0.logicalBytes > $1.logicalBytes
        }
        return stop.isStopped ? ExactCopyReport(incomplete: true) : report
    }

    static func withFile<T>(_ file: ExactCopyFile, _ body: (Int32) -> T?) -> T? {
        guard !Task.isCancelled else { return nil }
        let fd = open(file.physicalURL.path, O_RDONLY | O_NOFOLLOW_ANY | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, file.matches(info) else { return nil }
        // Data forks alone cannot prove equality for classic Mac documents.
        let fork = fgetxattr(fd, "com.apple.ResourceFork", nil, 0, 0, 0)
        guard fork == 0 || (fork < 0 && (errno == ENOATTR || errno == ENOTSUP)) else { return nil }
        guard let value = body(fd), fstat(fd, &info) == 0, file.matches(info),
              let pathInfo = readSortStat(file.url.path), file.matches(pathInfo) else { return nil }
        return value
    }

    private static func digest(_ file: ExactCopyFile, sample: Bool, stop: Stop) -> SHA256.Digest? {
        withFile(file) { fd in
            var hash = SHA256()
            let window = sample ? 32 * 1024 : chunk
            var data = [UInt8](repeating: 0, count: window)
            var offset: Int64 = 0
            while offset < file.logicalBytes {
                let count = min(window, Int(file.logicalBytes - offset))
                guard !stop.isStopped, pread(fd, &data, count, offset) == count else { return nil }
                data.withUnsafeBytes { hash.update(bufferPointer: UnsafeRawBufferPointer(rebasing: $0.prefix(count))) }
                offset = sample && offset == 0 ? file.logicalBytes - Int64(window) : offset + Int64(count)
            }
            return hash.finalize()
        }
    }

    static func identical(_ a: ExactCopyFile, _ b: ExactCopyFile, stop: DeveloperProjectScanner.StopFlag?) -> Bool {
        guard a.stamp.device == b.stamp.device, a.stamp.inode != b.stamp.inode,
              a.logicalBytes == b.logicalBytes, a.url != b.url else { return false }
        let same: Bool? = withFile(a) { input in
            withFile(b) { other in
                let capacity = min(Int(a.logicalBytes), chunk)
                var x = [UInt8](repeating: 0, count: capacity)
                var y = x
                var offset: Int64 = 0
                while offset < a.logicalBytes {
                    let count = min(capacity, Int(a.logicalBytes - offset))
                    guard !Task.isCancelled, stop?.isStopped != true,
                          pread(input, &x, count, offset) == count, pread(other, &y, count, offset) == count,
                          memcmp(&x, &y, count) == 0 else { return false }
                    offset += Int64(count)
                }
                return true
            }
        }
        return same == true
    }

    #if !ROOM_APP_STORE
    /// The comparison is repeated immediately before each move. Even unchanged content cannot substitute
    /// a new file at either reviewed path. An unavailable keeper makes the pair ineligible.
    package static func stillMatches(_ request: FolderTrashRequest) -> Bool {
        (try? withoutDatalessMaterialization {
            guard let keeper = request.copyKeeper, let expected = request.expectedStamp, !expected.isDirectory,
                  let info = readSortStat(request.url.path), isLocalFile(info) else { return false }
            let copy = ExactCopyFile(request.url, info)
            return expected == copy.stamp && identical(keeper, copy, stop: nil)
        }) == true
    }
    #endif
}
