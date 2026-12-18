import AppKit
import RoomCore
import SwiftUI

/// The security scope lasts only as long as this sheet and its in-flight reads.
final class RoomCopyScope: Identifiable, Sendable {
    let url: URL
    private let active: Bool
    nonisolated init(_ url: URL) {
        self.url = url
        active = url.startAccessingSecurityScopedResource()
    }
    deinit { if active { url.stopAccessingSecurityScopedResource() } }
}

nonisolated struct RoomCopySelection: Sendable {
    private(set) var selected: Set<URL> = []
    private var keepers: [URL: URL] = [:]
    private var suggestions: [URL: URL] = [:]
    private(set) var preference: URL?
    private(set) var keeperRevision = UUID()

    func keeper(in group: ExactCopyGroup) -> URL? { keepers[group.id] ?? suggestions[group.id] }
    func preferenceLabel(in options: RoomCopyOptions) -> String? { preference.flatMap { options.labels[$0] } }

    func feedback(outside: Int) -> (subtitle: String, action: String)? {
        guard !selected.isEmpty else { return nil }
        let count = selected.count.formatted()
        guard outside > 0 else { return ("\(count) selected", "Review") }
        let line = outside == selected.count ? "\(count) selected outside search"
            : "\(count) selected · \(outside.formatted()) outside search"
        return (line, selected.count == 1 ? "Review 1 file" : "Review all \(count)")
    }

    mutating func keep(_ file: ExactCopyFile, in group: ExactCopyGroup) {
        guard group.files.contains(file) else { return }
        selected.subtract(group.files.map(\.url))
        keepers[group.id] = file.url
        keeperRevision = UUID()
    }

    /// Never tick a file or replace an explicit choice. Ticks belong to one keeper.
    mutating func prefer(_ folder: URL?, groups: [ExactCopyGroup], options: RoomCopyOptions) {
        if let folder, options.labels[folder] == nil { return }
        preference = folder
        let next = folder.flatMap { options.suggestions[$0] } ?? [:]
        if !selected.isEmpty {
            for group in groups where keepers[group.id] == nil && suggestions[group.id] != next[group.id] {
                selected.subtract(group.files.map(\.url))
                if selected.isEmpty { break }
            }
        }
        suggestions = next
        keeperRevision = UUID()
    }

    mutating func toggle(_ file: ExactCopyFile, in group: ExactCopyGroup) {
        guard let keeper = keeper(in: group), file.url != keeper, group.files.contains(file) else { return }
        if !selected.insert(file.url).inserted { selected.remove(file.url) }
    }

    /// Finder remains available for every match. Only offer choices when a keeper and another
    /// eligible file both exist. Repeat these checks on the selection just before review.
    static func reviewable(_ group: ExactCopyGroup, trash: RoomFolderTrashModel?, protected: [RoomProtectionPath]) -> Set<URL> {
        #if ROOM_APP_STORE
        return []
        #else
        guard let trash else { return [] }
        let allowed = Set(group.files.compactMap { file -> URL? in
            let path = RoomProtectionPath(file.url.path)
            guard trash.protection(for: file.url) == nil, FolderTrashEngine.protection(for: file.url, home: trash.home) == nil,
                  !protected.contains(where: { $0.overlaps(path) }) else { return nil }
            return file.url
        })
        return allowed.count >= 2 ? allowed : []
        #endif
    }

    @concurrent func review(groups: [ExactCopyGroup], trash: RoomFolderTrashModel,
                            protected: [RoomProtectionPath], root: URL? = nil) async -> RoomFolderTrashModel.Review? {
        #if ROOM_APP_STORE
        return nil
        #else
        guard !selected.isEmpty else { return nil }
        let requests = groups.flatMap { group -> [FolderTrashRequest] in
            guard let keeper = keeper(in: group) else { return [] }
            let wanted = selected.intersection(group.files.map(\.url))
            guard !wanted.isEmpty else { return [] }
            let allowed = Self.reviewable(group, trash: trash, protected: protected)
            guard allowed.contains(keeper), wanted.isSubset(of: allowed) else { return [] }
            return group.requests(keeping: keeper, selected: wanted)
        }
        guard requests.count == selected.count else { return nil }
        for request in requests {
            guard !Task.isCancelled, ExactCopyScanner.stillMatches(request) else { return nil }
        }
        let files = selected.union(requests.compactMap { $0.copyKeeper?.url })
        let labels = RoomCopyOptions.reviewLabels(for: files, root: root ?? trash.home)
        return .init(requests: requests, names: requests.map(\.url.lastPathComponent), origin: "copies", copyLabels: labels)
        #endif
    }
}

