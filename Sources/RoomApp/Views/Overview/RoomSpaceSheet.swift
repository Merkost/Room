import AppKit
import RoomCore
import SwiftUI

nonisolated struct RoomSpaceWords: Equatable, Sendable {
    let headline: String
    let systemData: String?
    let notes: [String]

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
            notes.append("These add up to more than is used: some files share storage, or have gone since the map.")
        }
        return RoomSpaceWords(
            headline: "\(format(report.used)) used of \(format(report.capacity))",
            systemData: hasHomeMap && report.systemDataBytes > 0
                ? "About \(format(report.systemDataBytes)) of what Room measured is what macOS usually calls System Data."
                : nil,
            notes: notes)
    }

    nonisolated enum Action: Equatable, Sendable {
        case caches, developer, trash, diskMap, mail, messages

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
            case .caches: "Caches"
            case .developer: "Developer"
            case .trash: "Open Trash"
            case .diskMap: "Disk Map"
            case .mail: "Open Mail"
            case .messages: "Open Messages"
            }
        }
    }

    /// VoiceOver's words for a row's link. One of the person's own folders is not named while Hide is on.
    static func actionLabel(_ action: Action, part id: String, title: String, hidden: Bool) -> String {
        if let app = action.app { return "Open \(app.name)" }
        let personal = hidden && id.hasPrefix(SpaceReport.folderPrefix)
        return "\(action.title) for \(personal ? "a folder, name hidden" : title)"
    }

    static func action(for part: String) -> Action? {
        switch part {
        case "caches": .caches
        case "developer", "hidden": .developer
        case "trash": .trash
        case "mail": .mail
        case "messages": .messages
        case "documents", "downloads", "media", "otherHome", "appData", "sandboxed", "otherLibrary", "cloud": .diskMap
        default: part.hasPrefix(SpaceReport.folderPrefix) ? .diskMap : nil
        }
    }
}

/// "Where is my space": the used part of the disk under the names people know, what Room can't explain included.
/// It only reads. Each row says what the space is and points to where it can be dealt with.
struct RoomSpaceSheet: View {
    let insights: RoomInsightsModel
    let space: RoomSpaceModel
    let navigate: (RoomDestination) -> Void
    let openTrash: () -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.roomHide) private var hide
    @Environment(\.roomAccent) private var accent

    private var report: SpaceReport? {
        guard let capacity = insights.volumeCapacity else { return nil }
        return SpaceReport.make(capacity: capacity.capacityBytes, free: capacity.freeBytes,
                                importantFree: space.reading.importantFree ?? capacity.freeBytes,
                                volumes: space.reading.volumes, home: insights.homeTree?.tree,
                                places: space.reading.places)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: RoomTokens.Space.group) {
            Text("Where is my space").font(RoomTokens.Screen2.sheetTitle).accessibilityAddTraits(.isHeader)
            if let report {
                let words = RoomSpaceWords.make(report: report, snapshots: space.reading.snapshots,
                                                hasHomeMap: insights.homeTree != nil, format: RoomFormat.gb)
                VStack(alignment: .leading, spacing: 2) {
                    RoomMaskable(words.headline).font(RoomTokens.Typography.body.weight(.medium))
                    if let line = words.systemData {
                        RoomMaskable(line).foregroundStyle(RoomTokens.Ink.secondary)
                    }
                }
                if insights.homeTree == nil { mapPrompt }
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(report.parts) { row($0, used: report.used) }
                    }
                }
                .frame(height: 340)
                VStack(alignment: .leading, spacing: RoomTokens.Space.tight) {
                    ForEach(words.notes, id: \.self) { RoomMaskable($0).fixedSize(horizontal: false, vertical: true) }
                    if let mapped = insights.homeTree?.scannedAt {
                        Text("Your folders as mapped \(mapped.formatted(.relative(presentation: .named))).")
                    }
                }
                .font(RoomTokens.Typography.caption)
                .foregroundStyle(RoomTokens.Ink.secondary)
            } else {
                Text("Room can’t read free space right now.")
            }
            HStack(spacing: RoomTokens.Space.row) {
                if space.isReading {
                    ProgressView().controlSize(.small)
                    Text("Measuring…").font(RoomTokens.Typography.caption).foregroundStyle(RoomTokens.Ink.secondary)
                }
                Spacer()
                Button("Done") { dismiss() }.roomSecondary().keyboardShortcut(.cancelAction)
            }
        }
        .font(RoomTokens.Typography.body)
        .padding(RoomTokens.Space.breath1)
        .frame(width: 560)
        .task {
            await insights.refreshHomeMap()
            await space.refresh()
        }
    }

    private var mapPrompt: some View {
        HStack(alignment: .firstTextBaseline, spacing: RoomTokens.Space.inner) {
            Text("Map your home folder to see what your own files take.")
                .foregroundStyle(RoomTokens.Ink.secondary)
            // The map asks its own question in a sheet on the window, which has to be free for it.
            Button(insights.isScanningDisk ? "Mapping…" : "Map home folder") {
                dismiss()
                insights.scanHome()
            }
                .roomLink(accent)
                .disabled(insights.isScanningDisk || insights.isChoosingDiskFolder)
        }
    }

    private func row(_ part: SpacePart, used: Int64) -> some View {
        let share = used > 0 ? min(1, Double(part.bytes) / Double(used)) : 0
        let size = part.atLeast ? RoomFormat.lowerBound(RoomFormat.gb(part.bytes)) : RoomFormat.gb(part.bytes)
        return VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline) {
                // A folder's own name is the person's; the other titles are Room's.
                Group {
                    if part.id.hasPrefix(SpaceReport.folderPrefix) { RoomMaskable(part.title, kind: .name) }
                    else { Text(part.title) }
                }
                .font(RoomTokens.Screen2.listName)
                Spacer(minLength: RoomTokens.Space.row)
                if let action = RoomSpaceWords.action(for: part.id) {
                    Button(action.title) { perform(action) }
                        .roomLink(accent)
                        .font(RoomTokens.Typography.caption.weight(.medium))
                        .accessibilityLabel(RoomSpaceWords.actionLabel(action, part: part.id, title: part.title,
                                                                       hidden: hide.masksNow))
                }
                RoomMaskable(size).font(RoomTokens.Screen2.listValue).frame(minWidth: 72, alignment: .trailing)
            }
            Text(part.note).font(RoomTokens.Typography.caption).foregroundStyle(RoomTokens.Ink.secondary)
                .fixedSize(horizontal: false, vertical: true)
            // With Hide on a bar would still say how big it is.
            if !hide.masksNow {
                GeometryReader { space in
                    Capsule().fill(part.id == SpaceReport.unexplainedID ? RoomTokens.Ink.tertiary : accent.fill)
                        .frame(width: max(2, space.size.width * share))
                }
                .frame(height: 3)
                .accessibilityHidden(true)
            }
        }
        .padding(.vertical, RoomTokens.Space.tight + 2)
        .padding(.trailing, RoomTokens.Space.inner)
        .overlay(alignment: .bottom) { Rectangle().fill(RoomTokens.Surface.line).frame(height: 1) }
    }

    private func perform(_ action: RoomSpaceWords.Action) {
        if action == .trash { return openTrash() }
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
        case .diskMap: navigate(.disk)
        case .trash, .mail, .messages: break
        }
    }
}
