import Foundation
import Observation
import RoomCore

/// The Disk Map's multi-select, kept pure: what is ticked anywhere on the map, its total and share, and what can't be.
nonisolated struct RoomMapSelection: Equatable, Sendable {
    struct Room: Equatable, Sendable {
        let path: String          // relative to the map root
        let name: String
        let bytes: Int64
        let protection: FolderProtection?
    }

    private(set) var ticked: [String] = []    // relative paths, in tick order
    /// The map the ticks were made on.
    private var map: String?

    var isEmpty: Bool { ticked.isEmpty }
    var count: Int { ticked.count }

    /// Ticks or unticks a room. A protected room never ticks; the caller shows its sentence instead.
    /// What goes with a ticked folder is never ticked beside it, so nothing is counted or moved twice.
    @discardableResult
    mutating func toggle(_ room: Room) -> FolderProtection? {
        if let protection = room.protection { return protection }
        if let index = ticked.firstIndex(of: room.path) {
            ticked.remove(at: index)
        } else if !isCovered(room.path) {
            ticked.removeAll { $0.hasPrefix(room.path + "/") }
            ticked.append(room.path)
        }
        return nil
    }

    /// Whether a folder it sits in is ticked.
    func isCovered(_ path: String) -> Bool { ticked.contains { path.hasPrefix($0 + "/") } }

    mutating func clear() { ticked.removeAll() }

    /// Called with the map on screen. Ticks are paths relative to a root, so another root's `data` is not this one.
    mutating func shows(map root: String?) {
        if map != root { ticked.removeAll() }
        map = root
    }

    /// Keeps only ticks on what is still there.
    mutating func keep(where isThere: (String) -> Bool) { ticked.removeAll { !isThere($0) } }

    func contains(_ path: String) -> Bool { ticked.contains(path) }

    func bytes(in rooms: [Room]) -> Int64 {
        rooms.filter { ticked.contains($0.path) }.reduce(0) { $0 + $1.bytes }
    }

    /// How much is ticked inside each of `folders`, where anything is.
    func inside(_ folders: [String], of rooms: [Room]) -> [String: Int64] {
        folders.reduce(into: [:]) { found, folder in
            let bytes = rooms.filter { contains($0.path) && $0.path.hasPrefix(folder + "/") }.reduce(Int64(0)) { $0 + $1.bytes }
            if bytes > 0 { found[folder] = bytes }
        }
    }

    /// "2 selected, 102 GB, 24% of your home".
    func line(in rooms: [Room], levelBytes: Int64, place: String) -> String {
        let total = bytes(in: rooms)
        let share = levelBytes > 0 ? Int((Double(total) / Double(levelBytes) * 100).rounded()) : 0
        return "\(count) selected, \(RoomFormat.gb(total)), \(share)% of \(place)"
    }
}

/// Folder moves for the window: the engine, its receipts, and the review in progress. What the person picks
/// (Disk Map, Exact copies) moves in both editions; the App Store edition asks macOS for each folder first.
/// What Room suggests (Clean Up groups, Sort, Developer) is direct only: see `isAvailable`.
@Observable @MainActor
final class RoomFolderTrashModel {
    nonisolated struct Review: Identifiable, Equatable, Sendable {
        let id = UUID()
        var requests: [FolderTrashRequest]
        let names: [String]
        /// Rooms that were ticked but could not be verified, so they are not in this review.
        var dropped: [String] = []
        /// nil for Disk Map folders; "developer" for project build folders.
        var origin: String?
        /// Display only. Moves and receipts always use the original requests.
        var copyLabels: [URL: String] = [:]
        var isBuildFolders: Bool { origin == Self.developer }
        /// Folders Clean Up sorted into a group and the person ticked there.
        var isFound: Bool { origin == Self.found }
        static let developer = "developer"
        static let found = "caches"
        /// Several sorts of things chosen together on Clean Up.
        static let cleanUp = "cleanup"
        var isCleanUp: Bool { origin == Self.cleanUp }
        var bytes: Int64 { requests.reduce(0) { $0 + $1.bytes } }
        var repeatedNameParents: [URL?] {
            RoomReviewNames.parents(for: zip(names, requests).map { ($0, $1.url.deletingLastPathComponent()) })
        }

        /// Several reviews as one. A single one stays what it was, so its own words still fit.
        /// What was chosen and is in none of them is named as dropped, even when nothing is left to move.
        static func joining(_ reviews: [Review?], chosen: [(url: URL, name: String)]) -> Review? {
            let reviews = reviews.compactMap { $0 }
            let requests = reviews.flatMap(\.requests)
            let kept = Set(requests.map(\.url))
            let dropped = chosen.filter { !kept.contains($0.url) }.map(\.name)
            if reviews.isEmpty, dropped.isEmpty { return nil }
            return Review(requests: requests, names: reviews.flatMap(\.names), dropped: dropped,
                          origin: reviews.count == 1 ? reviews[0].origin : cleanUp)
        }

        /// The same review with each item's cautions accepted, in the review's order.
        func accepting(_ cautions: [Set<FolderCaution>]) -> Review {
            var accepted = self
            for index in accepted.requests.indices where cautions.indices.contains(index) {
                accepted.requests[index].accepted = cautions[index]
            }
            return accepted
        }
    }

