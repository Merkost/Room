#if !ROOM_APP_STORE
import AppKit
import Observation
import RoomCore
import SwiftUI

nonisolated struct RoomHandoffRow: Identifiable, Equatable, Sendable {
    let tool: ToolHandoff
    var id: String { tool.id }
    /// Nil until measured, and for a store Room does not open.
    var bytes: Int64?
    var atLeast = false
}

/// Which tool stores are on this Mac and what they take. Reads sizes only and runs nothing.
@Observable @MainActor
final class RoomHandoffModel {
    private(set) var rows: [RoomHandoffRow] = []
    private(set) var isReading = false
    @ObservationIgnored private let home: URL

    init(home: URL = FileManager.default.homeDirectoryForCurrentUser) { self.home = home }

    #if DEBUG
    @ObservationIgnored private var isSample = false
    /// Screenshot fixture only: fixed rows that nothing reads over.
    func show(sample: [RoomHandoffRow]) {
        isSample = true
        rows = Self.ordered(sample)
    }
    #endif

    func refresh() async {
        guard !isReading else { return }
        #if DEBUG
        if isSample { return }
        #endif
        isReading = true
        defer { isReading = false }
        let found = ToolHandoff.all.compactMap { tool in tool.location(home: home).map { (tool, $0) } }
        rows = found.map { tool, _ in rows.first { $0.id == tool.id } ?? RoomHandoffRow(tool: tool) }
        for (tool, folder) in found where tool.isMeasurable {
            guard !Task.isCancelled else { return }
            let size = await Self.measure(folder)
            guard !Task.isCancelled, let index = rows.firstIndex(where: { $0.id == tool.id }) else { return }
            rows[index].bytes = size.bytes
            rows[index].atLeast = !size.complete
        }
        rows = Self.ordered(rows)
    }

    nonisolated static func ordered(_ rows: [RoomHandoffRow]) -> [RoomHandoffRow] {
        rows.sorted { ($0.bytes ?? -1, $1.tool.title) > ($1.bytes ?? -1, $0.tool.title) }
    }

    @concurrent
    private nonisolated static func measure(_ folder: URL) async -> (bytes: Int64, complete: Bool) {
        let size = FolderSizer.allocated(folder, deadline: Date().addingTimeInterval(15), isCancelled: { Task.isCancelled })
        return (size.bytes, size.complete)
    }
}

/// "Tools that clean themselves": what each command removes, what is lost and how to look first. Nothing runs here.
struct RoomToolHandoffSheet: View {
    let model: RoomHandoffModel

    @Environment(\.dismiss) private var dismiss
    @Environment(\.roomAccent) private var accent
    @Environment(\.roomMotion) private var motion
    @State private var copied: String?
    @State private var open: String?

    var body: some View {
        VStack(alignment: .leading, spacing: RoomTokens.Space.group) {
            RoomSheetHeading(title: "Tools that clean themselves",
                             subtitle: "Copy a command and run it in Terminal. What it removes skips Trash, so it can’t be restored.")
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    if model.rows.isEmpty && !model.isReading {
                        Text("Room found none of these tools on this Mac.").foregroundStyle(RoomTokens.Ink.secondary)
                    }
                    ForEach(model.rows) { row($0) }
                }
            }
            .frame(height: 380)
            HStack(spacing: RoomTokens.Space.row) {
                if model.isReading {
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
        .task { await model.refresh() }
    }

    /// A tool and its size; pressed, what its command does and the command itself. One is open at a time.
    private func row(_ row: RoomHandoffRow) -> some View {
        let isOpen = (open ?? model.rows.first?.id) == row.id
        return VStack(alignment: .leading, spacing: RoomTokens.Space.row) {
            Button { open = isOpen ? "" : row.id } label: {
                HStack(spacing: RoomTokens.Space.row) {
                    RoomThingIcon(path: nil, name: row.tool.title, fallback: .box, size: RoomTokens.Screen2.iconSmall)
                    Text(row.tool.title).font(RoomTokens.Screen2.listName)
                    Spacer(minLength: RoomTokens.Space.row)
                    if let bytes = row.bytes {
                        RoomMaskable(row.atLeast ? RoomFormat.lowerBound(RoomFormat.gb(bytes)) : RoomFormat.gb(bytes))
                            .font(RoomTokens.Screen2.listValue)
                    }
                    Image(systemName: isOpen ? "chevron.down" : "chevron.right").font(RoomTokens.Typography.micro).foregroundStyle(RoomTokens.Ink.tertiary)
                        .frame(width: RoomTokens.Space.group)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(isOpen ? [.isHeader, .isSelected] : .isHeader)
            .accessibilityHint(isOpen ? "Closes the details" : "Shows the command")
            if isOpen { details(row.tool, id: row.id).transition(.opacity) }
        }
        .padding(RoomTokens.Screen2.planPad)
        .background(isOpen ? RoomTokens.Surface.tile : Color.clear, in: .rect(cornerRadius: RoomTokens.Screen2.mapTileRadius))
        .roomRowHover()
        .animation(motion.animation(RoomTokens.Motion.ui, fallback: RoomTokens.Motion.fade), value: isOpen)
    }

    private func details(_ tool: ToolHandoff, id: String) -> some View {
        VStack(alignment: .leading, spacing: RoomTokens.Space.tight) {
            Group {
                Text(tool.loses).foregroundStyle(RoomTokens.Ink.graphite)
                Text(tool.removes)
            }
            .foregroundStyle(RoomTokens.Ink.secondary)
            .fixedSize(horizontal: false, vertical: true)
            if let preview = tool.preview { command(preview, label: "Look first", id: id + ".preview") }
            command(tool.command, label: tool.preview == nil ? "Run" : "Then", id: id)
            if let docs = tool.docs {
                Link("\(tool.title) documentation", destination: docs)
                    .font(RoomTokens.Typography.caption).tint(accent.text).foregroundStyle(accent.text)
            }
        }
    }

    private func command(_ text: String, label: String, id: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: RoomTokens.Space.row) {
            Text(label).font(RoomTokens.Typography.caption).foregroundStyle(RoomTokens.Ink.secondary)
                .frame(width: 64, alignment: .leading)
            Text(text).font(RoomTokens.Typography.caption.monospaced()).textSelection(.enabled)
            Spacer(minLength: RoomTokens.Space.row)
            Button(copied == id ? "Copied" : "Copy") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
                copied = id
            }
            .roomLink(accent)
            .font(RoomTokens.Typography.caption.weight(.medium))
            .accessibilityLabel("Copy \(text)")
        }
    }
}
#endif
