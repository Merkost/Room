import Darwin
import Foundation

/// The one rule that lets Room offer an app's own folder in `~/Library/Caches`: macOS asks apps to keep there only what
/// they can make again. Room still never ticks it, and offers it only for an installed, closed app, when nothing inside
/// has changed for a month and it holds no personal files. The App Store edition can't see running apps and has no such rule.
extension CacheRoot {
    public static let appCachePrefix = "appcache:"
    static let appCacheAge: TimeInterval = 30 * 86_400
    static let smallestAppCache: Int64 = 10_000_000

    /// Where every item of this root must still have its place: the root's own folder, or the folder that holds it.
    var anchorURL: URL { scope == .children ? url : url.deletingLastPathComponent() }

    /// A bundle identifier with at least three parts that isn't Apple's or Room's own, safe to use as one folder name.
    static func isOfferableAppCacheName(_ name: String) -> Bool {
        let parts = name.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count >= 3, parts.allSatisfy({ !$0.isEmpty }),
              name.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "-" || $0 == "_") })
        else { return false }
        let lower = name.lowercased()
        return !["com.apple.", "com.merkost.", "app.room."].contains { lower.hasPrefix($0) }
    }

    static func appCache(bundleID: String, title: String, processes: [String], home: URL) -> CacheRoot {
        CacheRoot(id: appCachePrefix + bundleID, title: title, subtitle: "Library/Caches/" + bundleID, symbol: "app",
            category: "apps", url: home.appendingPathComponent("Library/Caches/" + bundleID, isDirectory: true),
            consequence: "\(title) keeps this to avoid downloading or computing things twice. It builds it again when it needs it, and may open slower the first time. Some apps also keep offline downloads here.",
            minimumAge: appCacheAge, guardedProcesses: processes + [bundleID], scope: .folderItself, isAppCache: true)
    }

    static func appCache(recovering id: String, home: URL) -> CacheRoot? {
        guard id.hasPrefix(appCachePrefix) else { return nil }
        let bundleID = String(id.dropFirst(appCachePrefix.count))
        guard isOfferableAppCacheName(bundleID) else { return nil }
        return appCache(bundleID: bundleID, title: bundleID, processes: [], home: home)
    }
}

/// An installed app, as its own `Info.plist` names it.
struct InstalledApp: Equatable, Sendable {
    let name: String
    let bundleID: String
    var executable: String? = nil
    /// A display label never replaces the names used to recognize running copies.
    var displayName: String? = nil

    /// Embedded identifiers are activity guards only. They are never installed cache roots.
    var componentIDs: Set<String> = []
    var identity: AppFileIdentity?

    var processNames: [String] {
        [name, executable, displayName].compactMap { $0 }.filter { !$0.isEmpty } + componentIDs.sorted()
    }
    var title: String? { displayName.flatMap(FolderDescriber.safeOwner) ?? FolderDescriber.safeOwner(name) }

    static func displayTitle(_ info: [String: Any]) -> String? {
        ["CFBundleDisplayName", "CFBundleName"].compactMap { info[$0] as? String }
            .compactMap(FolderDescriber.safeOwner).first
    }

    static func titles(in bundles: [String: [InstalledApp]]) -> [String: String] {
        bundles.compactMapValues { copies in
            let names = Set(copies.compactMap(\.title))
            return names.count == 1 ? names.first : nil
        }
    }

    /// A regular build and its beta can share a cache. Otherwise, keep the
    /// identifier visible when the installed copies disagree on the product.
    static func cacheTitle(for copies: [InstalledApp], identifier: String) -> String {
        let names = Set(copies.compactMap(\.title))
        guard let base = names.min(by: { $0.count < $1.count }) else { return identifier }
        let channels = ["Beta", "Alpha", "Nightly", "Preview", "Canary", "Dev"]
        return names.allSatisfy { name in
            name == base || channels.contains { name == base + " " + $0 }
        } ? base : identifier
    }

