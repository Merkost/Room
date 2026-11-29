import Foundation

/// What a folder holds, as far as Room can tell. A description only explains a folder Room leaves alone: nothing here
/// reaches cleanup eligibility, the selection or the review.
public enum FolderKind: String, Codable, Sendable, CaseIterable {
    case cache, logs, downloads, buildOutput, models, userData, appState, unknown
}

public enum FolderRegenerates: String, Codable, Sendable, CaseIterable { case yes, no, unsure }

/// How far the words can be trusted. `known` comes from facts Room checked itself; the other two from the model.
public enum FolderCertainty: String, Codable, Sendable { case known, likely, possibly }

public enum FolderPlace: String, Codable, Sendable {
    case appCaches, hiddenCaches, logs, temporary, userCache, approvedFolder
}

/// Yes-or-no facts Room checks itself, from names, one backup flag and the 43 bytes of a cache tag.
public enum FolderMark: String, Codable, Sendable, CaseIterable {
    case cacheTag, noBackup, hasDatabase, hasApps, hasGit, hasPersonalFiles, mostlyDocuments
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
    public var daysUnchanged: Int = 0
    public var marks: Set<FolderMark> = []
    /// Installed apps that Room itself matched to this folder.
    public var ownerCandidates: [String] = []
    /// The installed app whose bundle identifier names this folder.
    public var bundleOwner: String?
    /// Which folder this is on disk, and its top-level names. Kept on the Mac to know when an answer has gone stale.
    public var identity = ""
    public var listing: [String] = []
    /// Whether some of the folder was left unread, so nothing may be promised about all of it.
    public var isPartial = false
    /// The caller's handle for telling answers apart. Never sent to the model, and saved only inside a hash.
    public var id = ""

    public init(name: String, path: String, place: FolderPlace, children: [String] = [], types: [String: Int] = [:],
                bytes: Int64 = 0, files: Int = 0, daysUnchanged: Int = 0, marks: Set<FolderMark> = [],
                ownerCandidates: [String] = [], bundleOwner: String? = nil) {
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

    /// The one line people read. Room writes it from the fields, so the wording never depends on the model.
    public var line: String {
        if kind == .userData { return "May hold your files · Room leaves it" }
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
            words = "downloaded models" + (owner.map { " (\($0))" } ?? "")
                + (regenerates == .yes ? " · downloads again, can be large" : "")
        case .appState:
            words = of("saved data", unowned: "an app’s saved data")
        case .userData, .unknown:
            if marksDocuments { return "Has documents or photos inside" }
            return owner.map { "Made by \($0) · Room can't tell what it holds" } ?? Self.unknownLine
        }
        if !prefix.isEmpty { return prefix + words }
        // An owner keeps its own spelling: "iCloud", "uv".
        if let owner, words.hasPrefix(owner) { return words }
        return words.prefix(1).uppercased() + words.dropFirst()
    }

    /// Set when a model's cache-like answer was withdrawn because the folder is full of documents or media.
    public var marksDocuments = false

    private enum CodingKeys: String, CodingKey { case owner, kind, regenerates, certainty, explanation, fromModel, marksDocuments }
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
        case .temporary: false
        case .approvedFolder: ["~/Library/Caches/", "~/.cache/", "~/Library/Logs/"].contains { subject.path.hasPrefix($0) }
        }
    }

    public static func byRules(_ subject: FolderSubject) -> FolderDescription {
        let entry = isCachePlace(subject) ? known[subject.name.lowercased()] : nil
        var description = FolderDescription(owner: subject.bundleOwner ?? entry?.owner)
        if let entry {
            description.kind = entry.kind
            description.regenerates = entry.regenerates
        } else if subject.place == .logs {
            description.kind = .logs
        } else if subject.marks.contains(.cacheTag) {
            description.kind = .cache
            description.regenerates = .yes
        }
        if !subject.marks.isDisjoint(with: [.hasGit, .hasPersonalFiles]), description.regenerates == .yes {
            description.regenerates = .unsure
        }
        if subject.marks.contains(.mostlyDocuments), [.cache, .logs, .downloads, .buildOutput, .unknown].contains(description.kind) {
            description.kind = .unknown
            description.regenerates = .unsure
            description.marksDocuments = true
        }
        return description
    }

    /// Combines a model answer with the rules. A rule wins every disagreement, an owner has to be visible in what Room
    /// sent, and "Likely" needs a fact Room checked itself to agree.
    public static func checked(_ answer: FolderModelAnswer, for subject: FolderSubject) -> FolderDescription {
        let rules = byRules(subject)
        guard !rules.marksDocuments else { return rules }
        let confidence = answer.confidence.lowercased()
        guard confidence == "high" || confidence == "medium" else { return rules }
        guard let modelKind = FolderKind(rawValue: answer.kind),
              let modelRegenerates = FolderRegenerates(rawValue: answer.regenerates) else { return rules }

        var owner = grounded(answer.owner, in: subject)
        var disagreed = false
        if let ruled = rules.owner {
            if let owner, appKey(owner) != appKey(ruled) { disagreed = true }
            owner = ruled
        }
        var kind = rules.kind == .unknown ? modelKind : rules.kind
        if rules.kind != .unknown, modelKind != .unknown, modelKind != rules.kind { disagreed = true }
        var regenerates = rules.regenerates == .unsure ? modelRegenerates : rules.regenerates

        // Databases, repositories and documents are where people's work and history live. Neither those nor a part
        // Room didn't read lets the model promise anything comes back.
        let holdsState = !subject.marks.isDisjoint(with: [.hasDatabase, .hasGit, .hasApps, .hasPersonalFiles])
        if holdsState || subject.isPartial, regenerates == .yes, rules.regenerates != .yes { regenerates = .unsure }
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
                                 explanation: sentence(answer.explanation), fromModel: true)
    }

    /// An owner is only repeated when it is a matched app, or reads straight out of one of the folder's own names.
    static func grounded(_ owner: String, in subject: FolderSubject) -> String? {
        let trimmed = owner.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 40, trimmed.lowercased() != "unknown",
              !trimmed.contains(where: \.isNewline) else { return nil }
        let candidates = subject.ownerCandidates + [subject.bundleOwner].compactMap { $0 }
        if let match = candidates.first(where: { appKey($0) == appKey(trimmed) }) { return match }
        let key = appKey(trimmed)
        // A bundle identifier read back is not an owner's name.
        let identifier = !trimmed.contains(" ") && trimmed.split(separator: ".").count >= 3
        guard key.count >= 3, !identifier, !advises(trimmed), !namesPath(trimmed),
              ([subject.name] + subject.children).contains(where: { appKey($0).contains(key) }) else { return nil }
        return trimmed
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
