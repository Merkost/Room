#if !ROOM_APP_STORE
import CryptoKit
import Darwin
import Foundation

extension CopySharing {
    /// The picker must be on the management folder itself or one project just below it.
    /// A broader scan of home never opts a checkout in.
    package func isWorktreeRoot(_ selection: URL) -> Bool {
        let root = selection.standardizedFileURL.roomWithoutSystemAliases
        guard root.isFileURL, root.host?.isEmpty != false || root.host == "localhost",
              root.pathComponents.starts(with: home.pathComponents),
              FolderTrashEngine.mapProtection(for: root, home: home, records: records) == nil,
              FolderTrashEngine.pathCautions(for: root, home: home) == [.hidden] else { return false }
        let parts = Array(root.pathComponents.dropFirst(home.pathComponents.count))
        guard let hidden = parts.firstIndex(where: { $0.hasPrefix(".") }) else { return false }
        let managed = Array(parts.dropFirst(hidden))
        if hidden != 0 && managed.first != ".claude" && managed.first != ".worktrees" { return false }
        let depth: Int
        if managed.first == ".worktrees" { depth = 1 }
        else if [".t3", ".codex", ".claude"].contains(managed.first), managed.dropFirst().first == "worktrees" {
            depth = 2
        } else { return false }
        return managed.count == depth || (managed.count == depth + 1 && managed.last?.hasPrefix(".") == false)
    }

    private struct Asset: Hashable, Sendable {
        let repository: URL
        let path: String
        let oid: String
    }

    private struct Inspection: Sendable {
        var trees: [CopyShareCheckout] = []
        var report = ExactCopyReport()
    }

    package enum WorktreePurpose: Sendable {
        case compare, findSavings
    }

