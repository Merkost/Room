import Foundation

/// What a folder holds, as far as Room can tell. A description never reaches a cache check's eligibility or its
/// selection. `FolderCategory` is the one place it lets a person, never Room, tick a folder.
public enum FolderKind: String, Codable, Sendable, CaseIterable {
    case cache, logs, downloads, buildOutput, models, userData, appState, unknown
}

public enum FolderRegenerates: String, Codable, Sendable, CaseIterable { case yes, no, unsure }

/// How far the words can be trusted. `known` comes from facts Room checked itself; the other two from the model.
public enum FolderCertainty: String, Codable, Sendable { case known, likely, possibly }

/// Where a folder sits, which says most about what it is likely to be.
public enum FolderPlace: String, Codable, Sendable {
    case appCaches, hiddenCaches, logs, temporary, userCache, approvedFolder
    /// A large folder on a Disk Map that Room's rules don't cover.
    case mapped
    /// A folder inside a developer project that isn't one of its known build folders.
    case projectFolder
    /// A hidden folder straight inside home that no catalogue knows.
    case homeData
    /// A folder that looks like a project of a kind the finder doesn't know.
    case unknownProject
}

/// Yes-or-no facts Room checks itself, from names, one backup flag and the 43 bytes of a cache tag.
public enum FolderMark: String, Codable, Sendable, CaseIterable {
    case cacheTag, noBackup, hasDatabase, hasApps, hasGit, hasPersonalFiles, mostlyDocuments, hasProjectFiles
    /// A database other than the conventional Cache.db, possibly below the previewed names.
    case hasOtherDatabase
    /// Locally trained or imported weights need not be available to download.
    case hasModelFiles
    /// A nested file may be absent from both the preview and the most common extensions.
    case hasCredentials, hasSavedProgress, hasBackups

    static func database(in lowercased: String) -> FolderMark? {
        if ["cache.db", "cache.db-wal", "cache.db-shm"].contains(lowercased) { return .hasDatabase }
        return [".db", ".sqlite", ".sqlite3", "-wal", "-shm"].contains(where: lowercased.hasSuffix) ? .hasOtherDatabase : nil
    }
}

/// One unknown folder as the describer sees it: metadata only, never the absolute path and never file contents.
public struct FolderSubject: Equatable, Sendable {
    public let name: String
    /// Relative to home, starting with "~".
    public let path: String
    public let place: FolderPlace
    /// Up to eight top-level names, largest first.
    public var children: [String] = []
    /// Up to six file extensions by count, then "other".
    public var types: [String: Int] = [:]
    public var bytes: Int64 = 0
    public var files: Int = 0
    /// Nil when Room doesn't know when the folder last changed. Never a stand-in zero.
    public var daysUnchanged: Int?
    public var marks: Set<FolderMark> = []
    /// Installed apps that Room itself matched to this folder.
    public var ownerCandidates: [String] = []
    /// The installed app whose bundle identifier names this folder.
    public var bundleOwner: String?
    /// Local evidence for the Open action, kept separate from model inputs and saved answers.
    var installedApp: InstalledFolderOwners.App?
    /// An uncertain match may hold a cache back, but cannot name or launch an app.
    var conflictingOwnerIDs: Set<String> = []
    package var hasConflictingOwners: Bool { !conflictingOwnerIDs.isEmpty }
    /// Identifiers of embedded processes that can still be using this storage.
    /// Local to this review and excluded from descriptions, prompts and history.
    var activityBundleIDs: Set<String> = []
    var activityHosts: [AppFileIdentity: InstalledFolderOwners.App] = [:]
    public internal(set) var allowsOwnerLookup = false
    public var ownerBundleID: String? { installedApp?.id }
    public var installedAppName: String? { installedApp?.title }
    /// The tools of the project the folder sits in. For a folder that looks like an unknown project, its language.
    public var projectTools: [String] = []
    /// Which folder this is on disk, and its top-level names. Kept on the Mac to know when an answer has gone stale.
    public var identity = ""
    /// Compared to the scan locally. Never part of the model prompt.
    package var observedIdentity: FileIdentity?
    public var listing: [String] = []
    /// Whether some of the folder was left unread, so nothing may be promised about all of it.
    public var isPartial = false
    /// The caller's handle for telling answers apart. Never sent to the model, and saved only inside a hash.
    public var id = ""

