import AppKit
import RoomCore
import SwiftUI

struct RoomBuildMeasurementPopover: View {
    let model: RoomDeveloperModel
    let back: () -> Void
    @Environment(\.roomAccent) private var accent
    @Environment(\.roomHide) private var hide
    @State private var chosen: URL?
    @State private var selected: Set<URL> = []
    @State private var filter = ""

    private var session: RoomBuildMeasurement { model.buildMeasurement }

    var body: some View {
        VStack(alignment: .leading, spacing: RoomTokens.Space.inner) {
            HStack {
                Button(action: back) { Image(systemName: "chevron.left") }
                    .roomQuiet().accessibilityLabel("Back to project storage")
                RoomListPart(title: "Measure a build")
                Spacer()
                if session.active {
                    Button(session.busy ? "Stop" : "Reset") {
                        session.reset()
                        selected = []
                        filter = ""
                    }
                    .roomQuiet().accessibilityIdentifier("RoomBuildReset")
                }
            }
            if hide.masksNow {
                note("Names and sizes hidden.")
            } else if session.busy {
                HStack {
                    ProgressView().controlSize(.small)
                    Text(session.baseline == nil ? "Saving baseline…" : "Comparing folders…")
                }
            } else if let baseline = session.baseline {
                measured(baseline)
            } else {
                setup
            }
            if !hide.masksNow, let problem = session.problem {
                Text(problem).font(RoomTokens.Typography.caption).foregroundStyle(RoomTokens.Status.elevated)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .font(RoomTokens.Typography.body)
        .onChange(of: hide.masksNow) { if hide.masksNow { filter = "" } }
    }

    @ViewBuilder private var setup: some View {
        let projects = model.buildProjects
        let matches = filter.isEmpty ? projects : projects.filter { $0.path.localizedCaseInsensitiveContains(filter) }
        let project = chosen.flatMap { matches.contains($0) ? $0 : nil } ?? matches.first
        if projects.count > 12 {
            TextField("Find a project", text: $filter).accessibilityLabel("Find a project")
        }
        if let project {
            let names = Dictionary(grouping: matches, by: \.lastPathComponent)
            Picker("Project", selection: Binding(get: { project }, set: { chosen = $0 })) {
                ForEach(matches, id: \.self) { row in
                    let duplicate = (names[row.lastPathComponent]?.count ?? 0) > 1
                    Text(verbatim: duplicate ? row.path : row.lastPathComponent)
                        .lineLimit(1).truncationMode(.middle).tag(row)
                }
            }
            .help(project.path)
            .accessibilityIdentifier("RoomBuildProject")
        } else {
            note("No matching projects.")
        }

        let tools = model.buildTools
        if !tools.isEmpty {
            note("Also measure")
            ScrollView {
                VStack(alignment: .leading, spacing: RoomTokens.Space.row) {
                    ForEach(tools) { tool in
                        Toggle(isOn: Binding(get: { selected.contains(tool.url) }, set: { include in
                            if include { selected.insert(tool.url) } else { selected.remove(tool.url) }
                        })) {
                            let duplicate = tools.contains { $0.id != tool.id && $0.title == tool.title }
                            Text(verbatim: duplicate ? tool.title + " · " + tool.url.path : tool.title)
                                .lineLimit(1).truncationMode(.middle)
                        }
                        .toggleStyle(.checkbox)
                        .help(tool.url.path)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 124)
            .fixedSize(horizontal: false, vertical: true)
        }
        action(project: project)
    }

    @ViewBuilder private func measured(_ baseline: DeveloperBuildSnapshot) -> some View {
        HStack {
            RoomMaskable(baseline.scope.project.lastPathComponent, kind: .name)
                .font(RoomTokens.Typography.bodyStrong).lineLimit(1).truncationMode(.middle)
                .help(baseline.scope.project.path)
            Spacer()
            note("Since " + baseline.measuredAt.formatted(date: .omitted, time: .shortened))
        }
        let withTools = !baseline.scope.shared.isEmpty || !baseline.scope.derivedData.isEmpty
        if let comparison = session.comparison {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: RoomTokens.Space.inner) {
                    changes(comparison.project, title: "Project builds", project: baseline.scope.project)
                    if withTools {
                        changes(comparison.shared, title: "Shared caches", project: baseline.scope.project)
                    }
                }
            }
            .frame(maxHeight: 280)
            .fixedSize(horizontal: false, vertical: true)
            if withTools { note("Other builds can change shared caches too.") }
        } else {
            note("Build as usual, then compare.")
            if withTools && !baseline.sharedComplete { note("Some shared caches couldn’t be measured.") }
        }
        action(project: baseline.scope.project)
    }

    private func action(project: URL?) -> some View {
        let comparing = session.baseline != nil
        let title = comparing ? (session.comparison == nil ? "Compare" : "Compare again") : "Save baseline"
        return HStack {
            if !comparing { note("Local to this session.") }
            Spacer()
            Button(title) {
                guard let project, !hide.masksNow else { return }
                if comparing { model.compareBuild() }
                else { model.measureBuild(project: project, tools: selected) }
            }
            .roomPrimary(accent)
            .disabled(project == nil || model.isScanning)
            .accessibilityIdentifier(comparing ? "RoomBuildCompare" : "RoomBuildBaseline")
        }
    }

    @ViewBuilder private func changes(_ group: DeveloperBuildSnapshot.Group, title: String, project: URL) -> some View {
        HStack {
            RoomListPart(title: title)
            Spacer()
            if let total = RoomBuildMeasurement.total(group) {
                RoomMaskable(total).font(RoomTokens.Typography.numeric)
            } else {
                note("Incomplete scan")
            }
        }
        ForEach(group.changes) { change in
            HStack(spacing: RoomTokens.Space.row) {
                let path = change.url.path
                let name = path.hasPrefix(project.path + "/") ? String(path.dropFirst(project.path.count + 1))
                    : model.buildTools.first { $0.url.path == path }?.title ?? change.url.lastPathComponent
                if change.exists {
                    Button {
                        guard !hide.masksNow else { return }
                        NSWorkspace.shared.activateFileViewerSelecting([change.url])
                    } label: {
                        HStack(spacing: RoomTokens.Space.tight) {
                            RoomMaskable(name, kind: .name).lineLimit(1).truncationMode(.middle)
                            Image(systemName: "arrow.up.forward")
                        }
                    }
                    .roomLink(accent).help(path).accessibilityHint("Show in Finder")
                } else {
                    RoomMaskable(name + " · Removed", kind: .name).lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength: 0)
                RoomMaskable(RoomBuildMeasurement.signed(change.delta)).font(RoomTokens.Typography.captionNumeric)
            }
            .font(RoomTokens.Typography.caption)
        }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(RoomTokens.Typography.caption).foregroundStyle(RoomTokens.Ink.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}
