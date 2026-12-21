import Darwin
import Foundation

/// A read-only index for one pass over the folders. It matches exact bundle IDs and
/// app names separately. A name match alone says nothing about what can be moved.
public struct InstalledFolderOwners: Sendable {
    struct App: Hashable, Sendable {
        let id: String
        let title: String
    }
    struct Match {
        var exact: String?
        var candidates: [String] = []
        var bundleID: String?
        // Keep possible IDs for process checks even when there is no name to show.
        var conflictingIDs: Set<String> = []
        var ambiguous: Bool { !conflictingIDs.isEmpty }
        var app: App? {
            guard let bundleID, let title = candidates.first, !ambiguous else { return nil }
            return App(id: bundleID, title: title)
        }
    }
    private var bundles: [String: Set<App>] = [:]
    private var names: [String: Set<App>] = [:]
    private var hosts: [String: Set<String>] = [:]
    private var components: [String: Set<String>] = [:]
    private var installations: [String: [AppFileIdentity: App]] = [:]

    public init(_ owners: [String: String]) {
        for (id, title) in owners {
            guard Self.isIdentifier(id), let name = FolderDescriber.safeOwner(title) else { continue }
            bundles[id.lowercased(), default: []].insert(App(id: id, title: name))
        }
        indexNames()
    }

    init(bundles: [String: [InstalledApp]]) {
        for (id, copies) in bundles where Self.isIdentifier(id) {
            // An empty entry blocks both lookup by ID and fallback to a helper parent.
            self.bundles[id.lowercased(), default: []].formUnion(copies.compactMap { copy in
                copy.title.map { App(id: id, title: $0) }
            })
            let host = id.lowercased()
            for copy in copies {
                if let identity = copy.identity, let title = copy.title {
                    installations[host, default: [:]][identity] = App(id: id, title: title)
                }
            }
            for child in copies.flatMap(\.componentIDs) {
                hosts[child, default: []].insert(host)
                components[host, default: []].insert(child)
            }
        }
        indexNames()
    }

    private mutating func indexNames() {
        for app in bundles.values.joined() {
            names[Self.nameKey(app.title), default: []].insert(app)
            // These profile names are also ordinary words. Require the matching
            // installation and keep collisions with other installed apps visible.
            let profile = switch app.id.lowercased() {
            case "com.microsoft.vscode": "Code"
            case "com.microsoft.vscodeinsiders": "Code - Insiders"
            default: ""
            }
            if !profile.isEmpty { names[Self.nameKey(profile), default: []].insert(app) }
        }
    }

    /// Normalize word separators, retaining punctuation that is part of a product name.
    /// For example, C++ and C are different tools.
    static func nameKey(_ name: String) -> String {
        name.lowercased().filter { $0 != "-" && $0 != "_" && $0 != " " }
    }

