#if !ROOM_APP_STORE
import Foundation

/// A proved build folder in a worktree.
public struct WorktreeBuild: Equatable, Sendable, Identifiable {
    public let url: URL
    /// Relative to the worktree.
    public let name: String
    public let proof: WorktreeBuildProof
    public let bytes: Int64
    public let device: UInt64
    public let inode: UInt64
    /// Nil when it is free to go.
    public let hold: WorktreeBuildHold?
    public var id: String { url.path }

    public var content: DeveloperBuildContent {
        switch proof {
        case .rule(let kind): DeveloperProjectScanner.content(for: name, kind: kind)
        case .marker: .mixed
        }
    }
}

/// A linked worktree and the builds in it.
public struct WorktreeBuilds: Equatable, Sendable, Identifiable {
    public let tree: URL
    public let repository: URL
    public let branch: String?
    /// The tool that keeps the worktree, or nil.
    public let tool: String?
    /// The app takes a build out once it has moved to Trash.
    public package(set) var builds: [WorktreeBuild]
    /// What the worktree holds besides the listed builds.
    public let otherBytes: Int64
    /// The rest of the worktree couldn't be measured completely, so `otherBytes` is a lower bound.
    public let partial: Bool
    public let lastChanged: Date?
    public let inUse: Bool
    public var id: String { tree.path }
    public var name: String { tree.lastPathComponent }
    public var project: String { repository.lastPathComponent }
}

public struct WorktreeBuildScan: Equatable, Sendable {
    public package(set) var worktrees: [WorktreeBuilds]
    /// Worktrees Git gave no answer for, or that were past the limit on their number or on the time for asking,
    /// and places that couldn't be listed.
    public let unchecked: Int
    public let scannedAt: Date
}

/// Lists the linked worktrees in the places tools keep them, with the builds in each. It only reads. Blocking work
/// runs off Swift's shared threads.
public enum WorktreeBuildScanner {
    private static let mostWorktrees = 256
    private static let askingAtOnce = 4
    /// After this, Git is asked about no more worktrees.
    private static let askingTime: TimeInterval = 60
    private static let limits = DeveloperProjectScanner.Limits()

    private struct Found: Sendable {
        let worktree: LinkedWorktree
        let tool: String?
    }

    private struct Proved: Sendable {
        let url: URL
        let name: String
        let proof: WorktreeBuildProof
        let device: UInt64
        let inode: UInt64
    }

    private struct Plan: Sendable {
        let found: Found
        let builds: [Proved]
        /// Nil when the running processes couldn't be listed.
        let inUse: Bool?
    }

    /// `skipping` holds full paths that are never offered or measured. Git and the search for cache markers can
    /// still read one that sits inside an ignored folder. A worktree appears only when all of it was measured, so
    /// cancelling returns the finished ones. `progress` hears how many those are.
    public static func scan(home: URL, projects: [URL], skipping: [String] = [],
                            environment: [String: String] = ProcessInfo.processInfo.environment, now: Date = Date(),
                            progress: (@Sendable (Int) -> Void)? = nil) async -> WorktreeBuildScan {
        let skipped = Set(skipping.map { URL(fileURLWithPath: $0).roomLexicallyNormalized.path })
        let (found, missed) = await DeveloperProjectScanner.offPool { stop in
            let places = WorktreePlaces.known(home: home, environment: environment,
                                              projects: WorktreePlaces.repositories(holding: projects, home: home))
            return find(in: places, home: home.roomLexicallyNormalized, environment: environment,
                        skipping: skipped, stop: stop)
        }
        let asked = await answers(found, atOnce: askingAtOnce, until: Date().addingTimeInterval(askingTime)) {
            await WorktreeGit.ignoredFolders(in: $0.worktree)
        }
        let unchecked = missed + asked.missed
        let answered = zip(found, asked.answers).compactMap { item, ignored in ignored.map { (item, $0) } }
        let plans = await DeveloperProjectScanner.offPool { stop in plan(answered, skipping: skipped, stop: stop) }
        let worktrees = await measure(plans, skipping: skipped, now: now, progress: progress)
        return WorktreeBuildScan(worktrees: worktrees.sorted { $0.tree.path < $1.tree.path },
                                 unchecked: unchecked, scannedAt: now)
    }

