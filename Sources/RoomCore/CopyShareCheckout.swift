#if !ROOM_APP_STORE
import Darwin
import Foundation

/// A linked checkout's registration, index and branch at the time its assets were read.
/// Only the approved comparison can use this proof. It grants no Trash access.
struct CopyShareCheckout: Equatable, Sendable {
    let scope: URL
    let tree: URL
    let admin: URL
    var common: URL { admin.deletingLastPathComponent().deletingLastPathComponent() }
    private let versions: [URL: FileIdentity]
    private let absent: [URL]

    init?(scope: URL, tree: URL, home: URL) {
        let pointer = tree.appendingPathComponent(".git")
        func read(_ url: URL) -> String? {
            guard let info = localSortMetadata(url, under: home), info.st_mode & S_IFMT == S_IFREG,
                  let data = try? AgentFilesystem.smallFile(url),
                  let line = String(data: data, encoding: .utf8), line.hasSuffix("\n"),
                  !line.dropLast().contains("\n"), !line.contains("\0") else { return nil }
            return String(line.dropLast())
        }
        guard tree.path.hasPrefix(scope.path + "/"),
              FolderTrashEngine.protection(for: tree, home: scope) == nil,
              let link = read(pointer), link.hasPrefix("gitdir: /") else { return nil }
        let path = String(link.dropFirst("gitdir: ".count))
        let admin = URL(fileURLWithPath: path, isDirectory: true).roomLexicallyNormalized
        let registry = admin.deletingLastPathComponent()
        let common = registry.deletingLastPathComponent()
        let project = common.deletingLastPathComponent()
        guard admin.path == path, registry.lastPathComponent == "worktrees", common.lastPathComponent == ".git",
              FolderTrashEngine.protection(for: project, home: home) == nil,
              FolderTrashEngine.pathCautions(for: project, home: home).isEmpty,
              read(admin.appendingPathComponent("gitdir")) == pointer.path,
              read(admin.appendingPathComponent("commondir")) == "../..",
              let head = read(admin.appendingPathComponent("HEAD")) else { return nil }

        var missing = ["locked", "index.lock", "HEAD.lock", "MERGE_HEAD", "CHERRY_PICK_HEAD", "REVERT_HEAD",
                       "rebase-merge", "rebase-apply", "config.worktree.lock"].map { admin.appendingPathComponent($0) }
        var wanted = [pointer, common.appendingPathComponent("config")]
        wanted += ["HEAD", "index", "gitdir", "commondir"].map { admin.appendingPathComponent($0) }
        let local = admin.appendingPathComponent("config.worktree")
        if AgentFilesystem.exists(local) { wanted.append(local) }
        else { missing.append(local) }
        if head.hasPrefix("ref: refs/heads/") {
            let name = String(head.dropFirst("ref: ".count))
            guard name.split(separator: "/", omittingEmptySubsequences: false).allSatisfy({
                !$0.isEmpty && !$0.hasPrefix(".") && !$0.contains("..")
            }) else { return nil }
            let ref = common.appendingPathComponent(name)
            missing.append(ref.appendingPathExtension("lock"))
            if AgentFilesystem.exists(ref) { wanted.append(ref) }
            else {
                missing.append(ref)
                wanted.append(common.appendingPathComponent("packed-refs"))
            }
        } else if !AgentGit.isOID(head) { return nil }

        var versions: [URL: FileIdentity] = [:]
        for url in wanted {
            guard let info = localSortMetadata(url, under: home), info.st_uid == geteuid(),
                  info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1 else { return nil }
            versions[url] = FileIdentity(info)
        }
        self.scope = scope
        self.tree = tree
        self.admin = admin
        self.versions = versions
        absent = missing
        guard isCurrent() else { return nil }
    }