    /// Whether Room may suggest folders to move: Clean Up groups, untouched files, Sort and Developer build folders.
    nonisolated static var isAvailable: Bool {
        #if ROOM_APP_STORE
        false
        #else
        true
        #endif
    }

    /// Items the person picks on the Disk Map or in Exact copies, their receipts and Put Back. Both editions.
    nonisolated static var movesPicked: Bool { true }

    private(set) var receipts: [FolderTrashReceipt] = []
    private(set) var activity: [RoomActivity] = []
    @ObservationIgnored private var historyRevision: UInt64 = 0
    private(set) var isMoving = false
    private(set) var lastMovedID: UUID?
    var lastMoved: FolderTrashReceipt? { receipts.first { $0.id == lastMovedID } }
    private(set) var message: String?
    /// Cache cleanups and restores in progress elsewhere: one cleanup at a time across Room.
    @ObservationIgnored weak var ignoreStore: RoomIgnoreStore?
    @ObservationIgnored var otherCleanupBusy: () -> Bool = { false }
    @ObservationIgnored private let engine: FolderTrashEngine
    nonisolated let home: URL
    private nonisolated let records: URL

    #if ROOM_APP_STORE
    /// macOS's approval for each exact parent folder, for the review in progress only. Nothing writable is saved.
    /// Replaced only by tests, before a review starts.
    var storeAccess: RoomStoreFolderReview
    private(set) var isPreparingStoreReview = false
    /// The Put Back under review and what macOS is asked for it. Worked out once: the sheet reads it while drawing.
    private var storeRestore: (plan: RoomRestorePlan, locations: [URL])?
    #endif

    init(home: URL = RoomFolderTrashModel.accountHome,
         directory: URL? = nil, trash: (@Sendable (URL) throws -> URL)? = nil) {
        self.home = home
        let room = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Room", isDirectory: true)
        let records = directory ?? room
        self.records = records.standardizedFileURL.resolvingSymlinksInPath()
        let receipts = directory ?? room.appendingPathComponent("FolderReceipts", isDirectory: true)
        engine = FolderTrashEngine(home: home, directory: receipts, records: records, trash: trash)
        #if ROOM_APP_STORE
        storeAccess = RoomStoreFolderReview()
        #endif
    }

    /// The account's home. In the App Store edition the process home is the app's container, which holds none of
    /// the person's files, so protections and Trash checks use the real one.
    nonisolated static var accountHome: URL {
        #if ROOM_APP_STORE
        if let home = RoomStoreEnvironment.userHome {
            return home.standardizedFileURL.resolvingSymlinksInPath()
        }
        #endif
        return FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.resolvingSymlinksInPath()
    }

    func load() async {
        guard !isMoving else { return }
        await look()
    }

