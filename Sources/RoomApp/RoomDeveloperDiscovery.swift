import Foundation
import RoomCore

/// Where Developer looks without being told: known tool folders, and the projects found in the home.
nonisolated struct RoomDeveloperDiscovery: Sendable {
    /// Finds project folders in the home, leaving out the skipped paths.
    let projects: @Sendable (URL, Set<String>) async -> DeveloperProjectFinder.Result
    /// Finds projects of every kind and measures their build folders. `progress` hears the project being measured.
    var buildFolders: (@Sendable (URL, Set<String>, @escaping @Sendable (String) -> Void) async -> DeveloperProjectScan)?
    /// Finds large folders no rule says anything about, given the projects, the names in home already explained and
    /// the skipped paths. Only run when the person asks to have them described.
    var otherFolders: (@Sendable (URL, [DeveloperFoundProject], Set<String>, Set<String>) async -> DeveloperOtherFolders.Result)?
    #if !ROOM_APP_STORE
    /// Lists agents' worktrees and the builds in them, given the projects and the skipped paths. `progress` hears how
    /// many are measured.
    var worktreeBuilds: (@Sendable (URL, [URL], [String], @escaping @Sendable (Int) -> Void) async -> WorktreeBuildScan)?
    #endif

    init(projects: @escaping @Sendable (URL, Set<String>) async -> DeveloperProjectFinder.Result,
         buildFolders: (@Sendable (URL, Set<String>, @escaping @Sendable (String) -> Void) async -> DeveloperProjectScan)? = nil,
         otherFolders: (@Sendable (URL, [DeveloperFoundProject], Set<String>, Set<String>) async -> DeveloperOtherFolders.Result)? = nil) {
        self.projects = projects
        self.buildFolders = buildFolders
        self.otherFolders = otherFolders
    }

    static let standard: RoomDeveloperDiscovery = {
        var discovery = RoomDeveloperDiscovery(projects: { home, skipped in
            await detached { DeveloperProjectFinder.find(home: home, excluding: skipped) }
        }, buildFolders: { home, skipped, progress in
            await detached { await DeveloperProjectScanner.scan(home: home, excluding: skipped, progress: progress) }
        }, otherFolders: { home, projects, known, skipped in
            await detached {
                await DeveloperOtherFolders.find(home: home, projects: projects, known: known, excluding: skipped)
            }
        })
        #if !ROOM_APP_STORE
        discovery.worktreeBuilds = { home, projects, skipped, progress in
            await detached {
                await WorktreeBuildScanner.scan(home: home, projects: projects, skipping: skipped, progress: progress)
            }
        }
        #endif
        return discovery
    }()

    /// A detached task does not inherit cancellation, and Stop must reach the walk.
    private static func detached<T: Sendable>(_ work: @escaping @Sendable () async -> T) async -> T {
        let walk = Task.detached(priority: .userInitiated) { await work() }
        return await withTaskCancellationHandler { await walk.value } onCancel: { walk.cancel() }
    }
}
