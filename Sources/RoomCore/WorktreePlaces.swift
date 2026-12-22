#if !ROOM_APP_STORE
import Darwin
import Foundation

/// A folder where Git worktrees are kept.
package struct WorktreePlace: Equatable, Sendable {
    package let url: URL
    /// The tool that keeps its worktrees there, or nil for a `.worktrees` folder.
    package let tool: String?
}

package enum WorktreePlaces {
    /// Places in home first, then the ones inside each project. A project outside home has none.
    static func known(home: URL, environment: [String: String], projects: [URL]) -> [WorktreePlace] {
        let home = home.roomLexicallyNormalized
        func place(_ path: String, in folder: URL, _ tool: String?) -> WorktreePlace {
            WorktreePlace(url: folder.appendingPathComponent(path, isDirectory: true), tool: tool)
        }
        var places = AgentWorkEngine.agentWorktreeRoots(home: home, environment: environment).map { url, owner in
            let tool: String? = switch owner {
            case .codex: "Codex"
            case .claude: "Claude Code"
            case .t3: "T3 Code"
            case .project: nil
            }
            return WorktreePlace(url: url, tool: tool)
        }
        places += [place(".grok/worktrees", in: home, "Grok"), place(".worktrees", in: home, nil)]
        for project in projects.map(\.roomLexicallyNormalized) where project.path.hasPrefix(home.path + "/") {
            places += [place(".claude/worktrees", in: project, "Claude Code"), place(".worktrees", in: project, nil)]
        }
        var seen: Set<String> = []
        return places.filter { seen.insert($0.url.path).inserted }
    }

    /// The repository each project is in: the nearest folder up to it, below home, with a `.git` folder of its own.
    /// A `.git` file only points elsewhere, and no link is followed. The move takes worktrees from a repository's
    /// root only, so places inside projects are looked for there.
    static func repositories(holding projects: [URL], home: URL) -> [URL] {
        let home = home.roomLexicallyNormalized
        return projects.compactMap { project in
            var folder = project.roomLexicallyNormalized
            while folder.path.hasPrefix(home.path + "/") {
                if let git = localSortMetadata(folder.appendingPathComponent(".git"), under: home),
                   git.st_mode & S_IFMT == S_IFDIR { return folder }
                folder = folder.deletingLastPathComponent()
            }
            return nil
        }
    }

    /// Shape only, no disk: a home place, or .claude/worktrees or .worktrees of this very repository.
    static func holds(_ tree: URL, repository: URL, home: URL, environment: [String: String]) -> Bool {
        let path = tree.roomLexicallyNormalized.path
        return known(home: home, environment: environment, projects: [repository])
            .contains { path.hasPrefix($0.url.path + "/") }
    }
}
#endif