    /// Publish the same snapshot for the timeline, the dock and the next restore.
    func look() async {
        guard Self.movesPicked, !Task.isCancelled || isMoving else { return }
        historyRevision &+= 1
        let revision = historyRevision
        let history = await engine.history()
        guard revision == historyRevision else { return }
        let rows = await Self.present(history, engine: engine)
        guard revision == historyRevision, !Task.isCancelled || isMoving else { return }
        if history != receipts { receipts = history }
        if rows != activity { activity = rows }
    }

    var canMove: Bool { Self.movesPicked && !isMoving && !otherCleanupBusy() }

    #if !ROOM_APP_STORE
    nonisolated var copySharing: CopySharing { CopySharing(home: home, records: records) }
    /// A comparison made from Clean Up can invalidate one open in Developer, and vice versa.
    private(set) var sharingRevision = UUID()

    private static var clearedInterruptedShares = false

    /// Once a launch: a share a crash cut short left a hidden copy beside the file. It goes only when identical
    /// to the file at the path. The journal skips shares of any Room still running, this one included.
    func clearInterruptedShares() async {
        guard !Self.clearedInterruptedShares else { return }
        Self.clearedInterruptedShares = true
        let journal = copySharing.journal
        let kept = await Task.detached(priority: .utility) { journal.sweep() }.value
        RoomInterruptedShares.shared.kept = kept
    }

    /// Reserve the same cleanup slot as a move, without creating a Trash receipt.
    func share(_ plan: CopySharePlan, selected: Set<URL>, protected: [RoomProtectionPath],
               progress: (@Sendable (Int) -> Void)? = nil) async -> CopyShareResult? {
        guard canMove else { return nil }
        isMoving = true
        defer { isMoving = false }
        let rules = (ignoreStore?.rules ?? []).map { RoomProtectionPath($0.path) }
        let result = await copySharing.share(plan, selected: selected, protecting: protected + rules, progress: progress)
        if result.shared > 0 || result.recovery != nil {
            sharingRevision = UUID()
            await RoomReclaimCache.shared.clear()
        }
        return result
    }
    #endif

    nonisolated func protection(for url: URL?) -> FolderProtection? {
        guard Self.movesPicked, let url else { return .unverified }
        return FolderTrashEngine.mapProtection(for: url, home: home, records: records)
    }

    /// What each item in a review needs accepted, in the review's order. Build folders are proven by their project.
    func cautions(for review: Review) async -> [Set<FolderCaution>] {
        #if ROOM_APP_STORE
        let scopes = Self.beginSharedReads()
        defer { Self.endSharedReads(scopes) }
        #endif
        var found: [Set<FolderCaution>] = []
        for request in review.requests {
            guard !Task.isCancelled else { return [] }
            // A project's or a worktree's build is proven by what made it.
            found.append(request.project == nil && request.worktree == nil ? await engine.cautions(for: request) : [])
        }
        return Task.isCancelled ? [] : found
    }

    private nonisolated struct ReviewEntry {
        let url: URL
        let name: String
        let bytes: Int64
        var offer: FolderOffer?
        var category: FolderCategory?
        var selectable = true
        var identity: FileIdentity?
        var stamp: FolderTrashStamp?
        /// Disk Map: the item as the map scanned it. Required there; an item whose device or inode differs now,
        /// or a map saved before Room kept this, is left out.
        var mapped: RoomTreeNode.ScannedID?
        var needsMapped = false
    }

