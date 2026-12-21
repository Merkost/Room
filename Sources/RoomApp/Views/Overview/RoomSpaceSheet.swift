import AppKit
import RoomCore
import SwiftUI

nonisolated struct RoomSpaceWords: Equatable, Sendable {
    let headline: RoomHeadline
    let systemData: String?
    let notes: [String]
    let contributors: [SpacePart]

    /// Without a home map the unexplained part is mostly the person's own files, so nothing is called System Data.
    static func make(report: SpaceReport, snapshots: Int?, hasHomeMap: Bool, format: (Int64) -> String) -> RoomSpaceWords {
        var notes: [String] = []
        if report.purgeable >= 1_000_000_000 {
            notes.append("macOS can clear about \(format(report.purgeable)) more by itself when something needs the room.")
        }
        if let snapshots, snapshots > 0 {
            notes.append(snapshots == 1
                ? "1 local Time Machine snapshot. macOS removes it itself as space runs short."
                : "\(snapshots) local Time Machine snapshots. macOS removes them itself as space runs short.")
        }
        if report.overlapped {
            notes.append("These add up to more than is used: some files share storage, or have gone since the scan.")
        }
        return RoomSpaceWords(
            headline: RoomHeadline(figure: format(report.used), words: "used"),
            systemData: hasHomeMap && report.systemDataBytes > 0
                ? "About \(format(report.systemDataBytes)) of this is what macOS usually calls System Data."
                : nil,
            notes: notes, contributors: hasHomeMap ? report.parts.filter(\.isSystemData) : [])
    }

    nonisolated enum Action: Equatable, Sendable {
        case caches, developer, trash, diskMap, mail, messages, intelligence

        /// The System Settings pane that owns the space, for parts only macOS should clear.
        var settings: URL? {
            self == .intelligence ? URL(string: "x-apple.systempreferences:com.apple.Siri-Settings.extension") : nil
        }

        /// The app that owns the space, for the parts only it should clear.
        var app: (name: String, bundleID: String)? {
            switch self {
            case .mail: ("Mail", "com.apple.mail")
            case .messages: ("Messages", "com.apple.MobileSMS")
            default: nil
            }
        }

        var title: String {
            switch self {
            case .caches: "Open Clean Up"
            case .developer: "Open Developer"
            case .trash: "Open Trash"
            case .diskMap: "Open Disk Map"
            case .mail: "Open Mail"
            case .messages: "Open Messages"
            case .intelligence: "Open Settings"
            }
        }
    }

    /// VoiceOver's words for a part's button. One of the person's own folders is not named while Hide is on.
    static func actionLabel(_ action: Action, part id: String, title: String, hidden: Bool) -> String {
        if let app = action.app { return "Open \(app.name)" }
        if action == .intelligence { return "Open Apple Intelligence and Siri settings" }
        let personal = hidden && id.hasPrefix(SpaceReport.folderPrefix)
        return "\(action.title) for \(personal ? "a folder, name hidden" : title)"
    }

    /// Prefer the actual spelling retained by the scan. Grouped categories open their common ancestor.
    static func location(for part: String, in home: RoomTreeNode? = nil) -> String? {
        if part.hasPrefix(SpaceReport.folderPrefix) {
            let folder = String(part.dropFirst(SpaceReport.folderPrefix.count))
            guard !folder.isEmpty, !folder.contains("/"), folder != ".", folder != ".." else { return nil }
            return folder
        }
        let options: [String]
        switch part {
        case "downloads": options = ["Downloads"]
        case "documents": options = ["Documents", "Desktop"]
        case "appData": options = ["Library/Application Support"]
        case "sandboxed": options = ["Library/Containers", "Library/Group Containers"]
        case "cloud": options = ["Library/Mobile Documents", "Library/CloudStorage"]
        case "otherLibrary": options = ["Library"]
        case "media": options = ["Pictures", "Movies", "Music"]
        case "otherHome", RoomSpaceGroup.morePrefix + "yours": return ""
        default: return nil
        }
        guard let home else { return options.first }
        let matching = options.compactMap { path -> String? in
            var node = home
            for part in path.split(separator: "/") {
                guard let next = node.children.first(where: { $0.isDirectory && $0.name.lowercased() == part.lowercased() })
                else { return nil }
                node = next
            }
            return node.relativePath
        }
        if matching.count == 1 { return matching.first }
        if options.count == 1 { return options.first }
        return options[0].hasPrefix("Library/") ? "Library" : ""
    }

    static func action(for part: String) -> Action? {
        switch part {
        case "caches": .caches
        case "developer", "hidden", "simulators": .developer
        case "intelligence": .intelligence
        case "trash": .trash
        case "mail": .mail
        case "messages": .messages
        case "documents", "downloads", "media", "otherHome", "appData", "sandboxed", "otherLibrary", "cloud",
             RoomSpaceGroup.morePrefix + "yours": .diskMap
        default: part.hasPrefix(SpaceReport.folderPrefix) ? .diskMap : nil
        }
    }
}

