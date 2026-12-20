import Foundation
import Observation
import RoomCore

/// The big files and folders nobody has changed for months, and what the person ticked among them. Nothing here is ever
/// ticked for them: these are their own files.
@Observable @MainActor
final class RoomCleanUpModel {
    private(set) var untouched: [UntouchedItem] = []
    private(set) var ticked: Set<String> = []
    private(set) var isLooking = false
    @ObservationIgnored private var generation = 0

    func toggle(_ id: String) {
        guard untouched.contains(where: { $0.id == id }) else { return }
        if ticked.remove(id) == nil { ticked.insert(id) }
    }

    func untick(overlapping path: String, cache: RoomViewModel, diskMap: RoomDiskMapModel, developer: RoomDeveloperModel) {
        let kept = RoomProtectionPath(path)
        func overlaps(_ path: String) -> Bool { kept.overlaps(RoomProtectionPath(path)) }
        ticked = ticked.filter { !overlaps($0) }
        cache.found.keep(cache.found.ticked.filter { !overlaps($0) })
        cache.untickCaches(overlapping: [kept])
        developer.untickBuilds(overlapping: kept)
        diskMap.ticks.keep { relativePath in
            guard let url = diskMap.url(for: relativePath) else { return false }
            return !overlaps(url.path)
        }
    }

    /// Installer discovery and the map finish independently. Don't count an
    /// installer twice or leave a selected parent above a newly protected file.
    private func excluding(_ paths: Set<String>) -> [UntouchedItem] {
        guard !untouched.isEmpty, !paths.isEmpty else { return untouched }
        let excluded = paths.map(RoomProtectionPath.init)
        return untouched.filter { item in
            let location = RoomProtectionPath(item.id)
            return !excluded.contains { $0.overlaps(location) }
        }
    }

    func availableUntouched(cache: RoomViewModel) -> [UntouchedItem] {
        excluding(cache.untouchedExclusions)
    }

    func stillLists(_ requests: [FolderTrashRequest], cache: RoomViewModel) -> Bool {
        let own = requests.filter { $0.offer == .untouched }
        guard !own.isEmpty else { return true }
        let current = availableUntouched(cache: cache)
        return own.allSatisfy { request in
            current.contains { $0.url.path == request.url.path && $0.stamp == request.expectedStamp && $0.bytes == request.bytes }
        }
    }

    /// Reads dates on disk, off the main thread. `scopes` are the folders macOS lets Room read.
    func look(in map: RoomStoredTree?, home: URL, excluding: Set<String>, scopes: [URL], now: Date = Date()) async {
        #if DEBUG
        if debugHolds { return }
        #endif
        generation += 1
        let mine = generation
        guard let tree = map?.tree else { isLooking = false; return install([]) }
        install(self.excluding(excluding))
        isLooking = true
        let search = Task.detached(priority: .utility) {
            let held = scopes.filter { $0.startAccessingSecurityScopedResource() }
            defer { held.forEach { $0.stopAccessingSecurityScopedResource() } }
            return UntouchedFinder.findForCleanUp(in: tree, root: home, excluding: excluding, now: now)
        }
        let found = await withTaskCancellationHandler { await search.value } onCancel: { search.cancel() }
        guard mine == generation else { return }
        isLooking = false
        if !Task.isCancelled { install(found) }
    }

    /// Takes what moved to Trash off the list, so it never counts twice.
    func removeMoved(_ receipt: FolderTrashReceipt) {
        let moved = receipt.items.filter { $0.status == .trashed }.map(\.originalPath)
        install(excluding(Set(moved)))
    }