    /// Disk Map brings the identity its scan saw. Clean Up brings the scan's original
    /// identity. Sort brings the observation behind the card the person saw.
    private nonisolated func review(entries: [ReviewEntry], origin: String? = nil,
                                    sorted: [String: FolderTrashStamp] = [:]) -> Review? {
        var requests: [FolderTrashRequest] = []
        var names: [String] = []
        var dropped: [String] = []
        let counts = Dictionary(entries.map { ($0.url.standardizedFileURL.path, 1) }, uniquingKeysWith: +)
        for entry in entries {
            guard !Task.isCancelled else { return nil }
            let path = entry.url.standardizedFileURL.path
            let card = sorted[path]
            let identity = card.map { (device: $0.device, inode: $0.inode) } ?? FolderTrashEngine.identity(of: entry.url)
            guard entry.selectable, counts[path] == 1, protection(for: entry.url) == nil, let identity,
                  !entry.needsMapped || entry.mapped == .init(device: identity.device, inode: identity.inode) else {
                dropped.append(entry.name)
                continue
            }
            let stamp = entry.stamp ?? card
            var scanned = entry.identity
            if entry.identity != nil || entry.stamp != nil {
                guard let root = FileIdentity.scanRoot(entry.url), root.device == identity.device, root.inode == identity.inode,
                      entry.identity.map({ $0 == root }) != false, entry.stamp?.matchesRoot(root) != false else {
                    dropped.append(entry.name)
                    continue
                }
                scanned = root
            }
            var request = FolderTrashRequest(url: entry.url, bytes: entry.bytes, device: identity.device, inode: identity.inode,
                                             offer: entry.offer, expectedStamp: stamp)
            request.scannedIdentity = scanned
            request.chosenCategory = entry.category
            requests.append(request)
            names.append(entry.name)
        }
        return requests.isEmpty ? nil : Review(requests: requests, names: names, dropped: dropped, origin: origin)
    }

    /// Disk Map rooms, each with the identity the map's scan recorded for it.
    nonisolated func review(_ rooms: [(url: URL, name: String, bytes: Int64, scanned: RoomTreeNode.ScannedID?)]) -> Review? {
        review(entries: rooms.map {
            ReviewEntry(url: $0.url, name: $0.name, bytes: $0.bytes, mapped: $0.scanned, needsMapped: true)
        })
    }

    nonisolated func review(found rows: [RoomFoundRow], stamps: [String: FolderTrashStamp] = [:]) -> Review? {
        review(entries: rows.map {
            ReviewEntry(url: $0.item.url, name: $0.item.name, bytes: $0.item.bytes, offer: $0.offer,
                        category: $0.category, selectable: $0.tickable, identity: $0.item.scannedIdentity, stamp: $0.item.stamp)
        }, origin: Review.found, sorted: stamps)
    }

    nonisolated func review(untouched items: [UntouchedItem], stamps: [String: FolderTrashStamp] = [:]) -> Review? {
        review(entries: items.map {
            ReviewEntry(url: $0.url, name: $0.url.lastPathComponent, bytes: $0.bytes, offer: .untouched, stamp: $0.stamp)
        }, origin: Review.cleanUp, sorted: stamps)
    }

    /// The folders macOS must allow before anything in a review can move: each item's exact parent.
    nonisolated static func parents(of review: Review) -> [URL] {
        Array(Set(review.requests.map { $0.url.deletingLastPathComponent().standardizedFileURL.path }))
            .sorted().map { URL(fileURLWithPath: $0, isDirectory: true) }
    }

    /// What macOS must allow to put items back: each original folder, and an exact item in Trash only when the
    /// access saved with it no longer works. nil when such an item lacks what Room needs to ask for it.
    nonisolated static func storeRestoreNeeds(_ items: [FolderTrashItem],
        savedAccessWorks: (FolderTrashItem) -> Bool = FolderTrashEngine.savedTrashAccessWorks
    ) -> (parents: [URL], trash: [(url: URL, identity: FileIdentity)])? {
        var trash: [(url: URL, identity: FileIdentity)] = []
        for item in items where !savedAccessWorks(item) {
            guard let path = item.trashPath, let mode = item.trashMode else { return nil }
            trash.append((URL(fileURLWithPath: path), .recorded(device: item.device, inode: item.inode, mode: mode)))
        }
        let parents = Set(items.map { URL(fileURLWithPath: $0.originalPath).deletingLastPathComponent().standardizedFileURL.path })
        return (parents.sorted().map { URL(fileURLWithPath: $0, isDirectory: true) }, trash)
    }

    #if ROOM_APP_STORE
    var isWorking: Bool { isMoving }
    var isScanning: Bool { false }
    var storeReviewLocations: [URL] { storeAccess.locations }
    var storeGrantedPaths: Set<String> { storeAccess.grantedPaths }
    var storeTrashPaths: Set<String> { storeAccess.trashPaths }

