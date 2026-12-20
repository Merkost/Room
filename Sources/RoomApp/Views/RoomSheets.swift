import AppKit
import SwiftUI

/// One cache: what can go, item by item, then what stays and why.
struct RoomSourceSheet: View {
    @Environment(\.roomHide) private var hide
    @Environment(\.roomAccent) private var accent
    private var hidden: Bool { hide.masksNow }
    let source: RoomSource
    @Bindable var model: RoomViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var itemQuery = ""

    private func size(_ bytes: Int64) -> String { RoomCachesVisibility.bytes(bytes, hidden: hidden) }

    private var stayingBytes: Int64 { max(0, source.bytes - source.eligibleBytes) }

    private var figures: String {
        let going = source.eligibleBytes > 0 ? "\(size(source.eligibleBytes)) can go" : "Nothing can go right now"
        return stayingBytes > 0 ? "\(going), \(source.isPartial ? "at least " : "")\(size(stayingBytes)) stays" : going
    }

    var body: some View {
        VStack(alignment: .leading, spacing: RoomTokens.Space.group) {
            RoomSheetHeading(title: hidden ? "Name hidden" : source.name, subtitle: figures)
            ScrollView {
                VStack(alignment: .leading, spacing: RoomTokens.Space.group) {
                    if model.cleanupCandidates(for: source.id).isEmpty { largest } else { candidateSelection }
                    staying
                    details
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 380)
            .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Show in Finder") { model.reveal(source: source) }.roomLink(accent)
                Spacer()
                Button("Done") { dismiss() }.roomSecondary().keyboardShortcut(.defaultAction)
            }
        }
        .font(RoomTokens.Typography.body)
        .padding(RoomTokens.Space.breath1)
        .frame(width: 560)
    }

    @ViewBuilder private var largest: some View {
        if !source.largestEntries.isEmpty {
            VStack(alignment: .leading, spacing: RoomTokens.Space.row) {
                RoomListPart(title: "Largest items")
                ForEach(source.largestEntries, id: \.path) { entry in
                    line(hidden ? "Item name hidden" : entry.name, size(entry.bytes),
                         url: URL(filePath: entry.path, directoryHint: .notDirectory))
                        .help(hidden ? "Location hidden" : entry.path + (entry.reason.map { "\n" + $0 } ?? ""))
                }
            }
        }
    }

    @ViewBuilder private var staying: some View {
        if !source.heldReasons.isEmpty {
            VStack(alignment: .leading, spacing: RoomTokens.Space.row) {
                RoomListPart(title: "What stays")
                // A reason can name the app that is open.
                ForEach(source.heldReasons, id: \.reason) { held in
                    line(hidden ? "Reason hidden" : held.reason, size(held.bytes))
                }
            }
        }
    }

