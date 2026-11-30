import Darwin
import Foundation

/// Large folders on a developer's Mac that no rule of Room's says anything about, found so they can be described:
/// unrecognised folders inside a project, hidden folders in home no catalogue knows, and folders that look like a
/// project of a kind the finder has no rules for. It reads names, sizes and dates, follows no links and stops at its
/// limits. Nothing it returns is a build folder, and nothing here leads to cleanup.
public enum DeveloperOtherFolders {
    public struct Folder: Identifiable, Equatable, Sendable {
        public let url: URL
        /// `.projectFolder`, `.homeData` or `.unknownProject`.
        public let place: FolderPlace
        /// The project a `.projectFolder` sits in.
        public let project: URL?
        public let bytes: Int64
        public let files: Int
        /// The walk stopped at a limit, so `bytes` is a lower bound.
        public let partial: Bool
        public let modifiedAt: Date?
        /// The project's tools, or the language of a project the finder doesn't know.
        public let tools: [String]
        public var id: String { url.path }

        public init(url: URL, place: FolderPlace, project: URL? = nil, bytes: Int64, files: Int, partial: Bool = false,
                    modifiedAt: Date? = nil, tools: [String] = []) {
            self.url = url
            self.place = place
            self.project = project
            self.bytes = bytes
            self.files = files
            self.partial = partial
            self.modifiedAt = modifiedAt
            self.tools = tools
        }
    }

    public struct Result: Equatable, Sendable {
        /// Largest first.
        public let folders: [Folder]
        /// A limit was reached, so there may be more.
        public let partial: Bool

        public init(folders: [Folder], partial: Bool) {
            self.folders = folders
            self.partial = partial
        }
    }

    public struct Limits: Sendable {
        public var smallest = FolderEvidence.smallestSubject
        public var most = FolderEvidence.maximumSubjects
        public var searchTime: TimeInterval = 8
        public var measureTime: TimeInterval = 30
        public var maximumDirectories = 4_000
        public var maximumDepth = 4
        public var maximumEntriesPerFolder = 300_000
        public init() {}
    }

    /// Hidden folders that hold keys, history or the system's own things. They are never listed.
    static let privateNames: Set<String> = [".ssh", ".gnupg", ".aws", ".kube", ".azure", ".password-store", ".Trash",
                                            ".git", ".1password"]
    /// Folder names that read as what a build leaves behind, for ecosystems the finder has no rules for.
    static let buildLike: Set<String> = ["build", "out", "dist", "target", "bin", "obj", "zig-cache", ".zig-cache",
                                         "zig-out", "_build", "dist-newstyle", ".stack-work", "nimcache", ".gleam",
                                         "elm-stuff", "output", ".spago", ".bloop", "lua_modules", "_opam"]

    /// The names in home that Room's catalogues already say something about: the first part of each of their paths.
    public static func catalogued(_ configuration: CacheConfiguration = .deep) -> Set<String> {
        let home = configuration.homeDirectory.roomLexicallyNormalized.path + "/"
        let urls = configuration.roots.map(\.url) + configuration.protectedLocations.map(\.url)
        return Set(urls.compactMap { url in
            let path = url.roomLexicallyNormalized.path
            guard path.hasPrefix(home) else { return nil }
            return path.dropFirst(home.count).split(separator: "/").first.map(String.init)
        })
    }

    /// Looks for the three kinds of folder. `projects` are the ones the finder already found, `known` the names in home
    /// something else in Room already explains, and `excluding` the paths the person told Room to leave out.
    public static func find(home: URL, projects: [DeveloperFoundProject], known: Set<String> = [],
                            excluding: Set<String> = [], limits: Limits = Limits()) async -> Result {
        await DeveloperProjectScanner.offPool { stop in
            search(home: home.roomLexicallyNormalized, projects: projects, known: known.union(catalogued()),
                   excluding: excluding, limits: limits, stop: stop)
        }
    }

