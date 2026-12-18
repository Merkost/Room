import Foundation
import RoomCore

/// Everything one project holds on this Mac, read from scans Developer already ran:
/// its build folders, what Xcode and Gradle keep for it elsewhere, and worktree copies
/// that could share storage. Nothing here adds to Developer's totals or a Trash plan.
nonisolated struct RoomProjectFootprint: Identifiable, Equatable, Sendable {
    struct Part: Equatable, Sendable {
        let title: String
        let bytes: Int64
        var note: String?
    }

    /// Plain inputs so the model can be tested without a scan.
    struct Folders: Sendable {
        let path: String
        let name: String
        let sizes: [DeveloperBuildContent: Int64]
        let partial: Bool
    }

    struct Tool: Sendable {
        let path: String
        let name: String
        let title: String
        let bytes: Int64
        let sharedBy: Int
        let partial: Bool
    }

    struct Copy: Sendable {
        let project: String
        let worktree: String?
        let bytes: Int64
    }

    let id: String
    let name: String
    var parts: [Part] = []
    var partial = false
    /// Identical worktree files that could share storage. Already inside other figures.
    var shareable: Int64 = 0
    var worktrees = 0

    var total: Int64 { RoomDeveloperBuildFolders.sum(parts.map(\.bytes)) }

    static func make(folders: [Folders], tools: [Tool], copies: [Copy]) -> [Self] {
        var byPath: [String: Self] = [:]
        func key(_ path: String) -> String { URL(fileURLWithPath: path).standardizedFileURL.path }
        for project in folders {
            let id = key(project.path)
            var item = byPath[id] ?? Self(id: id, name: project.name)
            for kind in DeveloperBuildContent.allCases {
                if let bytes = project.sizes[kind], bytes > 0 { item.parts.append(Part(title: kind.title, bytes: bytes)) }
            }
            item.partial = item.partial || project.partial
            byPath[id] = item
        }
        for tool in tools where tool.bytes > 0 {
            let id = key(tool.path)
            var item = byPath[id] ?? Self(id: id, name: tool.name)
            let note = tool.sharedBy > 1 ? "Shared with \(tool.sharedBy - 1) more" : nil
            // Two versions of one tool read as one part, so each title appears once.
            if let index = item.parts.firstIndex(where: { $0.title == tool.title }) {
                let known = item.parts[index]
                item.parts[index] = Part(title: known.title, bytes: RoomDeveloperBuildFolders.sum([known.bytes, tool.bytes]),
                                         note: known.note ?? note)
            } else {
                item.parts.append(Part(title: tool.title, bytes: tool.bytes, note: note))
            }
            item.partial = item.partial || tool.partial
            byPath[id] = item
        }
        for (project, found) in Dictionary(grouping: copies, by: { key($0.project) }) {
            guard var item = byPath[project] else { continue }
            item.shareable = RoomDeveloperBuildFolders.sum(found.map(\.bytes))
            item.worktrees = Set(found.compactMap(\.worktree)).count
            byPath[project] = item
        }
        return byPath.values.filter { $0.total > 0 || $0.shareable > 0 }
            .sorted { $0.total == $1.total ? $0.id < $1.id : $0.total > $1.total }
    }

    var shareLine: String? {
        guard shareable > 0 else { return nil }
        let copies = worktrees == 1 ? "1 worktree" : "\(worktrees) worktrees"
        return "\(copies) could share \(RoomFormat.gb(shareable))"
    }
}
