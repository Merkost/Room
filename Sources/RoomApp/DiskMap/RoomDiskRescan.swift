import RoomCore

/// Evidence belongs to one live map. Nothing here follows a saved map, an access
/// change, or a relaunch. The engine independently verifies every reused file.
nonisolated struct RoomDiskRescan: Sendable {
    enum Action { case full, prepare, verify }

    private(set) var identity: DiskRootIdentity?
    private(set) var location: RoomTreeLocation?
    private(set) var local = false
    private(set) var seed: DiskRefreshSeed?
    private var candidate = false
    private var files = 0
    private var fullPasses = 1

    var next: Action {
        guard candidate, fullPasses == 0 else { return .full }
        return seed == nil ? .prepare : .verify
    }

    init() {}

    init(_ map: DiskTreeReport, location: RoomTreeLocation?, previous: Self? = nil, mode: DiskRefreshMode = .full,
         prepared: DiskRefreshSeed? = nil) {
        identity = map.rootIdentity
        self.location = location
        local = map.isLocal
        files = map.report.fileCount
        guard local, identity != nil, !map.report.isPartial, !map.tree.isPartial, map.report.issues.isEmpty else { return }
        candidate = files >= 4_096 && Self.hasDenseLeaves(map.tree)
        if mode == .manual {
            seed = prepared
            fullPasses = 0
            return
        }
        guard let previous, previous.identity == identity, previous.location == location, candidate else { return }
        if mode == .full {
            // Wait for a stable repeat. A substantially different tree starts over.
            if abs(files - previous.files) <= previous.files / 4 {
                fullPasses = max(0, previous.fullPasses - 1)
            }
            return
        }
        // A changed automatic leaf is measured in full and drops out of the seed.
        // Count files, so a tiny unchanged directory cannot outweigh a busy one.
        let prior = previous.seed?.reusableFiles ?? 0
        guard let prepared, prepared.reusableFiles >= files / 3,
              Double(prepared.reusableFiles) >= Double(prior) * 0.7 else {
            fullPasses = 3
            return
        }
        fullPasses = 0
        seed = prepared
    }

    mutating func invalidate() {
        seed = nil
        fullPasses = 1
    }

    private static func hasDenseLeaves(_ tree: RoomTreeNode) -> Bool {
        var plausible = 0
        func visit(_ node: RoomTreeNode) {
            for child in node.children where child.isDirectory && !child.isPartial && child.fileCount >= 64 {
                if child.children.contains(where: \.isDirectory) {
                    visit(child)
                } else {
                    plausible += child.fileCount
                }
                if plausible >= 1_024 { return }
            }
        }
        visit(tree)
        return plausible >= 1_024
    }
}