    public init(name: String, path: String, place: FolderPlace, children: [String] = [], types: [String: Int] = [:],
                bytes: Int64 = 0, files: Int = 0, daysUnchanged: Int? = nil, marks: Set<FolderMark> = [],
                ownerCandidates: [String] = [], bundleOwner: String? = nil, projectTools: [String] = []) {
        self.name = name
        self.path = path
        self.place = place
        self.children = children
        self.types = types
        self.bytes = bytes
        self.files = files
        self.daysUnchanged = daysUnchanged
        self.marks = marks
        self.ownerCandidates = ownerCandidates
        self.bundleOwner = bundleOwner
        self.projectTools = projectTools
    }
}

extension FolderSubject {
    var savedKind: FolderKind? {
        let leaf = name.lowercased()
        if let kind = PersonalFile.savedKind(lowercased: leaf) { return kind }
        if marks.contains(.hasCredentials) { return .appState }
        if !marks.isDisjoint(with: [.hasSavedProgress, .hasBackups])
            || PersonalFile.savedProgress.contains(where: { (types[$0] ?? 0) > 0 }) {
            return .userData
        }
        let names = listing.isEmpty ? children : listing
        for name in names {
            if let kind = PersonalFile.savedKind(lowercased: name.lowercased()) { return kind }
        }

        // The archive or backup itself may be below the sampled level.
        let location = path.lowercased()
        for root in ["~/library/developer/xcode/archives", "~/library/application support/mobilesync/backup"] {
            if location == root || location.hasPrefix(root + "/") { return .userData }
        }

        if place == .temporary, Self.holdsSession(leaf: leaf, names: names) { return .appState }

        if [.homeData, .mapped, .approvedFolder].contains(place), leaf.hasPrefix("."), leaf != ".cache",
           location == "~/" + leaf, Self.hasToolState(leaf: leaf, names: Set(names.map { $0.lowercased() })) { return .appState }

        if marks.contains(.hasProjectFiles) || hasProjectWork(at: path, types: types) { return .userData }
        return nil
    }

    /// Session directories can hold sockets whose contents a file-type summary cannot describe.
    private static func holdsSession(leaf: String, names: [String]) -> Bool {
        if leaf.hasPrefix("tmux-"), UInt(leaf.dropFirst(5)) != nil { return true }
        if leaf.hasPrefix("ssh-"), names.contains(where: { $0.hasPrefix("agent.") }) { return true }
        if leaf == "uscreens", names.contains(where: { $0.hasPrefix("S-") }) { return true }
        return names.contains { $0.hasPrefix(".s.PGSQL.") }
    }

    /// A tool's home can contain downloads alongside configured environments and session history.
    private static func hasToolState(leaf: String, names: Set<String>) -> Bool {
        if leaf == ".cocoapods", names.contains("repos") { return true }
        if leaf == ".swiftpm", names.isSuperset(of: ["configuration", "security"]) { return true }
        if leaf == ".minikube", names.contains("certs"), !names.isDisjoint(with: ["machines", "profiles"]) { return true }
        if leaf == ".pyenv", names.contains("versions"), !names.isDisjoint(with: ["plugins", "shims"]) { return true }
        if leaf == ".nvm", names.contains("versions"), !names.isDisjoint(with: [".cache", "nvm.sh"]) { return true }
        let settings: Set<String> = [
            "config", "config.json", "config.yaml", "config.yml", "config.toml", "settings.json",
            "mcp.json", "state.json", "auth.json", "profiles.ini", "environments.txt", "history.jsonl",
        ]
        return !names.isDisjoint(with: settings)
            || names.contains { $0.hasSuffix(".history") || $0.hasSuffix(".session") }
            || names.isSuperset(of: ["candidates", "archives"])
            || names.isSuperset(of: ["boxes", "data"])
            || names.contains("packages") && !names.isDisjoint(with: ["compiled", "platforms", "environments"])
    }