    private struct Candidate {
        let url: URL
        let place: FolderPlace
        var project: URL?
        var tools: [String] = []
    }

    static func search(home: URL, projects: [DeveloperFoundProject], known: Set<String>, excluding: Set<String>,
                       limits: Limits, stop: DeveloperProjectScanner.StopFlag) -> Result {
        let home = home.roomLexicallyNormalized
        func isExcluded(_ url: URL) -> Bool {
            excluding.contains { url.path == $0 || url.path.hasPrefix($0 + "/") }
        }
        let projectPaths = projects.map { $0.url.roomLexicallyNormalized.path }

        // Cheapest first: if time runs out, it is the open-ended search that is cut short.
        var candidates = inside(projects, projectPaths: projectPaths, isExcluded: isExcluded)
        candidates += hidden(in: home, known: known, isExcluded: isExcluded)
        let unknown = unknownProjects(in: home, projectPaths: projectPaths, isExcluded: isExcluded,
                                      limits: limits, stop: stop)
        candidates += unknown.found

        var partial = unknown.partial
        var folders: [Folder] = []
        let deadline = Date().addingTimeInterval(limits.measureTime)
        for candidate in candidates {
            if stop.isStopped || Date() >= deadline {
                partial = true
                break
            }
            let size = DeveloperProjectScanner.measure(candidate.url, maximumEntries: limits.maximumEntriesPerFolder,
                                                       deadline: deadline, stop: stop)
            if size.partial { partial = true }
            guard size.bytes >= limits.smallest else { continue }
            var info = stat()
            let changed = lstat(candidate.url.path, &info) == 0
                ? Date(timeIntervalSince1970: TimeInterval(info.st_mtimespec.tv_sec)) : nil
            folders.append(Folder(url: candidate.url, place: candidate.place, project: candidate.project,
                bytes: size.bytes, files: size.files, partial: size.partial, modifiedAt: changed,
                tools: candidate.tools))
        }
        folders.sort { $0.bytes == $1.bytes ? $0.id < $1.id : $0.bytes > $1.bytes }
        if folders.count > limits.most { partial = true }
        return Result(folders: Array(folders.prefix(limits.most)), partial: partial)
    }

