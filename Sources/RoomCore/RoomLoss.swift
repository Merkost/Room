/// What is lost if something goes. The order is cheapest to lose first.
public enum RoomLoss: Int, CaseIterable, Comparable, Sendable {
    case rebuilds, downloadsAgain, goneForGood, unknown

    public static func < (left: RoomLoss, right: RoomLoss) -> Bool { left.rawValue < right.rawValue }

    public var title: String {
        switch self {
        case .rebuilds: "Rebuilds itself"
        case .downloadsAgain: "Downloads again"
        case .goneForGood: "Gone for good"
        case .unknown: "Not known what’s lost"
        }
    }

    /// For Room's own cleanup rules, which are named one by one. Anything not named here is `unknown`, and a test
    /// fails when a rule that may move something has no name here.
    public static func ofRule(_ id: String) -> RoomLoss {
        func starts(_ prefixes: [String]) -> Bool { prefixes.contains(where: id.hasPrefix) }
        // Diagnostics and old shell snapshots are records: nothing makes them again.
        if id.hasSuffix("-logs") || ["claude-debug", "claude-shell-snapshots", "claude-session-env"].contains(id) {
            return .goneForGood
        }
        if ["xcode-derived", "xcode-app-cache", "simulator-caches", "ccache", "sccache", "go-build", "xcode-previews",
            "xcode-playground-devices", "python-bytecode", "blender-kernels", "pkg-native", "temporary-karma",
            "codex-system", "codex-bundle"].contains(id)
            // Compiled interface data, graphics caches and IDE indexes.
            || starts(["codex-desktop-", "claude-desktop-", "codex-profile-", "claude-profile-", "vscode-", "cursor-",
                       "antigravity-", "jetbrains-", "androidstudio-", "xcode-device-support-", "slack-", "discord-",
                       "notion-", "figma-", "obsidian-", "postman-", "insomnia-", "lmstudio-render",
                       "store-code-", "store-cursor-"]) {
            return .rebuilds
        }
        if ["codex-cache", "codex-component-downloads", "claude-changelog", "claude-cli", "claude-model-catalog",
            "gradle", "npm", "npm-exec", "yarn", "pip", "homebrew", "cocoapods", "pnpm-cache", "dart-pub",
            "electron-downloads", "electron-builder", "typescript", "composer", "android-user-cache", "cargo",
            "cargo-index", "cargo-git-db", "go-downloads", "node-gyp", "konan", "corepack", "github-cli",
            "prisma-engines", "selenium", "poetry-cache", "poetry-artifacts", "pipenv", "chatgpt-cache", "chrome",
            "brave", "edge", "firefox", "safari", "spotify"].contains(id)
            || starts(["swiftpm-", "deno-", "update-", "app:", "store-npm-sha512-"]) {
            return .downloadsAgain
        }
        return .unknown
    }
}

/// How Room knows what a loss line says.
public enum RoomProof: Sendable {
    case rule, cacheTag, notBackedUp, cacheFolder, guess

    public var title: String {
        switch self {
        case .rule: "Room’s rule"
        case .cacheTag: "tagged as cache"
        case .notBackedUp: "kept out of backups"
        case .cacheFolder: "in a cache folder"
        case .guess: "a guess"
        }
    }
}

public struct RoomLossLabel: Equatable, Sendable {
    public var loss: RoomLoss
    public var proof: RoomProof?

    public init(loss: RoomLoss, proof: RoomProof? = nil) {
        self.loss = loss
        self.proof = proof
    }

    /// Known to be made or downloaded again. A guess, or no proof at all, doesn't count.
    public var comesBack: Bool {
        guard let proof, proof != .guess else { return false }
        return loss == .rebuilds || loss == .downloadsAgain
    }

    public var line: String { proof.map { "\(loss.title) · \($0.title)" } ?? loss.title }

    /// The label for what one of Room's cleanup rules would move. An installed app's own cache folder has no rule
    /// naming what is in it: where it sits says it can be had again, and some apps keep offline downloads there.
    public static func ofRule(_ id: String) -> RoomLossLabel {
        if id.hasPrefix(CacheRoot.appCachePrefix) { return RoomLossLabel(loss: .downloadsAgain, proof: .cacheFolder) }
        let loss = RoomLoss.ofRule(id)
        return RoomLossLabel(loss: loss, proof: loss == .unknown ? nil : .rule)
    }

    /// The label for a folder Room has no cleanup rule for. Doubt is `unknown`, with no proof to show for it.
    public static func of(_ description: FolderDescription?, _ subject: FolderSubject?) -> RoomLossLabel {
        guard let description, let subject, !subject.isPartial else { return RoomLossLabel(loss: .unknown) }
        let kind = description.kind
        let loss: RoomLoss = if description.marksDocuments || description.project != nil
            || kind == .userData || kind == .logs {
            .goneForGood
        } else {
            switch description.regenerates {
            case .yes: kind == .downloads || kind == .models ? .downloadsAgain : .rebuilds
            case .no: .goneForGood
            case .unsure: .unknown
            }
        }
        guard loss != .unknown else { return RoomLossLabel(loss: .unknown) }
        let ruled = FolderDescriber.byRules(subject)
        let proof: RoomProof = if description.marksDocuments || (kind == .logs && FolderDescriber.isLogsPlace(subject)) {
            .rule
        } else if subject.marks.contains(.cacheTag) && kind == .cache {
            .cacheTag
        } else if ruled.kind == kind && ruled.regenerates == description.regenerates && ruled.kind != .unknown {
            .rule
        } else if loss == .goneForGood {
            .guess
        } else if subject.marks.contains(.noBackup) {
            .notBackedUp
        } else if FolderDescriber.isCachePlace(subject) {
            .cacheFolder
        } else {
            .guess
        }
        return RoomLossLabel(loss: loss, proof: proof)
    }
}