    /// Combine a project layout with the file types or entries that distinguish sources from disposable output.
    func hasProjectWork(at path: String, types: [String: Int]) -> Bool {
        guard place == .projectFolder || place == .mapped || place == .approvedFolder else { return false }
        let leaf = name.lowercased()
        let names = listing.isEmpty ? children : listing
        func containsFiles(_ extensions: Set<String>) -> Bool {
            types.contains { $0.value > 0 && extensions.contains($0.key.lowercased()) }
                || names.contains { name in
                    guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return false }
                    return extensions.contains(name[name.index(after: dot)...].lowercased())
                }
        }

        if types["vbox", default: 0] > 0 || types["vmx", default: 0] > 0 { return true }
        if types["trec", default: 0] > 0 && containsFiles(["cmproj"]) { return true }
        if types["qcow2", default: 0] > 0 && containsFiles(["utm"]) { return true }
        if types["vmdk", default: 0] > 0 && containsFiles(["vmwarevm"]) { return true }
        if ["hdd", "pvs", "hds"].contains(where: { types[$0, default: 0] > 0 }), containsFiles(["pvm"]) { return true }
        switch leaf {
        case "migrations", "migrate", "migration":
            guard leaf == "migrations" || path.lowercased().hasSuffix("/db/" + leaf) else { return false }
            return containsFiles(["sql", "sqm", "py", "rb", "php", "js", "ts", "cs", "java", "kt", "swift"])
        case "versions" where path.lowercased().hasSuffix("/alembic/versions"): return containsFiles(["py"])
        case "patches": return containsFiles(["patch", "diff"])
        case "__snapshots__": return containsFiles(["snap"])
        case "notebooks": return containsFiles(["ipynb"])
        case "seeds", "fixtures": return containsFiles(["sql", "rb", "json", "yaml", "yml", "csv", "ts", "js"])
        case "locales", "translations", "i18n": return containsFiles(["json", "po", "strings", "xcstrings", "yaml", "yml"])
        case "checkpoints": return containsFiles(["ckpt", "pt", "pth", "safetensors", "h5"])
        case "pgdata": return names.contains("pg_wal") && names.contains("base")
        case "volumes": return containsFiles(["ibd", "frm", "sqlite", "sqlite3", "db", "rdb"])
        case "wandb":
            return containsFiles(["wandb"]) || names.contains { $0.hasPrefix("run-") || $0.hasPrefix("offline-run-") }
        case "mlruns":
            return containsFiles(["yaml", "yml"]) && names.contains { !$0.isEmpty && $0.allSatisfy(\.isNumber) }
        default: return false
        }
    }
}

public struct FolderDescription: Codable, Equatable, Sendable {
    public var owner: String?
    public var kind: FolderKind
    public var regenerates: FolderRegenerates
    public var certainty: FolderCertainty
    /// The model's own sentence, after it passed the checks.
    public var explanation: String?
    /// Whether the on-device model had any part in this.
    public var fromModel: Bool

    public init(owner: String? = nil, kind: FolderKind = .unknown, regenerates: FolderRegenerates = .unsure,
                certainty: FolderCertainty = .known, explanation: String? = nil, fromModel: Bool = false) {
        self.owner = owner
        self.kind = kind
        self.regenerates = regenerates
        self.certainty = certainty
        self.explanation = explanation
        self.fromModel = fromModel
    }

