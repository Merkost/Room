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

    func keeper(in group: ExactCopyGroup) -> URL? { keepers[group.id] }

    mutating func keep(_ file: ExactCopyFile, in group: ExactCopyGroup) {
        guard group.files.contains(file) else { return }
        selected.subtract(group.files.map(\.url))
        keepers[group.id] = file.url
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
                            protected: [RoomProtectionPath]) async -> RoomFolderTrashModel.Review? {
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
        return .init(requests: requests, names: requests.map(\.url.lastPathComponent), origin: "copies")
        #endif
    }
}

struct RoomExactCopies: View {
    let scope: RoomCopyScope
    let trash: RoomFolderTrashModel?
    let protected: () -> [RoomProtectionPath]
    let moved: (FolderTrashReceipt) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.roomHide) private var hide
    @Environment(\.roomAccent) private var accent
    @State private var result: ExactCopyReport?
    @State private var selection = RoomCopySelection()
    @State private var revision = UUID()
    @State private var review: RoomFolderTrashModel.Review?
    @State private var verifying = false
    @State private var changed = false
    @State private var visited = 0
    @State private var didMove = false

    var body: some View {
        VStack(alignment: .leading, spacing: RoomTokens.Space.group) {
            RoomSheetHeading(title: "Exact copies", subtitle: subtitle)
            if let result {
                if result.groups.isEmpty {
                    Text(result.incomplete ? "Couldn’t finish checking this folder." : "No exact copies found.")
                        .font(RoomTokens.Typography.body).frame(maxWidth: .infinity, minHeight: 106)
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: RoomTokens.Space.group) {
                            ForEach(result.groups) { group in copies(group) }
                        }
                    }
                    .frame(maxHeight: 360)
                    .disabled(verifying)
                }
                if changed {
                    Text("A file changed or is protected. Scan again.").foregroundStyle(RoomTokens.Status.elevated)
                } else if result.incomplete || result.skipped > 0 {
                    Text(result.incomplete ? "Partial scan. Some files couldn’t be checked." :
                        "Skipped linked, protected or unavailable items.")
                        .font(RoomTokens.Typography.caption).foregroundStyle(RoomTokens.Ink.secondary)
                }
            } else {
                ProgressView().frame(maxWidth: .infinity, minHeight: 120)
            }
            HStack {
                if result != nil {
                    Button("Scan again") { revision = UUID() }.roomQuiet().disabled(verifying)
                }
                Spacer()
                Button(result == nil ? "Stop" : "Done") { dismiss() }.roomSecondary().keyboardShortcut(.cancelAction)
                #if !ROOM_APP_STORE
                if let trash, !selection.selected.isEmpty {
                    Button(verifying ? "Checking…" : "Review") { verifying = true }
                        .roomPrimary(accent)
                        .disabled(verifying || changed || selection.selected.isEmpty || !trash.canMove || hide.masksNow)
                        .accessibilityIdentifier("RoomCopiesReview")
                }
                #endif
            }
        }
        .padding(RoomTokens.Screen2.sheetPad)
        .frame(width: 580, alignment: .leading)
        .task(id: revision) { await scan() }
        .task(id: verifying) { if verifying { await verify() } }
        .sheet(item: $review, onDismiss: { if didMove { dismiss() } }) { review in
            if let trash {
                RoomFolderReviewSheet(review: review, model: trash, scanIsCurrent: {
                    let held = protected()
                    return !review.requests.contains { item in held.contains { $0.overlaps(RoomProtectionPath(item.url.path)) } }
                }) { receipt, _ in
                    if let receipt, receipt.movedCount > 0 {
                        didMove = true
                        moved(receipt)
                    } else { changed = true }
                }
            }
        }
    }

    private var subtitle: String {
        guard let result else { return visited > 0 && !hide.masksNow ? "Checking \(visited.formatted()) items locally…" : "Comparing files locally…" }
        if result.groups.isEmpty { return hide.masksNow ? "Folder hidden" : scope.url.lastPathComponent }
        #if ROOM_APP_STORE
        return "Identical contents. Review these files in Finder."
        #else
        guard let trash, RoomFileAccess.contains(parent: trash.home, child: scope.url) else {
            return "Identical contents. Review these files in Finder."
        }
        return "Keep one copy, then select others to review."
        #endif
    }

    private func copies(_ group: ExactCopyGroup) -> some View {
        let allowed = RoomCopySelection.reviewable(group, trash: trash, protected: protected())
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
                            RoomMaskable(file.url.path, kind: .name).lineLimit(1).truncationMode(.middle)
                        }
                    }
                    .roomLink(accent)
                    .disabled(hide.masksNow)
                    .help(hide.masksNow ? "Path hidden" : file.url.path)
                    .accessibilityHint("Show in Finder")
                    .roomQuickLook(hide.masksNow ? nil : file.url)
                    Spacer()
                    #if !ROOM_APP_STORE
                    if allowed.contains(file.url) {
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
            if allowed.isEmpty && !hide.masksNow {
                Text("Review in Finder").font(RoomTokens.Typography.caption).foregroundStyle(RoomTokens.Ink.secondary)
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
        changed = false
        result = nil
        visited = 0
        let key = revision
        let report = await ExactCopyScanner.scan(in: scope.url) { count in
            Task { @MainActor in
                if revision == key, result == nil { visited = count }
            }
        }
        if !Task.isCancelled, key == revision { result = report }
    }

    private func verify() async {
        defer { verifying = false }
        guard let trash, let result, !hide.masksNow else { return }
        let checked = await selection.review(groups: result.groups, trash: trash, protected: protected())
        guard !Task.isCancelled, !hide.masksNow else { return }
        changed = checked == nil
        review = checked
    }
}
