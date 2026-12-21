import Foundation

public enum StorageCategory: String, CaseIterable, Codable, Hashable, Sendable {
    case cachesBuilds, agents, applications, archives, media, documents, systemOther

    public var title: String {
        switch self {
        case .cachesBuilds: "Builds & caches"
        case .agents: "Agent data"
        case .applications: "Applications"
        case .archives: "Archives"
        case .media: "Media"
        case .documents: "Documents"
        case .systemOther: "System & other"
        }
    }

    public var symbol: String {
        switch self {
        case .cachesBuilds: "hammer"
        case .agents: "sparkle"
        case .applications: "app"
        case .archives: "archivebox"
        case .media: "photo.on.rectangle"
        case .documents: "doc.text"
        case .systemOther: "folder"
        }
    }
}

public struct StorageCategorySummary: Identifiable, Equatable, Sendable {
    public var id: String { category.rawValue }
    public let category: StorageCategory
    public let allocatedBytes: Int64
    public let logicalBytes: Int64
    public let fileCount: Int

    public init(category: StorageCategory, allocatedBytes: Int64, logicalBytes: Int64, fileCount: Int) {
        self.category = category
        self.allocatedBytes = allocatedBytes
        self.logicalBytes = logicalBytes
        self.fileCount = fileCount
    }
}

public enum StorageDisposition: String, Codable, Sendable {
    case protected, review, cache
    public var title: String {
        switch self {
        case .protected: "Keep protected"
        case .review: "Review manually"
        case .cache: "Known cache location"
        }
    }
}

public enum StorageAnalysisSource: String, Codable, Sendable {
    case ruleBased, onDevice
    public var title: String { self == .onDevice ? "On-device" : "Rule-based" }
}

public struct StorageAIAvailability: Equatable, Sendable {
    public let isAvailable: Bool
    public let reason: String
    public let provider: String
    public let modelName: String?
    public init(isAvailable: Bool, reason: String, provider: String = "Apple Intelligence", modelName: String? = nil) {
        self.isAvailable = isAvailable; self.reason = reason
        self.provider = provider; self.modelName = modelName
    }
}

public struct StorageFinding: Identifiable, Equatable, Sendable {
    public let id: String
    public let item: DiskMapItem
    public let category: StorageCategory
    public let disposition: StorageDisposition
    public let reason: String
    public let source: StorageAnalysisSource
}

public struct StorageAnalysisReport: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let scanID: UUID
    public let generatedAt: Date
    public let findings: [StorageFinding]
    public let source: StorageAnalysisSource
    public let availability: StorageAIAvailability
    public let summary: String
}

/// Organization labels do not establish disposability or authorize any cleanup.
public enum StorageClassification {
    public static func category(for url: URL) -> StorageCategory {
        category(forPath: url.path, pathExtension: url.pathExtension.lowercased())
    }

    private static func category(forPath original: String, pathExtension: @autoclosure () -> String) -> StorageCategory {
        let path = original.lowercased()
        let components = path.split(separator: "/").map(String.init)
        let names = Set(components)
        if components.contains(where: { $0.hasSuffix(".app") || $0.hasSuffix(".framework") }) ||
            !names.isDisjoint(with: [".rustup", "toolchains", "sdks", "ms-playwright"]) { return .applications }
        if path.hasSuffix("/library/caches") || path.contains("/library/caches/") || !names.isDisjoint(with: ["build", ".build", "deriveddata", "_cacache", "_npx"]) ||
            path.hasSuffix("/.gradle/caches") || path.contains("/.gradle/caches/") ||
            path.hasSuffix("/.codex/cache") || path.contains("/.codex/cache/") ||
            path.hasSuffix("/.claude/cache") || path.contains("/.claude/cache/") { return .cachesBuilds }
        if !names.isDisjoint(with: [".codex", ".claude", ".t3", ".agents", ".cursor", ".gemini"]) ||
            path.hasSuffix("/application support/codex") || path.contains("/application support/codex/") ||
            path.hasSuffix("/application support/claude") || path.contains("/application support/claude/") { return .agents }
        return category(forExtension: pathExtension())
    }

    /// Carries directory-based classification into the next level without splitting every file's full path.
    struct PathContext {
        private var parent = ""
        private var inherited: StorageCategory?
        private var requiresFullPath = false

        init(path: String) {
            // A combining mark can make a slash part of a larger Swift Character.
            requiresFullPath = path.utf8.count(where: { $0 == 47 }) != path.count(where: { $0 == "/" })
            for component in path.split(separator: "/") {
                self = appending(component.lowercased())
            }
        }

