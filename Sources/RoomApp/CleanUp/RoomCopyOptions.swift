import Foundation
import RoomCore

/// Search the approved folder's relative names in memory. A hit always brings
/// its entire group along, including the file the user chose to keep.
nonisolated struct RoomCopySearch: Sendable {
    let query: String
    private(set) var groups: [ExactCopyGroup] = []
    private var visible: Set<URL> = []

    func outside(_ selected: Set<URL>) -> Int {
        guard !query.isEmpty else { return 0 }
        return selected.count { !visible.contains($0) }
    }

    @concurrent static func find(_ text: String, in groups: [ExactCopyGroup], root: URL) async -> Self {
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var answer = Self(query: query)
        guard !query.isEmpty else {
            answer.groups = groups
            return answer
        }
        let path = root.standardizedFileURL.path
        let prefix = path == "/" ? "/" : path + "/"
        for group in groups {
            guard !Task.isCancelled else { break }
            if group.files.contains(where: { file in
                let path = file.url.path
                let name = path.hasPrefix(prefix) ? String(path.dropFirst(prefix.count)) : file.url.lastPathComponent
                return name.localizedStandardContains(query)
            }) {
                answer.groups.append(group)
                answer.visible.formUnion(group.files.lazy.map(\.url))
            }
        }
        return answer
    }
}

/// Computed once, off the main thread, for the lifetime of a comparison. These are
/// display choices only. Review and the move engine still validate both files.
nonisolated struct RoomCopyOptions: Sendable {
    private(set) var allowed: Set<URL> = []
    private(set) var locations: [URL: String] = [:]
    private(set) var folders: [URL] = []
    private(set) var labels: [URL: String] = [:]
    private(set) var suggestions: [URL: [URL: URL]] = [:]
    private(set) var finderReasons: [URL: String] = [:]
    private var commonReason: String?

    var instructions: String {
        if !allowed.isEmpty { return "Choose Keep to select other copies for Trash." }
        return commonReason ?? "Identical contents. Review in Finder."
    }

    /// A rule can change while eligibility is calculated. Reuse the scan, but never
    /// show a choice computed with a previous set of protections.
    @MainActor static func current(groups: [ExactCopyGroup], root: URL, trash: RoomFolderTrashModel?,
                                   protection: () -> [RoomProtectionPath]) async -> Self {
        var held = protection()
        while !Task.isCancelled {
            let options = await make(groups: groups, root: root, trash: trash, protected: held)
            let latest = protection()
            if Set(latest) == Set(held) { return options }
            held = latest
        }
        return Self()
    }

    @concurrent static func make(groups: [ExactCopyGroup], root: URL, trash: RoomFolderTrashModel?,
                                 protected: [RoomProtectionPath]) async -> Self {
        let root = root.standardizedFileURL
        var options = Self()
        let home = trash.map { RoomProtectionPath($0.home.path) }
        for group in groups {
            guard !Task.isCancelled else { return Self() }
            let eligible = RoomCopySelection.reviewable(group, trash: trash, protected: protected)
            options.allowed.formUnion(eligible)
            let parents = Self.distinguish(Set(group.files.map { $0.url.deletingLastPathComponent() }), root: root)
            for file in group.files {
                options.locations[file.url] = parents[file.url.deletingLastPathComponent()]
            }
            #if !ROOM_APP_STORE
            if eligible.count < group.files.count {
                if let home, group.files.allSatisfy({ !home.contains(RoomProtectionPath($0.url.path)) }) {
                    options.finderReasons[group.id] = "Outside your home folder. Review in Finder."
                } else if trash != nil {
                    options.finderReasons[group.id] = eligible.isEmpty ? "Some copies are protected. Review in Finder."
                        : "Review protected copies in Finder."
                }
            }
            if !eligible.isEmpty { options.addFolders(group, root: root, eligible: eligible) }
            #endif
        }
        if options.allowed.isEmpty, let reason = options.finderReasons.values.first,
           options.finderReasons.values.allSatisfy({ $0 == reason }) {
            options.commonReason = reason
            options.finderReasons.removeAll()
        }
        options.folders = options.labels.keys.sorted {
            (options.labels[$0] ?? "").localizedStandardCompare(options.labels[$1] ?? "") == .orderedAscending
        }
        return options
    }

    /// Distinguish all files in the review together. Two different groups can have
    /// identical filenames and identical short labels in the comparison.
    static func reviewLabels(for files: Set<URL>, root: URL) -> [URL: String] {
        let parents = distinguish(Set(files.map { $0.deletingLastPathComponent() }), root: root.standardizedFileURL)
        var labels: [URL: String] = [:]
        for file in files {
            if let parent = parents[file.deletingLastPathComponent()] {
                labels[file] = parent + "/" + file.lastPathComponent
            }
        }
        return labels
    }

    /// The shortest parent suffix distinguishing each location in this set.
    static func distinguish(_ parents: Set<URL>, root: URL) -> [URL: String] {
        var suffixes: [URL: [String]] = [:]
        var counts: [String: Int] = [:]
        for parent in parents {
            var parts: [String] = []
            var url = parent
            while true {
                let name = url.lastPathComponent
                let suffix = parts.last.map { name + "/" + $0 } ?? name
                parts.append(suffix)
                counts[suffix, default: 0] += 1
                if url.path == root.path || url.path == "/" { break }
                url.deleteLastPathComponent()
            }
            suffixes[parent] = parts
        }
        return suffixes.compactMapValues { parts in
            parts.first { counts[$0] == 1 } ?? parts.last
        }
    }

    /// A protected second match makes a folder ambiguous too.
    private mutating func addFolders(_ group: ExactCopyGroup, root: URL, eligible: Set<URL>) {
        var seen: Set<URL> = []
        var choices: [URL: URL] = [:]
        for file in group.files {
            var parent = file.url.deletingLastPathComponent()
            while parent.path != root.path && parent.path != "/" {
                if seen.insert(parent).inserted, eligible.contains(file.url) {
                    choices[parent] = file.url
                } else {
                    choices[parent] = nil
                }
                parent.deleteLastPathComponent()
            }
        }
        for (folder, file) in choices {
            if labels[folder] == nil {
                guard RoomFileAccess.contains(parent: root, child: folder) else { continue }
                labels[folder] = folder.pathComponents.dropFirst(root.pathComponents.count).joined(separator: "/")
            }
            suggestions[folder, default: [:]][group.id] = file
        }
    }
}