    private var details: some View {
        DisclosureGroup("Details") {
            VStack(alignment: .leading, spacing: RoomTokens.Space.row) {
                Text(hidden ? "Location hidden" : source.path).font(RoomTokens.Typography.caption)
                Text(hidden ? "Details hidden" : source.notes).fixedSize(horizontal: false, vertical: true)
            }
            .foregroundStyle(RoomTokens.Ink.secondary)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, RoomTokens.Space.row)
        }
        .font(RoomTokens.Typography.bodyStrong)
    }

    private func line(_ text: String, _ value: String, url: URL? = nil) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: RoomTokens.Space.group) {
            Text(text).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Text(value).monospacedDigit().foregroundStyle(RoomTokens.Ink.secondary).fixedSize()
        }
        .padding(.leading, url == nil ? 0 : RoomTokens.Screen2.tick + RoomTokens.Space.row)
        .overlay(alignment: .leading) {
            if let url { RoomThumbnail(url: url, size: RoomTokens.Screen2.tick) }
        }
        .accessibilityElement(children: .combine)
        // Hidden sizes are drawn as bullets, which VoiceOver would read out one by one.
        .accessibilityLabel(text)
        .accessibilityValue(hidden ? "Size hidden" : value)
        .roomQuickLook(url, focusRow: true) { EmptyView() }
    }

    /// What tells two items with one name apart: the item's own file name, or else the folder it is in.
    nonisolated static func place(of url: URL, named name: String) -> String {
        url.lastPathComponent != name ? url.lastPathComponent : (url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath
    }

    private var candidateSelection: some View {
        let candidates = model.cleanupCandidates(for: source.id)
        let query = itemQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let filtered = hidden || query.isEmpty ? candidates : candidates.filter {
            $0.name.localizedStandardContains(query) || $0.url.path.localizedStandardContains(query)
        }
        // Items that share a name say where they are.
        let twins = Dictionary(grouping: candidates, by: \.name).filter { $0.value.count > 1 }
        return VStack(alignment: .leading, spacing: RoomTokens.Space.inner) {
            HStack {
                RoomListPart(title: "What can go")
                Spacer()
                let chosen = model.selectedBytes(for: source.id)
                if chosen != source.eligibleBytes {
                    Text("\(size(chosen)) chosen").font(RoomTokens.Typography.caption).foregroundStyle(RoomTokens.Ink.secondary)
                }
            }
            if !hidden, candidates.count > 6 {
                TextField("Filter items", text: $itemQuery)
                    .textFieldStyle(.roundedBorder)
            }
            if filtered.isEmpty {
                Text("No matching items.").foregroundStyle(RoomTokens.Ink.secondary)
            }
            LazyVStack(alignment: .leading, spacing: RoomTokens.Space.row) {
                ForEach(filtered) { item in
                    let on = model.isEntrySelected(item.id, sourceID: source.id)
                    Button { model.toggleEntrySelection(id: item.id, sourceID: source.id) } label: {
                        HStack(spacing: RoomTokens.Space.row) {
                            RoomTick(on: on)
                            RoomThumbnail(url: item.url, size: RoomTokens.Screen2.tick)
                            RoomMaskable(item.name, kind: .name).lineLimit(1).truncationMode(.middle)
                            if let place = twins[item.name] != nil ? Self.place(of: item.url, named: item.name) : nil {
                                RoomMaskable(place, kind: .name)
                                    .font(RoomTokens.Typography.caption).foregroundStyle(RoomTokens.Ink.secondary)
                                    .lineLimit(1).truncationMode(.middle)
                            }
                            Spacer(minLength: RoomTokens.Space.row)
                            Text(RoomCachesVisibility.bytes(item.bytes, hidden: hidden)).monospacedDigit()
                                .foregroundStyle(on ? RoomTokens.Ink.graphite : RoomTokens.Ink.secondary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(on ? .isSelected : [])
                    .disabled(!model.canEditSelection)
                    .help(hidden ? "Location hidden" : item.url.path)
                    .roomQuickLook(item.url)
                }
            }
        }
    }
}

struct RoomScanIssuesSheet: View {
    nonisolated struct Issue: Sendable {
        var place: URL?
        let reason: String
    }

    /// Places with the same reason, under that reason once.
    nonisolated struct Group: Equatable, Sendable {
        let reason: String
        var places: [URL]

        static func make(_ issues: [Issue]) -> [Group] {
            var groups: [Group] = []
            for issue in issues {
                let reason = plain(issue.reason)
                if let index = groups.firstIndex(where: { $0.reason == reason }) {
                    if let place = issue.place { groups[index].places.append(place) }
                } else {
                    groups.append(Group(reason: reason, places: issue.place.map { [$0] } ?? []))
                }
            }
            return groups
        }

        /// The system's words for a closed folder, said plainly. Anything else stays as it came.
        private static func plain(_ reason: String) -> String {
            reason.hasSuffix("Operation not permitted.") || reason.hasSuffix("Permission denied.") ? "macOS keeps these closed" : reason
        }
    }

    let issues: [Issue]
    /// Full Disk Access is the way past these.
    var offersAccess = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.roomHide) private var hide

    var body: some View {
        VStack(alignment: .leading, spacing: RoomTokens.Space.group) {
            RoomSheetHeading(title: "What Room couldn’t read", subtitle: "Everything else was counted.")
            ScrollView {
                LazyVStack(alignment: .leading, spacing: RoomTokens.Space.group) {
                    ForEach(Group.make(issues), id: \.reason) { group in
                        VStack(alignment: .leading, spacing: RoomTokens.Space.row) {
                            // A system's own words can name the file.
                            if group.places.isEmpty || !hide.masksNow {
                                Text(group.reason)
                                    .font(group.places.isEmpty ? RoomTokens.Typography.body : RoomTokens.Typography.bodyStrong)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            ForEach(group.places, id: \.self) { row($0) }
                        }
                    }
                }
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 340)
            .fixedSize(horizontal: false, vertical: true)
            HStack {
                #if !ROOM_APP_STORE
                if offersAccess { RoomFullDiskAccessLink() }
                #endif
                Spacer()
                Button("Done") { dismiss() }.roomSecondary().keyboardShortcut(.defaultAction)
            }
        }
        .font(RoomTokens.Typography.body)
        .padding(RoomTokens.Space.breath1)
        .frame(width: 560)
    }

    private func row(_ place: URL) -> some View {
        HStack(spacing: RoomTokens.Space.row) {
            RoomThingIcon(path: place.path, fallback: .folder, size: RoomTokens.Screen2.iconSmall)
            RoomMaskable(place.lastPathComponent, kind: .name)
            RoomMaskable((place.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath, kind: .name)
                .font(RoomTokens.Typography.caption).foregroundStyle(RoomTokens.Ink.secondary)
                .truncationMode(.middle)
        }
        .lineLimit(1)
        .accessibilityElement(children: .combine)
    }
}

/// How every sheet starts: what it is about, and one line on what to know first.
struct RoomSheetHeading: View {
    let title: String
    var subtitle: String?

    var body: some View {
        VStack(alignment: .leading, spacing: RoomTokens.Space.tight) {
            Text(title).font(RoomTokens.Screen2.sheetTitle).foregroundStyle(RoomTokens.Ink.graphite)
                .accessibilityAddTraits(.isHeader)
            if let subtitle {
                Text(subtitle).font(RoomTokens.Typography.body).foregroundStyle(RoomTokens.Ink.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