    private func install(_ items: [UntouchedItem]) {
        // Same path and size do not make a replacement the item someone chose.
        let old = Dictionary(untouched.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        ticked.formIntersection(items.lazy.filter { old[$0.id] == $0 }.map(\.id))
        untouched = items
    }

    #if DEBUG
    /// Screenshot fixture only.
    static var debugInjected: RoomCleanUpModel?
    @ObservationIgnored private var debugHolds = false
    func debugInstall(_ items: [UntouchedItem]) {
        install(items)
        debugHolds = true
    }
    #endif
}

extension RoomCleanUpModel {
    /// Everything that could go, from caches, projects and the person's own files, with its ticks as they stand. Empty
    /// until a check has finished.
    func items(cache: RoomViewModel, developer: RoomDeveloperModel, folderTrash: RoomFolderTrashModel?, home: URL,
               now: Date = Date(), foundGroups: [RoomFoundGroup]? = nil) -> [RoomCleanUpItem] {
        guard cache.hasReport, !cache.isScanning, !cache.isPartialScan else { return [] }
        let groups = foundGroups ?? cache.foundGroups(folderTrash)
        var items = cacheItems(cache)
        items += groups.flatMap(\.rows).filter(\.tickable).map { row in
            let label = row.category == .installers ? nil
                : RoomLossLabel.of(cache.descriptions.description(of: row.item), cache.descriptions.subject(of: row.item))
            let note = label.map { $0.loss.title + "." } ?? "An installer you can probably download again. \(row.item.reason ?? "")"
            return RoomCleanUpItem(id: Self.foundID(row.id), part: row.category == .installers ? .untouched : .caches,
                                   name: row.item.name, note: note, url: row.item.url, bytes: row.item.bytes,
                                   goingBytes: cache.found.isTicked(row) ? row.item.bytes : 0,
                                   kind: row.category == .installers ? .archives : .apps, changedAt: row.item.modifiedAt,
                                   isFound: true, scannedDevice: row.item.scannedDevice)
        }
        let canMove = folderTrash != nil
        let selected = developer.buildSelection
        let protected = developer.buildProtections + (cache.ignoreStore?.rules ?? []).map { RoomProtectionPath($0.path) }
        items += (developer.projectScan?.projects ?? []).filter {
            RoomDeveloperBuildFolders.eligible($0, now: now, protected: protected) && developer.buildFoldersState != .stopped
        }
            .compactMap { project -> RoomCleanUpItem? in
                let folders = RoomDeveloperBuildFolders.movable(project, keepingDependencies: developer.keepDependencies,
                                                                  keptProjects: developer.keptDependencyProjects)
                let bytes = RoomDeveloperBuildFolders.sum(folders.map(\.bytes))
                guard bytes > 0 else { return nil }
                return RoomCleanUpItem(id: Self.build + project.id, part: .builds, name: "\(project.name) builds",
                                note: RoomCleanUpList.buildNote(project, now: now, folders: folders), url: project.url, bytes: bytes,
                                goingBytes: canMove && selected.contains(project.id) ? bytes : 0,
                                kind: .developer, changedAt: project.lastChanged, tickable: canMove,
                                scannedDevice: RoomCleanUpList.commonDevice(folders.lazy.map(\.scannedDevice)))
            }
        let trashed = folderTrash?.trashedPaths ?? []
        items += availableUntouched(cache: cache).filter { !trashed.contains($0.url.standardizedFileURL.path)
                || FileManager.default.fileExists(atPath: $0.url.path) }.map { item in
            RoomCleanUpItem(id: Self.own + item.id, part: .untouched, name: item.url.lastPathComponent,
                            note: RoomCleanUpList.untouchedNote(item, home: home, now: now), url: item.url, bytes: item.bytes,
                            goingBytes: canMove && ticked.contains(item.id) ? item.bytes : 0,
                            kind: item.kind.flatMap(StorageKind.init(rawValue:)) ?? .documents, changedAt: item.changedAt,
                            tickable: canMove, scannedDevice: item.scannedDevice)
        }
        return RoomCleanUpList.sorted(items)
    }

    /// What a scan has found so far, so its rooms fill in while it runs. Nothing is chosen until it ends.
    func foundSoFar(_ cache: RoomViewModel) -> [RoomCleanUpItem] {
        guard cache.isScanning else { return [] }
        return RoomCleanUpList.sorted(cache.sources.map { source in
            RoomCleanUpItem(id: source.id, part: .caches, name: source.name, note: "You can choose once the scan ends.", url: nil,
                            bytes: cache.foundSoFar[source.id] ?? 0, kind: source.category == .apps ? .apps : .developer)
        })
    }