    /// Whether every folder this review needs is allowed, and nothing else.
    func storeAllows(_ review: Review) -> Bool {
        storeAccess.allGranted && Set(storeAccess.locations.map(\.path)) == Set(Self.parents(of: review).map(\.path))
    }

    /// Lists the folders to allow for a review, read through the folders the person already shared.
    func prepareStoreMove(_ review: Review) {
        message = nil
        storeRestore = nil
        isPreparingStoreReview = true
        defer { isPreparingStoreReview = false }
        do { try Self.readingShared { try storeAccess.prepare(Self.parents(of: review)) } }
        catch { message = error.localizedDescription }
    }

    func allowStoreReviewLocation(_ url: URL) async {
        guard !isMoving, storeAccess.locations.contains(url) else { return }
        message = nil
        do { try await storeAccess.allow(url) } catch { message = error.localizedDescription }
    }

    func discardStoreReview() {
        guard !isMoving else { return }
        storeAccess.discard()
        storeRestore = nil
    }

    func prepareStoreRestore(_ plan: RoomRestorePlan) {
        message = nil
        storeRestore = nil
        guard case .folders(let items) = plan.items, let needed = Self.storeRestoreNeeds(items) else {
            storeAccess.discard()
            message = "Room can’t ask macOS for these items. Put them back from Trash in Finder."
            return
        }
        isPreparingStoreReview = true
        defer { isPreparingStoreReview = false }
        do {
            try Self.readingShared { try storeAccess.prepare(needed.parents, trashItems: needed.trash) }
            storeRestore = (plan, needed.parents + needed.trash.map(\.url))
        } catch { message = error.localizedDescription }
    }

    func storeAllowsRestore(_ plan: RoomRestorePlan) -> Bool {
        guard let storeRestore, storeRestore.plan == plan else { return false }
        return storeAccess.allGranted && Set(storeAccess.locations.map(\.path)) == Set(storeRestore.locations.map(\.path))
    }

    /// Runs `body` with read access to every folder the person shared with Room.
    static func readingShared<T>(_ body: () throws -> T) rethrows -> T {
        let scopes = beginSharedReads()
        defer { endSharedReads(scopes) }
        return try body()
    }

    static func beginSharedReads() -> [(URL, Bool)] {
        RoomFileAccess.shared.folders.map { ($0.url, $0.url.startAccessingSecurityScopedResource()) }
    }

    static func endSharedReads(_ scopes: [(URL, Bool)]) {
        for (url, active) in scopes where active { url.stopAccessingSecurityScopedResource() }
    }
    #endif

    /// Where the folders still in Trash came from.
    var trashedPaths: Set<String> {
        Set(receipts.flatMap(\.items).filter { $0.status == .trashed }.map(\.originalPath))
    }

    /// Builds the review for project build folders chosen on Developer. Each is checked again on disk when it moves.
    #if ROOM_APP_STORE
    nonisolated func review(buildFolders: [(url: URL, project: URL, name: String, bytes: Int64)]) -> Review? {
        guard Self.isAvailable, let projects = projectRequests(buildFolders) else { return nil }
        return Self.developerReview(projects)
    }
    #else
    /// One review for those and for the builds ticked in agents' worktrees.
    nonisolated func review(buildFolders: [(url: URL, project: URL, name: String, bytes: Int64)],
        worktreeBuilds: [(build: WorktreeBuild, origin: WorktreeOrigin, name: String)] = []) -> Review? {
        guard Self.isAvailable, var found = projectRequests(buildFolders) else { return nil }
        for (build, origin, name) in worktreeBuilds {
            guard !Task.isCancelled else { return nil }
            // What the scan saw, never a fresh reading: the folder must still be that one.
            guard let identity = FolderTrashEngine.identity(of: build.url),
                  identity.device == build.device, identity.inode == build.inode else {
                found.dropped.append(name)
                continue
            }
            var request = FolderTrashRequest(url: build.url, bytes: build.bytes, device: build.device, inode: build.inode)
            request.worktree = origin
            found.requests.append(request)
            found.names.append(name)
        }
        return Self.developerReview(found)
    }
    #endif

    private typealias DeveloperEntries = (requests: [FolderTrashRequest], names: [String], dropped: [String])