    static func isIdentifier(_ name: String) -> Bool {
        name.utf8.count <= 255 && name.contains(".")
            && name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "-" || $0 == "_") }
            && !name.split(separator: ".", omittingEmptySubsequences: false).contains(where: \.isEmpty)
    }

    /// Only conventional helper names inherit the parent app. Dropping arbitrary
    /// dotted suffixes also matches backups and unrelated apps from the same vendor.
    private static let helpers = [
        ".helper.renderer", ".helper.plugin", ".helper.gpu", ".helper.utility",
        ".shipit", ".helper", ".updater", ".loginitem", ".savedstate",
    ]

    static func parentID(of lower: String) -> String? {
        if lower.hasPrefix("com.apple.webkit.webcontent+") {
            let id = String(lower.dropFirst("com.apple.webkit.webcontent+".count))
            return isIdentifier(id) ? id : nil
        }
        guard let suffix = helpers.first(where: lower.hasSuffix) else { return nil }
        let id = String(lower.dropLast(suffix.count))
        return isIdentifier(id) ? id : nil
    }

    private func identifierMatch(_ id: String) -> Match? {
        let parents = hosts[id] ?? []
        if !parents.isEmpty, parents.count > 1 || bundles[id] != nil {
            return Match(conflictingIDs: parents.union([id]))
        }
        let key = parents.first ?? id
        guard let hits = bundles[key] else { return nil }
        guard hits.count == 1, let app = hits.first else { return Match(conflictingIDs: [key, id]) }
        return Match(exact: app.title, candidates: [app.title], bundleID: app.id)
    }

    func isComponent(_ id: String) -> Bool { hosts[id.lowercased()] != nil }

    func match(_ folder: String) -> Match {
        let lower = folder.lowercased()
        if let hit = identifierMatch(lower) { return hit }
        if let parent = Self.parentID(of: lower), let hit = identifierMatch(parent) { return hit }
        let key = Self.nameKey(folder)
        guard !key.isEmpty, let hits = names[key] else { return Match() }
        guard hits.count == 1, let app = hits.first, bundles[app.id.lowercased()]?.count == 1 else {
            return Match(candidates: hits.count > 1 ? hits.map(\.title).sorted() : [],
                         conflictingIDs: Set(hits.map { $0.id.lowercased() }))
        }
        if let collision = identifierMatch(app.id.lowercased()), collision.ambiguous { return collision }
        return Match(candidates: [app.title], bundleID: app.id)
    }

    /// Electron's updater uses the package name, sometimes prefixed with @.
    func updateMatch(_ folder: String) -> Match {
        let direct = match(folder)
        if !direct.ambiguous, direct.candidates.isEmpty, folder.hasSuffix("-updater") {
            var base = folder.dropLast("-updater".count)
            if base.first == "@" { base = base.dropFirst() }
            return match(String(base))
        }
        return direct
    }

    /// Only a recognized storage location can make an installed app actionable.
    /// Never treat the name of a generic storage leaf as the name of its owner.
    func identify(_ subject: inout FolderSubject, folder: String, storagePath: String? = nil) {
        subject.installedApp = nil
        subject.conflictingOwnerIDs = []
        subject.activityBundleIDs = []
        subject.activityHosts = [:]
        subject.ownerCandidates = []
        subject.bundleOwner = nil
        subject.allowsOwnerLookup = false
        let path = storagePath ?? subject.path
        guard subject.place != .unknownProject, !FolderDescriber.readsAsInstruction(subject),
              path.hasSuffix("/" + folder) else { return }
        let parts = path.lowercased().split(separator: "/")
        let library = parts.starts(with: ["~", "library"])
        let update = folder.hasSuffix("-updater") && (path == "~/Library/Caches/" + folder
            || path == "~/Library/Application Support/Caches/" + folder)
        let nameRoot = FolderOwnership.isAppRoot(path: path, name: folder, place: subject.place)
        let idRoot = library && parts.count == 4
            && ["containers", "webkit", "httpstorages", "saved application state"].contains(parts[2])
        let hit: Match
        if nameRoot || update || idRoot {
            hit = update ? updateMatch(folder) : match(folder)
            subject.ownerCandidates = hit.candidates
            subject.bundleOwner = hit.exact
            if idRoot, hit.exact == nil, !hit.ambiguous {
                subject.ownerCandidates = []
                subject.allowsOwnerLookup = true
                return
            }
        } else if subject.place == .temporary, parts.count == 2, parts.first == "…",
                  folder.lowercased().hasPrefix("com.apple.webkit.webcontent+"),
                  let id = Self.parentID(of: folder.lowercased()), let webContent = identifierMatch(id) {
            hit = webContent
        } else if library, let enclosing = enclosingMatch(parts) {
            hit = enclosing
        } else { return }

        subject.conflictingOwnerIDs = hit.conflictingIDs
        subject.allowsOwnerLookup = !hit.ambiguous
        subject.installedApp = hit.app
        var ids = hit.conflictingIDs
        if let id = hit.bundleID { ids.insert(id.lowercased()) }
        for id in ids {
            subject.activityBundleIDs.formUnion(components[id] ?? [])
            subject.activityHosts.merge(installations[id] ?? [:]) { first, _ in first }
        }
    }

    /// Only known storage leaves, never profile documents or a group container.
    private func enclosingMatch(_ parts: [Substring]) -> Match? {
        guard parts.count >= 5 else { return nil }
        var storage = parts.dropFirst(4)
        switch parts[2] {
        case "containers":
            guard storage.starts(with: ["data", "library"]), storage.count >= 3,
                  let owner = identifierMatch(String(parts[3])) else { return nil }
            storage = storage.dropFirst(2)
            if storage.first == "application support" {
                storage = storage.dropFirst()
                if storage.isEmpty { return owner }
            }
            return Self.isStorage(storage) ? owner : nil
        case "application support", "caches", "logs", "webkit", "httpstorages":
            if parts[2] == "caches" || parts[2] == "application support" {
                if let id = Self.browserPaths["\(parts[3])/\(parts[4])"] {
                    storage = storage.dropFirst()
                    guard storage.isEmpty || Self.isStorage(storage) else { return nil }
                    return identifierMatch(id)
                }
                if parts[3] == "firefox", storage.first == "profiles" {
                    guard Self.isFirefoxCache(storage) else { return nil }
                    return identifierMatch("org.mozilla.firefox")
                }
            }
            guard Self.isStorage(storage) else { return nil }
            let owner = match(String(parts[3]))
            return owner.ambiguous || owner.bundleID != nil ? owner : nil
        default: return nil
        }
    }

    private static let browserPaths = [
        "google/chrome": "com.google.chrome", "google/chrome canary": "com.google.chrome.canary",
        "google/chrome beta": "com.google.chrome.beta", "google/chrome dev": "com.google.chrome.dev",
        "bravesoftware/brave-browser": "com.brave.browser", "bravesoftware/brave-browser-beta": "com.brave.browser.beta",
    ]

    private static func isFirefoxCache(_ path: ArraySlice<Substring>) -> Bool {
        guard path.count == 3 || path.count == 4, let profile = path.dropFirst().first else { return false }
        let pieces = profile.split(separator: ".", maxSplits: 1)
        guard pieces.count == 2, pieces[0].count == 8,
              pieces[0].allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }),
              ["default", "default-release"].contains(pieces[1]) else { return false }
        let cache = path.dropFirst(2)
        return cache.first == "cache2" && (cache.count == 1 || cache.last == "entries" || cache.last == "doomed")
    }

    private static func isProfile(_ name: Substring) -> Bool {
        if name == "default" || name == "guest profile" { return true }
        let number = name.dropFirst("profile ".count)
        return name.hasPrefix("profile ") && (1...10).contains(number.count)
            && number.allSatisfy { $0.isASCII && $0.isNumber }
    }

    private static func isStorage(_ path: ArraySlice<Substring>) -> Bool {
        let parts = path.first.map(isProfile) == true ? path.dropFirst() : path
        guard let folder = parts.first, let last = parts.last else { return false }
        switch folder {
        case "cache": return parts.count == 1 || (parts.count == 2 && last == "cache_data")
        case "code cache": return parts.count == 1 || (parts.count == 2 && ["js", "wasm"].contains(last))
        case "service worker": return parts.count == 1 || (parts.count == 2 && ["cachestorage", "scriptcache"].contains(last))
        case "caches", "gpucache", "dawncache", "dawnwebgpucache", "dawngraphitecache", "gpupersistentcache",
             "graphitedawncache", "crashpad", "logs", "indexeddb", "local storage", "session storage",
             "webkit", "httpstorages": return parts.count == 1
        default: return false
        }
    }

    /// Without a verified installation, only try full identifiers and recognized
    /// helper parents. Two-word names like "zoom.us" also look like identifiers.
    public static func lookupIdentifiers(for folder: String) -> [String] {
        guard isIdentifier(folder), folder.split(separator: ".").count >= 3 else { return [] }
        var ids = [folder]
        if let parent = parentID(of: folder.lowercased()), parent.split(separator: ".").count >= 3 {
            ids.append(String(folder.prefix(parent.count)))
        }
        return ids
    }

    /// Two installations can have the same name, path and bundle identifier.
    /// Comparing the directory as well prevents a stale click opening a replacement.
    package struct OpenableApp: Equatable, Sendable {
        package let name: String
        package let url: URL
        let identity: AppFileIdentity
    }

    package static func openableApp(at url: URL, matching id: String, subject: FolderSubject? = nil) -> OpenableApp? {
        guard isIdentifier(id), url.isFileURL, url.host?.isEmpty != false, url.path == url.roomLexicallyNormalized.path,
              url.pathExtension.lowercased() == "app",
              !url.deletingLastPathComponent().pathComponents.contains(where: {
                  ["app", "appex", "xpc", "framework"].contains(($0 as NSString).pathExtension.lowercased())
              }) else { return nil }
        let url = url.roomWithoutSystemAliases
        return AppFiles.withoutDownloading {
            guard let info = AppFiles.metadata(url), info.st_mode & S_IFMT == S_IFDIR else { return nil }
            // An update, replacement or second copy can have the same identifier.
            // Only offer an indexed app if we saw this installation in the review.
            let identity = AppFileIdentity(info)
            if let subject {
                guard subject.allowsOwnerLookup else { return nil }
                if let expected = subject.ownerBundleID {
                    guard expected.lowercased() == id.lowercased(),
                          subject.activityHosts[identity]?.id == expected else { return nil }
                }
            }
            guard let fields = AppFiles.bundleInfo(url, matching: info),
                  let current = fields["CFBundleIdentifier"] as? String, isIdentifier(current),
                  current.lowercased() == id.lowercased(), AppFiles.isForegroundApplication(fields)
            else { return nil }
            guard let name = InstalledApp.displayTitle(fields)
                    ?? FolderDescriber.safeOwner(url.deletingPathExtension().lastPathComponent) else { return nil }
            return OpenableApp(name: name, url: url, identity: identity)
        } ?? nil
    }

    /// A fresh snapshot for each review. A running helper can also be using the
    /// main app's files, and a maker's folder can be shared by several apps.
    public struct Running: Sendable {
        private var byID: [String: String] = [:]
        private var byName: [String: String] = [:]
        private var byMaker: [String: String] = [:]

        public init(_ apps: [(id: String, name: String)]) {
            for app in apps {
                let id = app.id.lowercased()
                let key = nameKey(app.name)
                if !id.isEmpty { byID[id] = app.name }
                if !key.isEmpty { byName[key] = app.name }
                if let maker = id.split(separator: ".").dropFirst().first {
                    byMaker[String(maker)] = app.name
                }
            }
            for app in apps {
                if let id = parentID(of: app.id.lowercased()), byID[id] == nil { byID[id] = app.name }
            }
        }

        public func owner(of subject: FolderSubject) -> String? {
            if let id = subject.ownerBundleID, let name = byID[id.lowercased()] { return name }
            for id in subject.conflictingOwnerIDs.union(subject.activityBundleIDs).sorted() {
                if let name = byID[id] { return name }
            }
            return nil
        }

        public func owner(of folder: String) -> String? {
            let lower = folder.lowercased()
            if let direct = byID[lower] ?? byName[nameKey(folder)] ?? byMaker[lower] { return direct }
            return parentID(of: lower).flatMap { byID[$0] }
        }
    }
}