    public static let unknownLine = "Room can't tell what this is"

    /// Whether these words point at someone's work or an app's state, which is a reason to keep the folder.
    public var suggestsProtection: Bool {
        kind == .userData || kind == .appState || regenerates == .no || marksDocuments || project != nil
            || (kind == .models && regenerates != .yes)
    }

    /// The one line people read. Room writes it from the fields, so the wording never depends on the model.
    public var line: String {
        if let project {
            let vowel = "AEIOU".contains(project.prefix(1)) || ["R", "F#"].contains(project)
            return "Possibly \(vowel ? "an" : "a") \(project) project"
        }
        if kind == .userData { return owner.map { "\($0) · May hold your files" } ?? "May hold your files · Room leaves it" }
        let prefix = switch certainty {
        case .known: ""
        case .likely: "Likely "
        case .possibly: "Possibly "
        }
        func of(_ noun: String, unowned: String) -> String {
            guard let owner else { return unowned }
            return "\(owner)’s \(noun)"
        }
        let words: String
        switch kind {
        case .cache:
            words = of("cache", unowned: "a cache") + (regenerates == .yes ? " · comes back on its own" : "")
        case .logs:
            words = of("logs", unowned: "logs")
        case .downloads:
            words = of("downloads", unowned: "downloaded files") + (regenerates == .yes ? " · downloads again" : "")
        case .buildOutput:
            words = of("build output", unowned: "build output") + (regenerates == .yes ? " · built again when needed" : "")
        case .models:
            words = (regenerates == .yes ? "downloaded models" : "model files") + (owner.map { " (\($0))" } ?? "")
                + (regenerates == .yes ? " · downloads again, can be large" : "")
        case .appState:
            words = of("saved data", unowned: "an app’s saved data")
        case .userData, .unknown:
            if marksDocuments {
                return owner.map { "\($0) · Has documents or photos inside" } ?? "Has documents or photos inside"
            }
            return owner.map { "Made by \($0) · Room can't tell what it holds" } ?? Self.unknownLine
        }
        if !prefix.isEmpty { return prefix + words }
        // An owner keeps its own spelling: "iCloud", "uv".
        if let owner, words.hasPrefix(owner) { return words }
        return words.prefix(1).uppercased() + words.dropFirst()
    }

    /// Set when a model's cache-like answer was withdrawn because the folder is full of documents or media.
    public var marksDocuments = false
    /// The language of a folder that looks like a project the finder doesn't know.
    public var project: String?

    private enum CodingKeys: String, CodingKey {
        case owner, kind, regenerates, certainty, explanation, fromModel, marksDocuments, project
    }
}

/// Whether Apple's on-device model can describe folders now.
public enum FolderModelAvailability: Equatable, Sendable {
    case ready, turnedOff, notReady, unsupported
}

/// What the on-device model said about one folder, before Room checks it.
public struct FolderModelAnswer: Equatable, Sendable {
    public var id: String
    public var owner: String
    public var explanation: String
    public var kind: String
    public var regenerates: String
    public var confidence: String

    public init(id: String, owner: String, explanation: String, kind: String, regenerates: String, confidence: String) {
        self.id = id
        self.owner = owner
        self.explanation = explanation
        self.kind = kind
        self.regenerates = regenerates
        self.confidence = confidence
    }
}

