import RoomCore
import SwiftUI

/// Copy for describing a map's large folders.
nonisolated enum RoomMapDescribeCopy {
    static let fromModel = "Described on this Mac from names, sizes and dates. It can be wrong."
    static let fromRules = "From the folder’s name and place."
    static let changesNothing = "Descriptions change nothing you can move or remove."
    static let failed = "Couldn’t describe this"

    /// Nil until the map has been read: an unknown count is never shown as none.
    /// The footer's link into the descriptions. Nil below the map's root, which they cover, and under Hide.
    static func entry(atRoot: Bool, hidden: Bool, described: Bool) -> String? {
        guard atRoot, !hidden else { return nil }
        return described ? "What these are" : "Describe large folders…"
    }

    static func uncovered(_ count: Int?) -> String? {
        guard let count else { return nil }
        return switch count {
        case 0: "No large folder here is left to describe."
        case 1: "1 large folder isn’t covered by Room’s rules."
        default: "\(count) large folders aren’t covered by Room’s rules."
        }
    }

    /// `brief` is the footer's form, which shares its line with the map's own note.
    static func progress(preparing: Bool, describing: Bool, done: Int, total: Int, folders: Int, localItems: Int?,
                         brief: Bool = false) -> String {
        if describing { return "Describing \(min(done + 1, total)) of \(total)" }
        if preparing { return "Looking inside \(folders) \(folders == 1 ? "folder" : "folders")" }
        if let localItems {
            let labelling = "Labelling \(localItems) \(localItems == 1 ? "item" : "items")"
            return brief ? labelling : "\(labelling) with the local model. This can take minutes."
        }
        return "Reading the scan"
    }
}

/// The map's way into its descriptions, at the end of its footer line: a link that opens "What these are", and the
/// counted progress with Stop while a run goes. Neither depends on what is chosen on the map or on its layout.
struct RoomMapDescribeLink: View {
    let atRoot: Bool
    let analysis: StorageAnalysisReport?
    let status: String?
    let isAnalyzing: Bool
    let canAnalyze: Bool
    let model: RoomDescribeModel
    var localItems: Int?
    var masked = false
    let describe: () -> Void
    let stop: () -> Void

    @State private var shows = false
    @State private var height: CGFloat?
    @Environment(\.roomAccent) private var accent

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: RoomTokens.Space.inner) {
            if isAnalyzing {
                Text(RoomMapDescribeCopy.progress(preparing: model.isPreparing, describing: model.isDescribing,
                    done: model.done, total: model.total, folders: model.items.count, localItems: localItems, brief: true))
                    .foregroundStyle(RoomTokens.Ink.secondary)
                    .monospacedDigit()
                Button("Stop", action: stop)
                    .roomLink(accent)
                    .accessibilityLabel("Stop describing")
                    .accessibilityIdentifier("RoomStopAnalyzeStorage")
            } else if let entry = RoomMapDescribeCopy.entry(atRoot: atRoot, hidden: masked, described: !model.items.isEmpty) {
                Button(entry) { shows = true }
                    .roomLink(accent)
                    .accessibilityIdentifier("RoomMapDescriptions")
            }
        }
        .font(RoomTokens.Typography.body)
        .lineLimit(1)
        .fixedSize()
        // On the row, not the link: the panel stays open when a run starts and the link gives way to the count.
        .popover(isPresented: $shows, arrowEdge: .top) {
            ScrollView {
                RoomMapWhatTheseAre(analysis: analysis, status: status, isAnalyzing: isAnalyzing, canAnalyze: canAnalyze,
                    model: model, localItems: localItems, masked: masked, describe: describe, stop: stop)
                    .padding(RoomTokens.Space.group)
                    .onGeometryChange(for: CGFloat.self, of: { $0.size.height }, action: { height = $0 })
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(width: RoomTokens.Map.describeWidth,
                   height: min(RoomTokens.Map.describeMaxHeight, height ?? RoomTokens.Map.describeMaxHeight))
        }
        .onAppear { model.isOnScreen = true }
        .onDisappear { model.isOnScreen = false }
    }
}

/// "What these are": how many large folders are left to explain, the one control that explains them, and what has been
/// said. Nothing here can be ticked.
struct RoomMapWhatTheseAre: View {
    let analysis: StorageAnalysisReport?
    let status: String?
    let isAnalyzing: Bool
    let canAnalyze: Bool
    let model: RoomDescribeModel
    var localItems: Int?
    /// Hide is on: only the counted progress and Stop show.
    var masked = false
    let describe: () -> Void
    let stop: () -> Void