/// The used space in as few pieces as say something: what tools keep, what is yours, what apps and macOS need.
nonisolated enum RoomSpaceGroup: CaseIterable, Sendable {
    case tools, yours, apps, unseen

    var title: String {
        switch self {
        case .tools: "Tools and caches"
        case .yours: "Your files"
        case .apps: "Apps and macOS"
        case .unseen: "Everything else"
        }
    }

    static func of(_ part: SpacePart) -> RoomSpaceGroup {
        switch part.id {
        case SpaceReport.unexplainedID: .unseen
        case "caches", "hidden", "developer", "temporary", "sharedTemporary", "homebrew", "libraryDeveloper", "simulators": .tools
        case "documents", "downloads", "media", "trash", "mail", "messages", "backups", "cloud", "shared", "otherHome": .yours
        default: part.id.hasPrefix(SpaceReport.folderPrefix) ? .yours : .apps
        }
    }

    /// Rooms a group shows before the rest share one.
    static let mostRooms = 5
    static let morePrefix = "more:"

    struct Column: Identifiable, Equatable, Sendable {
        let group: RoomSpaceGroup
        let parts: [SpacePart]
        var id: RoomSpaceGroup { group }
        var bytes: Int64 { parts.reduce(0) { $0 + $1.bytes } }
    }

    /// The groups that hold something, in order, each with its largest parts. The smaller ones share a room that names them.
    static func columns(_ parts: [SpacePart], format: (Int64) -> String) -> [Column] {
        let held = Dictionary(grouping: parts, by: of)
        return allCases.compactMap { group in
            guard let parts = held[group] else { return nil }
            guard parts.count > mostRooms + 1 else { return Column(group: group, parts: parts) }
            let rest = parts.dropFirst(mostRooms)
            return Column(group: group, parts: parts.prefix(mostRooms) + [
                SpacePart(id: morePrefix + "\(group)", title: "\(rest.count) smaller",
                          note: rest.map { "\($0.title) \(format($0.bytes))" }.formatted(.list(type: .and)) + ".",
                          bytes: rest.reduce(0) { $0 + $1.bytes }, atLeast: rest.contains(where: \.atLeast)),
            ])
        }
    }

    /// Lengths as long as each amount is large, none shorter than `minimum` while there is space for that. With Hide on
    /// all are the same.
    static func lengths(_ bytes: [Int64], in length: CGFloat, gap: CGFloat, minimum: CGFloat, hidden: Bool) -> [CGFloat] {
        guard !bytes.isEmpty else { return [] }
        let space = max(0, length - gap * CGFloat(bytes.count - 1))
        let floor = min(minimum, space / CGFloat(bytes.count))
        let sizes = bytes.map { hidden ? 1 : CGFloat(max(1, $0)) }
        var small: Set<Int> = []
        // Lengthening the small ones shortens the rest, which may make another one small.
        while true {
            let left = space - floor * CGFloat(small.count)
            let rest = sizes.indices.filter { !small.contains($0) }
            let total = rest.reduce(CGFloat(0)) { $0 + sizes[$1] }
            let more = rest.filter { sizes[$0] / total * left < floor - 0.01 }
            if more.isEmpty { return sizes.indices.map { small.contains($0) ? floor : sizes[$0] / total * left } }
            small.formUnion(more)
        }
    }
}

