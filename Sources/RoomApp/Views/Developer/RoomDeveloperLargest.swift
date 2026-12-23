import RoomCore
import Foundation

/// One row of a Developer section: the largest things in it.
nonisolated struct RoomDeveloperLargestRow: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let meta: String?
    let bytes: Int64
    let path: String?
    var project = false
    var glyph: RoomGlyph = .folder
    /// Build folders in it that can be ticked and moved to Trash.
    var buildBytes: Int64 = 0
    /// Sizes are lower bounds.
    var partial = false
    /// The quiet line is a name (a worktree's branch), so Hide masks its letters too.
    var metaIsName = false

    var metaMask: RoomMaskKind { metaIsName ? .name : .figure }
}

/// What Developer may show and say about a project while Hide is on.
nonisolated enum RoomDeveloperWords {
    /// VoiceOver's label for a tickable project: its name, folders and quiet line, none of them with Hide on.
    static func rowLabel(name: String, summary: String, meta: String?, hidden: Bool) -> String {
        hidden ? "Project, name hidden" : "\(name), \(summary), \(meta ?? "")"
    }

    /// Said when ticks sit in a list that isn't showing; it counts everything the review will hold.
    static func reviewNote(shown: RoomDeveloperPage.Kind, projects: Int, worktrees: Int, hidden: Bool) -> String? {
        guard (projects > 0 && shown != .projects) || (worktrees > 0 && shown != .worktrees) else { return nil }
        func part(_ count: Int, _ noun: String) -> String? {
            guard count > 0 else { return nil }
            return hidden ? noun + "s" : "\(count) \(noun)\(count == 1 ? "" : "s")"
        }
        // Hidden, the counts go too.
        let words = [part(projects, "project"), part(worktrees, "worktree")].compactMap { $0 }.joined(separator: " and ")
        return hidden ? "Review selected \(words)" : "Review \(words)"
    }

    /// Said beside the Worktrees list; with no Worktrees category it could never be seen, so then beside any.
    static func saysUnchecked(_ unchecked: Int, shown: RoomDeveloperPage.Kind, listed: Bool) -> Bool {
        unchecked > 0 && (shown == .worktrees || !listed)
    }

    /// The running scan's line, which names the project being measured.
    static func progress(_ progress: String, hidden: Bool) -> String {
        hidden && progress.hasPrefix("Measuring ") ? "Measuring build folders…" : progress
    }
}

/// The rows each Developer section leads with, largest first.
enum RoomDeveloperLargest {
    /// Every project found, of any kind: its build folders, plus what Gradle and Xcode keep for it elsewhere.
    /// Projects Room suggests clearing lead, so nothing ticked hides behind "N more"; ticking never reorders the list.
    static func projects(_ summary: RoomDevSummary?, scan: DeveloperProjectScan? = nil, now: Date = Date(),
                         suggestions: Set<String>? = nil, keepDependencies: Bool = false,
                         keptProjects: RoomProjectKeeps = []) -> [RoomDeveloperLargestRow] {
        let suggested = suggestions ?? RoomDeveloperBuildFolders.suggested(scan, now: now)
        var rows: [String: RoomDeveloperLargestRow] = [:]
        for row in summary?.rows ?? [] where row.totalBytes > 0 {
            let builds = row.segments.filter { $0.kind == .derivedData }.reduce(Int64(0)) { $0 + $1.bytes }
            let meta = builds > 0 ? "\(RoomFormat.gb(builds)) builds" : (row.kindLine.isEmpty ? nil : row.kindLine)
            let path = URL(fileURLWithPath: row.project.root).standardizedFileURL.path
            rows[path] = RoomDeveloperLargestRow(id: path, name: row.project.name, meta: meta, bytes: row.totalBytes,
                                                 path: row.project.root, project: true, glyph: .term)
        }
        for project in scan?.projects ?? [] where project.buildBytes > 0 {
            let path = project.url.standardizedFileURL.path
            let elsewhere = rows[path]?.bytes ?? 0
            let keeping = keepDependencies || keptProjects.contains(project.id)
            let movable = RoomDeveloperBuildFolders.movable(project, keepingDependencies: keepDependencies, keptProjects: keptProjects)
            let choice = RoomDeveloperBuildFolders.sum(movable.map(\.bytes))
            let meta = if choice == 0 {
                keeping && RoomDeveloperBuildFolders.hasDependencies(project) ? "Kept" : "Review in Finder"
            } else if keeping && RoomDeveloperBuildFolders.hasDependencies(project) {
                "\(RoomFormat.gb(choice)) builds only"
            } else {
                RoomDeveloperBuildFolders.meta(project, now: now, alsoElsewhere: elsewhere > 0)
            }
            rows[path] = RoomDeveloperLargestRow(id: project.id, name: project.name,
                                                 meta: meta,
                                                 bytes: RoomDeveloperPresentation.sum([project.buildBytes, elsewhere]),
                                                 path: project.url.path, project: true, glyph: .term,
                                                 buildBytes: choice, partial: project.partial)
        }
        return rows.values.sorted { left, right in
            let (a, b) = (suggested.contains(left.id), suggested.contains(right.id))
            if a != b { return a }
            return left.bytes == right.bytes ? left.id < right.id : left.bytes > right.bytes
        }
    }

