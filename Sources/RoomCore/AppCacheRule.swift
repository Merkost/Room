import Foundation

/// The one rule that lets Room offer an app's own folder in `~/Library/Caches`: macOS asks apps to keep there only what
/// they can make again. Room still never ticks it, and offers it only for an installed, closed app, when nothing inside
/// has changed for a month and it holds no documents. The App Store edition can't see running apps and has no such rule.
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

    /// The apps in the Applications folders and one level of their subfolders. Only each app's `Info.plist` is read.
    static func all(in folders: [URL]) -> [InstalledApp] {
        var apps: [InstalledApp] = []
        func contents(_ folder: URL) -> [String] {
            ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted().prefix(1_000).map { $0 }
        }
        func read(_ url: URL) {
            let plist = url.appendingPathComponent("Contents/Info.plist")
            guard let size = (try? FileManager.default.attributesOfItem(atPath: plist.path))?[.size] as? Int, size < 1_000_000,
                  let data = try? Data(contentsOf: plist),
                  let info = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any],
                  let bundleID = info["CFBundleIdentifier"] as? String else { return }
            apps.append(InstalledApp(name: String(url.lastPathComponent.dropLast(4)), bundleID: bundleID,
                                     executable: info["CFBundleExecutable"] as? String))
        }
        for folder in folders {
            for name in contents(folder) {
                let url = folder.appendingPathComponent(name, isDirectory: true)
                if name.hasSuffix(".app") { read(url); continue }
                for inner in contents(url) where inner.hasSuffix(".app") { read(url.appendingPathComponent(inner, isDirectory: true)) }
            }
        }
        return apps
    }

    static func standardFolders(home: URL) -> [URL] {
        [URL(fileURLWithPath: "/Applications", isDirectory: true), home.appendingPathComponent("Applications", isDirectory: true)]
    }
}

/// A file whose name says a person made it, so a folder holding one is not offered as a cache. Plain text and pictures
/// are everyday cache contents, so their names say nothing here.
enum PersonalFile {
    /// Folders that are one document or project to the person who made them.
    static let packages: Set<String> = [
        "rtfd", "pages", "numbers", "key", "sketch", "photoslibrary", "musiclibrary", "tvlibrary", "fcpbundle", "logicx",
        "band", "xcodeproj", "xcworkspace", "agilekeychain", "opvault",
    ]
    static let extensions: Set<String> = packages.union([
        "pdf", "rtf", "csv", "epub", "doc", "docx", "docm", "xls", "xlsx", "xlsm", "ppt", "pptx", "pptm", "odt", "ods",
        "odp", "odg", "eml", "mbox", "ics", "vcf", "psd", "ai", "fig", "xcf", "blend", "aep", "prproj", "als", "flp",
        "kdbx", "1pux", "keychain", "keychain-db", "wallet", "pem", "p12", "pfx", "gpg", "ppk",
    ])

    static func matches(_ name: String, isDirectory: Bool) -> Bool {
        // A repository's folder, or the file a worktree or submodule keeps in its place.
        if name == ".git" { return true }
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return false }
        return (isDirectory ? packages : extensions).contains(name[name.index(after: dot)...].lowercased())
    }
}