    /// `ask` for each item, a few at a time, with the answers in the items' order. `missed` counts the items that got
    /// no answer or whose turn came after `until`. Cancelling asks nothing more, and what it cuts off isn't missed.
    static func answers<Item: Sendable, Answer: Sendable>(
        _ items: [Item], atOnce: Int, until: Date, ask: @escaping @Sendable (Item) async -> Answer?
    ) async -> (answers: [Answer?], missed: Int) {
        var answers = [Answer?](repeating: nil, count: items.count)
        var missed = 0
        await withTaskGroup(of: (Int, Answer?).self) { group in
            var next = 0
            func start() {
                guard next < items.count, !Task.isCancelled else { return }
                guard Date() < until else {
                    missed += items.count - next
                    next = items.count
                    return
                }
                let index = next, item = items[next]
                next += 1
                group.addTask { (index, await ask(item)) }
            }
            for _ in 0..<max(1, atOnce) { start() }
            for await (index, answer) in group {
                answers[index] = answer
                if answer == nil, !Task.isCancelled { missed += 1 }
                start()
            }
        }
        return (answers, missed)
    }

    private static func isSkipped(_ url: URL, _ skipped: Set<String>) -> Bool {
        skipped.contains { url.path == $0 || url.path.hasPrefix($0 + "/") }
    }

    private static func find(in places: [WorktreePlace], home: URL, environment: [String: String], skipping: Set<String>,
                             stop: DeveloperProjectScanner.StopFlag) -> (found: [Found], unchecked: Int) {
        var found: [Found] = []
        var unchecked = 0
        var seen: Set<String> = []
        for place in places where !isSkipped(place.url, skipping) {
            if stop.isStopped { break }
            let folders: [(URL, AgentWorkOwner)]
            do {
                folders = try AgentFilesystem.discover(place.url, owner: .project) { isSkipped($0, skipping) }
            } catch {
                unchecked += 1
                continue
            }
            for (folder, _) in folders {
                let tree = URL(fileURLWithPath: folder.path, isDirectory: true)
                // A repository's place can hold another's worktree, which the move would refuse.
                guard seen.insert(tree.path).inserted, let worktree = LinkedWorktree(tree, home: home),
                      WorktreePlaces.holds(tree, repository: worktree.repository, home: home,
                                           environment: environment) else { continue }
                found.append(Found(worktree: worktree, tool: place.tool))
            }
        }
        return (Array(found.prefix(mostWorktrees)), unchecked + max(0, found.count - mostWorktrees))
    }

    /// Proves the builds, then takes one look at the running processes for all the worktrees.
    private static func plan(_ answered: [(Found, [String])], skipping: Set<String>,
                             stop: DeveloperProjectScanner.StopFlag) -> [Plan] {
        var proved: [(found: Found, builds: [Proved])] = []
        for (found, ignored) in answered {
            if stop.isStopped { return [] }
            let tree = found.worktree.tree
            func url(_ name: String) -> URL { tree.appendingPathComponent(name, isDirectory: true) }
            let open = ignored.filter { !isSkipped(url($0), skipping) }
            let builds = WorktreeBuildCheck.proved(in: tree, ignored: open).compactMap { name, proof -> Proved? in
                let folder = url(name)
                // The marker search can reach a skipped folder from one above it.
                guard !isSkipped(folder, skipping),
                      let identity = FolderTrashEngine.identity(of: folder) else { return nil }
                return Proved(url: folder, name: name, proof: proof, device: identity.device, inode: identity.inode)
            }
            proved.append((found, builds))
        }
        guard !proved.isEmpty else { return [] }
        // Room's own scans open folders in worktrees, so its own open files don't count.
        let activity = CopyShareActivity(stop: stop, tracking: Set(proved.map(\.found.worktree.tree)), scope: .otherApps)
        if stop.isStopped { return [] }
        return proved.map {
            Plan(found: $0.found, builds: $0.builds, inUse: activity?.isUsed($0.found.worktree.tree))
        }
    }