    func isCurrent() -> Bool {
        for url in absent {
            var info = stat()
            guard lstat(url.path, &info) != 0, errno == ENOENT else { return false }
        }
        for (url, prior) in versions {
            guard let info = readSortStat(url.path), info.st_uid == geteuid(), info.st_nlink == 1,
                  FileIdentity(info) == prior else { return false }
        }
        return true
    }

    /// Compare the index with HEAD without invoking content filters, following
    /// submodules, taking optional locks or fetching missing Git objects.
    func trackedAssets() async throws -> [String: String] {
        let git = URL(fileURLWithPath: "/usr/bin/git")
        let options = AgentGit.options + ["--no-lazy-fetch", "-c", "protocol.https.allow=never",
                                          "-c", "protocol.ssh.allow=never", "-c", "protocol.file.allow=never"]
        func run(_ arguments: [String]) async throws -> AgentCommandResult {
            let result = try await AgentCommand.run(git, options + arguments, tree, 15)
            guard result.status == 0, result.stderr.isEmpty else { throw Inspection.unavailable }
            return result
        }
        let optionsOnly = ["--no-includes", "--null", "--name-only", "--list"]
        let local = admin.appendingPathComponent("config.worktree")
        if versions[local] != nil {
            let allowed: Set<String> = ["user.name", "user.email", "core.sparsecheckout",
                                        "core.sparsecheckoutcone", "index.sparse"]
            let overrides = try await run(["config", "--file", local.path] + optionsOnly)
            guard overrides.data.split(separator: 0).allSatisfy({
                allowed.contains(String(decoding: $0, as: UTF8.self).lowercased())
            }) else { throw Inspection.unavailable }
        }
        let config = try await run(["config", "--local"] + optionsOnly)
        for key in config.data.split(separator: 0) {
            let name = String(decoding: key, as: UTF8.self).lowercased()
            if name.hasPrefix("include.") || name.hasPrefix("includeif.")
                || name == "core.worktree" || name.hasPrefix("filter.") { throw Inspection.unavailable }
        }
        let list = try AgentGit.parseWorktrees(try await run(["worktree", "list", "--porcelain", "-z"]))
        guard list.first?.url.path == common.deletingLastPathComponent().path,
              let entry = list.dropFirst().first(where: { $0.url.path == tree.path }),
              !entry.locked, !entry.prunable, isCurrent() else { throw Inspection.unavailable }
        let index = try Self.assets(try await run(["ls-files", "--stage", "-z"]).data, index: true)
        let head = try Self.assets(try await run(["ls-tree", "-r", "-z", "HEAD"]).data, index: false)
        guard isCurrent() else { throw Inspection.unavailable }
        return index.filter { head[$0.key] == $0.value }
    }

    private enum Inspection: Error { case unavailable }
    private static let types: Set<String> = [
        "png", "jpg", "jpeg", "heic", "webp", "avif", "gif", "mp4", "mov", "webm", "ttf", "otf", "woff", "woff2"
    ]

    private static func assets(_ data: Data, index: Bool) throws -> [String: String] {
        var entries: [String: String] = [:]
        for raw in data.split(separator: 0) {
            try Task.checkCancellation()
            guard let tab = raw.firstIndex(of: 9),
                  let name = String(data: raw[raw.index(after: tab)...], encoding: .utf8),
                  let ext = name.split(separator: ".").last, types.contains(ext.lowercased()),
                  name.split(separator: "/", omittingEmptySubsequences: false).allSatisfy({
                      !$0.isEmpty && !$0.hasPrefix(".")
                  }) else { continue }
            let fields = String(decoding: raw[..<tab], as: UTF8.self).split(separator: " ")
            guard fields.count == 3, fields[0] == "100644", index ? fields[2] == "0" : fields[1] == "blob" else { continue }
            let oid = String(fields[index ? 1 : 2])
            guard AgentGit.isOID(oid), entries.updateValue(oid, forKey: name) == nil else { throw Inspection.unavailable }
        }
        return entries
    }
}
#endif
