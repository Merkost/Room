import Foundation

/// Names an app or tool using evidence on this Mac. This catalogue supplies only
/// names. It never says that a folder is disposable or will be rebuilt.
enum FolderOwnership {
    static func name(for subject: FolderSubject, known: String?) -> String? {
        guard subject.place != .unknownProject, subject.conflictingOwnerIDs.isEmpty,
              !FolderDescriber.readsAsInstruction(subject) else { return nil }
        if let owner = installed(for: subject) { return owner }
        if let known { return known }
        let name = subject.name.lowercased()
        let path = subject.path.lowercased()
        guard path.hasSuffix("/" + name) else { return nil }
        let parent = String(path.dropLast(name.count + 1))
        if let owner = paths[path] { return owner }
        if parent.hasPrefix("~/library/developer/xcode/deriveddata/"), parent.split(separator: "/").count == 6,
           ["build", "index.noindex", "logs"].contains(name) { return "Xcode" }
        if parent == "~", let owner = home[name] { return owner }
        if parent == "~/library/caches/jetbrains" || parent == "~/library/logs/jetbrains" {
            return jetBrainsProduct(name)
        }
        if subject.place == .projectFolder, let tool = projects[name] { return tool }
        if subject.place == .temporary { return temporary(name, subject: subject) }
        if subject.place == .userCache, let service = userCaches[name] { return service }
        if FolderDescriber.isCachePlace(subject), isAppRoot(subject) {
            if FolderDescriber.isLogsPlace(subject), let owner = logs[name] { return owner }
            if let owner = caches[name] { return owner }
            if let owner = toolCaches[name] { return owner }
        }
        return signature(of: subject, path: path, name: name)
    }

    /// Whole app names have meaning directly inside a conventional app directory.
    /// A folder named after an app in Documents does not identify its author.
    static func installed(for subject: FolderSubject) -> String? {
        if let title = subject.installedAppName { return title }
        if let name = subject.bundleOwner { return FolderDescriber.safeOwner(name) }
        guard subject.ownerCandidates.count == 1, isAppRoot(subject),
              let raw = subject.ownerCandidates.first, let title = FolderDescriber.safeOwner(raw),
              InstalledFolderOwners.nameKey(subject.name) == InstalledFolderOwners.nameKey(title) else { return nil }
        return title
    }

    static func isAppRoot(_ subject: FolderSubject) -> Bool {
        isAppRoot(path: subject.path, name: subject.name, place: subject.place)
    }

    static func isAppRoot(path: String, name: String, place: FolderPlace) -> Bool {
        let path = path.lowercased()
        let name = name.lowercased()
        guard path.hasSuffix("/" + name) else { return false }
        let parent = path.dropLast(name.count + 1)
        switch parent {
        case "~/library/caches", "~/.cache", "~/library/logs", "~/library/application support": return true
        case "…", "~": return [.appCaches, .hiddenCaches, .userCache, .logs].contains(place)
        default: return false
        }
    }

    private static let paths = [
        "~/library/caches/google/chrome": "Google Chrome", "~/library/caches/google/chrome canary": "Google Chrome Canary",
        "~/library/application support/google/chrome": "Google Chrome",
        "~/library/application support/mobilesync/backup": "Apple",
        "~/library/application support/plex media server": "Plex",
        "~/library/developer/xcode/deriveddata": "Xcode", "~/library/developer/xcode/archives": "Xcode",
        "~/library/developer/xcode/ios devicesupport": "Xcode", "~/library/developer/coresimulator/devices": "Simulator",
        "~/library/developer/coresimulator/caches": "Simulator", "~/library/android/sdk": "Android",
        "~/library/caches/org.swift.swiftpm/artifacts": "SwiftPM", "~/library/caches/org.swift.swiftpm/repositories": "SwiftPM",
        "~/library/caches/org.swift.swiftpm/manifests": "SwiftPM", "~/.gradle/caches": "Gradle",
        "~/.gradle/caches/modules-2": "Gradle", "~/.gradle/wrapper/dists": "Gradle",
        "~/.config/gcloud": "Google Cloud", "~/.local/share/atuin": "Atuin",
        "~/.local/share/pnpm": "pnpm", "~/.local/share/uv": "uv", "~/.local/share/nvim": "Neovim",
    ]

