import Foundation

/// A store that its own tool should clean. Room shows the command and what it costs; it never runs it, because what
/// these remove does not go to Trash.
public struct ToolHandoff: Identifiable, Equatable, Sendable {
    public let id: String
    public let title: String
    /// Where the store sits. The first that exists is measured; relative ones are in home.
    public let folders: [String]
    /// Looks, removes nothing. Nil where the tool has no such command.
    public let preview: String?
    public let command: String
    public let removes: String
    public let loses: String
    public let docs: URL?

    /// Commands and what they remove follow each tool's own documentation, checked in November 2026.
    public static let all: [ToolHandoff] = [
        ToolHandoff(id: "simulators", title: "Unavailable simulators",
            folders: ["Library/Developer/CoreSimulator/Devices"],
            preview: "xcrun simctl list devices unavailable", command: "xcrun simctl delete unavailable",
            removes: "Simulators the current Xcode can’t run. The size shown is every simulator, not only these.",
            loses: "You lose the apps and data inside those simulators.", docs: nil),
        ToolHandoff(id: "homebrew", title: "Homebrew",
            folders: ["/opt/homebrew/Cellar", "/usr/local/Cellar"],
            preview: "brew cleanup --dry-run", command: "brew cleanup",
            removes: "Old versions of installed packages, stale lock files and old downloads. The size shown is every installed package.",
            loses: "You lose older versions you could switch back to.", docs: URL(string: "https://docs.brew.sh/Manpage")),
        ToolHandoff(id: "docker", title: "Docker",
            folders: [],
            preview: "docker system df", command: "docker system prune",
            removes: "Stopped containers, unused networks, dangling images and unused build cache. Volumes stay unless you add --volumes.",
            loses: "You lose stopped containers and anything written only inside them.",
            docs: URL(string: "https://docs.docker.com/reference/cli/docker/system/prune/")),
        ToolHandoff(id: "uv", title: "uv", folders: [".cache/uv"],
            preview: nil, command: "uv cache prune",
            removes: "Cache entries and centralized environments that nothing uses.",
            loses: "Downloads and builds are made again when needed.", docs: URL(string: "https://docs.astral.sh/uv/concepts/cache/")),
        ToolHandoff(id: "pnpm", title: "pnpm store", folders: ["Library/pnpm/store", ".pnpm-store"],
            preview: "pnpm store path", command: "pnpm store prune",
            removes: "Packages no project on this Mac uses.",
            loses: "Removed packages are downloaded again by the next install that needs them.", docs: URL(string: "https://pnpm.io/cli/store")),
        ToolHandoff(id: "go", title: "Go modules", folders: ["go/pkg/mod"],
            preview: nil, command: "go clean -modcache",
            removes: "The whole module cache.", loses: "Every dependency is downloaded again.",
            docs: URL(string: "https://go.dev/ref/mod#clean-modcache")),
        ToolHandoff(id: "conda", title: "conda packages",
            folders: ["miniconda3/pkgs", "anaconda3/pkgs", "miniforge3/pkgs", "mambaforge/pkgs"],
            preview: "conda clean --all --dry-run", command: "conda clean --all",
            removes: "Index cache, unused packages, archives, temporary files and logs.",
            loses: "Packages are downloaded again when needed.",
            docs: URL(string: "https://docs.conda.io/projects/conda/en/stable/commands/clean.html")),
        ToolHandoff(id: "huggingface", title: "Hugging Face models", folders: [".cache/huggingface/hub"],
            preview: "hf cache prune --dry-run", command: "hf cache prune",
            removes: "Revisions nothing points to and unfinished downloads. Use “hf cache ls” and “hf cache rm” for whole models.",
            loses: "Anything removed is downloaded again when needed.",
            docs: URL(string: "https://huggingface.co/docs/huggingface_hub/guides/manage-cache")),
        ToolHandoff(id: "ollama", title: "Ollama models", folders: [".ollama/models"],
            preview: "ollama ls", command: "ollama rm <model>",
            removes: "The model you name.",
            loses: "The model has to be pulled again. One you made yourself may exist nowhere else.",
            docs: URL(string: "https://docs.ollama.com/cli")),
    ]

    /// The store on this Mac, or nil. Docker keeps its store inside another app's container, which Room does not
    /// open, so it is found by the folder its command line keeps in home.
    public func location(home: URL, exists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) -> URL? {
        if id == "docker" {
            return exists(home.appendingPathComponent(".docker").path) ? home.appendingPathComponent(".docker") : nil
        }
        return folders.map { $0.hasPrefix("/") ? URL(fileURLWithPath: $0, isDirectory: true)
            : home.appendingPathComponent($0, isDirectory: true) }.first { exists($0.path) }
    }

    /// Whether the folder found is the store itself and so worth measuring.
    public var isMeasurable: Bool { id != "docker" }
}
