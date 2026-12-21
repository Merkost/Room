import AppKit
import RoomCore
import SwiftUI

struct RoomHistoryFind: View {
    @Bindable var find: RoomHistoryFindState
    let covered: Bool

    var body: some View {
        RoomFindField(title: find.receiptID == nil ? "Find in History" : "Find in this receipt",
                      prefix: "RoomHistory", text: $find.text, covered: covered, close: find.close)
    }
}

/// Display only matched items. Whole-receipt actions live on the timeline.
struct RoomHistoryResults: View {
    let model: RoomViewModel
    let activity: [RoomActivity]
    @Bindable var find: RoomHistoryFindState
    let busy: Bool
    let restore: (RoomRestorePlan) -> Void
    @State private var index = RoomHistorySearch.Index()
    @State private var reply: (request: RoomHistorySearch, results: RoomHistorySearch.Results)?
    @Environment(\.roomAccent) private var accent
    @Environment(\.roomHide) private var hide

    var body: some View {
        if !hide.isOn {
            let request = RoomHistorySearch(text: find.text.trimmingCharacters(in: .whitespacesAndNewlines),
                                            receiptID: find.receiptID, filter: find.filter, receipts: activity)
            VStack(alignment: .leading, spacing: RoomTokens.Space.row) {
                if let reply, reply.request == request {
                    tools(reply.results)
                    results(reply.results.groups, request: request)
                } else {
                    Text("Searching…")
                        .font(RoomTokens.Typography.caption).foregroundStyle(RoomTokens.Ink.secondary)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .task(id: request) {
                guard let results = await index.matches(request), !Task.isCancelled else { return }
                reply = (request, results)
            }
        }
    }

    private func tools(_ result: RoomHistorySearch.Results) -> some View {
        let count = result.count
        let choices = RoomHistorySearch.Filter.allCases.filter { $0 == find.filter || result.filters.contains($0) }
        return HStack(spacing: RoomTokens.Space.row) {
            Text(count == 0 ? "No matches" : count == 1 ? "1 item" : "\(count.formatted()) items")
                .foregroundStyle(RoomTokens.Ink.secondary)
                .accessibilityIdentifier("RoomHistoryResultCount")
            if find.receiptID != nil {
                Button("Search all receipts", action: find.allReceipts).roomLink(accent)
                    .accessibilityHint("Keeps the search and looks across History")
                    .accessibilityIdentifier("RoomHistorySearchAll")
            } else if count == 0 {
                if find.filter != .all {
                    Button("Show all items") { find.filter = .all }.roomLink(accent)
                } else if !find.text.isEmpty {
                    Button("Clear search") { find.text = "" }.roomLink(accent)
                }
            }
            Spacer(minLength: 0)
            if choices.count > 1 {
                Menu {
                    Picker("Items", selection: $find.filter) {
                        ForEach(choices) { option in Text(option.rawValue).tag(option) }
                    }
                } label: {
                    Text(find.filter.rawValue)
                }
                .roomDropdown()
                .accessibilityIdentifier("RoomHistoryItemFilter")
            }
        }
        .font(RoomTokens.Typography.body)
    }

    private func results(_ groups: [RoomHistorySearch.Group], request: RoomHistorySearch) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0, pinnedViews: .sectionHeaders) {
                ForEach(groups) { group in
                    let receipt = activity[group.receiptIndex]
                    Section {
                        ForEach(group.rows, id: \.self) { row in
                            let item = receipt.details[row.position]
                            HStack(spacing: RoomTokens.Space.row) {
                                RoomQuietTile(glyph: item.source == "developer" ? .developer : receipt.namesFiles ? .diskMap : .caches)
                                RoomHistoryItemRow(model: model, receipt: receipt, item: item, busy: busy, restore: restore)
                            }
                            .padding(.horizontal, RoomTokens.Space.row)
                            .roomRowHover()
                        }
                    } header: {
                        HStack(spacing: RoomTokens.Space.tight) {
                            Text(receipt.date, format: .dateTime.day().month(.wide).year())
                                .font(RoomTokens.Typography.bodyStrong)
                            Text(receipt.date, style: .time)
                                .font(RoomTokens.Typography.captionNumeric)
                                .foregroundStyle(RoomTokens.Ink.secondary)
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityAddTraits(.isHeader)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, RoomTokens.Space.row)
                        .padding(.vertical, RoomTokens.Space.row)
                        .background(RoomTokens.Surface.canvas)
                    }
                }
            }
            .padding(.bottom, RoomTokens.Space.group)
        }
        .roomScrollFade()
        .padding(.horizontal, -RoomTokens.Space.row)
        .id([request.text, request.filter.rawValue, request.receiptID?.uuidString ?? ""])
    }
}

struct RoomReceiptDate: View {
    let date: Date

    var body: some View {
        VStack(alignment: .trailing, spacing: 2) {
            Text(RoomHistoryScreen.when(date)).font(RoomTokens.Typography.bodyStrong)
            Text(date, style: .time).font(RoomTokens.Typography.captionNumeric)
                .foregroundStyle(RoomTokens.Ink.secondary)
        }
        .frame(width: 110, height: 52, alignment: .trailing)
        .lineLimit(1)
        .minimumScaleFactor(0.86)
        .help(date.formatted(date: .long, time: .shortened))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(date.formatted(date: .long, time: .shortened))
    }
}