    /// These are home-directory conventions. None is matched as a basename elsewhere.
    private static let home = [
        ".ssh": "SSH", ".sdkman": "SDKMAN!", ".pyenv": "pyenv", ".nvm": "nvm", ".cocoapods": "CocoaPods",
        ".swiftpm": "SwiftPM", ".minikube": "minikube", ".vagrant.d": "Vagrant", ".conda": "Conda",
        ".julia": "Julia", ".stack": "Haskell Stack", ".ghcup": "GHCup", ".platformio": "PlatformIO", ".expo": "Expo",
        ".zsh_sessions": "zsh", ".aws": "AWS", ".kube": "Kubernetes", ".docker": "Docker", ".terraform.d": "Terraform",
        ".azure": "Azure", ".netlify": "Netlify", ".vercel": "Vercel", ".heroku": "Heroku", ".gem": "Ruby",
        ".thunderbird": "Thunderbird", ".electrum": "Electrum", ".bitcoin": "Bitcoin", ".ethereum": "Ethereum",
        ".android": "Android", ".lima": "Lima", ".colima": "Colima", ".orbstack": "OrbStack",
        ".jupyter": "Jupyter", ".ipython": "IPython", ".codex": "Codex", ".t3": "T3 Code", ".cursor": "Cursor",
        ".wrangler": "Wrangler", ".fastlane": "fastlane", ".cargo": "Rust", ".rustup": "Rust",
        ".gradle": "Gradle", ".m2": "Maven", ".bun": "Bun", ".npm": "npm", ".yarn": "Yarn",
        ".pub-cache": "Dart", ".vscode": "Visual Studio Code", ".ollama": "Ollama", ".lmstudio": "LM Studio",
        ".rbenv": "rbenv", ".deno": "Deno", ".asdf": "asdf", ".oh-my-zsh": "Oh My Zsh",
    ]

    private static let projects = [
        ".turbo": "Turborepo", ".nx": "Nx", ".serverless": "Serverless", ".terraform": "Terraform",
        ".next": "Next.js", ".nuxt": "Nuxt", ".vite": "Vite", ".svelte-kit": "SvelteKit", ".parcel-cache": "Parcel",
        ".pytest_cache": "pytest", ".mypy_cache": "mypy", ".ruff_cache": "Ruff", ".gradle": "Gradle",
        ".swiftpm": "SwiftPM", ".vscode": "Visual Studio Code", ".idea": "JetBrains",
    ]

    private static let caches = [
        "mozilla": "Mozilla", "adobe": "Adobe", "microsoft": "Microsoft", "org.swift.swiftpm": "SwiftPM",
        "pypoetry": "Poetry", "codex-runtimes": "Codex", "vscode-cpptools": "Visual Studio Code",
        "msedgedriver": "Microsoft Edge", "com.apple.homekit": "HomeKit", "com.apple.mobilesms": "Messages",
        "com.apple.safari": "Safari", "com.apple.mail": "Mail", "com.apple.dt.xcode": "Xcode",
        "com.apple.mobilemail": "Mail", "com.apple.ical": "Calendar", "com.apple.finder": "Finder",
        "com.apple.preview": "Preview", "com.apple.photos": "Photos", "com.apple.music": "Music",
        "com.apple.podcasts": "Podcasts", "realtimeboard": "Miro", "unityhub": "Unity Hub",
    ]
    private static let toolCaches: [String: String] = {
        let tools = [
            "CocoaPods", "pnpm", "Deno", "Cypress", "Electron", "electron-builder", "ccache", "sccache", "clangd",
            "Zig", "Ruff", "mypy", "Matplotlib", "fontconfig", "gitstatus", "golangci-lint", "Prisma", "Nix",
            "Jedi", "Pylint", "GPT4All", "Keras", "ModelScope", "NuGet", "Gradle", "pipenv", "pipx", "esbuild",
            "Composer", "Vite", "SwiftPM", "Playwright", "CMake", "Conda", "pytest", "Jupyter", "Neovim",
        ]
        return Dictionary(uniqueKeysWithValues: tools.map { ($0.lowercased(), $0) })
    }()
    private static let logs = [
        "coresimulator": "Simulator", "docker desktop": "Docker Desktop", "unity": "Unity",
        "discrecording.log": "DiscRecording", "crashreporter": "macOS",
    ]
    private static let userCaches = [
        "com.apple.metal": "Metal", "modulecache": "Clang", "com.apple.iconservices": "Icon Services",
        "com.apple.fontregistry": "Font Registry", "com.apple.quicklook.thumbnailcache": "Quick Look",
    ]

    private static func jetBrainsProduct(_ name: String) -> String? {
        let prefix = name.prefix(while: { !$0.isNumber })
        let version = name.dropFirst(prefix.count)
        guard !version.isEmpty, version.first?.isNumber == true,
              version.allSatisfy({ $0.isNumber || $0 == "." }) else { return nil }
        return ["intellijidea": "IntelliJ IDEA", "ideaic": "IntelliJ IDEA", "pycharm": "PyCharm",
                "goland": "GoLand", "webstorm": "WebStorm", "phpstorm": "PhpStorm", "datagrip": "DataGrip",
                "rider": "Rider", "rubymine": "RubyMine", "clion": "CLion"][String(prefix)]
    }

