import RoomCore
import SwiftUI

/// Details use the existing scan until the user explicitly requests a comparison.
struct RoomDeveloperContents: View {
    let model: RoomDeveloperModel
    @Environment(\.roomAccent) private var accent
    @Environment(\.roomHide) private var hide
    @State private var comparing = false

    private var rows: [RoomProjectFootprint] {
        let folders = (model.projectScan?.projects ?? []).filter { $0.buildBytes > 0 }.map { project in
            RoomProjectFootprint.Folders(path: project.url.path, name: project.name,
                                         sizes: Dictionary(grouping: project.buildFolders, by: \.content)
                                             .mapValues { RoomDeveloperBuildFolders.sum($0.map(\.bytes)) },
                                         partial: project.partial)
        }
        var tools: [RoomProjectFootprint.Tool] = []
        for row in model.summary?.rows ?? [] {
            for segment in row.segments {
                tools.append(.init(path: row.project.root, name: row.project.name, title: segment.kind.title,
                                   bytes: segment.bytes, sharedBy: segment.sharedBy, partial: segment.partial))
            }
        }
        // DerivedData whose project was not found still belongs to its own workspace.
        let roots = Set(tools.map(\.path)).union(folders.map(\.path)).map { URL(fileURLWithPath: $0).standardizedFileURL.path }
        for tool in model.report?.toolchains ?? [] where tool.kind == .derivedData {
            guard let path = tool.workspacePath, let sizes = tool.breakdown, !sizes.isEmpty,
                  !roots.contains(where: { path == $0 || path.hasPrefix($0 + "/") }) else { continue }
            let name = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
            tools.append(.init(path: path, name: name, title: "Xcode DerivedData",
                               bytes: RoomDeveloperBuildFolders.sum(Array(sizes.values)), sharedBy: 1, partial: tool.partial))
        }
        var copies: [RoomProjectFootprint.Copy] = []
        #if !ROOM_APP_STORE
        for pair in model.sharedAssets?.opportunities.flatMap(\.review.plan.pairs) ?? [] {
            guard let project = pair.project else { continue }
            copies.append(.init(project: project.path, worktree: pair.worktree?.path, bytes: pair.bytes))
        }
        #endif
        return RoomProjectFootprint.make(folders: folders, tools: tools, copies: copies)
    }

    var body: some View {
        Group {
            if comparing {
                RoomBuildMeasurementPopover(model: model) { comparing = false }
            } else {
                details
            }
        }
        .padding(RoomTokens.Space.group)
        .frame(width: comparing ? 364 : 320)
        .onAppear { comparing = model.buildMeasurement.active }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: RoomTokens.Space.inner) {
            HStack {
                RoomListPart(title: "Project footprint")
                Spacer()
                if !hide.masksNow, !model.buildProjects.isEmpty, model.buildFoldersState != .stopped {
                    Button(model.buildMeasurement.active ? "Build comparison" : "Measure a build") { comparing = true }
                        .roomLink(accent).disabled(model.isScanning)
                        .accessibilityIdentifier("RoomMeasureBuild")
                }
            }
            let rows = rows
            if rows.isEmpty {
                Text("No build folders yet.").font(RoomTokens.Typography.caption).foregroundStyle(RoomTokens.Ink.secondary)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: RoomTokens.Space.inner) {
                    ForEach(rows) { RoomProjectFootprintRow(row: $0) }
                }
            }
            .frame(maxHeight: rows.isEmpty ? 0 : 300)
            .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// One project's footprint: what it holds in total, then each part.
struct RoomProjectFootprintRow: View {
    let row: RoomProjectFootprint
    @Environment(\.roomAccent) private var accent

    /// One decimal when whole-GB parts would not seem to add up to the total.
    private func size(_ bytes: Int64) -> String {
        guard !row.partial, RoomFormat.disagrees(row.parts.map(\.bytes), total: row.total) else {
            return RoomFormat.gb(bytes, partial: row.partial)
        }
        return RoomFormat.precise(bytes)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: RoomTokens.Space.tight) {
            HStack {
                RoomMaskable(row.name, kind: .name)
                    .lineLimit(1).truncationMode(.middle)
                Spacer()
                RoomMaskable(size(row.total)).monospacedDigit()
            }
            .font(RoomTokens.Typography.bodyStrong)
            ForEach(row.parts, id: \.title) { part in
                HStack {
                    Text(part.note.map { "\(part.title) · \($0)" } ?? part.title)
                    Spacer()
                    RoomMaskable(size(part.bytes)).monospacedDigit()
                }
                .font(RoomTokens.Typography.caption)
                .foregroundStyle(RoomTokens.Ink.secondary)
            }
            if let share = row.shareLine {
                RoomMaskable(share)
                    .font(RoomTokens.Typography.caption)
                    .foregroundStyle(accent.text)
                    .help("Identical files in worktrees can share storage. Use Share space… to review.")
            }
        }
        .accessibilityElement(children: .combine)
    }
}