    static func devices(_ report: DeveloperResourcesReport?) -> [RoomDeveloperLargestRow] {
        guard let report else { return [] }
        let android = report.androidDevices.map {
            RoomDeveloperLargestRow(id: $0.id, name: $0.displayName, meta: $0.apiLevel.map { "API \($0)" },
                                    bytes: $0.allocatedBytes, path: $0.url.path, glyph: .phone)
        }
        let simulators = report.simulatorDevices.map {
            RoomDeveloperLargestRow(id: $0.id, name: $0.displayName, meta: $0.runtimeIdentifier.map(runtime),
                                    bytes: $0.allocatedBytes, path: $0.url.path, glyph: .phone)
        }
        return (android + simulators).sorted { $0.bytes > $1.bytes }
    }

    static func storage(_ report: DeveloperResourcesReport?) -> [RoomDeveloperLargestRow] {
        guard let report else { return [] }
        return report.storageResources.map {
            RoomDeveloperLargestRow(id: $0.id, name: $0.runtime?.name ?? $0.kind.title,
                                    meta: $0.runtime != nil ? $0.kind.title.lowercased() : "rebuildable",
                                    bytes: $0.allocatedBytes, path: $0.url.path, glyph: .box)
        }.sorted { $0.bytes > $1.bytes }
    }

    static func aiTools(_ report: DeveloperResourcesReport?) -> [RoomDeveloperLargestRow] {
        guard let report else { return [] }
        return Dictionary(grouping: report.aiStorageResources, by: \.tool).map { tool, items in
            let kinds = items.sorted { $0.allocatedBytes > $1.allocatedBytes }.map { $0.title.lowercased() }
            var seen = Set<String>()
            let meta = kinds.filter { seen.insert($0).inserted }.prefix(2).joined(separator: " and ")
            return RoomDeveloperLargestRow(id: tool.rawValue, name: title(tool), meta: meta,
                                           bytes: items.reduce(0) { $0 + $1.allocatedBytes }, path: nil, glyph: .spark)
        }.sorted { $0.bytes > $1.bytes }
    }

    #if !ROOM_APP_STORE
    static func worktrees(_ report: AgentWorkReport?) -> [RoomDeveloperLargestRow] {
        guard let report else { return [] }
        return report.items.map {
            RoomDeveloperLargestRow(id: $0.id, name: $0.title, meta: $0.branch, bytes: $0.allocatedBytes,
                                    path: $0.url.path, glyph: .branch, metaIsName: true)
        }.sorted { $0.bytes > $1.bytes }
    }
    #endif

    static func title(_ tool: DeveloperAITool) -> String {
        switch tool {
        case .codex: "Codex"
        case .claudeCode: "Claude Code"
        case .chatGPT: "ChatGPT"
        case .cursor: "Cursor"
        case .gemini: "Gemini CLI"
        case .copilot: "GitHub Copilot CLI"
        case .ollama: "Ollama"
        case .claudeApp: "Claude app"
        case .codexApp: "Codex app"
        case .lmStudio: "LM Studio"
        case .huggingFace: "Hugging Face"
        }
    }

    /// "com.apple.CoreSimulator.SimRuntime.iOS-26-1" → "iOS 26.1"; plain names pass through.
    static func runtime(_ identifier: String) -> String {
        guard let last = identifier.split(separator: ".").last, identifier.contains("SimRuntime") else { return identifier }
        let parts = last.split(separator: "-")
        guard let os = parts.first else { return identifier }
        return "\(os) \(parts.dropFirst().joined(separator: "."))"
    }
}