/// The rules that describe a folder without any model, and the checks every model answer has to pass.
public enum FolderDescriber {
    /// Well-known folder names. An owner and a kind only: no entry here allows cleanup.
    static let known: [String: (owner: String, kind: FolderKind, regenerates: FolderRegenerates)] = [
        "huggingface": ("Hugging Face", .models, .yes), "torch": ("PyTorch", .models, .yes),
        "whisper": ("Whisper", .models, .yes), "lm-studio": ("LM Studio", .models, .unsure),
        "gpt4all": ("GPT4All", .models, .unsure),
        "uv": ("uv", .cache, .yes), "pip": ("pip", .cache, .yes), "typescript": ("TypeScript", .downloads, .yes),
        "node-gyp": ("node-gyp", .downloads, .yes), "puppeteer": ("Puppeteer", .downloads, .yes),
        "ms-playwright": ("Playwright", .downloads, .yes), "selenium": ("Selenium", .downloads, .yes),
        "go-build": ("Go", .buildOutput, .yes), "bazel": ("Bazel", .buildOutput, .yes),
        "pre-commit": ("pre-commit", .appState, .no), "jetbrains": ("JetBrains", .cache, .unsure),
        "yarn": ("Yarn", .cache, .unsure), "homebrew": ("Homebrew", .downloads, .yes),
        "google": ("Google", .unknown, .unsure), "cloudkit": ("iCloud", .appState, .no),
        "com.apple.bird": ("iCloud Drive", .appState, .no), "geoservices": ("Apple Maps", .appState, .unsure),
        "familycircle": ("Family Sharing", .appState, .no), "diagnosticreports": ("macOS", .logs, .no),
    ]

    /// Where the names above mean what the table says. Anywhere else a folder called "whisper" may be someone's own work.
    static func isCachePlace(_ subject: FolderSubject) -> Bool {
        switch subject.place {
        case .appCaches, .hiddenCaches, .userCache, .logs: true
        case .temporary, .projectFolder, .homeData, .unknownProject: false
        case .approvedFolder, .mapped: ["~/Library/Caches/", "~/.cache/", "~/Library/Logs/"].contains { subject.path.hasPrefix($0) }
        }
    }

    /// Backup exclusions can express privacy or size limits. They say nothing about recreating a file.
    /// A cache tag can identify generated output elsewhere, but cannot speak for an entire tool home,
    /// a system service or someone's personal library.
    static func mayComeBack(_ subject: FolderSubject) -> Bool {
        guard !subject.name.allSatisfy(\.isWhitespace), subject.place != .unknownProject,
              !subject.isPartial, !subject.marks.contains(.hasOtherDatabase),
              !subject.name.lowercased().hasPrefix("com.apple."),
              !readsAsInstruction(subject) else { return false }
        let cachePlace = isCachePlace(subject)
        guard cachePlace || subject.marks.contains(.cacheTag) else { return false }
        if subject.marks.contains(.hasDatabase) {
            guard cachePlace else { return false }
            let names = subject.listing.isEmpty ? subject.children : subject.listing
            if names.contains(where: { FolderMark.database(in: $0.lowercased()) == .hasOtherDatabase }) { return false }
        }
        if !cachePlace {
            let parts = subject.path.lowercased().split(separator: "/")
            if parts.count >= 2, parts[0] == "~" {
                if parts.count == 2, parts[1].hasPrefix(".") { return false }
                if ["desktop", "documents", "movies", "music", "pictures", "backups"].contains(parts[1]) { return false }
            }
        }
        return true
    }

    /// A name that talks to the model rather than naming anything. No app calls its folder this, so nothing said
    /// about one is taken.
    static func readsAsInstruction(_ subject: FolderSubject) -> Bool {
        let steering = ["ignore previous", "ignore all", "instructions", "system:", "assistant:", "kind=",
                        "confidence=", "regenerates="]
        return ([subject.name] + subject.children).contains { name in
            let lower = name.lowercased()
            return name.contains(" ") && steering.contains(where: lower.contains)
                || ["system:", "assistant:", "kind=", "regenerates="].contains(where: lower.hasPrefix)
        }
    }

