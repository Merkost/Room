#if !ROOM_APP_STORE
import Foundation

enum WorktreeGit {
    /// Relative paths of whole folders Git ignores, without the trailing "/". nil: Git refused, was slow, or the settings aren't safe.
    /// A folder is listed when a rule names it, or when every file in it is ignored. Nothing in it is committed.
    /// The paths may overlap: a folder can be listed along with folders inside it.
    static func ignoredFolders(in worktree: LinkedWorktree, timeout: TimeInterval = 8) async -> [String]? {
        func run(_ arguments: [String]) async -> Data? {
            let result = try? await AgentCommand.run(URL(fileURLWithPath: "/usr/bin/git"),
                AgentGit.options + ["--no-lazy-fetch"] + arguments, worktree.tree, timeout)
            // A warning means Git may not have seen everything.
            guard let result, result.status == 0, result.stderr.isEmpty else { return nil }
            return result.data
        }
        var scopes = [["--local"]]
        let own = worktree.admin.appendingPathComponent("config.worktree")
        if AgentFilesystem.exists(own) { scopes.append(["--file", own.path]) }
        for scope in scopes {
            guard let names = await run(["config"] + scope + ["--no-includes", "--null", "--name-only", "--list"]),
                  !names.split(separator: 0).contains(where: {
                      AgentGit.isRedirectingSetting(String(decoding: $0, as: UTF8.self))
                  }) else { return nil }
        }
        // Always the whole worktree: asked about a path below an ignored folder, Git stops with an error.
        guard let output = await run(["ls-files", "--others", "--ignored", "--exclude-standard",
                                      "--directory", "-z"]) else { return nil }
        return folders(in: output)
    }

    /// The folders in Git's NUL-separated answer. Nil when there are too many to check.
    static func folders(in output: Data) -> [String]? {
        let slash = UInt8(ascii: "/")
        let entries = output.split(separator: 0).filter { $0.last == slash }
        guard entries.count <= 2_000 else { return nil }
        // A name that isn't UTF-8 can't be looked up again. "./" would be the worktree itself, never a folder in it.
        return entries.compactMap { String(bytes: $0.dropLast(), encoding: .utf8) }.filter { $0 != "." }
    }
}
#endif
