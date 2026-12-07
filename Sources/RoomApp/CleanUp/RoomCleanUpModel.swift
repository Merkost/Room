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

    /// Reads dates on disk, off the main thread. `scopes` are the folders macOS lets Room read.
    func look(in map: RoomStoredTree?, home: URL, excluding: Set<String>, scopes: [URL], now: Date = Date()) async {
        #if DEBUG
        if debugHolds { return }
        #endif
        generation += 1
        let mine = generation
        guard let tree = map?.tree else { return install([]) }
        isLooking = true
        let search = Task.detached(priority: .utility) {
            let held = scopes.filter { $0.startAccessingSecurityScopedResource() }
            defer { held.forEach { $0.stopAccessingSecurityScopedResource() } }
            return UntouchedFinder.find(in: tree, root: home, excluding: excluding, now: now)
        }
        let found = await withTaskCancellationHandler { await search.value } onCancel: { search.cancel() }
        guard mine == generation else { return }
        isLooking = false
        if !Task.isCancelled { install(found) }
    }

    /// Takes what moved to Trash off the list, so it never counts twice.
    func removeMoved(_ receipt: FolderTrashReceipt) {
        let moved = receipt.items.filter { $0.status == .trashed }.map(\.originalPath)
        install(untouched.filter { item in
            let path = item.url.standardizedFileURL.path
            return !moved.contains { path == $0 || path.hasPrefix($0 + "/") }
        })
    }

    private func install(_ items: [UntouchedItem]) {
        untouched = items
        // A tick never outlives the thing it was made on.
        ticked.formIntersection(items.map(\.id))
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
               now: Date = Date()) -> [RoomCleanUpItem] {
        guard cache.hasReport, !cache.isScanning, !cache.isPartialScan else { return [] }
        let groups = cache.foundGroups(folderTrash)
        var items = cacheItems(cache)
        items += groups.flatMap(\.rows).filter(\.tickable).map { row in
            let label = row.category == .installers ? nil
                : RoomLossLabel.of(cache.descriptions.description(of: row.item), cache.descriptions.subject(of: row.item))
            let note = label.map { $0.loss.title + "." } ?? "An installer you can probably download again. \(row.item.reason ?? "")"
            return RoomCleanUpItem(id: Self.found + row.id, part: row.category == .installers ? .untouched : .caches,
                                   name: row.item.name, note: note, url: row.item.url, bytes: row.item.bytes,
                                   goingBytes: cache.found.isTicked(row) ? row.item.bytes : 0,
                                   kind: row.category == .installers ? .archives : .apps, changedAt: row.item.modifiedAt,
                                   isFound: true, scannedDevice: row.item.scannedDevice)
        }
        let canMove = folderTrash != nil
        items += (developer.projectScan?.projects ?? []).filter { $0.buildBytes > 0 && RoomDeveloperBuildFolders.isStale($0, now: now) }
            .map { project in
                RoomCleanUpItem(id: Self.build + project.id, part: .builds, name: "\(project.name) builds",
                                note: RoomCleanUpList.buildNote(project, now: now), url: project.url, bytes: project.buildBytes,
                                goingBytes: canMove && developer.buildSelection.contains(project.id) ? project.buildBytes : 0,
                                kind: .developer, changedAt: project.lastChanged, tickable: canMove,
                                scannedDevice: RoomCleanUpList.commonDevice(project.buildFolders.lazy.map(\.scannedDevice)))
            }
        let trashed = folderTrash?.trashedPaths ?? []
        items += untouched.filter { !trashed.contains($0.url.standardizedFileURL.path)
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
                                   changedAt: cache.newestChange(in: sourceID, matches), scannedDevice: cache.selectedDevice(for: key))
        }
        func sentence(_ text: String) -> String { text.prefix(1).uppercased() + text.dropFirst() }
        return cache.sources.filter(\.isAvailable).map {
            item($0.id, $0.id, $0.name, cache.putBack.contains($0.id) ? "You put this back before" : "",
                 $0.previewURL, $0.eligibleBytes, \.isEligible)
        } + cache.recentRows.map {
            item($0.id, $0.sourceID, $0.name, sentence($0.note), $0.previewURL, $0.bytes, \.isRecent)
        } + cache.offeredRows.map {
            item($0.id, $0.sourceID, $0.name, sentence($0.note), $0.previewURL, $0.bytes, \.isOffered)
        }
    }

    private static let found = "found:", build = "build:", own = "own:"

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
                             folderTrash: RoomFolderTrashModel?, keeps: [RoomSortKeep], now: Date = Date(),
                             liveCaches: [RoomMakeRoomPlan.Candidate]? = nil) -> [RoomMakeRoomPlan.Candidate] {
        guard cache.canEditSelection else { return [] }
        let keptPaths = keeps.filter { $0.isCurrent(at: now) }.map(\.path)
        let ignored = cache.ignoreStore?.rules ?? []
        func held(_ path: String) -> Bool {
            RoomIgnoreFilter.keeps(path: path, rules: ignored) || keptPaths.contains { RoomSortSearch.overlaps($0, path) }
        }
        var items = (liveCaches ?? cache.spacePlanCandidates).filter { !$0.paths.contains(where: held) }
        guard let folderTrash, RoomFolderTrashModel.isAvailable, !folderTrash.isMoving else { return items }

        for row in cache.foundGroups(folderTrash).flatMap(\.rows) where row.tickable && !held(row.item.url.path) {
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

        if !developer.isScanning {
            for project in developer.projectScan?.projects ?? []
            where project.fullyRead && !project.partial && RoomDeveloperBuildFolders.isStale(project, now: now) {
                let paths = project.buildFolders.map { $0.url.standardizedFileURL.path }
                guard !paths.contains(where: held) else { continue }
                items.append(.init(id: Self.build + project.id, bytes: project.buildBytes, kind: .oldBuild, paths: paths,
                                   scannedDevice: RoomCleanUpList.commonDevice(project.buildFolders.lazy.map(\.scannedDevice))))
            }
        }
        return items
    }

    func applySpacePlan(_ plan: RoomMakeRoomPlan, cache: RoomViewModel, developer: RoomDeveloperModel,
                        folderTrash: RoomFolderTrashModel?) {
        guard cache.canEditSelection else { return }
        cache.applySpacePlan(plan)
        guard let folderTrash, RoomFolderTrashModel.isAvailable else { return }
        let picked = plan.pickedIDs
        for row in cache.foundGroups(folderTrash).flatMap(\.rows) {
            let id = Self.found + row.id
            if plan.managedIDs.contains(id), picked.contains(id) != cache.found.isTicked(row) { cache.found.toggle(row) }
        }
        for project in developer.projectScan?.projects ?? [] {
            let id = Self.build + project.id
            if plan.managedIDs.contains(id), picked.contains(id) != developer.buildSelection.contains(project.id) {
                developer.toggleBuildFolders(project.id)
            }
        }
    }

    /// The files and folders ticked here, as one review. Caches are moved by their own engine.
    func review(cache: RoomViewModel, developer: RoomDeveloperModel, folderTrash: RoomFolderTrashModel?,
                now: Date = Date(), plan: RoomMakeRoomPlan? = nil) -> RoomFolderTrashModel.Review? {
        guard let folderTrash else { return nil }
        let picked = plan?.pickedIDs
        // Only what this screen lists: a fresh project ticked on Developer is reviewed there.
        let projects = (developer.projectScan?.projects ?? []).filter {
            RoomDeveloperBuildFolders.isStale($0, now: now) && (picked?.contains(Self.build + $0.id) ?? true)
        }
        let listed = Set(projects.map(\.url))
        let builds: [(url: URL, project: URL, name: String, bytes: Int64)] = if plan != nil {
            projects.flatMap { project in
                project.buildFolders.map { ($0.url, project.url, project.name + " · " + $0.name, $0.bytes) }
            }
        } else {
            developer.selectedBuildFolders.filter { listed.contains($0.project) }
        }
        let found = cache.foundGroups(folderTrash).flatMap(\.rows).filter { row in
            row.tickable && (picked?.contains(Self.found + row.id) ?? cache.found.isTicked(row))
        }
        let own = plan == nil ? untouched.filter { ticked.contains($0.id) } : []
        return .joining([folderTrash.review(buildFolders: builds), folderTrash.review(found: found),
                         folderTrash.review(untouched: own)],
                        chosen: builds.map { ($0.url, $0.name) } + found.map { ($0.item.url, $0.item.name) }
                            + own.map { ($0.url, $0.url.lastPathComponent) })
    }

    /// The per-entry rules used both before the mixed review starts and immediately before each folder moves.
    func plannedFolderChecks(for review: RoomFolderTrashModel.Review, cache: RoomViewModel,
                             developer: RoomDeveloperModel, folderTrash: RoomFolderTrashModel) -> RoomPlannedFolderChecks {
        var rules: [String: RoomPlannedFolderChecks.Rule] = [:]
        for row in cache.foundGroups(folderTrash).flatMap(\.rows) where row.tickable {
            let names = RoomFoundList.ownerNames(for: row.item, said: cache.descriptions.description(of: row.item))
            rules[row.item.url.standardizedFileURL.path] = row.category == .installers ? .installer : .found(ownerNames: names)
        }
        if let scan = developer.projectScan {
            for project in scan.projects {
                let paths = Set(project.buildFolders.map { $0.url.standardizedFileURL.path })
                let rule = RoomPlannedFolderChecks.Rule.build(project: project.url, scannedAt: scan.scannedAt, buildPaths: paths)
                for path in paths { rules[path] = rule }
            }
        }
        let named = Set(review.requests.map { $0.url.standardizedFileURL.path })
        return RoomPlannedFolderChecks(rules: rules.filter { named.contains($0.key) })
    }
}