    /// Folders straight inside a found project that are none of its tools' build folders, hold none, and hold no
    /// project of their own.
    private static func inside(_ projects: [DeveloperFoundProject], projectPaths: [String],
                               isExcluded: (URL) -> Bool) -> [Candidate] {
        projects.flatMap { project -> [Candidate] in
            let root = project.url.roomLexicallyNormalized
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: root.path) else { return [] }
            let set = Set(names)
            let kinds = DeveloperProjectScanner.kinds(names: set, folder: root)
            let built = project.buildFolders.map { $0.url.roomLexicallyNormalized.path }
            return names.sorted().compactMap { name in
                let url = root.appendingPathComponent(name, isDirectory: true).roomLexicallyNormalized
                func holds(_ path: String) -> Bool { path == url.path || path.hasPrefix(url.path + "/") }
                guard name != ".git", !isExcluded(url), DeveloperProjectScanner.isPhysicalDirectory(url),
                      !built.contains(where: holds), !projectPaths.contains(where: holds), !holdsProject(url),
                      DeveloperProjectScanner.match(name: name, in: root, names: set, kinds: kinds, projectRoot: root) == nil,
                      // "vendor/bundle" and the like are build folders one level further down.
                      !DeveloperProjectScanner.rules.contains(where: { $0.name.hasPrefix(name + "/") })
                else { return nil }
                return Candidate(url: url, place: .projectFolder, project: root, tools: project.kinds.map(\.title))
            }
        }
    }

    /// Whether a folder is a project of its own, or a monorepo's folder of them.
    private static func holdsProject(_ url: URL) -> Bool {
        func isProject(_ folder: URL, _ names: [String]) -> Bool {
            !DeveloperProjectScanner.kinds(names: Set(names), folder: folder).isEmpty
        }
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: url.path) else { return false }
        if isProject(url, names) { return true }
        return names.prefix(200).contains { name in
            let child = url.appendingPathComponent(name, isDirectory: true)
            guard !name.hasPrefix("."), DeveloperProjectScanner.isPhysicalDirectory(child),
                  let held = try? FileManager.default.contentsOfDirectory(atPath: child.path) else { return false }
            return isProject(child, held)
        }
    }

    /// Hidden folders straight inside home that nothing in Room knows.
    private static func hidden(in home: URL, known: Set<String>, isExcluded: (URL) -> Bool) -> [Candidate] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: home.path)) ?? []
        return names.sorted().compactMap { name in
            guard name.hasPrefix("."), !privateNames.contains(name), !known.contains(name) else { return nil }
            let url = home.appendingPathComponent(name, isDirectory: true).roomLexicallyNormalized
            guard !isExcluded(url), DeveloperProjectScanner.isPhysicalDirectory(url) else { return nil }
            return Candidate(url: url, place: .homeData)
        }
    }

    /// Folders with source files of a language Room has no project rules for, beside something that reads as a build.
    private static func unknownProjects(in home: URL, projectPaths: [String], isExcluded: (URL) -> Bool,
                                        limits: Limits, stop: DeveloperProjectScanner.StopFlag)
        -> (found: [Candidate], partial: Bool) {
        let deadline = Date().addingTimeInterval(limits.searchTime)
        let found = Set(projectPaths)
        var result: [Candidate] = []
        var queue: [(url: URL, depth: Int)] = [(home, 0)]
        var next = 0
        while next < queue.count {
            if next >= limits.maximumDirectories || Date() >= deadline || stop.isStopped { return (result, true) }
            let (folder, depth) = queue[next]
            next += 1
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { continue }
            if depth > 0 {
                // A project the finder knows is not an unknown one, whatever else is in it.
                if found.contains(folder.path)
                    || !DeveloperProjectScanner.kinds(names: Set(names), folder: folder).isEmpty { continue }
                // Documents, a synced folder and the like are searched through, never called a project themselves.
                if FolderTrashEngine.protection(for: folder, home: home) == nil,
                   let language = language(of: folder, names: names) {
                    result.append(Candidate(url: folder, place: .unknownProject, tools: [language]))
                    continue
                }
            }
            guard depth < limits.maximumDepth else { continue }
            for name in names.sorted() where !name.hasPrefix(".") && !DeveloperProjectScanner.skipped.contains(name)
                && !DeveloperProjectScanner.packages.contains((name as NSString).pathExtension.lowercased()) {
                let url = folder.appendingPathComponent(name, isDirectory: true).roomLexicallyNormalized
                guard !isExcluded(url), DeveloperProjectScanner.isPhysicalDirectory(url) else { continue }
                queue.append((url, depth + 1))
            }
        }
        return (result, false)
    }

    /// The language of a folder that looks like a project: at least two source files of one kind at its top or in its
    /// source folder, and a folder beside them that reads as a build.
    static func language(of folder: URL, names: [String]) -> String? {
        guard names.contains(where: { name in
            buildLike.contains(name)
                && DeveloperProjectScanner.isPhysicalDirectory(folder.appendingPathComponent(name, isDirectory: true))
        }) else { return nil }
        var files = names
        for source in ["src", "Sources", "source", "lib", "app"] where names.contains(source) {
            let url = folder.appendingPathComponent(source, isDirectory: true)
            guard DeveloperProjectScanner.isPhysicalDirectory(url) else { continue }
            files += (try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []
        }
        var types: [String: Int] = [:]
        for file in files.prefix(2_000) {
            let type = (file as NSString).pathExtension.lowercased()
            if let language = FolderDescriber.languages[type] { types[language, default: 0] += 1 }
        }
        return types.filter { $0.value >= 2 }.max { $0.value == $1.value ? $0.key > $1.key : $0.value < $1.value }?.key
    }
}