    private func cacheItems(_ cache: RoomViewModel) -> [RoomCleanUpItem] {
        func item(_ key: String, _ sourceID: String, _ name: String, _ note: String, _ url: URL?, _ bytes: Int64,
                  _ matches: (Eligibility) -> Bool) -> RoomCleanUpItem {
            let loss = cache.lossLabel(of: sourceID, matches).loss.title
            let category = cache.sources.first { $0.id == sourceID }?.category
            return RoomCleanUpItem(id: key, part: .caches, name: name, note: note.isEmpty ? loss + "." : "\(loss). \(note).",
                                   url: url, bytes: bytes,
                                   goingBytes: cache.selectedBytes(for: key), kind: category == .apps ? .apps : .developer,
                                   changedAt: cache.newestChange(for: key), scannedDevice: cache.selectedDevice(for: key))
        }
        func sentence(_ text: String) -> String { text.prefix(1).uppercased() + text.dropFirst() }
        // What happened last time: put back by hand, or found again soon after a cleanup.
        func history(_ sourceID: String) -> String {
            if cache.putBack.contains(sourceID) { return "You put this back before" }
            return cache.returnedFast(sourceID).map { "\($0.label) last time" } ?? ""
        }
        return cache.sources.filter(\.isAvailable).map {
            item($0.id, $0.id, $0.name, history($0.id), $0.previewURL, $0.eligibleBytes, \.isEligible)
        } + cache.recentRows.map {
            item($0.id, $0.sourceID, $0.name, sentence($0.note), $0.previewURL, $0.bytes, \.isRecent)
        } + cache.offeredRows.map {
            item($0.id, $0.sourceID, $0.name, sentence($0.note), $0.previewURL, $0.bytes, \.isOffered)
        }
    }

    private nonisolated static let found = "found:"
    private static let build = "build:", own = "own:"

    nonisolated static func foundID(_ id: String) -> String { found + id }

    /// Ticks or unticks an item wherever its tick is kept.
    func toggle(_ item: RoomCleanUpItem, cache: RoomViewModel, developer: RoomDeveloperModel,
                folderTrash: RoomFolderTrashModel?) {
        guard item.tickable else { return }
        if item.id.hasPrefix(Self.found) {
            let id = String(item.id.dropFirst(Self.found.count))
            if let row = cache.foundGroups(folderTrash).flatMap(\.rows).first(where: { $0.id == id }) { cache.found.toggle(row) }
        } else if item.id.hasPrefix(Self.build) {
            developer.toggleBuildFolders(String(item.id.dropFirst(Self.build.count)))
        } else if item.id.hasPrefix(Self.own) {
            toggle(String(item.id.dropFirst(Self.own.count)))
        } else {
            cache.toggleSelection(id: item.id)
        }
    }

    /// Only known move routes enter a plan. New kinds in Clean Up stay outside it until explicitly supported.
    func spacePlanCandidates(cache: RoomViewModel, developer: RoomDeveloperModel,
                             folderTrash: RoomFolderTrashModel?, keeps: [RoomSortKeep], found: [RoomFoundRow],
                             now: Date = Date(), liveCaches: [RoomMakeRoomPlan.Candidate]? = nil) -> [RoomMakeRoomPlan.Candidate] {
        guard cache.canEditSelection else { return [] }
        let keptPaths = RoomSortKeep.currentPaths(keeps, at: now)
        let ignored = cache.ignoreStore?.rules ?? []
        func held(_ path: String) -> Bool {
            RoomIgnoreFilter.keeps(path: path, rules: ignored) || keptPaths.contains { $0.overlaps(RoomProtectionPath(path)) }
        }
        var items = (liveCaches ?? cache.spacePlanCandidates).filter { !$0.paths.contains(where: held) }
        guard let folderTrash, RoomFolderTrashModel.isAvailable, !folderTrash.isMoving else { return items }

        for row in found where row.tickable && !held(row.item.url.path) {
            let path = row.item.url.standardizedFileURL.path
            let kind: RoomMakeRoomPlan.Candidate.Kind
            switch row.category {
            case .installers:
                guard cache.downloadedInstallerPaths.contains(path) else { continue }
                kind = .oldInstaller
            case .cache, .downloads, .models:
                guard let changed = row.item.modifiedAt,
                      now.timeIntervalSince(changed) >= TimeInterval(RoomDeveloperBuildFolders.staleDays) * 86_400 else { continue }
                kind = .cache(RoomLossLabel.of(cache.descriptions.description(of: row.item),
                                              cache.descriptions.subject(of: row.item)))
            case .logs, .buildOutput, .appData, .yourFiles, .unknown:
                continue
            }
            items.append(.init(id: Self.found + row.id, bytes: row.item.bytes, kind: kind, paths: [path],
                               scannedDevice: row.item.scannedDevice))
        }

        if !developer.isScanning && developer.buildFoldersState != .stopped {
            let protected = keptPaths + ignored.map { RoomProtectionPath($0.path) }
            for project in developer.projectScan?.projects ?? []
            where RoomDeveloperBuildFolders.eligible(project, now: now, protected: protected) {
                // A project whose dependencies the person keeps offers only what rebuilds offline.
                let folders = developer.keptDependencyProjects.contains(project.id)
                    ? RoomDeveloperBuildFolders.movable(project, keepingDependencies: false, keptProjects: developer.keptDependencyProjects)
                    : project.buildFolders
                guard !folders.isEmpty else { continue }
                items.append(.project(id: Self.build + project.id, folders: folders))
            }
        }
        return items
    }

