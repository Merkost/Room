import RoomCore
import SwiftUI

/// What Room knows about one folder it leaves alone: what it is, where that came from, and where to go from it. Hide
/// replaces all of it. Nothing here can tick, move or remove anything.
struct RoomFolderDetails: View {
    let item: RoomLeftItem
    let description: FolderDescription?
    /// When the model said it, or nil.
    let described: Date?
    /// What would be lost with the folder, or nil where Room has no folder to judge it by.
    var loss: RoomLossLabel? = nil
    var showsReclaim = false
    var subject: FolderSubject?
    var hold: RoomFoundHold?
    var showOnMap: (() -> Void)?

    @Environment(\.roomHide) private var hide

    var body: some View {
        VStack(alignment: .leading, spacing: RoomTokens.Space.row) {
            if hide.masksNow {
                Text("Details hidden").foregroundStyle(RoomTokens.Ink.secondary)
            } else {
                Text(item.name).font(RoomTokens.Typography.section).accessibilityAddTraits(.isHeader)
                if let description {
                    Text("What this is").fontWeight(.semibold).accessibilityAddTraits(.isHeader)
                    Text(description.line)
                    if let explanation = description.explanation {
                        Text(explanation).foregroundStyle(RoomTokens.Ink.secondary)
                    }
                }
                if let hold {
                    Text(hold.title).fontWeight(.semibold).accessibilityAddTraits(.isHeader)
                    Text(hold.line)
                }
                if hold == nil || hold == .readOnly, let loss {
                    Text("If it goes").fontWeight(.semibold).accessibilityAddTraits(.isHeader)
                    Text(loss.line)
                }
                if showsReclaim && hold == nil { RoomReclaimNote(url: item.url) }
                Text(Self.facts(item, now: Date())).foregroundStyle(RoomTokens.Ink.secondary)
                Text(Self.path(item.url)).font(RoomTokens.Typography.caption.monospaced())
                    .foregroundStyle(RoomTokens.Ink.secondary)
                    .lineLimit(2).truncationMode(.middle).textSelection(.enabled)
                Divider()
                if hold == nil && !showsReclaim { Text(item.reason ?? "Room leaves it where it is.") }
                if description != nil {
                    Text(RoomCachesLeftCopy.source(
                        fromModel: description?.fromModel == true,
                        described: described?.formatted(date: .abbreviated, time: .omitted)))
                        .foregroundStyle(RoomTokens.Ink.tertiary)
                }
                if hold != .changed { RoomFolderActions(url: item.url, subject: subject, showOnMap: showOnMap) }
            }
        }
        .font(RoomTokens.Typography.caption)
        .fixedSize(horizontal: false, vertical: true)
        .frame(width: 300, alignment: .leading)
        .padding(RoomTokens.Space.group)
    }

    /// The size, the file count and, where the date is known, how long it has been left alone.
    static func facts(_ item: RoomLeftItem, now: Date) -> String {
        let size = (item.isPartial ? "≥ " : "") + RoomFormat.gb(item.bytes)
        let files = item.files == 1 ? "1 file" : "\(item.files.formatted()) files"
        let age = item.modifiedAt.map { RoomCacheRow.unchangedNote(newest: $0, now: now) }
        return ["\(size) in \(files)", age].compactMap { $0 }.joined(separator: " · ")
    }

    static func path(_ url: URL) -> String {
        #if ROOM_APP_STORE
        let home = RoomStoreEnvironment.userHome
        #else
        let home: URL? = FileManager.default.homeDirectoryForCurrentUser
        #endif
        return home.map { RoomPillPath.abbreviate(url.path, home: $0.path) } ?? url.path
    }
}