    /// Only top-level apps and apps one folder down count as installations.
    static func all(in folders: [URL]) -> [InstalledApp] {
        AppFiles.withoutDownloading {
            var apps: [InstalledApp] = []
            for folder in folders.map(\.roomWithoutSystemAliases) {
                guard !Task.isCancelled, let root = AppFiles.metadata(folder) else { continue }
                let device = root.st_dev
                func read(_ url: URL) {
                    guard !Task.isCancelled, let info = AppFiles.metadata(url), AppFiles.isLocal(info, on: device),
                          let bundle = AppFiles.inspect(url, matching: info),
                          let id = bundle.info["CFBundleIdentifier"] as? String else { return }
                    var app = InstalledApp(name: url.deletingPathExtension().lastPathComponent, bundleID: id,
                                           executable: bundle.info["CFBundleExecutable"] as? String,
                                           displayName: displayTitle(bundle.info))
                    if bundle.hasExecutable, (bundle.info["CFBundlePackageType"] as? String ?? "APPL") == "APPL" {
                        app.identity = AppFileIdentity(info)
                        app.componentIDs = app.components(in: url, matching: info)
                    }
                    apps.append(app)
                }
                for name in AppFiles.directories(folder, on: device, limit: 1_000) {
                    let url = folder.appendingPathComponent(name, isDirectory: true)
                    if name.hasSuffix(".app") { read(url); continue }
                    guard !name.lowercased().hasSuffix(".app") else { continue }
                    for inner in AppFiles.directories(url, on: device, limit: 1_000) where inner.hasSuffix(".app") {
                        read(url.appendingPathComponent(inner, isDirectory: true))
                    }
                }
            }
            return apps
        } ?? []
    }

    /// Direct children of standard component directories only. An extension's
    /// marketing name and the files in Resources never become product aliases.
    private func components(in app: URL, matching parent: stat) -> Set<String> {
        let host = bundleID.lowercased()
        guard InstalledFolderOwners.isIdentifier(host) else { return [] }
        let locations = [("PlugIns", ".appex", "XPC!"), ("XPCServices", ".xpc", "XPC!"),
                         ("Library/LoginItems", ".app", "APPL"), ("Frameworks", ".app", "APPL")]
        var found: Set<String> = []
        for (path, suffix, type) in locations {
            let directory = app.appendingPathComponent("Contents/" + path, isDirectory: true)
            for name in AppFiles.directories(directory, on: parent.st_dev, limit: 64) where name.hasSuffix(suffix) {
                let url = directory.appendingPathComponent(name, isDirectory: true)
                guard let info = AppFiles.metadata(url), AppFiles.isLocal(info, on: parent.st_dev),
                      let fields = AppFiles.bundleInfo(url, matching: info), fields["CFBundlePackageType"] as? String == type,
                      let id = (fields["CFBundleIdentifier"] as? String)?.lowercased(),
                      InstalledFolderOwners.isIdentifier(id), id != host,
                      !id.hasPrefix("group."), !id.hasPrefix("org.sparkle-project."),
                      !id.hasPrefix("app.room."), !id.hasPrefix("com.merkost."),
                      !id.hasPrefix("com.apple.") || (host.hasPrefix("com.apple.") && AppFiles.isSystemPath(app))
                else { continue }
                found.insert(id)
            }
        }
        guard !found.isEmpty, let current = AppFiles.metadata(app),
              AppFileIdentity(current) == AppFileIdentity(parent) else { return [] }
        return found
    }

    static func standardFolders(home: URL) -> [URL] {
        [URL(fileURLWithPath: "/Applications", isDirectory: true), home.appendingPathComponent("Applications", isDirectory: true)]
    }
}

/// A file whose name says a person made it, so a folder holding one is not offered as a cache. Plain text and pictures
/// are everyday cache contents, so their names say nothing here.
enum PersonalFile {
    /// Both the app cache walk and the folder check can encounter a person's only copy.
    /// Match whole names or specific suffixes, never a substring like "key".
    private static let credentialNames: Set<String> = [
        ".ssh", ".gnupg", ".netrc", ".env", "authorized_keys", "known_hosts",
        "id_dsa", "id_ecdsa", "id_ecdsa_sk", "id_ed25519", "id_ed25519_sk", "id_rsa",
        "credentials", "credentials.json", "wallet.dat", "adbkey", ".npmrc", ".pypirc", ".git-credentials",
        ".terraformrc", ".authinfo", "application_default_credentials.json"
    ]
    private static let loginState: Set<String> = [
        "credentials.db", "credentials.tfrc.json", "auth.json", "msal_token_cache.json", "access_tokens.db"
    ]
    private static let credentialExtensions: Set<String> = [
        "kdbx", "1pux", "keychain", "keychain-db", "wallet", "pem", "p8", "p12", "pfx", "gpg", "ppk",
        "keystore", "jks", "agilekeychain", "opvault",
    ]
    static let savedProgress: Set<String> = ["sav", "save", "savegame"]
    /// Backups and archives can be packages, including when nested inside a cache.
    private static let backups: Set<String> = ["backup", "bak", "ofocus-backup", "dump", "sql"]
    private static let libraries: Set<String> = ["ofocus", "dtbase2"]
    private static let stateExtensions = credentialExtensions.union(savedProgress).union(libraries).union(backups).union([
        "swp", "swo", "xcarchive", "har", "pcap", "pcapng", "trec", "vbox", "vdi", "vmdk", "qcow2",
    ])

