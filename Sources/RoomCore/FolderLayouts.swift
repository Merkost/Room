import Foundation

extension FolderSubject {
    /// A layout identifies contents only. Use the full listing when available,
    /// since the preview can omit the small files that distinguish two layouts.
    var recognizedLayout: FolderKind? {
        let leaf = name.lowercased()
        let location = path.lowercased()
        guard !leaf.isEmpty, !leaf.contains("/"), location.hasSuffix("/" + leaf) else { return nil }
        let names = listing.isEmpty ? children : listing
        if place == .projectFolder, leaf == "coverage" {
            return names.has("lcov.info") && (names.has("lcov-report") || names.has("coverage-final.json"))
                ? .buildOutput : nil
        }
        if place == .userCache {
            switch location {
            case "…/com.apple.metal":
                guard names.has("functions.data"), hasFiles("data"),
                      names.contains(where: { $0.wholeMatch(of: /[0-9]+_[0-9]+/) != nil }) else { return nil }
                return .cache
            case "…/com.apple.iconservices":
                return names.has("store") && hasFiles("isdata") ? .cache : nil
            case "…/com.apple.fontregistry":
                return names.has("fontregistry.user") ? .appState : nil
            case "…/com.apple.quicklook.thumbnailcache":
                return names.has("index.sqlite") && names.has("thumbnails.data") ? .cache : nil
            default: return nil
            }
        }
        if place == .temporary {
            switch location {
            case "…/node-compile-cache":
                return names.contains { $0.wholeMatch(of: /v[0-9]+\.[0-9]+\.[0-9]+-(arm64|x64)(-[0-9a-f]+)*/) != nil } ? .cache : nil
            case "…/metro-cache": return names.hasBuckets(width: 2) ? .cache : nil
            default: return nil
            }
        }
        let browsed = place == .mapped || place == .approvedFolder
        if location == "~/.stack", browsed || place == .homeData {
            return names.has("pantry") && names.has("snapshots") ? .appState : nil
        }
        if location == "~/.cache/" + leaf, browsed || place == .hiddenCaches {
            return toolCache(leaf, names: names)
        }
        if location == "~/library/caches/" + leaf, browsed || place == .appCaches {
            return appCache(leaf, names: names)
        }
        return nil
    }

    private func appCache(_ leaf: String, names: [String]) -> FolderKind? {
        if leaf.hasSuffix(".shipit"), names.has("ShipItState.plist"), hasFiles("zip"),
           names.contains(where: { $0.wholeMatch(of: /update\.[A-Za-z0-9]+/) != nil }) { return .downloads }
        switch leaf {
        case "org.swift.swiftpm":
            guard names.has("repositories"), names.has("manifests") || names.has("artifacts") else { return nil }
            return .downloads
        case "electron-builder":
            guard names.has("winCodeSign"), names.has("nsis") || names.has("nsis-resources") else { return nil }
            return .downloads
        case "electron":
            return names.has("httpsgithub.comelectron") && hasFiles("zip") ? .downloads : nil
        case "firefox": return names.has("Profiles") ? .cache : nil
        case "mozilla": return names.has("updates") && hasFiles("mar") ? .downloads : nil
        case "com.apple.dt.xcode":
            return names.has("Downloads") && hasFiles("xip") ? .downloads : nil
        default:
            // A regular URL cache has both a backing store and an index. A
            // database with an unfamiliar name can also contain app history.
            guard names.has("fsCachedData"), !marks.contains(.hasOtherDatabase) else { return nil }
            if leaf == "zoom.us", names.has("data") { return .cache }
            if leaf == "org.videolan.vlc", names.has("art") { return .cache }
            return names.has("Cache.db") && marks.contains(.hasDatabase)
                && !FolderDescriber.readsAsInstruction(self) ? .cache : nil
        }
    }

    private func toolCache(_ leaf: String, names: [String]) -> FolderKind? {
        switch leaf {
        case "fontconfig":
            // A versioned index in the tool's cache tree. A font file or
            // a similarly named document does not establish a cache.
            for name in names {
                guard let match = name.wholeMatch(of: /[0-9a-fA-F]{6,64}(?:-(?:le|be)(?:32|64))?\.(cache-[0-9]{1,2})/),
                      hasFiles(String(match.1)) else { continue }
                return .cache
            }
            return nil
        case "matplotlib":
            guard hasFiles("json"), names.contains(where: { $0.wholeMatch(of: /fontlist-v[0-9]+\.json/) != nil })
            else { return nil }
            return .cache
        case "vscode-cpptools": return names.has("ipch") && hasFiles("ipch") ? .cache : nil
        case "sccache": return names.hasBuckets(width: 1) ? .cache : nil
        case "golangci-lint": return names.hasBuckets(width: 2) ? .cache : nil
        case "trunk": return names.has("tools") && names.has("linters") ? .downloads : nil
        case "prisma": return names.has("master") && hasFiles("node") ? .downloads : nil
        case "pylint": return names.has("stats") && hasFiles("stats") ? .cache : nil
        case "gitstatus":
            return names.contains { $0.wholeMatch(of: /gitstatusd-darwin-(arm64|x86_64)/) != nil } ? .downloads : nil
        case "msedgedriver":
            return names.contains { ["mac64_m1", "mac64", "mac-arm64", "mac-x64"].contains($0) } ? .downloads : nil
        case "nix":
            guard names.contains(where: { $0.wholeMatch(of: /eval-cache-v[0-9]+/) != nil }),
                  names.contains(where: { $0.wholeMatch(of: /binary-cache-v[0-9]+\.sqlite/) != nil }) else { return nil }
            return .cache
        default: return nil
        }
    }

    private func hasFiles(_ type: String) -> Bool { (types[type] ?? 0) > 0 }

    /// An unrecognized layout and unknown extensions alone cannot establish
    /// what the files contain. A checked rule or cache tag is stronger evidence.
    var hasOnlyUnidentifiedFiles: Bool {
        hasFiles("other") && types.allSatisfy { $0.key == "other" || $0.value <= 0 }
    }
}

private extension Array where Element == String {
    func has(_ name: String) -> Bool {
        contains { $0.caseInsensitiveCompare(name) == .orderedSame }
    }

    /// Hash fan-out must include multiple distinct buckets of the expected width.
    func hasBuckets(width: Int) -> Bool {
        var first: String?
        for name in self where name.utf8.count == width && name.allSatisfy(\.isHexDigit) {
            if let first, first != name.lowercased() { return true }
            first = name.lowercased()
        }
        return false
    }
}
