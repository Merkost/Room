import RoomCore
import SwiftUI

/// Include saved projects even when they are outside the most recent scan.
nonisolated struct RoomProjectKeepRow: Equatable, Identifiable, Sendable {
    let id: String
    let name: String
    let parent: String
    let kept: Bool
    let outsideScan: Bool

    static func rows(keeps: RoomProjectKeeps, scan: DeveloperProjectScan?, query: String,
                     onlyKept: Bool, hidden: Bool) -> [Self] {
        guard !hidden else { return [] }
        let projects = scan?.projects ?? []
        let present = Set(projects.map { RoomProtectionPath($0.id) })
        var paths = keeps.paths
        if !onlyKept {
            for project in projects where !keeps.contains(project.id) && RoomDeveloperBuildFolders.hasDependencies(project) {
                paths.insert(project.id)
            }
        }
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return paths.compactMap { id -> Self? in
            guard search.isEmpty || id.localizedStandardContains(search) else { return nil }
            return Self(id: id, name: (id as NSString).lastPathComponent, parent: (id as NSString).deletingLastPathComponent,
                        kept: keeps.contains(id), outsideScan: scan != nil && !present.contains(RoomProtectionPath(id)))
        }.sorted {
            let order = $0.name.localizedStandardCompare($1.name)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
    }
}

struct RoomProjectKeepsSheet: View {
    @Bindable var model: RoomDeveloperModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.roomHide) private var hide
    @State private var query = ""
    @State private var onlyKept = false
    @State private var couldNotAdd = false

    private var subtitle: String {
        model.keepDependencies
            ? "All projects are protected while Keep dependencies is on."
            : "Checked projects keep their packages. You can still clear builds."
    }

    var body: some View {
        let rows = RoomProjectKeepRow.rows(keeps: model.keptDependencyProjects, scan: model.projectScan,
                                           query: query, onlyKept: onlyKept, hidden: hide.masksNow)
        VStack(alignment: .leading, spacing: RoomTokens.Space.group) {
            RoomSheetHeading(title: "Keep by project", subtitle: subtitle)
            if !hide.masksNow {
                HStack {
                    RoomInventoryFilter(title: "projects", query: $query, identifier: "RoomKeptProjectFilter")
                    Spacer()
                    Picker("Show projects", selection: $onlyKept) {
                        Text("All").tag(false)
                        Text("Kept").tag(true)
                    }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
                }
                list(rows)
            }
            HStack(spacing: RoomTokens.Space.row) {
                if model.checkingProjectKeeps {
                    ProgressView().controlSize(.small).accessibilityLabel("Checking saved projects")
                } else if !hide.masksNow, couldNotAdd || model.keptDependencyProjects.count >= RoomDeveloperModel.keptDependencyLimit {
                    Text("List full. Uncheck a project to add another.")
                        .font(RoomTokens.Typography.caption).foregroundStyle(RoomTokens.Ink.secondary)
                }
                Spacer()
                Button("Done") { dismiss() }.roomSecondary().keyboardShortcut(.defaultAction)
            }
        }
        .font(RoomTokens.Typography.body)
        .padding(RoomTokens.Space.breath1)
        .frame(width: 530)
        .onExitCommand { dismiss() }
        .onChange(of: hide.masksNow, initial: true) { _, hidden in
            if hidden { query = ""; dismiss() }
        }
        .accessibilityIdentifier("RoomKeptProjectsSheet")
    }

    private func list(_ rows: [RoomProjectKeepRow]) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(rows) { row in
                    Toggle(isOn: Binding(get: { row.kept }, set: { setKept($0, row: row) })) {
                        HStack(spacing: RoomTokens.Space.inner) {
                            VStack(alignment: .leading, spacing: RoomTokens.Space.tight) {
                                Text(row.name).font(RoomTokens.Screen2.listName)
                                Text(row.parent).font(RoomTokens.Typography.caption)
                                    .foregroundStyle(RoomTokens.Ink.secondary).truncationMode(.middle)
                            }
                            Spacer(minLength: 0)
                            if row.outsideScan {
                                Text("Not in last scan").font(RoomTokens.Typography.caption)
                                    .foregroundStyle(RoomTokens.Ink.secondary)
                            }
                        }
                        .lineLimit(1)
                        .contentShape(Rectangle())
                    }
                    .toggleStyle(.checkbox)
                    .padding(.vertical, RoomTokens.Space.row)
                    .padding(.horizontal, RoomTokens.Space.inner)
                    .roomRowHover()
                    .help(row.id)
                    .accessibilityHint("Keep packages and mixed build folders in this project")
                }
            }
        }
        .frame(height: 265)
        .background(RoomTokens.Surface.group, in: RoundedRectangle(cornerRadius: RoomTokens.Radius.card))
        .overlay {
            if rows.isEmpty {
                Text(query.isEmpty ? "No projects kept" : "No matches").foregroundStyle(RoomTokens.Ink.secondary)
            }
        }
        .disabled(model.checkingProjectKeeps || model.isScanning)
    }

    private func setKept(_ keep: Bool, row: RoomProjectKeepRow) {
        guard !hide.masksNow, !model.isScanning, !model.checkingProjectKeeps else { return }
        couldNotAdd = false
        guard !model.setKeepsDependencies(keep, of: row.id), keep else { return }
        Task {
            if !(await model.keepDependenciesForProject(row.id)) {
                couldNotAdd = true
                onlyKept = true
                query = ""
                AccessibilityNotification.Announcement("List full. Uncheck a project to add another.").post()
            }
        }
    }
}
