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

    /// Each title appears once: two versions of a tool, or one project reached by two paths, add up.
    /// A part whose pieces are shared differently says so rather than borrowing one piece's note.
    mutating func add(_ part: Part) {
        guard let index = parts.firstIndex(where: { $0.title == part.title }) else { parts.append(part); return }
        let known = parts[index]
        let note: String? = switch (known.note, part.note) {
        case let (a, b) where a == b: a
        case (.some, .some): "Shared"
        default: "Partly shared"
        }
        parts[index] = Part(title: known.title, bytes: RoomDeveloperBuildFolders.sum([known.bytes, part.bytes]), note: note)
    }

    static func make(folders: [Folders], tools: [Tool], copies: [Copy]) -> [Self] {
        var byPath: [String: Self] = [:]
        func key(_ path: String) -> String { URL(fileURLWithPath: path).standardizedFileURL.path }
        var measured: Set<String> = []
        for project in folders {
            let id = key(project.path)
            // The same folder found twice is measured once.
            guard measured.insert(id).inserted else { continue }
            var item = byPath[id] ?? Self(id: id, name: project.name)
            for kind in DeveloperBuildContent.allCases {
                if let bytes = project.sizes[kind], bytes > 0 { item.add(Part(title: kind.title, bytes: bytes)) }
            }
            item.partial = item.partial || project.partial
            byPath[id] = item
        }
        for tool in tools where tool.bytes > 0 {
            let id = key(tool.path)
            var item = byPath[id] ?? Self(id: id, name: tool.name)
            let note = tool.sharedBy > 1 ? "Shared with \(tool.sharedBy - 1) more" : nil
            item.add(Part(title: tool.title, bytes: tool.bytes, note: note))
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