/// "Where is my space": the used part of the disk as rooms, what Room can't see included. It only reads. The chosen
/// room says what it is and where it can be dealt with.
struct RoomSpaceSheet: View {
    let insights: RoomInsightsModel
    let space: RoomSpaceModel
    let navigate: (RoomDestination) -> Void
    let openTrash: () -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.roomHide) private var hide
    @Environment(\.roomAccent) private var accent
    @State private var chosen: String?
    @State private var showsNotes = false
    @State private var showsCoverage = false

    private var report: SpaceReport? {
        guard let capacity = insights.volumeCapacity else { return nil }
        return SpaceReport.make(capacity: capacity.capacityBytes, free: capacity.freeBytes,
                                importantFree: space.reading.importantFree ?? capacity.freeBytes,
                                volumes: space.reading.volumes, home: insights.homeTree?.tree,
                                places: space.reading.places)
    }

    private var needsHome: Bool { insights.homeTree == nil }

    /// What was pressed; until then the largest part something can be done about.
    private func shown(_ parts: [SpacePart]) -> SpacePart? {
        parts.first { $0.id == chosen }
            ?? parts.first { needsHome ? $0.id == SpaceReport.unexplainedID : RoomSpaceWords.action(for: $0.id) != nil }
            ?? parts.first
    }

    var body: some View {
        VStack(alignment: .leading, spacing: RoomTokens.Space.group) {
            if let report {
                let words = RoomSpaceWords.make(report: report, snapshots: space.reading.snapshots,
                                                hasHomeMap: !needsHome, format: RoomFormat.gb)
                let columns = RoomSpaceGroup.columns(report.parts, format: RoomFormat.gb)
                let part = shown(columns.flatMap(\.parts))
                RoomHeadlineView(headline: words.headline, compact: true)
                picture(columns, shown: part?.id)
                if let part { detail(part) }
                footer(words)
            } else {
                Text("Where is my space").font(RoomTokens.Screen2.sheetTitle).accessibilityAddTraits(.isHeader)
                Text("Room can’t read free space right now.")
                footer(nil)
            }
        }
        .font(RoomTokens.Typography.body)
        .padding(RoomTokens.Space.breath1)
        .frame(width: RoomTokens.SpaceSheet.width)
        .task {
            await insights.refreshHomeMap()
            await space.refresh()
        }
    }

    // MARK: The picture

    private func picture(_ columns: [RoomSpaceGroup.Column], shown: String?) -> some View {
        GeometryReader { area in
            let widths = RoomSpaceGroup.lengths(columns.map(\.bytes), in: area.size.width, gap: RoomTokens.Space.inner,
                                                minimum: RoomTokens.SpaceSheet.groupMinimum, hidden: hide.masksNow)
            HStack(alignment: .top, spacing: RoomTokens.Space.inner) {
                ForEach(Array(columns.enumerated()), id: \.element.id) { index, column in
                    VStack(alignment: .leading, spacing: RoomTokens.Space.row) {
                        VStack(alignment: .leading, spacing: 0) {
                            RoomMaskable(RoomFormat.gb(column.bytes))
                                .font(RoomTokens.Screen2.figure).foregroundStyle(RoomTokens.Ink.graphite)
                            Text(column.group.title).font(RoomTokens.Typography.caption).foregroundStyle(RoomTokens.Ink.secondary)
                        }
                        .lineLimit(1)
                        .accessibilityElement(children: .combine)
                        .accessibilityAddTraits(.isHeader)
                        GeometryReader { area in rooms(column, used: columns.reduce(0) { $0 + $1.bytes }, in: area.size, shown: shown) }
                    }
                    .frame(width: widths[index])
                }
            }
        }
        .frame(height: RoomTokens.SpaceSheet.picture)
    }

    private func rooms(_ column: RoomSpaceGroup.Column, used: Int64, in size: CGSize, shown: String?) -> some View {
        let heights = RoomSpaceGroup.lengths(column.parts.map(\.bytes), in: size.height, gap: RoomTokens.Screen2.planGap,
                                             minimum: RoomTokens.SpaceSheet.roomMinimum, hidden: hide.masksNow)
        return VStack(spacing: RoomTokens.Screen2.planGap) {
            ForEach(Array(column.parts.enumerated()), id: \.element.id) { index, part in
                RoomDotTile(name: title(part), masksName: part.id.hasPrefix(SpaceReport.folderPrefix), value: column.parts.count == 1 ? "" : self.size(of: part),
                            color: color(column.group), size: CGSize(width: size.width, height: heights[index]), isInline: true,
                            dots: hide.masksNow ? nil : max(1, Int(Double(part.bytes) * Double(RoomTokens.SpaceSheet.dots) / Double(max(1, used)))),
                            selected: part.id == shown) { chosen = part.id }
            }
        }
    }

    private func color(_ group: RoomSpaceGroup) -> Color {
        switch group {
        case .tools: RoomTokens.Kind.developer.mark
        case .yours: RoomTokens.Kind.documents.mark
        case .apps: RoomTokens.Kind.apps.mark
        case .unseen: RoomTokens.Ink.tertiary
        }
    }

    // MARK: The chosen room

    private func title(_ part: SpacePart) -> String {
        part.id == SpaceReport.unexplainedID && needsHome ? "Not scanned yet" : part.title
    }

    private func note(_ part: SpacePart) -> String {
        if part.id == SpaceReport.unexplainedID, needsHome {
            return "Mostly your own files. Select your home folder to see what they are."
        }
        // This one lists names and sizes.
        return part.id.hasPrefix(RoomSpaceGroup.morePrefix) && hide.masksNow ? "Names and sizes hidden." : part.note
    }

    private func size(of part: SpacePart) -> String {
        part.atLeast ? RoomFormat.lowerBound(RoomFormat.gb(part.bytes)) : RoomFormat.gb(part.bytes)
    }

    private func detail(_ part: SpacePart) -> some View {
        HStack(spacing: RoomTokens.Space.group) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: RoomTokens.Space.row) {
                    // A folder's own name is the person's; the other titles are Room's.
                    Group {
                        if part.id.hasPrefix(SpaceReport.folderPrefix) { RoomMaskable(part.title, kind: .name) } else { Text(title(part)) }
                    }
                    .font(RoomTokens.Typography.bodyStrong)
                    RoomMaskable(size(of: part)).foregroundStyle(RoomTokens.Ink.secondary).monospacedDigit()
                }
                Text(note(part))
                    .foregroundStyle(RoomTokens.Ink.secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                if let largest = part.largest {
                    // Folder names are the person's.
                    RoomMaskable(largest, kind: .name)
                        .foregroundStyle(RoomTokens.Ink.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 0)
            next(part).fixedSize()
        }
        .padding(.horizontal, RoomTokens.Space.group)
        .frame(maxWidth: .infinity, minHeight: RoomTokens.SpaceSheet.detail)
        .background(RoomTokens.Surface.tile, in: .rect(cornerRadius: RoomTokens.Screen2.planRadius))
    }

    /// The one thing to do about it.
    @ViewBuilder private func next(_ part: SpacePart) -> some View {
        if part.id == SpaceReport.unexplainedID {
            if needsHome {
                // The folder picker opens on the window, which has to be free for it.
                Button(insights.isScanningDisk ? "Scanning…" : "Select home folder") {
                    dismiss()
                    insights.scanHome()
                }
                .roomSecondary()
                .disabled(insights.isScanningDisk || insights.isChoosingDiskFolder)
            } else {
                Button("Review scan coverage") { showsCoverage = true }
                    .roomSecondary()
                    .popover(isPresented: $showsCoverage) { coverage }
            }
        } else if let action = RoomSpaceWords.action(for: part.id) {
            Button(action.title) { perform(action, part: part.id) }
                .roomSecondary()
                .accessibilityLabel(RoomSpaceWords.actionLabel(action, part: part.id, title: part.title, hidden: hide.masksNow))
        }
    }

    private func footer(_ words: RoomSpaceWords?) -> some View {
        HStack(spacing: RoomTokens.Space.row) {
            if space.isReading {
                ProgressView().controlSize(.small)
                Text("Measuring…").font(RoomTokens.Typography.caption).foregroundStyle(RoomTokens.Ink.secondary)
            } else if let words {
                Button("About these sizes") { showsNotes.toggle() }
                    .roomLink(accent)
                    .font(RoomTokens.Typography.caption.weight(.medium))
                    .popover(isPresented: $showsNotes, arrowEdge: .top) { notes(words) }
            }
            Spacer()
            Button("Done") { dismiss() }.roomSecondary().keyboardShortcut(.cancelAction)
        }
    }

    private func notes(_ words: RoomSpaceWords) -> some View {
        VStack(alignment: .leading, spacing: RoomTokens.Space.row) {
            if let line = words.systemData {
                RoomMaskable(line)
                ForEach(words.contributors) { part in
                    HStack {
                        RoomMaskable(part.title, kind: .name)
                        Spacer()
                        RoomMaskable(size(of: part)).monospacedDigit()
                    }
                    .font(RoomTokens.Typography.caption)
                }
            }
            ForEach(words.notes, id: \.self) { RoomMaskable($0) }
            if let scanned = insights.homeTree?.scannedAt {
                RoomMaskable("Home · \(scanned.formatted(date: .abbreviated, time: .shortened))")
            }
            Text("Room only reads sizes here. Nothing moves.")
        }
        .font(RoomTokens.Typography.body)
        .fixedSize(horizontal: false, vertical: true)
        .padding(RoomTokens.Space.group)
        .frame(width: 320, alignment: .leading)
    }

    private var coverage: some View {
        VStack(alignment: .leading, spacing: RoomTokens.Space.inner) {
            RoomListPart(title: "Scan coverage")
            if let map = insights.homeTree {
                RoomMaskable("Home · \(map.scannedAt.formatted(date: .abbreviated, time: .shortened))")
                if map.isPartial { Text("Some folders couldn’t be read.") }
            }
            Text("Protected folders, other accounts and snapshots can leave space unexplained.")
                .font(RoomTokens.Typography.caption).foregroundStyle(RoomTokens.Ink.secondary)
            #if !ROOM_APP_STORE
            if let cantSee = RoomFullDiskAccessWords.cantSee(RoomFullDiskAccess.shared.locked) {
                Text(cantSee).font(RoomTokens.Typography.caption).foregroundStyle(RoomTokens.Ink.secondary)
            }
            #endif
            HStack {
                Button("Choose a folder…") {
                    showsCoverage = false
                    dismiss()
                    insights.chooseDiskFolderAndOpenMap()
                }.roomSecondary().disabled(!insights.canChooseDiskLocation)
                #if !ROOM_APP_STORE
                if RoomFullDiskAccess.shared.step != .on { RoomFullDiskAccessButton().roomSecondary() }
                #endif
            }
        }
        .padding(RoomTokens.Space.group)
        .frame(width: 370, alignment: .leading)
    }

    private func perform(_ action: RoomSpaceWords.Action, part: String) {
        if action == .trash { return openTrash() }
        if let pane = action.settings {
            if !NSWorkspace.shared.open(pane), let settings = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.systempreferences") {
                NSWorkspace.shared.openApplication(at: settings, configuration: NSWorkspace.OpenConfiguration())
            }
            return
        }
        if let app = action.app {
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: app.bundleID) {
                NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
            }
            return
        }
        dismiss()
        switch action {
        case .caches: navigate(.clean)
        case .developer: navigate(.developer)
        case .diskMap:
            if let path = RoomSpaceWords.location(for: part, in: insights.homeTree?.tree) {
                insights.openHomeLocation(path)
            }
        case .trash, .mail, .messages, .intelligence: break
        }
    }
}