    /// For each worktree, its builds and then the rest of it, a few folders at a time against one deadline.
    private static func measure(_ plans: [Plan], skipping: Set<String>, now: Date,
                                progress: (@Sendable (Int) -> Void)?) async -> [WorktreeBuilds] {
        struct Job: Sendable { let plan: Int; let slot: Int; let url: URL; let skipping: Set<String> }
        var jobs: [Job] = []
        for (index, plan) in plans.enumerated() {
            for (slot, build) in plan.builds.enumerated() {
                jobs.append(Job(plan: index, slot: slot, url: build.url, skipping: skipping))
            }
            let tree = plan.found.worktree.tree
            let counted = plan.builds.map(\.url.path) + [tree.appendingPathComponent(".git").path]
            jobs.append(Job(plan: index, slot: plan.builds.count, url: tree, skipping: skipping.union(counted)))
        }
        let deadline = Date().addingTimeInterval(limits.measureTime)
        let maximum = limits.maximumEntriesPerFolder
        var sizes = plans.map { [DeveloperProjectScanner.Size?](repeating: nil, count: $0.builds.count + 1) }
        var finished: [WorktreeBuilds] = []
        await withTaskGroup(of: (Job, DeveloperProjectScanner.Size?).self) { group in
            var next = 0
            func start() {
                guard next < jobs.count else { return }
                let job = jobs[next]
                next += 1
                group.addTask {
                    guard !Task.isCancelled else { return (job, nil) }
                    return (job, await DeveloperProjectScanner.offPool { stop in
                        let size = DeveloperProjectScanner.measure(job.url, maximumEntries: maximum, deadline: deadline,
                                                                   stop: stop, skipping: job.skipping)
                        // Cut short by the stop, not by a limit: there is no answer to show.
                        return size.partial && stop.isStopped ? nil : size
                    })
                }
            }
            for _ in 0..<max(1, limits.measuringAtOnce) { start() }
            for await (job, size) in group {
                start()
                guard let size else { continue }
                sizes[job.plan][job.slot] = size
                let measured = sizes[job.plan].compactMap(\.self)
                guard measured.count == sizes[job.plan].count else { continue }
                finished.append(worktree(plans[job.plan], sizes: measured, now: now))
                progress?(finished.count)
            }
        }
        return finished
    }

    /// `sizes` follows the builds, with the rest of the worktree last.
    private static func worktree(_ plan: Plan, sizes: [DeveloperProjectScanner.Size], now: Date) -> WorktreeBuilds {
        let rest = sizes[plan.builds.count]
        var otherBytes = rest.bytes
        var builds: [WorktreeBuild] = []
        for (build, size) in zip(plan.builds, sizes) {
            // A folder that wasn't read through may be larger than it looks, so it stays in the list.
            guard size.partial || size.bytes >= limits.smallestFolder else {
                otherBytes += size.bytes
                continue
            }
            let hold = if let inUse = plan.inUse {
                WorktreeBuildCheck.hold(size, inUse: inUse, now: now)
            } else {
                WorktreeBuildHold.unread
            }
            builds.append(WorktreeBuild(url: build.url, name: build.name, proof: build.proof, bytes: size.bytes,
                                        device: build.device, inode: build.inode, hold: hold))
        }
        let newest = sizes.map(\.newest).max() ?? 0
        let worktree = plan.found.worktree
        return WorktreeBuilds(tree: worktree.tree, repository: worktree.repository, branch: worktree.branch,
                              tool: plan.found.tool, builds: builds, otherBytes: otherBytes, partial: rest.partial,
                              lastChanged: newest > 0 ? Date(timeIntervalSince1970: TimeInterval(newest)) : nil,
                              inUse: plan.inUse ?? false)
    }
}
#endif