    package func worktreeScan(in selection: URL, protecting paths: [RoomProtectionPath] = [],
                              purpose: WorktreePurpose = .compare,
                              progress: (@Sendable (Int) -> Void)? = nil) async -> ExactCopyReport {
        let root = selection.standardizedFileURL.roomWithoutSystemAliases
        let partial = ExactCopyReport(incomplete: true)
        guard isWorktreeRoot(root), !paths.contains(where: { $0.contains(RoomProtectionPath(root.path)) }) else {
            return partial
        }
        let inspection = await DeveloperProjectScanner.offPool { stop -> Inspection? in
            try? withoutDatalessMaterialization {
                guard !stop.isStopped,
                      let info = localSortMetadata(root, under: home), info.st_mode & S_IFMT == S_IFDIR,
                      info.st_uid == geteuid(), !FolderTrashEngine.insidePackage(root),
                      let urls = try? AgentFilesystem.discover(root, owner: .project) else { return nil }
                var scan = Inspection()
                var watched = Set<URL>()
                for (url, _) in urls {
                    let tree = URL(fileURLWithPath: url.path, isDirectory: true)
                    guard !stop.isStopped else { return nil }
                    guard !paths.contains(where: { $0.contains(RoomProtectionPath(tree.path)) }),
                          let checkout = CopyShareCheckout(scope: root, tree: tree, home: home),
                          !paths.contains(where: { $0.overlaps(RoomProtectionPath(checkout.admin.path)) }) else {
                        scan.report.skipped += 1
                        continue
                    }
                    watched.insert(tree)
                    watched.insert(checkout.admin)
                    scan.trees.append(checkout)
                }
                guard !watched.isEmpty else { return scan }
                guard let activity = CopyShareActivity(stop: stop, tracking: watched) else { return nil }
                let count = scan.trees.count
                scan.trees.removeAll(where: activity.contains)
                scan.report.skipped += count - scan.trees.count
                return scan
            }
        }
        guard let inspection, !Task.isCancelled else { return partial }
        var report = inspection.report
        var assets: [Asset: [CopyShareCheckout]] = [:]
        var total = 0
        for tree in inspection.trees {
            guard !Task.isCancelled else { return partial }
            guard let files = try? await tree.trackedAssets() else {
                report.incomplete = true
                report.skipped += 1
                continue
            }
            guard total + files.count <= 150_000 else { report.incomplete = true; break }
            for (path, oid) in files {
                let key = Asset(repository: tree.common, path: path, oid: oid)
                assets[key, default: []].append(tree)
            }
            total += files.count
            if purpose == .compare { progress?(total) }
        }
        report.inspectedAssets = total
        let collected = assets
        let initial = report
        return await DeveloperProjectScanner.offPool { stop in
            (try? withoutDatalessMaterialization {
                var result = initial
                var inspected = 0, lastUpdate = 0
                for (asset, trees) in collected {
                    guard !stop.isStopped else { return partial }
                    // Developer reports completed checks, including groups ruled out by metadata alone.
                    defer {
                        inspected += trees.count
                        if purpose == .findSavings, inspected == initial.inspectedAssets || inspected - lastUpdate >= 128 {
                            lastUpdate = inspected
                            progress?(inspected)
                        }
                    }
                    guard trees.count > 1 else { continue }
                    var candidates: [ExactCopyFile] = []
                    for checkout in trees.sorted(by: { $0.tree.path < $1.tree.path }) {
                        let url = checkout.tree.appendingPathComponent(asset.path, isDirectory: false)
                        guard !stop.isStopped else { return partial }
                        guard !paths.contains(where: { $0.overlaps(RoomProtectionPath(url.path)) }),
                              let info = localSortMetadata(url, under: checkout.tree), info.st_size >= 32 * 1024,
                              info.st_mode & 0o111 == 0, ExactCopyScanner.isLocalFile(info) else {
                            result.skipped += 1
                            continue
                        }
                        var file = ExactCopyFile(url, info)
                        file.checkout = checkout
                        guard permits(file, under: root, protecting: paths) else {
                            result.skipped += 1
                            continue
                        }
                        file.privateBytes = Reclaim.estimate(url, limit: 1, matching: info)?.comesBackNow
                        candidates.append(file)
                    }
                    // A Developer rescan needn't read gigabytes of assets that already share their blocks.
                    // Keep shared candidates as possible sources whenever a private destination exists.
                    if purpose == .findSavings {
                        guard candidates.count > 1, candidates.contains(where: {
                            $0.allocatedBytes > 0 && $0.privateBytes == $0.allocatedBytes
                        }) else { continue }
                    }
                    var copies: [ExactCopyFile] = []
                    for file in candidates {
                        guard !stop.isStopped else { return partial }
                        guard Self.clean(file, matching: copies.first, oid: asset.oid, stop: stop),
                              let now = readSortStat(file.url.path), file.matches(now) else {
                            result.skipped += 1
                            continue
                        }
                        copies.append(file)
                    }
                    if copies.count > 1 { result.groups.append(ExactCopyGroup(files: copies)) }
                }
                result.groups.sort {
                    $0.logicalBytes == $1.logicalBytes ? $0.id.path < $1.id.path : $0.logicalBytes > $1.logicalBytes
                }
                return result
            }) ?? partial
        }
    }

    /// The first asset must match the raw committed blob. All other worktrees in
    /// this bucket have that same blob in HEAD and the index and must match it byte for byte.
    private static func clean(_ file: ExactCopyFile, matching first: ExactCopyFile?, oid: String,
                              stop: DeveloperProjectScanner.StopFlag) -> Bool {
        if let first { return ExactCopyScanner.identical(first, file, stop: stop) }
        func matches<Hash: HashFunction>(_ algorithm: Hash.Type) -> Bool {
            ExactCopyScanner.withFile(file) { fd in
                var digest = Hash()
                digest.update(data: Data("blob \(file.logicalBytes)\0".utf8))
                var buffer = [UInt8](repeating: 0, count: 256 * 1024)
                var offset: Int64 = 0
                while offset < file.logicalBytes {
                    let size = min(buffer.count, Int(file.logicalBytes - offset))
                    guard !stop.isStopped, pread(fd, &buffer, size, offset) == size else { return false }
                    buffer.withUnsafeBytes { digest.update(bufferPointer: UnsafeRawBufferPointer(rebasing: $0.prefix(size))) }
                    offset += Int64(size)
                }
                return digest.finalize().map { String(format: "%02x", $0) }.joined() == oid
            } == true
        }
        return oid.count == 40 ? matches(Insecure.SHA1.self) : matches(SHA256.self)
    }
}
#endif