    /// nil when the task is cancelled.
    private nonisolated func projectRequests(
        _ folders: [(url: URL, project: URL, name: String, bytes: Int64)]) -> DeveloperEntries? {
        var found: DeveloperEntries = ([], [], [])
        for folder in folders {
            guard !Task.isCancelled else { return nil }
            guard DeveloperProjectScanner.isBuildFolder(folder.url, project: folder.project),
                  let identity = FolderTrashEngine.identity(of: folder.url) else {
                found.dropped.append(folder.name)
                continue
            }
            found.requests.append(FolderTrashRequest(url: folder.url, bytes: folder.bytes, device: identity.device,
                                                     inode: identity.inode, project: folder.project))
            found.names.append(folder.name)
        }
        return found
    }

    private nonisolated static func developerReview(_ found: DeveloperEntries) -> Review? {
        found.requests.isEmpty ? nil
            : Review(requests: found.requests, names: found.names, dropped: found.dropped, origin: Review.developer)
    }

    func move(_ review: Review) async -> FolderTrashReceipt? {
        guard canMove else {
            message = "Room is already moving or restoring something. Try again when it finishes."
            return nil
        }
        if let rules = ignoreStore?.rules,
           review.requests.contains(where: { request in
               #if !ROOM_APP_STORE
               // A worktree's build names no project, and a rule on the project's folder covers it too.
               if let worktree = request.worktree {
                   return RoomWorktreeBuildRows.isKept(request.url, worktree, by: rules.map { RoomProtectionPath($0.path) })
               }
               #endif
               return (request.offer != nil || request.project != nil || review.origin == "copies")
                   && RoomIgnoreFilter.keeps(path: request.url.path, rules: rules)
           }) {
            message = "Your exclusions changed. Review the selection again."
            return nil
        }
        #if ROOM_APP_STORE
        do { try storeAccess.validate(exactly: Self.parents(of: review)) } catch {
            message = error.localizedDescription
            return nil
        }
        defer { discardStoreReview() }
        let scopes = Self.beginSharedReads()
        defer { Self.endSharedReads(scopes) }
        #endif
        isMoving = true
        defer { isMoving = false }
        let receipt: FolderTrashReceipt
        do {
            receipt = try await engine.move(review.requests, origin: review.origin)
        } catch {
            message = "Room could not save a receipt, so nothing moved."
            return nil
        }
        if receipt.movedCount > 0, !receipts.contains(where: { $0.id == receipt.id }) {
            receipts.insert(receipt, at: 0)
        }
        message = Self.summary(receipt)
        if receipt.canRestore { lastMovedID = receipt.id }
        await look()
        return receipt
    }

    /// One plain line about what did not go to plan, or nil when every folder moved and the receipt is safe.
    static func summary(_ receipt: FolderTrashReceipt) -> String? {
        var lines: [String] = []
        let failed = receipt.failedCount
        let noun = receipt.origin == Review.developer ? "folder" : "item"
        if failed > 0 {
            lines.append(failed == 1 ? "1 \(noun) did not move. It is where it was." : "\(failed) \(noun)s did not move. They are where they were.")
        }
        if let stranded = stranded(receipt) { lines.append(stranded) }
        if receipt.receiptWriteFailed {
            lines.append("Room could not finish writing the receipt. Restore works until Room quits.")
        }
        return lines.isEmpty ? nil : lines.joined(separator: " ")
    }

    /// What left its place and Room can't put back, or nil.
    nonisolated static func stranded(_ receipt: FolderTrashReceipt) -> String? {
        receipt.items.first { $0.status == .trashed && $0.trashPath == nil }?.message
    }

    /// Restores and says what happened: "Put back", or how many came back and why the rest stayed.
    @discardableResult
    func restore(_ id: UUID) async -> String {
        guard let plan = activity.first(where: { $0.id == id })?.restorePlan,
              let updated = await restore(plan) else { return "Room couldn’t put these items back. Check History." }
        return Self.restoreOutcome(updated)
    }