    @Environment(\.roomAccent) private var accent

    private struct Row: Identifiable {
        let id: String
        let name: String
        let line: String
    }

    var body: some View {
        VStack(alignment: .leading, spacing: RoomTokens.Space.row) {
            Text("What these are").font(RoomTokens.Typography.section).accessibilityAddTraits(.isHeader)
            if isAnalyzing {
                HStack(alignment: .firstTextBaseline, spacing: RoomTokens.Space.inner) {
                    Text(RoomMapDescribeCopy.progress(preparing: model.isPreparing, describing: model.isDescribing,
                        done: model.done, total: model.total, folders: model.items.count, localItems: localItems))
                        .monospacedDigit()
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button("Stop", action: stop)
                        .roomLink(accent)
                        .accessibilityLabel("Stop describing")
                        .accessibilityIdentifier("RoomStopAnalyzeStorage")
                }
            } else {
                if let uncovered = RoomMapDescribeCopy.uncovered(uncoveredCount) {
                    Text(uncovered).foregroundStyle(RoomTokens.Ink.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Button(action: describe) {
                    Label("Describe large folders", systemImage: "text.magnifyingglass")
                        .labelStyle(.titleAndIcon)
                        .frame(maxWidth: .infinity)
                }
                .roomSecondary()
                .disabled(!canAnalyze)
                .accessibilityIdentifier("RoomAnalyzeStorage")
            }
            if let status, !masked {
                Text(status).fixedSize(horizontal: false, vertical: true)
                    .foregroundStyle(RoomTokens.Ink.secondary)
                    .accessibilityIdentifier("RoomAnalyzeStorageStatus")
            }
            let rows = masked ? [] : rows
            if !rows.isEmpty {
                ForEach(rows) { row in
                    VStack(alignment: .leading, spacing: RoomTokens.Space.tight) {
                        Text(row.name).fontWeight(.semibold).lineLimit(1).truncationMode(.middle)
                        Text(row.line).foregroundStyle(RoomTokens.Ink.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .accessibilityElement(children: .combine)
                }
                Text(RoomMapDescribeCopy.changesNothing).foregroundStyle(RoomTokens.Ink.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .font(RoomTokens.Typography.caption)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var uncoveredCount: Int? {
        if !model.items.isEmpty { return model.items.count }
        return analysis.map { StorageAnalyzer.describable($0).count }
    }

    /// Each described folder's line, largest first; then what the local model labelled, where that ran instead.
    private var rows: [Row] {
        let described = model.items.compactMap { item -> Row? in
            if model.state(of: item) == .failed { return Row(id: item.id, name: item.name, line: RoomMapDescribeCopy.failed) }
            guard let words = model.words(at: item.id),
                  words.fromModel || words.line != FolderDescription.unknownLine else { return nil }
            return Row(id: item.id, name: item.name, line: words.line)
        }
        let labelled = (analysis?.findings ?? []).filter { finding in
            finding.source == .onDevice && !described.contains { $0.id == finding.item.url.path }
                && model.words(at: finding.item.url.path)?.fromModel != true
        }
        return described + labelled.map { Row(id: $0.id, name: $0.item.name, line: $0.reason) }
    }
}

/// "What this is", for the folder or file chosen on the map.
struct RoomMapWhatThisIs: View {
    let finding: StorageFinding?
    let path: String
    let model: RoomDescribeModel

    var body: some View {
        let words = model.words(at: path)
        let informative = words.map { $0.fromModel || $0.line != FolderDescription.unknownLine } ?? false
        if informative || finding != nil {
            VStack(alignment: .leading, spacing: RoomTokens.Space.tight) {
                Text("What this is").font(RoomTokens.Typography.section).accessibilityAddTraits(.isHeader)
                if let words, informative {
                    Text(words.line)
                    if let finding, finding.disposition == .protected {
                        Text(finding.reason).foregroundStyle(RoomTokens.Ink.secondary)
                    }
                    Text(words.fromModel ? RoomMapDescribeCopy.fromModel : RoomMapDescribeCopy.fromRules)
                        .foregroundStyle(RoomTokens.Ink.tertiary)
                } else if let finding {
                    Text(finding.reason)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .font(RoomTokens.Typography.caption)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
