import Foundation
import RoomCore

/// The biggest single things inside what the map shows, however deep they sit. No two of them overlap, so ticking
/// several never counts anything twice.
nonisolated enum RoomDiskBiggest {
    static let most = 30
    /// A folder is looked into while one thing in it makes up this much of it. Otherwise the folder is the thing.
    static let openShare = 0.25
    private static let wholeExtensions = FolderTrashEngine.libraryExtensions.union(["app", "bundle", "framework", "xcarchive"])

    /// `openFirst` looks into each of `nodes` whatever it holds: at the top, "Movies" is a place rather than a thing.
    static func find(in nodes: [RoomTreeNode], openFirst: Bool, limit: Int = most) -> [RoomTreeNode] {
        var found = openFirst ? nodes.flatMap { $0.children.isEmpty || isWhole($0) ? [$0] : $0.children } : nodes
        sort(&found)
        // Largest first, so what is opened is always something the list would have shown.
        while let index = found.prefix(limit).firstIndex(where: opens) {
            found.replaceSubrange(index...index, with: found[index].children)
            sort(&found)
        }
        return Array(found.prefix(limit).filter { $0.allocatedBytes > 0 })
    }

    /// The folder a thing sits in, seen from `level`. Nil when it is right there.
    static func place(of path: String, in level: String) -> String? {
        let parent = path.split(separator: "/").dropLast()
        return parent.count > level.split(separator: "/").count ? parent.last.map(String.init) : nil
    }

    private static func opens(_ node: RoomTreeNode) -> Bool {
        guard node.isDirectory, !isWhole(node), let largest = node.children.map(\.allocatedBytes).max() else { return false }
        return Double(largest) >= Double(node.allocatedBytes) * openShare
    }

    /// Photo libraries and apps are one thing to the person, however many files they hold.
    private static func isWhole(_ node: RoomTreeNode) -> Bool {
        wholeExtensions.contains((node.name as NSString).pathExtension.lowercased())
    }

    private static func sort(_ nodes: inout [RoomTreeNode]) {
        nodes.sort { $0.allocatedBytes == $1.allocatedBytes ? $0.relativePath < $1.relativePath : $0.allocatedBytes > $1.allocatedBytes }
    }
}