    func applySpacePlan(_ plan: RoomMakeRoomPlan, cache: RoomViewModel, developer: RoomDeveloperModel,
                        found: [RoomFoundRow]) {
        guard cache.canEditSelection else { return }
        cache.applySpacePlan(plan)
        guard RoomFolderTrashModel.isAvailable else { return }
        let picked = plan.pickedIDs
        for row in found {
            let id = Self.found + row.id
            if plan.managedIDs.contains(id), picked.contains(id) != cache.found.isTicked(row) { cache.found.toggle(row) }
        }
        developer.keepDependencies = plan.keepDependencies
        let current = developer.buildSelection
        for project in developer.projectScan?.projects ?? [] {
            let id = Self.build + project.id
            if plan.managedIDs.contains(id), picked.contains(id) != current.contains(project.id) {
                developer.toggleBuildFolders(project.id)
            }
        }
    }

    nonisolated struct FolderSelection: Sendable {
        let builds: [(url: URL, project: URL, name: String, bytes: Int64)]
        let found: [RoomFoundRow]
        let own: [UntouchedItem]

        func review(using trash: RoomFolderTrashModel) -> RoomFolderTrashModel.Review? {
            .joining([trash.review(buildFolders: builds), trash.review(found: found), trash.review(untouched: own)],
                     chosen: builds.map { ($0.url, $0.name) } + found.map { ($0.item.url, $0.item.name) }
                         + own.map { ($0.url, $0.url.lastPathComponent) })
        }

        @concurrent func prepareReview(using trash: RoomFolderTrashModel) async -> RoomFolderTrashModel.Review? {
            review(using: trash)
        }
    }

    /// Snapshot the selected rows. Both a plan's picks and hand ticks make the same requests from here.
    func folderSelection(cache: RoomViewModel, developer: RoomDeveloperModel, found: [RoomFoundRow],
                         picked: Set<String>? = nil, now: Date = Date(), keepDependencies: Bool? = nil) -> FolderSelection {
        let selected = developer.buildSelection
        let protected = developer.buildProtections + (cache.ignoreStore?.rules ?? []).map { RoomProtectionPath($0.path) }
        let builds = (developer.projectScan?.projects ?? []).filter { project in
            developer.buildFoldersState != .stopped && RoomDeveloperBuildFolders.eligible(project, now: now, protected: protected)
                && (picked?.contains(Self.build + project.id) ?? selected.contains(project.id))
        }.flatMap { project in
            RoomDeveloperBuildFolders.movable(project, keepingDependencies: keepDependencies ?? developer.keepDependencies,
                                              keptProjects: developer.keptDependencyProjects)
                .map { ($0.url, project.url, project.name + " · " + $0.name, $0.bytes) }
        }
        let chosen = found.filter { $0.tickable && (picked?.contains(Self.found + $0.id) ?? cache.found.isTicked($0)) }
        let own = picked == nil ? availableUntouched(cache: cache).filter { ticked.contains($0.id) } : []
        return FolderSelection(builds: builds, found: chosen, own: own)
    }
}