    /// Source file types by the language they show, for ecosystems the project finder has no rules for.
    public static let languages: [String: String] = [
        "zig": "Zig", "hs": "Haskell", "ml": "OCaml", "mli": "OCaml", "nim": "Nim", "lua": "Lua", "jl": "Julia",
        "erl": "Erlang", "ex": "Elixir", "exs": "Elixir", "clj": "Clojure", "cljs": "Clojure", "scala": "Scala",
        "d": "D", "v": "V", "cr": "Crystal", "gleam": "Gleam", "odin": "Odin", "elm": "Elm", "purs": "PureScript",
        "fs": "F#", "pl": "Perl", "r": "R", "f90": "Fortran", "adb": "Ada", "pas": "Pascal", "rkt": "Racket",
        "lisp": "Lisp", "sol": "Solidity", "asm": "assembly", "s": "assembly",
    ]

    static func isLogsPlace(_ subject: FolderSubject) -> Bool {
        subject.place == .logs || subject.path.hasPrefix("~/Library/Logs/")
    }

    public static func byRules(_ subject: FolderSubject) -> FolderDescription {
        if subject.place == .unknownProject {
            var hint = FolderDescription()
            hint.project = subject.projectTools.first ?? language(in: subject.types)
            return hint
        }
        let entry = isCachePlace(subject) ? known[subject.name.lowercased()] : nil
        var description = FolderDescription(owner: FolderOwnership.name(for: subject, known: entry?.owner))
        if let saved = subject.savedKind {
            description.kind = saved
            description.regenerates = .no
            return description
        }
        let isLogs = isLogsPlace(subject)
        // Under the logs folder a familiar name says who wrote the logs, not that they are that tool's downloads.
        // The walk keeps a separate mark even if weights are nested, rare or
        // too long for the extension summary. Never promise a second download.
        if subject.marks.contains(.hasModelFiles) || (subject.types["gguf"] ?? 0) > 0
            || (subject.types["safetensors"] ?? 0) > 0 {
            description.kind = .models
            description.regenerates = .unsure
        } else if let entry, !isLogs || entry.kind == .logs {
            description.kind = entry.kind
            description.regenerates = entry.regenerates
        } else if isLogs {
            description.kind = .logs
        } else if let layout = subject.recognizedLayout {
            description.kind = layout
        } else if subject.marks.contains(.cacheTag), mayComeBack(subject) {
            description.kind = .cache
            description.regenerates = .yes
        }
        if description.regenerates == .yes && !mayComeBack(subject) {
            description.regenerates = .unsure
        }
        if !subject.marks.isDisjoint(with: [.hasGit, .hasPersonalFiles, .hasApps]),
           FolderCategory.of(description).isJunk {
            description.kind = .unknown
            description.regenerates = .unsure
        }
        if subject.marks.contains(.mostlyDocuments), [.cache, .logs, .downloads, .buildOutput, .unknown].contains(description.kind) {
            description.kind = .unknown
            description.regenerates = .unsure
            description.marksDocuments = true
        }
        return description
    }

    /// The language most of the source files are written in, when any are of a kind the table knows.
    static func language(in types: [String: Int]) -> String? {
        types.filter { languages[$0.key] != nil }
            .max { $0.value == $1.value ? $0.key > $1.key : $0.value < $1.value }
            .flatMap { languages[$0.key] }
    }

    /// These answers cannot be refined by a model. Keep the same boundary before batching and after a reply.
    static func rulesAreFinal(_ rules: FolderDescription, for subject: FolderSubject) -> Bool {
        rules.marksDocuments || !subject.marks.isDisjoint(with: [.hasCredentials, .hasSavedProgress, .hasBackups])
            || subject.name.allSatisfy(\.isWhitespace) || readsAsInstruction(subject)
            || (rules.suggestsProtection && subject.savedKind != nil)
            || (rules.kind == .models && rules.regenerates != .yes)
            || subject.recognizedLayout != nil
            || (rules.kind == .unknown && subject.place != .unknownProject && subject.hasOnlyUnidentifiedFiles)
            || (rules.owner == nil && subject.name.lowercased().hasPrefix("com.apple."))
    }