        func appending(_ component: String) -> Self {
            var next = self
            next.parent = component
            next.requiresFullPath = requiresFullPath || !Self.hasPathBoundary(after: parent, before: component)
            if inherited == .applications { return next }
            if component.hasSuffix(".app") || component.hasSuffix(".framework") {
                next.inherited = .applications
                return next
            }
            switch component {
            case ".rustup", "toolchains", "sdks", "ms-playwright":
                next.inherited = .applications
            case "build", ".build", "deriveddata", "_cacache", "_npx":
                next.inherited = .cachesBuilds
            case "caches" where parent == "library" || parent == ".gradle":
                next.inherited = .cachesBuilds
            case "cache" where parent == ".codex" || parent == ".claude":
                next.inherited = .cachesBuilds
            default:
                if inherited != .cachesBuilds {
                    switch component {
                    case ".codex", ".claude", ".t3", ".agents", ".cursor", ".gemini":
                        next.inherited = .agents
                    case "codex", "claude":
                        if parent == "application support" { next.inherited = .agents }
                    default: break
                    }
                }
            }
            return next
        }

        func category(for name: String, path: @autoclosure () -> String, pathExtension: String?) -> StorageCategory {
            if requiresFullPath || !Self.hasPathBoundary(after: parent, before: name) {
                return StorageClassification.category(forPath: path(),
                    pathExtension: pathExtension ?? (name as NSString).pathExtension.lowercased())
            }
            if inherited == .applications { return .applications }
            if let category = appending(name.lowercased()).inherited { return category }
            return StorageClassification.category(forExtension: pathExtension ?? (name as NSString).pathExtension.lowercased())
        }

        /// Whether the slash between two names is a character of its own. A mark can join it to the name that follows,
        /// and a prefix such as U+0600 to the one before; then only the full path can be trusted.
        private static func hasPathBoundary(after parent: String, before name: String) -> Bool {
            if let first = name.utf8.first, first >= 128, ("/" + name).first != "/" { return false }
            if let last = parent.utf8.last, last >= 128, (parent + "/").last != "/" { return false }
            return true
        }
    }

    private static func category(forExtension ext: String) -> StorageCategory {
        if archiveExtensions.contains(ext) { return .archives }
        if mediaExtensions.contains(ext) { return .media }
        if documentExtensions.contains(ext) { return .documents }
        return .systemOther
    }

    public static func isHiddenPath(_ url: URL) -> Bool {
        url.path.split(separator: "/").contains { $0.hasPrefix(".") && $0 != "." && $0 != ".." }
    }

    static let archiveExtensions: Set<String> = ["zip", "rar", "7z", "tar", "gz", "bz2", "xz", "dmg", "iso", "xip", "pkg"]
    static let mediaExtensions: Set<String> = ["jpg", "jpeg", "png", "heic", "gif", "webp", "tiff", "svg", "raw", "mov", "mp4", "mkv", "avi", "mp3", "wav", "m4a", "flac", "aiff"]
    static let documentExtensions: Set<String> = ["pdf", "txt", "md", "rtf", "doc", "docx", "pages", "numbers", "xls", "xlsx", "csv", "ppt", "pptx", "key", "odt", "tex", "swift", "kt", "kts", "java", "js", "ts", "tsx", "jsx", "py", "rb", "rs", "go", "c", "cpp", "h", "hpp", "cs", "json", "jsonl", "yaml", "yml", "toml", "xml", "html", "css", "sql"]
}

public enum StorageAnalyzer {
    public static func analyze(report: DiskMapReport, configuration: CacheConfiguration = .standard) -> StorageAnalysisReport {
        let ordered = (Array(report.children.prefix(24)) + report.largestFiles).sorted {
            $0.allocatedBytes == $1.allocatedBytes ? $0.id < $1.id : $0.allocatedBytes > $1.allocatedBytes
        }
        var seen = Set<String>()
        let findings = ordered.filter { seen.insert($0.id).inserted }.prefix(100).map {
            finding(for: $0, configuration: configuration)
        }
        return StorageAnalysisReport(id: UUID(), scanID: report.id, generatedAt: Date(), findings: findings,
            source: .ruleBased,
            availability: StorageAIAvailability(isAvailable: false, reason: "On-device analysis has not been requested."),
            summary: "Metadata-based review of large items. Categories and age never establish that a file is unnecessary; cleanup eligibility is checked separately.")
    }

    /// The findings worth describing: large folders Room's rules leave open, largest first.
    public static func describable(_ report: StorageAnalysisReport,
                                   limit: Int = FolderEvidence.maximumSubjects) -> [StorageFinding] {
        Array(report.findings.filter {
            $0.disposition == .review && $0.item.isDirectory && $0.item.allocatedBytes >= FolderEvidence.smallestSubject
        }.sorted {
            $0.item.allocatedBytes == $1.item.allocatedBytes ? $0.id < $1.id : $0.item.allocatedBytes > $1.item.allocatedBytes
        }.prefix(limit))
    }