    private static func temporary(_ name: String, subject: FolderSubject) -> String? {
        switch name {
        case "temporaryitems": return "macOS"
        case "node-compile-cache": return "Node.js"
        case "metro-cache": return "Metro"
        case "vim-swaps" where subject.children.contains(where: { $0.hasSuffix(".swp") }): return "Vim"
        default: break
        }
        if name.hasPrefix("go-build"), name.count > 8, name.dropFirst(8).allSatisfy(\.isNumber) { return "Go" }
        if name.hasPrefix("pytest-of-"), subject.children.contains(where: { $0.hasPrefix("pytest-") }) { return "pytest" }
        if name.hasPrefix("xcrun_db-"), subject.children.contains("xcrun_db") { return "xcrun" }
        if name.hasPrefix("com.apple.launchd."), subject.children.contains("Listeners") { return "launchd" }
        return nil
    }

    /// A user's chosen name can mean anything. Look for distinctive product
    /// metadata or a collection of matching packages, and abstain on conflicts.
    private static func signature(of subject: FolderSubject, path: String, name: String) -> String? {
        let entries = subject.listing.isEmpty ? subject.children : subject.listing
        guard !entries.isEmpty else { return nil }
        let children = Set(entries.map { $0.lowercased() })
        var matches: Set<String> = []
        if children.isSuperset(of: ["workspace-state.json", "checkouts", "repositories"]) { matches.insert("SwiftPM") }
        if name == "caches", children.isSuperset(of: ["modules-2", "journal-1"]) { matches.insert("Gradle") }
        // A custom Gradle home can live anywhere. Require the versioned cache
        // layout and multiple hash directories before identifying a transform store.
        if name == "transforms", path.contains(#/\/caches\/[0-9]+(\.[0-9]+)+\/transforms$/#),
           children.lazy.filter({ $0.count == 32 && $0.allSatisfy(\.isHexDigit) }).prefix(2).count == 2 {
            matches.insert("Gradle")
        }
        let types = Set(subject.types.compactMap { $0.value > 0 ? $0.key : nil })
        if children.contains(where: { $0.hasSuffix(".pvm") }), types.isSuperset(of: ["pvs", "hdd"]) {
            matches.insert("Parallels")
        }
        if name == "saves", types.isSuperset(of: ["mca", "dat"]) { matches.insert("Minecraft") }
        if path == "~/documents/zoom", types.isSuperset(of: ["mp4", "m4a"]),
           children.contains(where: { $0.prefixMatch(of: #/[0-9]{4}-[0-9]{2}-[0-9]{2} /#) != nil }) {
            matches.insert("Zoom")
        }
        if path == "~/library/caches/mail downloads", subject.marks.contains(.mostlyDocuments) {
            matches.insert("Mail")
        }
        if children.contains(".obsidian") { matches.insert("Obsidian") }
        if children.isSuperset(of: ["assets", "projectsettings", "packages"]) { matches.insert("Unity") }
        if children.contains("zotero.sqlite") && children.contains("storage") { matches.insert("Zotero") }
        if name.contains("calibre") && children.contains("metadata.db") { matches.insert("calibre") }
        if name == "virtualbox vms" && path == "~/virtualbox vms" { matches.insert("VirtualBox") }
        if name == "blender" && children.contains(where: { $0.hasSuffix(".blend") }) { matches.insert("Blender") }
        if path.hasPrefix("~/music/ableton/") && children.contains(where: { $0.hasSuffix(".als") }) { matches.insert("Ableton") }
        if name.contains("lightroom") && children.contains(where: { $0.hasSuffix(".lrcat") }) { matches.insert("Lightroom") }
        if name == "camtasia" && children.contains(where: { $0.hasSuffix(".cmproj") }) { matches.insert("Camtasia") }
        if name == "mobilesync backup" && children.contains("manifest.db") { matches.insert("MobileSync") }
        if path == "~/.fly" && children.contains("config.yml") { matches.insert("Fly") }
        if FolderDescriber.isCachePlace(subject) && isAppRoot(subject) {
            if name == "final cut backups" && children.contains(where: { $0.hasSuffix(".fcpbundle") }) {
                matches.insert("Final Cut Pro")
            }
            if name == "password-store" && children.contains(".git") { matches.insert("pass") }
            if name == "clip" && children.contains(where: { $0.hasSuffix(".pt") }) { matches.insert("CLIP") }
            if name == "chroma" && children.contains("onnx_models") { matches.insert("Chroma") }
            if name == "trunk" && children.contains("linters") { matches.insert("Trunk") }
        }
        for (suffix, tool) in [(".pvm", "Parallels"), (".vmwarevm", "VMware"), (".utm", "UTM"),
                               (".dtbase2", "DEVONthink"), (".ofocus-backup", "OmniFocus")] {
            if children.lazy.filter({ $0.hasSuffix(suffix) }).prefix(2).count == 2 { matches.insert(tool) }
        }
        return matches.count == 1 ? matches.first : nil
    }
}
