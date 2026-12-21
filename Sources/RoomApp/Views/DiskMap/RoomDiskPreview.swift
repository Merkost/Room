import RoomCore
import SwiftUI

/// A second level of detail from the saved map. Only the parent accepts clicks and keyboard focus.
struct RoomDiskPreview: View {
    nonisolated struct Part: Equatable, Sendable {
        let name: String?
        let bytes: Int64
    }

    let parts: [Part]
    let color: Color
    let active: Bool
    @Environment(\.roomHide) private var hide

    /// Fold the tail, including anything the scan couldn't itemise, into one unnamed area.
    nonisolated static func parts(of node: RoomTreeNode, excluding moved: (String) -> Bool = { _ in false }) -> [Part] {
        guard node.isDirectory, node.allocatedBytes > 0, !node.children.isEmpty else { return [] }
        let ordered = node.children.filter { $0.allocatedBytes > 0 && !moved($0.relativePath) }.sorted {
            $0.allocatedBytes == $1.allocatedBytes ? $0.relativePath < $1.relativePath : $0.allocatedBytes > $1.allocatedBytes
        }
        var left = node.allocatedBytes
        var result: [Part] = []
        for child in ordered.prefix(5) {
            guard child.allocatedBytes <= left else { return [] }
            if !result.isEmpty, child.allocatedBytes < node.allocatedBytes / 20 { break }
            result.append(Part(name: child.name, bytes: child.allocatedBytes))
            left -= child.allocatedBytes
        }
        guard !result.isEmpty else { return [] }
        if left > 0 { result.append(Part(name: nil, bytes: left)) }
        return result
    }

    var body: some View {
        GeometryReader { geometry in
            let frames = RoomDiskRoomsLayout.frames(parts.map(\.bytes), in: geometry.size, gap: 3)
            ZStack(alignment: .topLeading) {
                if !hide.masksNow {
                    ForEach(frames.indices, id: \.self) { index in
                        let frame = frames[index]
                        let opacity = (active ? 0.48 : 0.32) - Double(index) * 0.035
                        RoundedRectangle(cornerRadius: RoomTokens.Radius.field, style: .continuous)
                            .fill(color.opacity(opacity))
                            .overlay {
                                if let name = parts[index].name, frame.width >= 78, frame.height >= 30 {
                                    Text(verbatim: name)
                                        .font(RoomTokens.Typography.navigationLabel)
                                        .foregroundStyle(RoomTokens.Ink.graphite)
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.87)
                                        .truncationMode(.middle)
                                        .padding(.horizontal, RoomTokens.Space.tight)
                                }
                            }
                            .frame(width: max(0, frame.width), height: max(0, frame.height))
                            .offset(x: frame.minX, y: frame.minY)
                    }
                }
            }
        }
        .clipped()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
