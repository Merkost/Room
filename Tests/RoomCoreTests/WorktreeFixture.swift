#if !ROOM_APP_STORE
import Darwin
import Foundation
import Testing
@testable import RoomCore

/// A real repository in a temporary home.
struct WorktreeFixture {
    /// The path as Git writes it, through no link: Foundation's temporary folder starts at /var.
    var home: URL = {
        let temporary = FileManager.default.temporaryDirectory.path
        let real = realpath(temporary, nil)
        defer { free(real) }
        return URL(fileURLWithPath: real.map { String(cString: $0) } ?? temporary, isDirectory: true)
            .appendingPathComponent("RoomWorktree-\(UUID())", isDirectory: true)
    }()
    var project: URL { home.appendingPathComponent("Project", isDirectory: true) }
    func remove() { try? FileManager.default.removeItem(at: home) }

    /// Ends a child a test started. Not with waitUntilExit, which can miss the exit on a test's thread and never return.
    static func end(_ process: Process) {
        process.terminate()
        for _ in 0..<500 where process.isRunning { usleep(10_000) }
        if process.isRunning { kill(process.processIdentifier, SIGKILL) }
    }

    @discardableResult
    func git(_ arguments: [String], in cwd: URL) async throws -> String {
        let result = try await AgentCommand.run(URL(fileURLWithPath: "/usr/bin/git"),
            AgentGit.options + arguments, cwd, 15)
        try #require(result.status == 0, "Fixture Git failed for \(arguments.first ?? "")")
        return result.text
    }

    /// The project is an empty repository until something is committed.
    func start() async throws {
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        try await git(["init", "--initial-branch=main"], in: project)
    }

    func write(_ path: String, in folder: URL, _ data: Data = Data("x".utf8)) throws {
        let url = folder.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
    }

    func commit(_ message: String) async throws {
        try await git(["add", "."], in: project)
        try await git(["-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid",
                       "commit", "-m", message], in: project)
    }

    /// `path` is relative to the temporary home.
    @discardableResult
    func addWorktree(_ path: String, branch: String) async throws -> URL {
        let tree = home.appendingPathComponent(path, isDirectory: true)
        try FileManager.default.createDirectory(at: tree.deletingLastPathComponent(), withIntermediateDirectories: true)
        try await git(["worktree", "add", "-b", branch, tree.path], in: project)
        return tree
    }

    /// Commits the rules, so that worktrees added afterwards have them.
    func ignore(_ lines: [String]) async throws {
        try write(".gitignore", in: project, Data((lines.joined(separator: "\n") + "\n").utf8))
        try await commit("Ignore rules")
    }
}
#endif
