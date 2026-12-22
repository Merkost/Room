#if !ROOM_APP_STORE
import Darwin
import Foundation

/// A folder that Git registered as a linked worktree, and that points back at its registration.
/// Locks and unfinished operations don't matter here: the code in the worktree is never touched.
struct LinkedWorktree: Equatable, Sendable {
    let tree: URL
    /// The folder that holds .git.
    let repository: URL
    /// This worktree's folder under .git/worktrees.
    let admin: URL
    /// Nil when no branch is checked out.
    let branch: String?
    let identity: FileIdentity

    init?(_ tree: URL, home: URL) {
        func owned(_ url: URL, _ type: mode_t) -> stat? {
            guard let info = localSortMetadata(url, under: home), info.st_uid == geteuid(),
                  info.st_mode & S_IFMT == type else { return nil }
            return info
        }
        func line(_ url: URL) -> String? {
            guard owned(url, S_IFREG) != nil, let data = try? AgentFilesystem.smallFile(url),
                  let text = String(data: data, encoding: .utf8), text.hasSuffix("\n"),
                  !text.dropLast().contains("\n"), !text.contains("\0") else { return nil }
            return String(text.dropLast())
        }
        let pointer = tree.appendingPathComponent(".git")
        guard let info = owned(tree, S_IFDIR), let link = line(pointer), link.hasPrefix("gitdir: /") else { return nil }
        let path = String(link.dropFirst("gitdir: ".count))
        let admin = URL(fileURLWithPath: path, isDirectory: true).roomLexicallyNormalized
        let registry = admin.deletingLastPathComponent()
        let common = registry.deletingLastPathComponent()
        let repository = common.deletingLastPathComponent()
        guard admin.path == path, registry.lastPathComponent == "worktrees", common.lastPathComponent == ".git",
              owned(repository, S_IFDIR) != nil, owned(common, S_IFDIR) != nil, owned(admin, S_IFDIR) != nil,
              line(admin.appendingPathComponent("gitdir")) == pointer.path,
              line(admin.appendingPathComponent("commondir")) == "../..",
              let head = line(admin.appendingPathComponent("HEAD")) else { return nil }
        let prefix = "ref: refs/heads/"
        self.tree = tree
        self.repository = repository
        self.admin = admin
        branch = head.hasPrefix(prefix) ? String(head.dropFirst(prefix.count)) : nil
        identity = AgentFilesystem.identity(info)
    }
}
#endif
