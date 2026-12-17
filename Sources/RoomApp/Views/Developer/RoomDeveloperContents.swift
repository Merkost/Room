import RoomCore
import SwiftUI

/// Read-only detail uses measurements from the existing walk. No new roots are opened here.
struct RoomDeveloperContents: View {
    let projects: [DeveloperFoundProject]
    let tools: [DeveloperToolchainResource]

    private struct Row: Identifiable {
        let id: String
        let name: String
        let sizes: [DeveloperBuildContent: Int64]
        let partial: Bool
        var total: Int64 { RoomDeveloperBuildFolders.sum(Array(sizes.values)) }
    }

    private var rows: [Row] {
        var result = projects.filter { $0.buildBytes > 0 }.map { project in
            let sizes = Dictionary(grouping: project.buildFolders, by: \.content)
                .mapValues { RoomDeveloperBuildFolders.sum($0.map(\.bytes)) }
            return Row(id: project.id, name: project.name, sizes: sizes, partial: project.partial)
        }
        for tool in tools {
            guard let path = tool.workspacePath, let sizes = tool.breakdown, !sizes.isEmpty else { continue }
            let name = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
            result.append(Row(id: tool.path, name: name + " · DerivedData", sizes: sizes, partial: tool.partial))
        }
        return result.sorted { $0.total == $1.total ? $0.id < $1.id : $0.total > $1.total }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: RoomTokens.Space.inner) {
            RoomListPart(title: "Project storage")
            ScrollView {
                LazyVStack(alignment: .leading, spacing: RoomTokens.Space.inner) {
                    ForEach(rows) { row in
                        VStack(alignment: .leading, spacing: RoomTokens.Space.tight) {
                            RoomMaskable(row.name, kind: .name)
                                .font(RoomTokens.Typography.bodyStrong)
                                .lineLimit(1).truncationMode(.middle)
                            ForEach(DeveloperBuildContent.allCases, id: \.self) { kind in
                                if let bytes = row.sizes[kind], bytes > 0 {
                                    HStack {
                                        Text(kind.title)
                                        Spacer()
                                        RoomMaskable(RoomFormat.gb(bytes, partial: row.partial)).monospacedDigit()
                                    }
                                    .font(RoomTokens.Typography.caption)
                                    .foregroundStyle(RoomTokens.Ink.secondary)
                                }
                            }
                        }
                    }
                }
            }
            .frame(maxHeight: 300)
        }
        .padding(RoomTokens.Space.group)
        .frame(width: 320)
    }
}
