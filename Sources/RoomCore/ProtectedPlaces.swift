/// Many protected paths, to check a long list against. A check costs the path's depth, however many places there are.
package struct ProtectedPlaces: Sendable {
    private let places: Set<String>
    /// Every folder that holds one of them.
    private let above: Set<String>

    package init(_ paths: [RoomProtectionPath]) {
        let keys = paths.map { Self.key($0) }
        places = Set(keys)
        above = Set(keys.flatMap(Self.folders))
    }

    /// Whether the path is one of them, holds one or lies in one.
    package func overlaps(_ path: RoomProtectionPath) -> Bool {
        guard !places.isEmpty else { return false }
        let key = Self.key(path)
        return places.contains(key) || above.contains(key) || Self.folders(over: key).contains(where: places.contains)
    }

    private static func key(_ path: RoomProtectionPath) -> String {
        let key = path.comparisonKey
        return key.utf8.count > 1 && key.utf8.last == UInt8(ascii: "/") ? String(Substring(key.utf8.dropLast())) : key
    }

    /// By bytes, because a name can start with a mark that Swift would join to the slash before it.
    private static func folders(over key: String) -> [String] {
        let bytes = key.utf8
        guard bytes.first == UInt8(ascii: "/"), bytes.count > 1 else { return [] }
        return ["/"] + bytes.indices.dropFirst().compactMap { bytes[$0] == UInt8(ascii: "/") ? String(key[..<$0]) : nil }
    }
}