struct RoomHistoryRestoreProgress: View {
    var body: some View {
        ProgressView()
            .controlSize(.small)
            .accessibilityLabel("Restoring")
            .accessibilityIdentifier("RoomHistoryRestoring")
    }
}

/// The same action and reason appear in a receipt and in Find. The choice is
/// resolved from this row's snapshot and checked again by its owning engine.
struct RoomHistoryItemRow: View {
    let model: RoomViewModel
    let receipt: RoomActivity
    let item: RoomActivityItem
    let busy: Bool
    var expanded = false
    let restore: (RoomRestorePlan) -> Void
    @State private var locating = false
    @State private var unavailable = false
    @Environment(\.roomAccent) private var accent
    @Environment(\.roomHide) private var hide

    /// The sentence shown under the path, when there is one worth reading.
    private var shownMessage: String? {
        guard expanded, !item.message.isEmpty, !["In Trash", "Restored", "Not moved"].contains(item.message),
              !item.wasPutBack, item.restoreState != .gone else { return nil }
        return item.message
    }

    var body: some View {
        if !hide.isOn {
            HStack(alignment: .center, spacing: RoomTokens.Space.inner) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.name)
                        .font(RoomTokens.Screen2.listName)
                        .lineLimit(expanded ? 2 : 1)
                        .truncationMode(.middle)
                    Text((item.parent as NSString).abbreviatingWithTildeInPath)
                        .font(RoomTokens.Screen2.listMeta).foregroundStyle(RoomTokens.Ink.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                    if let message = shownMessage {
                        Text(message)
                            .font(RoomTokens.Typography.caption).foregroundStyle(RoomTokens.Ink.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .help(item.path)
                .accessibilityElement(children: .combine)
                .accessibilityLabel(item.path)
                .accessibilityValue(shownMessage ?? "")
                Spacer(minLength: 0)
                RoomMaskable(RoomFormat.gb(item.bytes)).font(RoomTokens.Screen2.listValue).fixedSize()
                action
                    .font(RoomTokens.Typography.bodyStrong)
                    .frame(minWidth: expanded ? 72 : 100, alignment: .trailing)
            }
            .frame(minHeight: 52)
            .accessibilityElement(children: .contain)
            .contextMenu {
                if item.wasPutBack {
                    Button("Show in Finder", systemImage: "arrow.up.forward.app") { locating = true }
                        .disabled(busy || locating)
                } else if item.canShowInTrash {
                    Button("Show in Trash", systemImage: "trash") { locating = true }
                        .disabled(busy || locating)
                }
                Button("Copy original path", systemImage: "doc.on.doc") {
                    guard !hide.isOn, !RoomHideControl.shared.state.isOn else { return }
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(item.path, forType: .string)
                }
            }
            .task(id: locating) {
                guard locating else { return }
                let opened = await model.revealHistoryItem(item, in: receipt)
                guard !Task.isCancelled else { return }
                locating = false
                unavailable = !opened && !RoomHideControl.shared.state.isOn
            }
            .alert("Couldn’t locate this item", isPresented: $unavailable) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(item.wasPutBack ? "Room couldn’t verify the original item at this location." : "Room couldn’t verify this item in Trash.")
            }
        }
    }

    @ViewBuilder private var action: some View {
        if let active = model.activeRestore, active.id == receipt.id, active.paths.contains(item.path) {
            RoomHistoryRestoreProgress()
        } else if item.canRequestRestore {
            let title = item.restoreState == .needsAccess ? "Check access…" : "Restore"
            Button(title) {
                guard !busy, !hide.isOn, let plan = receipt.restorePlan(for: item) else { return }
                restore(plan)
            }
            .roomLink(accent)
            .disabled(busy)
            .help("Restore only \(item.path)")
            .accessibilityLabel("\(title) \(item.name)")
            .accessibilityHint("Only this item goes back to \(item.parent)")
            .accessibilityIdentifier("RoomHistoryRestoreItem")
        } else if item.wasPutBack || (item.restoreState == .occupied && item.canShowInTrash) {
            let target = item.wasPutBack ? "Show in Finder" : "Show in Trash"
            Button { locating = true } label: {
                HStack(spacing: RoomTokens.Space.tight) {
                    Text(item.historyStatus)
                    Image(systemName: "arrow.up.right").font(RoomTokens.Typography.micro)
                }
            }
            .buttonStyle(.plain)
            .foregroundStyle(RoomTokens.Ink.secondary)
            .disabled(busy || locating)
            .help(item.wasPutBack ? target : "Show the older item in Trash. Nothing will be replaced.")
            .accessibilityLabel("\(item.historyStatus). \(target), \(item.name)")
            .accessibilityIdentifier(item.wasPutBack ? "RoomHistoryRevealItem" : "RoomHistoryShowInTrash")
        } else {
            Text(item.historyStatus)
                .foregroundStyle(RoomTokens.Ink.secondary)
                .help(item.restoreState == .occupied ? "A newer item is in this location. Nothing will be replaced." : item.historyStatus)
        }
    }
}
