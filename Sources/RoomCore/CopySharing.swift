#if !ROOM_APP_STORE
import Darwin
import Foundation

/// One scan and one approved root. Never persisted or submitted to the Trash engine.
package struct CopySharePlan: Sendable {
    package struct Pair: Identifiable, Sendable {
        package let source: ExactCopyFile
        package let file: ExactCopyFile
        package let bytes: Int64
        package var id: URL { file.url }
        package var project: URL? { file.checkout?.common.deletingLastPathComponent() }
        package var worktree: URL? { file.checkout?.tree }
    }

    let root: URL
    package fileprivate(set) var pairs: [Pair] = []
    package fileprivate(set) var alreadyShared = 0
    package var bytes: Int64 { pairs.reduce(0) { $0 + $1.bytes } }
}

package struct CopySharing: Sendable {
    let home: URL
    let records: URL

    package init(home: URL, records: URL) {
        self.home = home.standardizedFileURL.roomWithoutSystemAliases
        self.records = records.standardizedFileURL.roomWithoutSystemAliases
    }

    /// Staging folders of shares under way, kept with Room's records.
    package var journal: CopyShareJournal { CopyShareJournal(records: records) }

    package func plan(in root: URL, groups: [ExactCopyGroup], protecting paths: [RoomProtectionPath] = [],
                      keepers: [URL: URL] = [:]) async -> CopySharePlan {
        let root = root.standardizedFileURL.roomWithoutSystemAliases
        return await DeveloperProjectScanner.offPool { stop in
            (try? withoutDatalessMaterialization {
                var plan = CopySharePlan(root: root)
                guard !groups.isEmpty else { return plan }
                var watched = Set<URL>()
                for group in groups {
                    for file in group.files {
                        if let checkout = file.checkout {
                            watched.insert(checkout.tree)
                            watched.insert(checkout.admin)
                        }
                    }
                }
                guard let activity = CopyShareActivity(stop: stop, tracking: watched) else { return plan }
                for group in groups {
                    guard !stop.isStopped else { return CopySharePlan(root: root) }
                    let candidates = group.files.compactMap { file -> CopyShareCandidate? in
                        guard !stop.isStopped, !activity.contains(file),
                              permits(file, under: root, protecting: paths) else { return nil }
                        return file.sharingCandidate()
                    }
                    var sources: [CopyShareMetadata: CopyShareCandidate] = [:]
                    if let preferred = keepers[group.id] {
                        guard let source = candidates.first(where: { $0.file.url == preferred }) else { continue }
                        sources[source.metadata] = source
                    } else {
                        for item in candidates {
                            if let current = sources[item.metadata],
                               current.storage.privateBytes <= item.storage.privateBytes { continue }
                            sources[item.metadata] = item
                        }
                    }
                    for item in candidates {
                        guard let source = sources[item.metadata] else { continue }
                        let (original, storage) = (source.file, source.storage)
                        let (file, current) = (item.file, item.storage)
                        guard original.url != file.url,
                              file.stamp.device == original.stamp.device, file.stamp.inode != original.stamp.inode,
                              file.logicalBytes == original.logicalBytes else { continue }
                        if storage.cloneID == current.cloneID && current.privateBytes == 0 {
                            plan.alreadyShared += 1
                        } else if storage.cloneID != current.cloneID && current.canReplace(file) {
                            plan.pairs.append(.init(source: original, file: file, bytes: current.privateBytes))
                        }
                    }
                }
                return plan
            }) ?? CopySharePlan(root: root)
        }
    }

    /// Revalidate only untouched destinations from this review. Never choose a different source
    /// for the remaining files, or offer a selected file again after a skip.
    package func remaining(in plan: CopySharePlan, excluding selected: Set<URL>,
                           protecting paths: [RoomProtectionPath]) async -> CopySharePlan? {
        guard !selected.isEmpty, selected.count < plan.pairs.count else { return nil }
        let groups = await DeveloperProjectScanner.offPool { stop -> [ExactCopyGroup] in
            (try? withoutDatalessMaterialization {
                var files: [URL: [ExactCopyFile]] = [:]
                var checked = Set<URL>()
                for pair in plan.pairs where !selected.contains(pair.id) {
                    guard !stop.isStopped else { return [] }
                    var source = pair.source
                    if checked.insert(source.url).inserted {
                        // Cloning can change the source's private allocation. Keep its original identity.
                        let physical = source.url.roomWithoutSystemAliases
                        guard permits(source, under: plan.root, protecting: paths),
                              let info = readSortStat(physical.path), source.matches(info),
                              let live = Reclaim.estimate(physical, limit: 1, matching: info) else { continue }
                        source.privateBytes = live.comesBackNow
                        files[source.url] = [source]
                    }
                    files[source.url]?.append(pair.file)
                }
                return files.values.map { ExactCopyGroup(files: $0) }.sorted {
                    $0.logicalBytes == $1.logicalBytes ? $0.id.path < $1.id.path : $0.logicalBytes > $1.logicalBytes
                }
            }) ?? []
        }
        guard !groups.isEmpty, !Task.isCancelled else { return nil }
        let keepers = Dictionary(uniqueKeysWithValues: groups.map { ($0.id, $0.id) })
        let updated = await self.plan(in: plan.root, groups: groups, protecting: paths, keepers: keepers)
        return updated.pairs.isEmpty ? nil : updated
    }

    private static let excludedExtensions: Set<String> = [
        "db", "db-shm", "db-wal", "db-journal", "sqlite", "sqlite3", "sqlite-shm", "sqlite-wal", "sqlite-journal",
        "realm", "key", "pem", "pfx", "jks", "keystore", "mobileprovision", "provisionprofile", "lock", "pid"
    ]

    func permits(_ file: ExactCopyFile, under root: URL, protecting paths: [RoomProtectionPath]) -> Bool {
        let url = file.url.roomWithoutSystemAliases
        let components = url.pathComponents
        let path = RoomProtectionPath(url.path)
        guard root.isFileURL, root.host?.isEmpty != false || root.host == "localhost",
              components.count > root.pathComponents.count, components.starts(with: root.pathComponents),
              !paths.contains(where: { $0.overlaps(path) }), !Self.excludedExtensions.contains(url.pathExtension.lowercased()),
              FolderTrashEngine.mapProtection(for: url, home: home, records: records) == nil,
              !FolderTrashEngine.insidePackage(url),
              let info = localSortMetadata(url, under: home), file.sharingMatch(info),
              let folder = readSortStat(url.deletingLastPathComponent().path),
              folder.st_uid == geteuid(), folder.st_mode & 0o022 == 0, folder.st_mode & 0o700 == 0o700 else { return false }
        let boundary: URL
        if let checkout = file.checkout {
            guard checkout.scope.path == root.path, isWorktreeRoot(root),
                  checkout.tree.path.hasPrefix(root.path + "/"), url.path.hasPrefix(checkout.tree.path + "/"),
                  FolderTrashEngine.protection(for: url, home: checkout.tree) == nil,
                  FolderTrashEngine.pathCautions(for: url, home: home) == [.hidden],
                  !paths.contains(where: { $0.overlaps(RoomProtectionPath(checkout.admin.path)) }),
                  checkout.isCurrent() else { return false }
            boundary = checkout.tree
        } else {
            guard FolderTrashEngine.protection(for: url, home: home) == nil,
                  FolderTrashEngine.pathCautions(for: url, home: home).isEmpty else { return false }
            boundary = home
        }
        // A folder comparison must never stand in for Git verification, including
        // when the picker starts inside a repository or a nested checkout.
        var parent = url.deletingLastPathComponent()
        while parent.path != boundary.path {
            var git = stat()
            guard parent.path.hasPrefix(boundary.path + "/"),
                  lstat(parent.appendingPathComponent(".git").path, &git) != 0, errno == ENOENT else { return false }
            parent.deleteLastPathComponent()
        }
        return true
    }
}
#endif
