#if !ROOM_APP_STORE
import AppKit
import RoomCore
import SwiftUI

struct RoomShareOffer: View {
    let groups: [ExactCopyGroup]
    let root: URL
    let choice: RoomCopySelection
    let model: RoomFolderTrashModel
    let protected: [RoomProtectionPath]
    let present: (RoomShareReview) -> Void

    @Environment(\.roomAccent) private var accent
    @State private var review: RoomShareReview?
    @State private var checking = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let review {
                if review.plan.pairs.isEmpty {
                    Label("Already sharing space", systemImage: "checkmark.circle")
                        .font(RoomTokens.Typography.body).foregroundStyle(RoomTokens.Ink.secondary)
                } else {
                    HStack(spacing: RoomTokens.Space.inner) {
                        Image(systemName: "square.on.square").foregroundStyle(accent.text)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: RoomTokens.Space.tight) {
                            Text("Keep every copy").font(RoomTokens.Typography.bodyStrong)
                            RoomMaskable("Save up to \(RoomFormat.planFree(review.plan.bytes))")
                                .font(RoomTokens.Typography.caption).foregroundStyle(RoomTokens.Ink.secondary)
                        }
                        Spacer()
                        Button("Share space…") { present(review) }
                            .roomSecondary().disabled(!model.canMove)
                            .accessibilityIdentifier("RoomCopiesShare")
                    }
                    .padding(RoomTokens.Space.inner)
                    .background(accent.wash, in: .rect(cornerRadius: RoomTokens.Radius.group))
                }
            } else if checking {
                HStack(spacing: RoomTokens.Space.row) {
                    ProgressView().controlSize(.small)
                    Text("Checking shared space…").font(RoomTokens.Typography.caption)
                        .foregroundStyle(RoomTokens.Ink.secondary)
                }
            }
        }
        .task {
            let indicator = Task {
                do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
                checking = true
            }
            defer {
                indicator.cancel()
                checking = false
            }
            let next = await choice.sharingReview(groups: groups, root: root, model: model, protected: protected)
            if !Task.isCancelled { review = next }
        }
    }
}

/// The Developer preview and the confirmation show the same two paths for each pair.
struct RoomSharePairLabel: View {
    let pair: CopySharePlan.Pair
    let review: RoomShareReview
    @Environment(\.roomHide) private var hide

    var body: some View {
        let destination = review.labels[pair.id] ?? pair.id.path
        let source = review.labels[pair.source.url] ?? pair.source.url.path
        HStack(spacing: RoomTokens.Space.inner) {
            VStack(alignment: .leading, spacing: RoomTokens.Space.tight) {
                RoomMaskable(destination, kind: .name).font(RoomTokens.Typography.bodyStrong)
                RoomMaskable("Matches \(source)", kind: .name)
                    .font(RoomTokens.Typography.caption).foregroundStyle(RoomTokens.Ink.secondary)
            }
            .lineLimit(1).truncationMode(.middle)
            Spacer()
            RoomMaskable(RoomFormat.gb(pair.bytes)).font(RoomTokens.Typography.body)
                .fixedSize().foregroundStyle(RoomTokens.Ink.secondary)
        }
        .contentShape(Rectangle())
        .help(hide.masksNow ? "" : "\(pair.id.path)\nMatches \(pair.source.url.path)")
    }
}