    /// Disk Map warns on an explicit choice. Age-based suggestions leave these alone.
    static func isCredential(lowercased name: String, suffix: String) -> Bool {
        credentialNames.contains(name) || loginState.contains(name) || name.hasPrefix(".env.")
            || credentialExtensions.contains(suffix)
    }

    static func keepsFromAgeSuggestions(_ name: String, suffix: String? = nil) -> Bool {
        let lower = name.lowercased()
        let ext = suffix ?? (lower as NSString).pathExtension
        return isCredential(lowercased: lower, suffix: ext) || isSavedWork(lowercased: lower, suffix: ext)
    }

    static func isSavedWork(lowercased name: String, suffix: String) -> Bool {
        savedProgress.contains(suffix) || libraries.contains(suffix) || isBackup(lowercased: name, suffix: suffix)
    }

    private static let compression: Set<String> = ["gz", "bz2", "xz", "zst", "zip", "lz4"]
    private static let archiveContents = backups.union(libraries).union(["db", "sqlite", "sqlite3"])

    static func isBackup(lowercased name: String, suffix: String) -> Bool {
        if backups.contains(suffix) { return true }
        // Check the last two suffixes. A thumbnail or a partial download
        // named after an archive is not enough to identify a backup.
        guard compression.contains(suffix), let dot = name.lastIndex(of: "."),
              let previous = name[..<dot].lastIndex(of: ".") else { return false }
        return archiveContents.contains(String(name[name.index(after: previous)..<dot]))
    }

    static func savedKind(lowercased name: String, matching types: Set<String> = stateExtensions) -> FolderKind? {
        if loginState.contains(name) || name == "pg_version" || name == "dump.rdb"
            || name.hasSuffix(".tfstate") || name.hasSuffix(".tfstate.d") { return .appState }
        if credentialNames.contains(name) || name.hasPrefix(".env.") || name.hasSuffix(".tfstate.backup") { return .userData }
        guard let dot = name.lastIndex(of: ".") else { return nil }
        let suffix = String(name[name.index(after: dot)...])
        if isBackup(lowercased: name, suffix: suffix) { return .userData }
        return (dot == name.startIndex ? stateExtensions : types).contains(suffix) ? .userData : nil
    }

    /// Folders that are one document or project to the person who made them.
    private static let packages = stateExtensions.union([
        "cmproj", "utm", "pvm", "vmwarevm",
        "rtfd", "pages", "numbers", "key", "sketch", "photoslibrary", "musiclibrary", "tvlibrary", "fcpbundle", "logicx",
        "band", "xcodeproj", "xcworkspace",
    ])
    static let extensions = packages.union([
        "pdf", "rtf", "csv", "epub", "doc", "docx", "docm", "xls", "xlsx", "xlsm", "ppt", "pptx", "pptm", "odt", "ods",
        "odp", "odg", "eml", "mbox", "ics", "vcf", "psd", "ai", "fig", "xcf", "blend", "aep", "prproj", "als", "flp",
    ])

    static func matches(_ name: String, isDirectory: Bool) -> Bool {
        mark(lowercased: name.lowercased(), isDirectory: isDirectory) != nil
    }

    static func mark(lowercased name: String, isDirectory: Bool) -> FolderMark? {
        if !isDirectory, name.hasSuffix(".gguf") || name.hasSuffix(".safetensors") { return .hasModelFiles }
        // Git uses both a directory and a file for its metadata.
        if name == ".git" || savedKind(lowercased: name, matching: isDirectory ? packages : extensions) != nil {
            return .hasPersonalFiles
        }
        return nil
    }
}