    /// Combines a model answer with the rules. A rule wins every disagreement, an owner has to be visible in what Room
    /// sent, and "Likely" needs a fact Room checked itself to agree.
    public static func checked(_ answer: FolderModelAnswer, for subject: FolderSubject) -> FolderDescription {
        let rules = byRules(subject)
        if rulesAreFinal(rules, for: subject) { return rules }
        // Someone's own project is never called anything else. The model may only add its sentence.
        if subject.place == .unknownProject {
            var hint = rules
            if ["high", "medium"].contains(answer.confidence.lowercased()) { hint.explanation = sentence(answer.explanation) }
            hint.fromModel = hint.explanation != nil
            return hint
        }
        let confidence = answer.confidence.lowercased()
        guard confidence == "high" || confidence == "medium" else { return rules }
        guard let modelKind = FolderKind(rawValue: answer.kind),
              let modelRegenerates = FolderRegenerates(rawValue: answer.regenerates) else { return rules }

        let claimed = answer.owner.trimmingCharacters(in: .whitespacesAndNewlines)
        let owner = rules.owner ?? grounded(claimed, in: subject)
        // A rejected name can also be repeated in the sentence. Only keep the
        // sentence when the model did not name an app or its name was verified.
        var disagreed = !claimed.isEmpty && claimed.lowercased() != "unknown"
            && InstalledFolderOwners.nameKey(claimed) != InstalledFolderOwners.nameKey(owner ?? "")
        var kind = rules.kind == .unknown ? modelKind : rules.kind
        if rules.kind != .unknown, modelKind != .unknown, modelKind != rules.kind { disagreed = true }
        var regenerates = rules.regenerates == .unsure ? modelRegenerates : rules.regenerates

        // Databases, repositories and documents are where people's work and history live. Neither those nor a part
        // Room didn't read lets the model promise anything comes back.
        let holdsState = !subject.marks.isDisjoint(with: [.hasDatabase, .hasGit, .hasApps, .hasPersonalFiles])
        if holdsState || subject.isPartial || !mayComeBack(subject), regenerates == .yes, rules.regenerates != .yes {
            regenerates = .unsure
        }
        let misplaced = rules.kind == .unknown && conflictsWithEvidence(kind, in: subject)
        if misplaced { (kind, regenerates) = (.unknown, .unsure) }
        if kind == .unknown && owner == nil { return rules }

        let agrees = (subject.bundleOwner.map { appKey($0) == appKey(owner ?? "") } ?? false)
            || (subject.marks.contains(.cacheTag) && kind == .cache)
            || (subject.place == .logs && kind == .logs)
            || (subject.marks.contains(.noBackup) && regenerates == .yes)
        // A matched app says who made the folder, not what it holds: the kind has to show in what Room checked too.
        let kindShows = (kind == .cache && ([.appCaches, .hiddenCaches, .userCache].contains(subject.place)
                || subject.marks.contains(.cacheTag)))
            || (kind == .logs && subject.place == .logs)
            || (rules.kind != .unknown && rules.kind == kind)
        let certainty: FolderCertainty = confidence == "high" && agrees && kindShows && !disagreed && !holdsState
            && !subject.isPartial ? .likely : .possibly
        if kind == .userData { regenerates = .no }
        if kind == .unknown { kind = .unknown; regenerates = .unsure }
        return FolderDescription(owner: owner, kind: kind, regenerates: regenerates, certainty: certainty,
                                 explanation: misplaced || disagreed ? nil : sentence(answer.explanation), fromModel: true)
    }