struct RoomExactCopies: View {
    let scope: RoomCopyScope
    let trash: RoomFolderTrashModel?
    let protected: () -> [RoomProtectionPath]
    let moved: (FolderTrashReceipt) -> Void
    let shared: () -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.roomHide) private var hide
    @Environment(\.roomAccent) private var accent
    @State private var result: ExactCopyReport?
    @State private var selection = RoomCopySelection()
    @State private var options = RoomCopyOptions()
    @State private var pickingFolder = false
    @State private var findText = ""
    @State private var matches: RoomCopySearch?
    @State private var listHeight: CGFloat?
    @FocusState private var finding: Bool
    @State private var revision = UUID()
    @State private var review: RoomFolderTrashModel.Review?
    @State private var verifying = false
    @State private var changed = false
    @State private var visited = 0
    @State private var didMove = false
    #if !ROOM_APP_STORE
    @State private var shareReview: RoomShareReview?
    @State private var didShare = false
    #endif

    var body: some View {
        VStack(alignment: .leading, spacing: RoomTokens.Space.group) {
            RoomSheetHeading(title: "Exact copies", subtitle: subtitle)
                .frame(maxWidth: .infinity, alignment: .leading)
                .overlay(alignment: .topTrailing) {
                    if let result, result.groups.count > 1, !hide.masksNow, !changed {
                        findField.disabled(verifying)
                    }
                }
            if let result {
                if result.groups.isEmpty {
                    Text(result.incomplete ? "Couldn’t finish checking this folder." :
                        (worktrees ? "No matching assets in inactive worktrees." : "No exact copies found."))
                        .font(RoomTokens.Typography.body).frame(maxWidth: .infinity, minHeight: 106)
                } else {
                    #if !ROOM_APP_STORE
                    if let trash, !changed, !verifying, !searching, selection.selected.isEmpty, !hide.masksNow {
                        RoomShareOffer(groups: query.isEmpty ? result.groups : matches?.groups ?? [],
                                       root: scope.url, choice: selection, model: trash, protected: protected()) {
                            shareReview = $0
                        }
                        .id(selection.keeperRevision)
                        .id(query)
                    }
                    #endif
                    copyList(result.groups)
                        .disabled(verifying)
                }
                if !changed, result.incomplete || result.skipped > 0 {
                    Text(result.incomplete ? "Partial scan. Some files couldn’t be checked." :
                        (worktrees ? "Skipped busy, changed or unavailable items." : "Skipped linked, protected or unavailable items."))
                        .font(RoomTokens.Typography.caption).foregroundStyle(RoomTokens.Ink.secondary)
                }
            } else {
                ProgressView().frame(maxWidth: .infinity, minHeight: 120)
            }
            HStack {
                if result != nil {
                    Button("Scan again") { revision = UUID() }.roomQuiet().disabled(verifying)
                }
                #if !ROOM_APP_STORE
                if let result, !options.folders.isEmpty, !hide.masksNow, !changed {
                    let label = selection.preferenceLabel(in: options)
                    Button {
                        pickingFolder = true
                    } label: {
                        Label(label ?? "Prefer folder", systemImage: "folder")
                            .lineLimit(1).truncationMode(.middle)
                    }
                    .roomQuiet().disabled(verifying || changed)
                    .help(label ?? "Suggest a keeper only when one copy is in this folder.")
                    .accessibilityIdentifier("RoomCopiesPreferFolder")
                    .popover(isPresented: $pickingFolder) {
                        RoomCopyFolderPicker(options: options, selected: selection.preference) { folder in
                            if !hide.masksNow { selection.prefer(folder, groups: result.groups, options: options) }
                            pickingFolder = false
                        }
                    }
                }
                #endif
                Spacer()
                Button(result == nil ? "Stop" : "Done") { dismiss() }.roomSecondary()
                    .keyboardShortcut(findText.isEmpty ? .cancelAction : nil)
                #if !ROOM_APP_STORE
                if let trash, !selection.selected.isEmpty {
                    Button(verifying ? "Checking…" : feedback?.action ?? "Review") { verifying = true }
                        .roomPrimary(accent)
                        .disabled(verifying || searching || changed || !trash.canMove || hide.masksNow)
                        .accessibilityIdentifier("RoomCopiesReview")
                }
                #endif
            }
        }
        .padding(RoomTokens.Screen2.sheetPad)
        .frame(width: 580, alignment: .leading)
        .task(id: revision) { await scan() }
        .task(id: query) {
            let text = query
            guard !text.isEmpty, let result else { matches = nil; return }
            let key = revision
            let answer = await RoomCopySearch.find(text, in: result.groups, root: scope.url)
            guard !Task.isCancelled, key == revision, query == text else { return }
            matches = answer
        }
        .onChange(of: Set(protected())) {
            guard result != nil else { return }
            changed = true
        }
        .onChange(of: hide.masksNow) { if hide.masksNow { resetSearch() } }
        .onChange(of: changed) {
            if changed {
                resetSearch()
                selection = RoomCopySelection()
            }
        }
        .task(id: verifying) { if verifying { await verify() } }
        #if !ROOM_APP_STORE
        .sheet(item: $shareReview, onDismiss: { if didShare { dismiss() } }) { review in
            if let trash {
                RoomShareSheet(review: review, model: trash, protected: protected, changed: changed) { outcome, _ in
                    if outcome.shared > 0 || outcome.recovery != nil {
                        didShare = true
                        shared()
                    } else if outcome.skipped > 0 { changed = true }
                }
            }
        }
        .sheet(item: $review, onDismiss: { if didMove { dismiss() } }) { review in
            if let trash {
                RoomFolderReviewSheet(review: review, model: trash, scanIsCurrent: {
                    let held = protected()
                    return !changed && !review.requests.contains { item in
                        guard let keeper = item.copyKeeper else { return true }
                        return held.contains { rule in
                            rule.overlaps(RoomProtectionPath(item.url.path)) || rule.overlaps(RoomProtectionPath(keeper.url.path))
                        }
                    }
                }) { receipt, _ in
                    if let receipt, receipt.movedCount > 0 {
                        didMove = true
                        moved(receipt)
                    } else { changed = true }
                }
            }
        }
        #endif
    }

    private var subtitle: String {
        guard let result else { return visited > 0 && !hide.masksNow ? "Checking \(visited.formatted()) items locally…" : "Comparing files locally…" }
        if result.groups.isEmpty { return hide.masksNow ? "Folder hidden" : scope.url.lastPathComponent }
        if changed { return "A file changed or is protected. Scan again." }
        if worktrees { return "Clean assets in inactive worktrees." }
        return feedback?.subtitle ?? options.instructions
    }

    private var worktrees: Bool {
        #if ROOM_APP_STORE
        false
        #else
        trash?.copySharing.isWorktreeRoot(scope.url) == true
        #endif
    }

    private var query: String {
        hide.masksNow || changed ? "" : findText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var searching: Bool { !query.isEmpty && matches?.query != query }
    private var feedback: (subtitle: String, action: String)? {
        guard !hide.masksNow, !changed else { return nil }
        let outside = query.isEmpty || searching ? 0 : matches?.outside(selection.selected) ?? 0
        return selection.feedback(outside: outside)
    }

    private var findField: some View {
        HStack(spacing: RoomTokens.Space.tight) {
            Button { finding = true } label: { Image(systemName: "magnifyingglass") }
                .keyboardShortcut("f", modifiers: .command)
                .accessibilityLabel("Find in copies")
                .help("Find in copies (⌘F)")
            TextField("Find file or folder", text: $findText)
                .textFieldStyle(.plain)
                .focused($finding)
                .accessibilityLabel("Find file or folder")
                .accessibilityIdentifier("RoomCopiesFind")
            if !findText.isEmpty {
                Button { findText = ""; finding = true } label: { Image(systemName: "xmark.circle.fill") }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityLabel("Clear search")
            }
        }
        .buttonStyle(.plain)
        .font(RoomTokens.Typography.body)
        .padding(.horizontal, RoomTokens.Space.row)
        .padding(.vertical, RoomTokens.Space.tight)
        .frame(width: 196)
        .background(RoomTokens.Surface.group, in: Capsule(style: .circular))
        .overlay { Capsule(style: .circular).strokeBorder(finding ? accent.text : RoomTokens.Surface.line) }
    }

    private func copyList(_ groups: [ExactCopyGroup]) -> some View {
        let shown = query.isEmpty ? groups : matches?.groups ?? []
        return ScrollView {
            if !searching {
                LazyVStack(alignment: .leading, spacing: RoomTokens.Space.group) {
                    ForEach(shown) { group in copies(group) }
                }
            }
        }
        .frame(maxHeight: 360)
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
            if query.isEmpty, height > 0 { listHeight = height }
        }
        .frame(height: query.isEmpty ? nil : listHeight, alignment: .top)
        .overlay {
            if searching {
                ProgressView().controlSize(.small)
            } else if shown.isEmpty {
                Text("No matching files or folders.").font(RoomTokens.Typography.body)
                    .foregroundStyle(RoomTokens.Ink.secondary)
            }
        }
    }

    private func resetSearch() {
        pickingFolder = false
        finding = false
        findText = ""
        matches = nil
    }

    private func copies(_ group: ExactCopyGroup) -> some View {
        return VStack(alignment: .leading, spacing: RoomTokens.Space.row) {
            RoomMaskable("\(group.files.count) copies · \(RoomFormat.gb(group.logicalBytes)) each")
                .font(RoomTokens.Typography.bodyStrong)
            ForEach(group.files) { file in
                HStack(spacing: RoomTokens.Space.inner) {
                    Button {
                        NSWorkspace.shared.activateFileViewerSelecting([file.url])
                    } label: {
                        HStack {
                            Image(systemName: "arrow.up.forward.square")
                            VStack(alignment: .leading, spacing: RoomTokens.Space.tight) {
                                RoomMaskable(file.url.lastPathComponent, kind: .name)
                                    .font(RoomTokens.Typography.bodyStrong)
                                if let location = options.locations[file.url] {
                                    RoomMaskable(location, kind: .name)
                                        .font(RoomTokens.Typography.caption).foregroundStyle(RoomTokens.Ink.secondary)
                                }
                            }
                            .lineLimit(1).truncationMode(.middle)
                        }
                    }
                    .roomLink(accent)
                    .disabled(hide.masksNow)
                    .help(hide.masksNow ? "Path hidden" : file.url.path)
                    .accessibilityHint("Show in Finder")
                    .roomQuickLook(hide.masksNow ? nil : file.url)
                    Spacer()
                    #if !ROOM_APP_STORE
                    if !changed, options.allowed.contains(file.url) {
                        let keeper = selection.keeper(in: group)
                        if keeper == file.url {
                            Label("Keep", systemImage: "checkmark.circle.fill").foregroundStyle(accent.text)
                        } else {
                            Button("Keep") { selection.keep(file, in: group) }
                                .roomQuiet().disabled(hide.masksNow)
                            if keeper != nil {
                                Toggle("Select", isOn: Binding(get: { selection.selected.contains(file.url) },
                                    set: { _ in selection.toggle(file, in: group) }))
                                    .toggleStyle(.checkbox).disabled(hide.masksNow)
                            }
                        }
                    }
                    #endif
                }
                .font(RoomTokens.Typography.body)
            }
            #if !ROOM_APP_STORE
            if let reason = options.finderReasons[group.id], !worktrees, !hide.masksNow, !changed {
                Text(reason).font(RoomTokens.Typography.caption).foregroundStyle(RoomTokens.Ink.secondary)
            }
            #endif
            let picked = group.files.filter { selection.selected.contains($0.url) }
            if !picked.isEmpty {
                let amounts = picked.compactMap(\.privateBytes)
                let possible = RoomDeveloperBuildFolders.sum(amounts)
                let line = amounts.count == picked.count
                    ? "Up to \(RoomFormat.gb(possible)) after emptying Trash" : "Disk savings unknown"
                RoomMaskable(line).font(RoomTokens.Typography.caption).foregroundStyle(RoomTokens.Ink.secondary)
            }
        }
    }

    private func scan() async {
        selection = RoomCopySelection()
        options = RoomCopyOptions()
        resetSearch()
        listHeight = nil
        changed = false
        result = nil
        visited = 0
        let key = revision
        let progress: @Sendable (Int) -> Void = { count in
            Task { @MainActor in
                if revision == key, result == nil { visited = count }
            }
        }
        #if ROOM_APP_STORE
        let report = await ExactCopyScanner.scan(in: scope.url, progress: progress)
        #else
        let report: ExactCopyReport
        if worktrees, let trash {
            report = await trash.copySharing.worktreeScan(in: scope.url, protecting: protected(), progress: progress)
        } else {
            report = await ExactCopyScanner.scan(in: scope.url, progress: progress)
        }
        #endif
        guard !Task.isCancelled, key == revision else { return }
        let choices = await RoomCopyOptions.current(groups: report.groups, root: scope.url, trash: trash, protection: protected)
        guard !Task.isCancelled, key == revision else { return }
        options = choices
        result = report
    }

    private func verify() async {
        defer { verifying = false }
        guard let trash, let result, !hide.masksNow else { return }
        let key = revision
        let checked = await selection.review(groups: result.groups, trash: trash, protected: protected(), root: scope.url)
        guard !Task.isCancelled, !hide.masksNow, revision == key, !changed else { return }
        changed = checked == nil
        review = checked
    }
}