    func restore(_ plan: RoomRestorePlan) async -> FolderTrashReceipt? {
        guard canMove, owns(plan.id), case .folders(let items) = plan.items, !items.isEmpty else { return nil }
        #if ROOM_APP_STORE
        guard let storeRestore, storeRestore.plan == plan else {
            message = RoomStoreAccessError.approvalRequired.errorDescription
            return nil
        }
        do { try storeAccess.validate(exactly: storeRestore.locations) } catch {
            message = error.localizedDescription
            return nil
        }
        defer { discardStoreReview() }
        let scopes = Self.beginSharedReads()
        defer { Self.endSharedReads(scopes) }
        #endif
        isMoving = true
        defer { isMoving = false }
        let updated = await engine.restore(receiptID: plan.id, scope: .only(items))
        await look()
        return updated
    }

    static func restoreOutcome(_ receipt: FolderTrashReceipt) -> String {
        let moved = receipt.items.filter { $0.status == .trashed || $0.status == .restored }
        let back = moved.filter { $0.status == .restored }.count
        if back == moved.count { return "Put back" }
        let reason = moved.first { $0.status == .trashed }?.message ?? "The rest stays in Trash."
        return "\(back) of \(moved.count) put back. \(reason)"
    }

    /// Build the file list once per observation, away from the window's main thread.
    @concurrent private static func present(_ records: [FolderTrashReceipt], engine: FolderTrashEngine) async -> [RoomActivity] {
        var rows: [RoomActivity] = []
        for receipt in records where receipt.movedCount > 0 {
            let recovery = receipt.canRestore ? await engine.recoveryOptions(receipt) : [:]
            let details = receipt.items.compactMap { item -> RoomActivityItem? in
                guard item.status == .trashed || item.status == .restored else { return nil }
                return RoomActivityItem(name: (item.originalPath as NSString).lastPathComponent,
                    path: item.originalPath, message: item.message ?? "", isRestored: item.status == .restored,
                    canRestore: item.status == .trashed && item.trashPath != nil, bytes: item.bytes,
                    source: receipt.origin ?? "diskMap", device: item.device, restoreState: recovery[item.originalPath])
            }
            rows.append(RoomActivity(id: receipt.id, date: receipt.date, bytes: receipt.movedBytes,
                itemCount: details.count, restoredCount: receipt.restoredCount, errorCount: receipt.failedCount,
                canRestore: receipt.canRestore, stranded: stranded(receipt), seen: FolderTrashEngine.observation(receipt),
                title: activityTitle(receipt), namesFiles: receipt.origin != Review.developer,
                details: details, originals: .folders(receipt.items)))
        }
        return rows
    }

    func verifiedTrashURL(receiptID: UUID, item: FolderTrashItem) async -> URL? {
        guard Self.movesPicked, owns(receiptID), !isMoving else { return nil }
        return await engine.verifiedTrashURL(receiptID: receiptID, item: item)
    }

    func owns(_ id: UUID) -> Bool { receipts.contains { $0.id == id } }

    nonisolated static func activityTitle(_ receipt: FolderTrashReceipt) -> String {
        let count = receipt.movedCount
        // Build folders share a handful of names, so those say nothing.
        if receipt.origin == Review.developer { return count == 1 ? "1 build folder" : "\(count) build folders" }
        let moved = receipt.items.filter { $0.status == .trashed || $0.status == .restored }
        return RoomReceiptName.make(moved.map { (name: ($0.originalPath as NSString).lastPathComponent, bytes: $0.bytes) }) ?? ""
    }
}

#if !ROOM_APP_STORE
/// Copies an interrupted share left that differ from the file at their path. Room keeps them and says so,
/// since either one could be the version the person wants.
@Observable @MainActor
final class RoomInterruptedShares {
    static let shared = RoomInterruptedShares()
    var kept: [URL] = []

    /// The files to show in Finder: what each kept folder still holds.
    var files: [URL] {
        kept.flatMap { folder in
            (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        }
    }

    /// Once the person has dealt with a copy, the note goes.
    func prune() {
        let left = kept.filter { FileManager.default.fileExists(atPath: $0.path) }
        if left != kept { kept = left }
    }
}
#endif