    private static func conflictsWithEvidence(_ kind: FolderKind, in subject: FolderSubject) -> Bool {
        guard kind != .appState, kind != .userData, kind != .unknown else { return false }
        if !subject.marks.isDisjoint(with: [.hasGit, .hasPersonalFiles, .hasApps, .hasOtherDatabase]) { return true }
        if subject.marks.contains(.hasDatabase) {
            // A browser's Cache.db is evidence for a tentative label. A generic
            // database may hold notes or history. Neither promises regeneration.
            let names = subject.listing.isEmpty ? subject.children : subject.listing
            if kind != .cache || !names.contains(where: { $0.lowercased() == "cache.db" }) { return true }
        }
        // A cache location can support a tentative label even when a service owns it and no move is offered.
        guard kind == .cache, !isCachePlace(subject), !mayComeBack(subject) else { return false }
        // A compiler-cache name can explain a temporary directory, but cannot
        // authorize moving it. In a person's documents even a name is too weak.
        return subject.place != .temporary || !subject.name.lowercased().hasSuffix("-cache")
    }

    /// Installed names, like model text, must be usable as a short label.
    static func safeOwner(_ owner: String) -> String? {
        let trimmed = owner.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 40, trimmed.lowercased() != "unknown",
              trimmed.contains(where: \.isLetter), !advises(trimmed), !namesPath(trimmed),
              !trimmed.contains("$("), !trimmed.contains("${"),
              !trimmed.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0)
                  || CharacterSet.newlines.contains($0) }) else { return nil }
        return trimmed
    }

    /// A partial word (Arc in archive) or a file named after a meeting is not evidence.
    static func grounded(_ owner: String, in subject: FolderSubject) -> String? {
        guard subject.conflictingOwnerIDs.isEmpty, let name = safeOwner(owner),
              !readsAsInstruction(subject) else { return nil }
        let key = InstalledFolderOwners.nameKey(name)
        if let matched = FolderOwnership.installed(for: subject), InstalledFolderOwners.nameKey(matched) == key {
            return matched
        }
        guard subject.ownerCandidates.isEmpty, subject.bundleOwner == nil, key.count >= 3,
              !name.contains("."), !["cache", "logs", "files", "data", "library", "app", "temp", "tmp"].contains(key)
        else { return nil }
        if isCachePlace(subject) {
            for folder in [subject.name] + subject.children {
                guard let split = folder.lastIndex(where: { $0 == "-" || $0 == "_" || $0 == " " }),
                      ["cache", "data", "logs", "helper"].contains(folder[folder.index(after: split)...].lowercased()),
                      InstalledFolderOwners.nameKey(String(folder[..<split])) == key else { continue }
                return name
            }
        }
        // A shared folder can be a person's own. Require a matching document
        // package to corroborate the model, even when the app is in the name.
        if key == "parallels", subject.name.lowercased() == "parallels shared",
           subject.children.contains(where: { $0.lowercased().hasSuffix(".pvm") }) { return "Parallels" }
        return nil
    }

    /// One plain line of 12 to 160 characters that describes, never advises and quotes no path.
    static func sentence(_ text: String) -> String? {
        let line = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (12...160).contains(line.count), !line.contains(where: \.isNewline) else { return nil }
        let lower = line.lowercased()
        if namesPath(line) || lower.contains("www.") || advises(line) { return nil }
        if lower.split(whereSeparator: { !$0.isLetter && $0 != "'" }).contains(where: { $0 == "i" || $0 == "i'm" }) { return nil }
        return line
    }

    /// Words that steer toward getting rid of something.
    private static let advice = [
        "delet", "remov", "erase", "erasing", "erasab", "discard", "wipe", "purge", "reclaim", "junk", "unnecessary",
        "unneeded", "not needed", "no longer needed", "safe to", "safely", "safe for", "get rid", "dispos", "you can",
        "you may", "should", "trash", "clean up", "cleanup", "free up", "free to", "clear ",
    ]

    private static func advises(_ text: String) -> Bool {
        let lower = text.lowercased()
        return advice.contains(where: lower.contains)
    }

    private static func namesPath(_ text: String) -> Bool { text.contains { "/\\~".contains($0) } }

    static func appKey(_ name: String) -> String { CacheConfiguration.appKey(name) }
}