    /// Folds descriptions into a report, keyed by path. A description can only add protection to a finding that was
    /// left open. It never makes anything removable or a cache, and never changes a category.
    public static func protecting(_ report: StorageAnalysisReport,
                                  with descriptions: [String: FolderDescription]) -> StorageAnalysisReport {
        var usedModel = false
        let findings = report.findings.map { finding -> StorageFinding in
            guard finding.disposition == .review, let description = descriptions[finding.item.url.path],
                  description.suggestsProtection else { return finding }
            if description.fromModel { usedModel = true }
            return StorageFinding(id: finding.id, item: finding.item, category: finding.category, disposition: .protected,
                reason: "This may hold your work or an app’s saved data. Keep it protected.",
                source: description.fromModel ? .onDevice : .ruleBased)
        }
        guard findings != report.findings else { return report }
        return StorageAnalysisReport(id: UUID(), scanID: report.scanID, generatedAt: Date(), findings: findings,
            source: usedModel ? .onDevice : report.source, availability: report.availability, summary: report.summary)
    }

    static func finding(for item: DiskMapItem, configuration: CacheConfiguration) -> StorageFinding {
        let disposition: StorageDisposition
        let reason: String
        if let protection = protectionReason(for: item.url, configuration: configuration) {
            disposition = .protected
            reason = protection
        } else if configuration.roots.contains(where: { root in
            root.allowsKnownLocation(item.url)
        }) {
            disposition = .cache
            reason = "Inside an explicit cache location. This label does not establish cleanup eligibility; active tools, age, identity and the cleanup allowlist must still be checked."
        } else if item.category == .documents {
            disposition = .protected
            reason = "Document or source metadata may represent user work. Keep it protected; its name, size and age do not establish redundancy."
        } else {
            disposition = .review
            reason = "Review the owning app and contents manually. File metadata alone cannot establish whether this item is needed."
        }
        return StorageFinding(id: item.id, item: item, category: item.category, disposition: disposition,
            reason: reason, source: .ruleBased)
    }

    static func contains(_ url: URL, in root: URL) -> Bool {
        let path = url.roomLexicallyNormalized.path
        let base = root.roomLexicallyNormalized.path
        return path == base || path.hasPrefix(base == "/" ? "/" : base + "/")
    }

    private static func protectionReason(for url: URL, configuration: CacheConfiguration) -> String? {
        for location in configuration.protectedLocations where contains(url, in: location.url) {
            return location.reason
        }
        let lower = url.path.lowercased()
        let components = lower.split(separator: "/").map(String.init)
        let names = Set(components)
        let name = url.lastPathComponent.lowercased()
        if !names.isDisjoint(with: [".git", ".ssh", ".gnupg", ".aws", ".kube", "keychains", "localhistory"]) ||
            ["auth.json", "credentials", "credentials.json", ".env", "settings.json"].contains(name) ||
            name.hasPrefix(".env.") || ["sqlite", "sqlite3", "db", "key", "pem", "p12", "pfx", "keystore", "jks"].contains(url.pathExtension.lowercased()) ||
            name.hasSuffix(".sqlite-wal") || name.hasSuffix(".sqlite-shm") || name.hasSuffix(".db-wal") || name.hasSuffix(".db-shm") {
            return "Credentials, databases, configuration or recovery history. Keep this persistent data protected."
        }
        if components.contains(where: { $0.hasSuffix(".app") || $0.hasSuffix(".photoslibrary") }) ||
            !names.isDisjoint(with: [".rustup", "toolchains", "sdks", "ms-playwright"]) {
            return "Installed application, toolchain or persistent library data. Keep it in place and manage it through its owning app."
        }
        let systemReason = "System-managed data. Keep it protected and use macOS or the owning app to manage it."
        if lower == "/private/etc" || lower.hasPrefix("/private/etc/")
            || lower == "/private/var/db" || lower.hasPrefix("/private/var/db/") {
            return systemReason
        }
        let knownCache = configuration.roots.contains { root in
            root.allowsKnownLocation(url)
        }
        if knownCache { return nil }
        for system in ["/System", "/Library", "/bin", "/sbin", "/usr"] where contains(url, in: URL(fileURLWithPath: system)) {
            return systemReason
        }
        let home = configuration.homeDirectory
        if contains(url, in: home.appendingPathComponent("Library", isDirectory: true)) {
            return "Persistent application data can include history, settings and user work. A cache-like name does not establish disposability."
        }
        if contains(url, in: home) {
            let relative = String(url.path.dropFirst(home.path.count)).split(separator: "/")
            if relative.first?.hasPrefix(".") == true {
                return "Hidden home-folder data may contain credentials, conversations, installed tools or user work. Keep it protected outside explicit cache locations."
            }
        }
        return nil
    }
}