struct RoomShareSheet: View {
    let review: RoomShareReview
    let model: RoomFolderTrashModel
    let protected: () -> [RoomProtectionPath]
    let changed: Bool
    let finished: (CopyShareResult, Set<URL>) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.roomHide) private var hide
    @Environment(\.roomAccent) private var accent
    @State private var choice = RoomShareSelection()
    @State private var expanded: Set<URL> = []
    @State private var filter = ""
    @State private var matches: RoomShareMatches?
    @State private var work: Task<Void, Never>?
    @State private var stopping = false
    @State private var processed = 0
    @State private var result: CopyShareResult?

    var body: some View {
        VStack(alignment: .leading, spacing: RoomTokens.Space.group) {
            RoomSheetHeading(title: "Share space", subtitle: "Each copy stays in place. Edits stay separate.")
            if let result {
                summary(result)
            } else if work != nil {
                progress
            } else if changed || hide.masksNow {
                Text(changed ? "Protections changed. Scan again." : "Show files to continue.")
                    .font(RoomTokens.Typography.body)
                HStack {
                    Spacer()
                    Button("Close") { dismiss() }.roomSecondary().keyboardShortcut(.cancelAction)
                }
            } else {
                reviewList
            }
        }
        .padding(RoomTokens.Screen2.sheetPad)
        .frame(width: 560, alignment: .leading)
        .interactiveDismissDisabled(work != nil || result?.recovery != nil)
        .onChange(of: changed) { if changed { stop() } }
        .onChange(of: hide.masksNow) { if hide.masksNow { filter = ""; stop() } }
        .task(id: query) {
            let text = query
            guard !text.isEmpty else { matches = nil; return }
            let result = await RoomShareMatches.find(text, in: review)
            if !Task.isCancelled && text == query { matches = result }
        }
        .onDisappear { work?.cancel() }
    }

    private var query: String { filter.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var searching: Bool { !query.isEmpty && matches?.query != query }
    private var visible: RoomShareMatches? { query.isEmpty || searching ? nil : matches }
    private var hiddenCount: Int { visible?.hidden(choice.ids) ?? 0 }

    @ViewBuilder private var selectionControl: some View {
        if let visible {
            let pairs = visible.pairs
            let all = !pairs.isEmpty && pairs.allSatisfy { choice.ids.contains($0.id) }
            Button(all ? "Deselect matches" : "Select matches") { choice.toggle(pairs) }
                .roomQuiet().disabled(pairs.isEmpty)
                .accessibilityIdentifier("RoomShareMatches")
        } else {
            Button(choice.ids.count == review.plan.pairs.count ? "Deselect all" : "Select all") {
                choice.toggleAll(review.plan)
            }
            .roomQuiet().disabled(searching).accessibilityIdentifier("RoomShareAll")
        }
    }

    private var reviewList: some View {
        Group {
            if review.plan.pairs.count > 8 {
                HStack {
                    RoomInventoryFilter(title: "Copies", query: $filter, identifier: "RoomShareFilter")
                    Spacer()
                    if searching {
                        ProgressView().controlSize(.small)
                    } else if hiddenCount > 0 {
                        Button("\(hiddenCount.formatted()) hidden · Show all") { filter = "" }
                            .roomLink(accent)
                    }
                }
            }
            HStack {
                RoomMaskable(choice.ids.isEmpty ? "Choose copies" :
                    "\(choice.ids.count.formatted()) selected · Up to \(RoomFormat.planFree(choice.bytes))")
                    .font(RoomTokens.Typography.bodyStrong)
                Spacer()
                selectionControl
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: RoomTokens.Space.group) {
                    if searching {
                        Color.clear.frame(height: RoomTokens.Control.height)
                    } else if let visible {
                        if visible.pairs.isEmpty {
                            Text("No matching copies").font(RoomTokens.Typography.body).foregroundStyle(RoomTokens.Ink.secondary)
                        }
                        ForEach(visible.pairs) { pair in row(pair) }
                    } else if review.groups.isEmpty {
                        ForEach(review.plan.pairs) { pair in row(pair) }
                    } else {
                        ForEach(review.groups) { group in
                            section(group)
                            if expanded.contains(group.id) {
                                ForEach(group.pairs) { pair in
                                    row(pair).padding(.leading, RoomTokens.Space.group)
                                }
                            }
                        }
                    }
                }
            }
            .frame(maxHeight: 300).fixedSize(horizontal: false, vertical: true)
            Text("Selected copies get new file IDs. Some aliases may need relinking.")
                .font(RoomTokens.Typography.caption).foregroundStyle(RoomTokens.Ink.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.roomSecondary().keyboardShortcut(.cancelAction)
                primaryAction
            }
        }
    }

    private func section(_ group: RoomShareReview.Group) -> some View {
        let selected = choice.count(in: group)
        let all = selected == group.pairs.count
        let open = expanded.contains(group.id)
        let count = group.pairs.count == 1 ? "1 copy" : "\(group.pairs.count.formatted()) copies"
        return HStack(spacing: RoomTokens.Space.inner) {
            Button { choice.toggle(group.pairs) } label: {
                Group {
                    if selected > 0 && !all {
                        Image(systemName: "minus.square.fill").foregroundStyle(accent.text)
                    } else {
                        RoomSelectionCheckmark(selected: all, color: accent.text)
                    }
                }
                .frame(width: RoomTokens.Control.height, height: RoomTokens.Control.height)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(all ? "Deselect" : "Select") \(group.title)")
            .accessibilityValue("\(selected) of \(group.pairs.count) selected")
            Button {
                if !expanded.insert(group.id).inserted { expanded.remove(group.id) }
            } label: {
                HStack(spacing: RoomTokens.Space.inner) {
                    RoomGlyphView(glyph: .branch).foregroundStyle(accent.text)
                    RoomMaskable(group.title, kind: .name).font(RoomTokens.Typography.bodyStrong)
                        .lineLimit(1).truncationMode(.middle)
                    RoomMaskable(count).font(RoomTokens.Typography.caption)
                        .foregroundStyle(RoomTokens.Ink.secondary).fixedSize()
                    Spacer()
                    RoomMaskable(RoomFormat.planFree(group.bytes)).font(RoomTokens.Screen2.listValue).fixedSize()
                    Image(systemName: open ? "chevron.down" : "chevron.right")
                        .font(RoomTokens.Typography.caption).foregroundStyle(RoomTokens.Ink.secondary)
                        .accessibilityHidden(true)
                }
                .frame(minHeight: RoomTokens.Control.height)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint(open ? "Hide copies" : "Show copies")
            .help(group.id.path)
        }
    }

    private func row(_ pair: CopySharePlan.Pair) -> some View {
        Toggle(isOn: Binding(get: { choice.ids.contains(pair.id) }, set: { selected in
            if choice.ids.contains(pair.id) != selected { choice.toggle(pair) }
        })) {
            RoomSharePairLabel(pair: pair, review: review)
        }
        .toggleStyle(.checkbox)
    }

    private var progress: some View {
        VStack(alignment: .leading, spacing: RoomTokens.Space.inner) {
            ProgressView(value: Double(processed), total: Double(choice.ids.count))
                .accessibilityLabel("Sharing space")
            HStack {
                RoomMaskable("\(processed.formatted()) of \(choice.ids.count.formatted())")
                    .font(RoomTokens.Typography.body)
                Spacer()
                Button(stopping ? "Stopping…" : "Stop") { stop() }.roomSecondary().disabled(stopping)
            }
        }
    }

    private func summary(_ outcome: CopyShareResult) -> some View {
        VStack(alignment: .leading, spacing: RoomTokens.Space.inner) {
            let number = outcome.shared.formatted()
            let copies = outcome.shared == 1 ? "1 copy" : "\(number) copies"
            RoomMaskable(outcome.shared == 0 ? "No space shared" : "\(RoomFormat.planFree(outcome.bytes)) shared · \(copies)")
                .font(RoomTokens.Typography.bodyStrong)
            if outcome.cancelled {
                Text("Stopped. Completed copies stay shared.").font(RoomTokens.Typography.body)
            }
            if outcome.skipped > 0 {
                RoomMaskable("\(outcome.skipped.formatted()) skipped · In use, changed or unavailable")
                    .font(RoomTokens.Typography.body).foregroundStyle(RoomTokens.Ink.secondary)
            }
            if let url = outcome.recovery {
                Text("Room stopped. Check the copy and the recovery folder in Finder.")
                    .font(RoomTokens.Typography.body).fixedSize(horizontal: false, vertical: true)
                Button("Show recovery file") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                    .roomSecondary().disabled(hide.masksNow)
            }
            HStack {
                Spacer()
                primaryAction
            }
        }
    }

    private var primaryAction: some View {
        Button(result == nil ? "Share space" : "Done") {
            if result == nil { start() } else { dismiss() }
        }
        .roomPrimary(accent)
        .disabled(result == nil && (choice.ids.isEmpty || !model.canMove || searching || hiddenCount > 0))
        .keyboardShortcut(result == nil ? nil : .defaultAction)
        .accessibilityIdentifier(result == nil ? "RoomShareConfirm" : "RoomShareDone")
    }

    private func start() {
        guard work == nil, !choice.ids.isEmpty, model.canMove, !changed, !hide.masksNow,
              !searching, hiddenCount == 0 else { return }
        let selected = choice.ids
        work = Task { @MainActor in
            defer { work = nil }
            guard !Task.isCancelled, !changed, !hide.masksNow else { return }
            let outcome = await model.share(review.plan, selected: selected, protected: protected()) { count in
                if count == selected.count || count.isMultiple(of: 16) || selected.count < 64 {
                    Task { @MainActor in processed = max(processed, count) }
                }
            }
            if let outcome {
                result = outcome
                finished(outcome, selected)
            }
        }
    }

    private func stop() {
        guard let work else { return }
        stopping = true
        work.cancel()
    }
}
#endif
