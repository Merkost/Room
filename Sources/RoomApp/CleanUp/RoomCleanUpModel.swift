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
    /// The free space wanted. Kept in memory only.
    private(set) var amount: RoomSpaceAmount?
    /// The amount the disk has since come to have.
    private(set) var reached: Int64?
    /// Overview asked for the review. Clean Up presses its own button for it, once.
    private(set) var reviewRequested = false
    #if !ROOM_APP_STORE
    /// A door asked for One by one. It waits here while Room still looks for big files.
    private(set) var oneByOneRequested = false
    #endif
    /// What the last pick ticked. `canUndoPick` says whether Undo still stands.
    private(set) var lastPick: Set<String> = []
    private(set) var isPicking = false
    /// Tests change things here while a pick waits.
    @ObservationIgnored var duringPick: (@MainActor () async -> Void)?
    @ObservationIgnored private var generation = 0
    /// The date of the home map last searched, which is nil where there was no map. Nothing before the first search.
    private var searched: Date??
    @ObservationIgnored private var wasMissing = false
    @ObservationIgnored private var picked: PickMoment?
    /// When a pick fell short because the rest was in use. Until something changes there is nothing to add.
    private var usedUp: UsedUp?

    func toggle(_ id: String, keeps: RoomSortStore = .shared, now: Date = Date()) {
        guard let file = untouched.first(where: { $0.id == id }) else { return }
        if ticked.remove(id) == nil {
            ticked.insert(id)
            endKeep(RoomSortItem(file), in: keeps, now: now)
        }
        forgetPick()
    }

    /// A tick by hand on a found folder or installer.
    func toggle(_ row: RoomFoundRow, cache: RoomViewModel, keeps: RoomSortStore = .shared, now: Date = Date()) {
        cache.found.toggle(row)
        if row.category == .installers, cache.found.isTicked(row) { endKeep(RoomSortItem(row.item), in: keeps, now: now) }
    }

    /// Ticking what was kept says it may go after all.
    private func endKeep(_ item: RoomSortItem?, in keeps: RoomSortStore, now: Date) {
        if let item { keeps.forget(item, at: now) }
    }

    /// Stops at the disk's capacity. Nothing above zero clears the amount.
    func setAmount(_ bytes: Int64?, disk: RoomVolumeCapacity?) {
        reached = nil
        wasMissing = false
        usedUp = nil
        amount = bytes.flatMap { $0 > 0 ? RoomSpaceAmount(wanted: min($0, disk?.capacityBytes ?? $0)) : nil }
        if let disk { diskChanged(disk) }
    }

    /// The one way from a door to Clean Up. An amount is only filled in: ticking is up to Pick for me and the person.
    func take(_ request: RoomCleanUpRequest, disk: RoomVolumeCapacity?, navigation: RoomWindowNavigation) {
        navigation.select(.screen(.clean), origin: .controlActivation)
        switch request {
        case .amount(let bytes?): setAmount(bytes, disk: disk)
        case .amount(nil): break
        case .review: reviewRequested = true
        #if !ROOM_APP_STORE
        case .oneByOne: oneByOneRequested = true
        #endif
        }
    }

    func takeReviewRequest() -> Bool {
        defer { reviewRequested = false }
        return reviewRequested
    }

    #if !ROOM_APP_STORE
    func takeOneByOneRequest() -> Bool {
        defer { oneByOneRequested = false }
        return oneByOneRequested
    }

    func forgetOneByOne() { oneByOneRequested = false }

    /// The file was opened since the list found it, and is otherwise the same.
    func renew(_ item: RoomSortItem, cache: RoomViewModel) {
        if item.installer {
            cache.renewInstaller(item)
        } else if let index = untouched.firstIndex(where: { $0.url.standardizedFileURL.path == item.id }) {
            untouched[index].stamp = item.stamp
        }
    }

    /// The ticked files that no longer look as the list found them. Only each file or folder itself is read.
    func tickedAndTouched(cache: RoomViewModel) -> [RoomSortItem] {
        availableUntouched(cache: cache).filter { ticked.contains($0.id) }.compactMap { RoomSortItem($0) }.filter { item in
            FileIdentity.scanRoot(item.url).map { !item.stamp.matchesRoot($0) } ?? false
        }
    }

    /// Those that were only opened are still what was ticked. The review leaves out the rest.
    func renewOpened(_ items: [RoomSortItem], cache: RoomViewModel, read: (RoomSortItem) async -> RoomSortItem?) async {
        for item in items {
            guard let current = await read(item), !Task.isCancelled,
                  untouched.contains(where: { RoomSortItem($0) == item }) else { continue }
            renew(current, cache: cache)
        }
    }

    /// The file changed since the list found it, or is gone.
    func drop(_ item: RoomSortItem, cache: RoomViewModel) {
        if item.installer {
            Task { await cache.refreshInstallers() }
        } else {
            install(untouched.filter { $0.url.standardizedFileURL.path != item.id })
        }
    }
    #endif

    /// Whether big files in this map are still to be found. A new map is here a moment before its search starts.
    func isSearching(_ map: RoomStoredTree?) -> Bool {
        isLooking || searched != .some(map?.scannedAt)
    }

    /// What a review says it works towards, while the disk doesn't have the amount yet.
    func reviewGoal(on disk: RoomVolumeCapacity?) -> RoomSpacePlanGoal? {
        guard let disk, let wanted = amount?.wanted, wanted > disk.freeBytes else { return nil }
        return RoomSpacePlanGoal(disk: disk, freeTarget: wanted)
    }

    /// Only free space counts. An amount the disk had from the start is never "reached".
    func diskChanged(_ disk: RoomVolumeCapacity) {
        guard let wanted = amount?.wanted else { return }
        if wanted > disk.freeBytes {
            wasMissing = true
        } else if wasMissing {
            reached = wanted
            amount = nil
            wasMissing = false
        }
    }

    /// A move changes what a pick was counted against, so it can no longer be taken back.
    func forgetPick() {
        lastPick = []
        usedUp = nil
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
        let excluded = ProtectedPlaces(paths.map(RoomProtectionPath.init))
        return untouched.filter { !excluded.overlaps(RoomProtectionPath($0.id)) }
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

    /// Reads dates on disk, off the main thread. `keeps` say what no folder may take along, and `inTrash` where things in
    /// Trash go when they are put back. `scopes` are the folders macOS lets Room read.
    func look(in map: RoomStoredTree?, home: URL, excluding: Set<String>, inTrash: Set<String>, keeps: () -> [RoomSortKeep],
              scopes: [URL], now: Date = Date(), smallest: Int64 = UntouchedFinder.smallest) async {
        searched = .some(map?.scannedAt)
        #if DEBUG
        if debugHolds { return }
        #endif
        generation += 1
        let mine = generation
        guard let tree = map?.tree else { isLooking = false; return install([]) }
        install(self.excluding(excluding))
        isLooking = true
        let kept = RoomSortKeep.current(keeps(), at: now)
        let search = Task.detached(priority: .utility) {
            let held = scopes.filter { $0.startAccessingSecurityScopedResource() }
            defer { held.forEach { $0.stopAccessingSecurityScopedResource() } }
            return UntouchedFinder.findForCleanUp(in: tree, root: home, excluding: excluding, kept: kept, inTrash: inTrash,
                                                  now: now, smallest: smallest)
        }
        let found = await withTaskCancellationHandler { await search.value } onCancel: { search.cancel() }
        guard mine == generation else { return }
        isLooking = false
        guard !Task.isCancelled else { return }
        // Kept while Room looked: neither what holds it nor what's in it may be listed. The next search looks closer.
        let since = RoomSortKeep.current(keeps(), at: now).filter { kept[$0.key] != $0.value }.keys.map(RoomProtectionPath.init)
        install(found.filter { item in
            let place = RoomProtectionPath(item.id)
            return !since.contains { $0 != place && $0.overlaps(place) }
        })
    }

    /// Takes what moved to Trash off the list, so it never counts twice.
    func removeMoved(_ receipt: FolderTrashReceipt) {
        let moved = receipt.items.filter { $0.status == .trashed }.map(\.originalPath)
        if !moved.isEmpty { forgetPick() }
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
    /// until a check has finished. `keeps` say which of the person's own files and installers are kept.
    func items(cache: RoomViewModel, developer: RoomDeveloperModel, folderTrash: RoomFolderTrashModel?, home: URL,
               now: Date = Date(), foundGroups: [RoomFoundGroup]? = nil, keeps: [RoomSortKeep] = []) -> [RoomCleanUpItem] {
        guard cache.hasReport, !cache.isScanning, !cache.isPartialScan else { return [] }
        let kept = RoomSortKeeps(keeps)
        func keptUntil(_ card: RoomSortItem?) -> Date? { card.flatMap { kept.keep(for: $0, now: now)?.until } }
        let groups = foundGroups ?? cache.foundGroups(folderTrash)
        var items = cacheItems(cache)
        items += groups.flatMap(\.rows).filter(\.tickable).map { row in
            let label = row.category == .installers ? nil
                : RoomLossLabel.of(cache.descriptions.description(of: row.item), cache.descriptions.subject(of: row.item))
            let card = row.category == .installers ? RoomSortItem(row.item) : nil
            let until = keptUntil(card)
            let note = until.map { RoomCleanUpList.keptNote($0) } ?? label.map { $0.loss.title + "." }
                ?? "An installer you can probably download again. \(row.item.reason ?? "")"
            return RoomCleanUpItem(id: Self.foundID(row.id), part: row.category == .installers ? .untouched : .caches,
                                   name: row.item.name, note: note, url: row.item.url, bytes: row.item.bytes,
                                   goingBytes: cache.found.isTicked(row) ? row.item.bytes : 0,
                                   kind: row.category == .installers ? .archives : .apps, changedAt: row.item.modifiedAt,
                                   isFound: true, scannedDevice: row.item.scannedDevice, comesBack: label?.comesBack == true,
                                   keptUntil: until, card: card)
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
                                scannedDevice: RoomCleanUpList.commonDevice(folders.lazy.map(\.scannedDevice)),
                                // `eligible` leaves out a folder with archives or anything Room can't name.
                                comesBack: true)
            }
        let trashed = folderTrash?.trashedPaths ?? []
        items += availableUntouched(cache: cache).filter { !trashed.contains($0.url.standardizedFileURL.path)
                || FileManager.default.fileExists(atPath: $0.url.path) }.map { item in
            let card = RoomSortItem(item)
            let until = keptUntil(card)
            let note = until.map { RoomCleanUpList.keptNote($0) } ?? RoomCleanUpList.untouchedNote(item, home: home, now: now)
            return RoomCleanUpItem(id: Self.own + item.id, part: .untouched, name: item.url.lastPathComponent,
                            note: note, url: item.url, bytes: item.bytes,
                            goingBytes: canMove && ticked.contains(item.id) ? item.bytes : 0,
                            kind: item.kind.flatMap(StorageKind.init(rawValue:)) ?? .documents, changedAt: item.changedAt,
                            tickable: canMove, scannedDevice: item.scannedDevice, keptUntil: until, card: card)
        }
        return RoomCleanUpList.sorted(items)
    }

    /// The rows One by one goes through: what can be ticked and is neither ticked nor kept.
    nonisolated static func cards(_ rows: [RoomCleanUpItem]) -> [RoomSortItem] {
        rows.filter { $0.part == .untouched && $0.tickable && !$0.isTicked && $0.keptUntil == nil }.compactMap(\.card)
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
                                   changedAt: cache.newestChange(for: key), scannedDevice: cache.selectedDevice(for: key),
                                   comesBack: cache.comesBack(sourceID, matches))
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

    /// Ticks or unticks an item wherever its tick is stored.
    func toggle(_ item: RoomCleanUpItem, cache: RoomViewModel, developer: RoomDeveloperModel,
                folderTrash: RoomFolderTrashModel?, keeps: RoomSortStore = .shared, now: Date = Date()) {
        guard item.tickable else { return }
        if item.id.hasPrefix(Self.found) {
            let id = String(item.id.dropFirst(Self.found.count))
            if let row = cache.foundGroups(folderTrash).flatMap(\.rows).first(where: { $0.id == id }) {
                toggle(row, cache: cache, keeps: keeps, now: now)
            }
        } else if item.id.hasPrefix(Self.build) {
            developer.toggleBuildFolders(String(item.id.dropFirst(Self.build.count)))
        } else if item.id.hasPrefix(Self.own) {
            toggle(String(item.id.dropFirst(Self.own.count)), keeps: keeps, now: now)
        } else {
            cache.toggleSelection(id: item.id)
        }
    }

    /// Only known move routes enter a plan. New kinds in Clean Up stay outside it until explicitly supported.
    func spacePlanCandidates(cache: RoomViewModel, developer: RoomDeveloperModel,
                             folderTrash: RoomFolderTrashModel?, keeps: [RoomSortKeep], found: [RoomFoundRow],
                             now: Date = Date(), liveCaches: [RoomMakeRoomPlan.Candidate]? = nil) -> [RoomMakeRoomPlan.Candidate] {
        guard cache.canEditSelection else { return [] }
        let protected = RoomSortKeep.currentPaths(keeps, at: now)
            + (cache.ignoreStore?.rules ?? []).map { RoomProtectionPath($0.path) }
        // Asked again after each tick, for every cache there is.
        let places = ProtectedPlaces(protected)
        func held(_ path: String) -> Bool { places.overlaps(RoomProtectionPath(path)) }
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

    /// Adds safe ticks until what is missing is covered. It never unticks, and never touches the person's own files or
    /// anything they unticked. What can change while it waits is asked for again afterwards.
    func pick(cache: RoomViewModel, developer: RoomDeveloperModel, folderTrash: RoomFolderTrashModel?, home: URL,
              disk: () -> RoomVolumeCapacity?, keeps: () -> [RoomSortKeep], waiting: () -> Int64,
              now: Date = Date()) async {
        let folderTrash = RoomFolderTrashModel.isAvailable ? folderTrash : nil
        func currentScan() -> RoomSpacePlanScan? {
            .current(cache: cache, developer: developer, folderTrash: folderTrash, disk: disk())
        }
        guard !isPicking, let amount, cache.canEditSelection, disk() != nil, let scan = currentScan() else { return }
        isPicking = true
        defer { isPicking = false }
        let liveCaches = await cache.liveSpacePlanCandidates()
        let groups = if let folderTrash {
            await cache.foundGroupsInput(folderTrash).readGroups()
        } else {
            [RoomFoundGroup]()
        }
        await duringPick?()
        // An amount that came in meanwhile, from a link for example, isn't the one that was asked for.
        guard !Task.isCancelled, cache.canEditSelection, currentScan() == scan, self.amount == amount,
              let disk = disk() else { return }

        let listed = items(cache: cache, developer: developer, folderTrash: folderTrash, home: home, now: now,
                           foundGroups: groups)
        let waits = waiting(), kept = keeps(), found = groups.flatMap(\.rows)
        func more(_ missing: Int64) -> Set<String> {
            additions(missing: missing, cache: cache, developer: developer, folderTrash: folderTrash, disk: disk, keeps: kept,
                      found: found, now: now, liveCaches: liveCaches)
        }
        let missing = amount.reading(disk: disk, items: listed, waiting: waits).missing
        let added = more(missing)
        if !added.isEmpty {
            func ids(_ prefix: String) -> Set<String> {
                Set(added.filter { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) })
            }
            let rows = ids(Self.found)
            cache.tick(added)
            cache.found.tick(found.filter { rows.contains($0.id) })
            developer.tick(ids(Self.build))
            lastPick = added
            picked = PickMoment(cache: cache, developer: developer)
        }
        let ticked = added.isEmpty ? listed : items(cache: cache, developer: developer, folderTrash: folderTrash, home: home,
                                                    now: now, foundGroups: groups)
        let left = amount.reading(disk: disk, items: ticked, waiting: waits).missing
        if left > 0, more(left).isEmpty { usedUp = UsedUp(cache: cache, developer: developer) }
    }

    /// Whether a pick could add anything to what is ticked, going by the scan. It doesn't ask which apps are open, so a
    /// pick can still find that everything left is in use, and that is remembered.
    func canAdd(cache: RoomViewModel, developer: RoomDeveloperModel, folderTrash: RoomFolderTrashModel?,
                disk: RoomVolumeCapacity?, keeps: [RoomSortKeep], found: [RoomFoundRow], now: Date = Date()) -> Bool {
        guard amount != nil, let disk, usedUp != UsedUp(cache: cache, developer: developer) else { return false }
        return !additions(missing: 1, cache: cache, developer: developer,
                          folderTrash: RoomFolderTrashModel.isAvailable ? folderTrash : nil, disk: disk, keeps: keeps,
                          found: found, now: now).isEmpty
    }

    /// Whether Keep dependencies is on and there are some to keep, so a pick adds less than it could.
    func holdsDependencies(cache: RoomViewModel, developer: RoomDeveloperModel, folderTrash: RoomFolderTrashModel?,
                           disk: RoomVolumeCapacity?, keeps: [RoomSortKeep], found: [RoomFoundRow], now: Date = Date()) -> Bool {
        guard amount != nil, developer.keepDependencies else { return false }
        let candidates = spacePlanCandidates(cache: cache, developer: developer,
                                             folderTrash: RoomFolderTrashModel.isAvailable ? folderTrash : nil,
                                             keeps: keeps, found: found, now: now)
        return RoomMakeRoomPlan.Prepared(candidates, disk: disk).hasDependencies
    }

    /// What a pick adds and what the panel says about it come from here, so they can't disagree.
    private func additions(missing: Int64, cache: RoomViewModel, developer: RoomDeveloperModel, folderTrash: RoomFolderTrashModel?,
                           disk: RoomVolumeCapacity, keeps: [RoomSortKeep], found: [RoomFoundRow], now: Date,
                           liveCaches: [RoomMakeRoomPlan.Candidate]? = nil) -> Set<String> {
        var excluded = cache.selection.union(cache.untickedByHand)
        excluded.formUnion(found.filter(cache.found.isTicked).map { Self.found + $0.id })
        excluded.formUnion(cache.found.untickedByHand.map { Self.found + $0 })
        excluded.formUnion(developer.buildSelection.union(developer.untickedByHand).map { Self.build + $0 })
        let candidates = spacePlanCandidates(cache: cache, developer: developer, folderTrash: folderTrash, keeps: keeps,
                                             found: found, now: now, liveCaches: liveCaches)
            .filter { !excluded.contains($0.id) }
        return RoomMakeRoomPlan.additions(from: candidates, missing: missing, disk: disk,
                                          keepDependencies: developer.keepDependencies,
                                          taken: tickedPaths(cache: cache, developer: developer, found: found))
    }

    /// Everything the two answers above depend on; how large the amount is isn't part of it. A view asks them again when
    /// this changes, and not on every redraw.
    func addQuestion(cache: RoomViewModel, developer: RoomDeveloperModel, folderTrash: RoomFolderTrashModel?,
                     disk: RoomVolumeCapacity?, keeps: [RoomSortKeep], found: [RoomFoundRow]) -> AddQuestion? {
        guard amount != nil else { return nil }
        return AddQuestion(
            device: disk?.device, moment: PickMoment(cache: cache, developer: developer), usedUp: usedUp,
            ticks: [cache.selection, cache.found.ticked, developer.buildSelection, ticked],
            ready: [cache.canEditSelection, developer.isScanning, folderTrash?.isMoving == true, developer.keepDependencies],
            buildsStopped: developer.buildFoldersState == .stopped, keptProjects: developer.keptDependencyProjects,
            keeps: keeps, ignored: (cache.ignoreStore?.rules ?? []).map(\.path), found: found,
            installers: cache.downloadedInstallerPaths)
    }

    struct AddQuestion: Equatable {
        fileprivate let device: UInt64?
        fileprivate let moment: PickMoment
        fileprivate let usedUp: UsedUp?
        fileprivate let ticks: [Set<String>]
        fileprivate let ready: [Bool]
        fileprivate let buildsStopped: Bool
        fileprivate let keptProjects: RoomProjectKeeps
        fileprivate let keeps: [RoomSortKeep]
        fileprivate let ignored: [String]
        fileprivate let found: [RoomFoundRow]
        fileprivate let installers: Set<String>
    }

    /// Where everything ticked in Clean Up is, so a pick takes nothing above or inside it.
    private func tickedPaths(cache: RoomViewModel, developer: RoomDeveloperModel, found: [RoomFoundRow]) -> [String] {
        let urls = cache.cleanupCandidates(matching: cache.selectedEntryIDs).values.map(\.url)
            + found.filter(cache.found.isTicked).map(\.item.url)
            + developer.selectedBuildFolders.map(\.url)
            + availableUntouched(cache: cache).filter { ticked.contains($0.id) }.map(\.url)
        return urls.map(\.standardizedFileURL.path)
    }

    /// No tick by hand, finished scan or move since the pick.
    func canUndoPick(cache: RoomViewModel, developer: RoomDeveloperModel) -> Bool {
        !lastPick.isEmpty && cache.canEditSelection && picked == PickMoment(cache: cache, developer: developer)
    }

    func undoPick(cache: RoomViewModel, developer: RoomDeveloperModel) {
        guard canUndoPick(cache: cache, developer: developer) else { return }
        func ids(_ prefix: String) -> Set<String> {
            Set(lastPick.filter { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) })
        }
        cache.untick(lastPick)
        cache.found.untick(ids(Self.found))
        developer.untick(ids(Self.build))
        forgetPick()
    }

    fileprivate struct PickMoment: Equatable {
        let report: UUID?
        let projects: Date?
        let revisions: [Int]

        @MainActor init(cache: RoomViewModel, developer: RoomDeveloperModel) {
            report = cache.spacePlanReportID
            projects = developer.projectScan?.scannedAt
            revisions = [cache.undoRevision, cache.found.handRevision, developer.undoRevision]
        }
    }

    /// A tick by hand, a finished scan or a move ends it, and so does letting dependencies go.
    fileprivate struct UsedUp: Equatable {
        let moment: PickMoment
        let keepDependencies: Bool

        @MainActor init(cache: RoomViewModel, developer: RoomDeveloperModel) {
            moment = PickMoment(cache: cache, developer: developer)
            keepDependencies = developer.keepDependencies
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
    }

    /// Snapshot the selected rows.
    func folderSelection(cache: RoomViewModel, developer: RoomDeveloperModel, found: [RoomFoundRow],
                         now: Date = Date()) -> FolderSelection {
        let selected = developer.buildSelection
        let protected = developer.buildProtections + (cache.ignoreStore?.rules ?? []).map { RoomProtectionPath($0.path) }
        let builds = (developer.projectScan?.projects ?? []).filter { project in
            developer.buildFoldersState != .stopped && RoomDeveloperBuildFolders.eligible(project, now: now, protected: protected)
                && selected.contains(project.id)
        }.flatMap { project in
            RoomDeveloperBuildFolders.movable(project, keepingDependencies: developer.keepDependencies,
                                              keptProjects: developer.keptDependencyProjects)
                .map { ($0.url, project.url, project.name + " · " + $0.name, $0.bytes) }
        }
        let chosen = found.filter { $0.tickable && cache.found.isTicked($0) }
        let own = availableUntouched(cache: cache).filter { ticked.contains($0.id) }
        return FolderSelection(builds: builds, found: chosen, own: own)
    }
}