#if !ROOM_APP_STORE
private struct RoomCopyFolderPicker: View {
    let options: RoomCopyOptions
    let selected: URL?
    let choose: (URL?) -> Void
    @State private var filter = ""
    @Environment(\.roomHide) private var hide

    var body: some View {
        VStack(alignment: .leading, spacing: RoomTokens.Space.row) {
            Text("Prefer folder").font(RoomTokens.Typography.bodyStrong)
            Text("Suggest a keeper when only one copy is in this folder.")
                .font(RoomTokens.Typography.caption).foregroundStyle(RoomTokens.Ink.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if !hide.masksNow {
                if options.folders.count > 9 { TextField("Find folder", text: $filter) }
                choice(nil, label: "No preference")
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: RoomTokens.Space.tight) {
                        ForEach(options.folders.filter { filter.isEmpty ||
                            options.labels[$0]?.localizedCaseInsensitiveContains(filter) == true }, id: \.self) { folder in
                            choice(folder, label: options.labels[folder] ?? folder.lastPathComponent)
                        }
                    }
                }
                .frame(maxHeight: 228)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(RoomTokens.Space.group)
        .frame(width: 310, alignment: .leading)
    }

    private func choice(_ url: URL?, label: String) -> some View {
        Button {
            choose(url)
        } label: {
            HStack {
                Image(systemName: url == selected ? "checkmark" : "folder")
                Text(verbatim: label).lineLimit(1).truncationMode(.middle)
                Spacer()
            }
            .contentShape(Rectangle())
        }
        .roomQuiet()
        .accessibilityAddTraits(url == selected ? .isSelected : [])
        .help(label)
    }
}
#endif
