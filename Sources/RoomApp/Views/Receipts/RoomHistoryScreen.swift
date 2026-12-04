import RoomCore
import SwiftUI

/// History's numbers, kept pure for tests: what still waits in Trash and receipts by month. A move frees nothing until
/// Trash is emptied, so the headline is what is still to come back.
nonisolated struct RoomHistoryPresentation: Equatable, Sendable {
    struct Month: Equatable, Sendable {
        let start: Date
        let receiptIDs: [UUID]
    }

    let receipts: Int
    let waitingBytes: Int64
    let months: [Month]

    static func make(_ activity: [RoomActivity], calendar: Calendar = .current) -> RoomHistoryPresentation {
        let grouped = Dictionary(grouping: activity) { calendar.dateInterval(of: .month, for: $0.date)?.start ?? $0.date }
        let months = grouped.keys.sorted(by: >).map { start in
            Month(start: start, receiptIDs: grouped[start]!.sorted { $0.date > $1.date }.map(\.id))
        }
        return RoomHistoryPresentation(receipts: activity.count, waitingBytes: activity.reduce(0) { $0 + $1.waitingBytes },
                                       months: months)
    }

    var headline: RoomHeadline {
        if receipts == 0 {
            return .words(String(localized: "history.empty.headline", defaultValue: "Nothing moved yet", bundle: RoomCopy.bundle))
        }
        return waitingBytes > 0 ? RoomHeadline(figure: RoomFormat.gb(waitingBytes), words: "in Trash") : .words("Nothing left in Trash")
    }

    func supporting(freeBytes: Int64?) -> String {
        if receipts == 0 { return "Anything Room moves goes to Trash first, with a receipt here." }
        if waitingBytes > 0 { return RoomCleanUpList.supporting(going: waitingBytes, freeBytes: freeBytes) }
        return receipts == 1 ? "What Room moved is gone or back in place" : "Everything Room moved is gone or back in place"
    }

    var note: String? { waitingBytes > 0 ? "Until you empty Trash, you can restore any of it." : nil }
}

/// History: what still waits in Trash as one dashed room of dots, beside the receipts it came with.
struct RoomHistoryScreen: View {
    let model: RoomViewModel
    /// Every receipt, with what Room last saw of it in Trash.
    let activity: [RoomActivity]
    let freeBytes: Int64?
    let restore: (RoomActivity) -> Void
    let cleanUp: () -> Void

    @State private var pointed: UUID?
    @Environment(\.roomAccent) private var accent
    @Environment(\.roomHide) private var hide

    var body: some View {
        let presentation = RoomHistoryPresentation.make(activity)
        RoomScreenFrame(headline: presentation.headline, supporting: presentation.supporting(freeBytes: freeBytes),
                        supportingMasked: presentation.waitingBytes > 0, note: presentation.note) {
            RoomPictureAndList {
                RoomTrashRoom(receipts: activity.filter { $0.waitingBytes > 0 }, pointed: pointed)
            } list: { _ in
                if presentation.receipts == 0 { RoomReceiptSkeleton() } else { list(presentation.months) }
            }
        } action: {
            EmptyView()
        }
        .roomDock(dock(presentation.waitingBytes))
        .task { await model.refreshHistory() }
    }

    private func dock(_ waiting: Int64) -> RoomDockAction {
        guard waiting > 0 else {
            return RoomDockAction(title: "Clean Up", hint: "Opens Clean Up, where you pick what goes",
                                  identifier: "RoomHistoryCleanUp", perform: cleanUp)
        }
        return .trash(model.openTrash)
    }

    private func list(_ months: [RoomHistoryPresentation.Month]) -> some View {
        let byID = Dictionary(activity.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
                ForEach(months, id: \.start) { month in
                    RoomGroupLabel(text: month.start.formatted(.dateTime.month(.wide)))
                        .padding(.top, month == months.first ? -RoomTokens.Space.group : 0)
                    ForEach(month.receiptIDs.compactMap { byID[$0] }) { explained($0) }
                }
            }
            .padding(.horizontal, RoomTokens.Space.row)
            .padding(.bottom, RoomTokens.Space.group)
        }
        .roomScrollFade()
        .padding(.horizontal, -RoomTokens.Space.row)
    }

    private func explained(_ receipt: RoomActivity) -> some View {
        let missing: Int64? = model.makeRoomStore?.entry(for: receipt.id).flatMap { RoomShortfall.missing($0) }
        return VStack(alignment: .leading, spacing: 0) {
            row(receipt)
            if let stranded = receipt.stranded {
                Text(stranded).font(RoomTokens.Typography.caption).foregroundStyle(RoomTokens.Ink.secondary)
                    .padding(.bottom, RoomTokens.Space.inner)
            }
            if let missing {
                RoomShortfallView(missing: missing).padding(.bottom, RoomTokens.Space.inner)
            }
        }
        .padding(.horizontal, RoomTokens.Space.row)
        .roomRowHover()
        .padding(.horizontal, -RoomTokens.Space.row)
        .onHover { inside in pointed = inside ? receipt.id : (pointed == receipt.id ? nil : pointed) }
    }

    /// Restore sits at the end of the row; a receipt that cannot come back says why in the quiet ink.
    private func row(_ receipt: RoomActivity) -> some View {
        let waits = receipt.waitingBytes > 0
        return RoomEvidenceRow(name: receipt.title, meta: Self.when(receipt.date), bytes: receipt.bytes,
                               masksName: receipt.namesFiles, dimmed: !waits, showsBar: false) {
            RoomQuietTile(glyph: receipt.namesFiles ? .diskMap : .caches)
        } trailing: {
            Group {
                if waits {
                    Button("Restore") { restore(receipt) }
                        .roomLink(accent)
                        .disabled(model.isScanning || model.isWorking)
                        .accessibilityLabel(hide.masksNow ? "Restore receipt" : "Restore \(receipt.title)")
                } else {
                    Text(Self.settledWord(receipt)).foregroundStyle(RoomTokens.Ink.tertiary)
                }
            }
            .font(RoomTokens.Typography.bodyStrong)
            .frame(minWidth: 64, alignment: .trailing)
        }
    }

    static func settledWord(_ receipt: RoomActivity) -> String {
        switch receipt.standing {
        case .restored: "Restored"
        case .emptied: "Emptied"
        case .waiting, .adrift: "In Trash"
        }
    }

    static func when(_ date: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return "Today" }
        if calendar.isDateInYesterday(date) { return "Yesterday" }
        if let days = calendar.dateComponents([.day], from: date, to: Date()).day, days < 7 {
            return date.formatted(.dateTime.weekday(.wide))
        }
        return date.formatted(.dateTime.day().month(.wide))
    }
}

/// What waits in Trash: the room Clean Up filled, still dashed because the space is not back. Pointing at a receipt
/// lights its dots.
struct RoomTrashRoom: View {
    let receipts: [RoomActivity]
    let pointed: UUID?

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: RoomTokens.Screen2.planRadius)
        let unit = RoomCleanUpStage.unit(for: receipts.reduce(0) { $0 + $1.waitingBytes })
        let parts = receipts.map { (id: $0.id, color: Self.color($0), dots: max(1, Int(($0.waitingBytes + unit / 2) / unit))) }
        let at = receipts.first { $0.id == pointed }
        VStack(alignment: .leading, spacing: RoomTokens.Space.row) {
            VStack(alignment: .leading, spacing: 1) {
                Group {
                    if let at {
                        RoomMaskable(at.title, kind: at.namesFiles ? .name : .figure)
                    } else {
                        Text(receipts.isEmpty ? "Nothing waiting" : "Waiting in Trash")
                    }
                }
                .font(RoomTokens.Typography.bodyStrong).foregroundStyle(RoomTokens.Ink.graphite)
                if !receipts.isEmpty {
                    RoomMaskable(at.map { RoomFormat.gb($0.waitingBytes) } ?? "Each dot is \(RoomFormat.gb(unit))")
                        .font(RoomTokens.Typography.caption).foregroundStyle(RoomTokens.Ink.secondary)
                }
            }
            .lineLimit(1)
            Canvas { context, size in
                guard !parts.isEmpty else { return }
                let pitch = Self.pitch(parts.map(\.dots), in: size)
                let columns = RoomCleanUpStage.grid(size, pitch: pitch).columns
                let d = pitch * RoomCleanUpStage.fill * 2
                let across = columns > 1 ? (size.width - d) / CGFloat(columns - 1) : pitch
                var top: CGFloat = 0
                for part in parts {
                    let color = at == nil || at?.id == part.id ? part.color : part.color.opacity(RoomTokens.CleanUp.staying)
                    for index in 0..<part.dots {
                        let rect = CGRect(x: CGFloat(index % columns) * across, y: top + CGFloat(index / columns) * pitch, width: d, height: d)
                        context.fill(Path(ellipseIn: rect), with: .color(color))
                    }
                    top += (CGFloat((part.dots - 1) / columns + 1) + Self.gap) * pitch
                }
            }
        }
        .padding(RoomTokens.Screen2.planPad)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background { shape.strokeBorder(RoomTokens.Ink.tertiary, style: StrokeStyle(lineWidth: 1.5, dash: RoomTokens.CleanUp.dash)) }
        .accessibilityElement(children: .combine)
    }

    /// Between two receipts, in rows.
    private static let gap: CGFloat = 0.6

    /// The widest spacing at which every receipt fits with rows of its own.
    static func pitch(_ dots: [Int], in size: CGSize) -> CGFloat {
        let range = RoomTokens.CleanUp.trashPitch
        return stride(from: range.upperBound, to: range.lowerBound, by: -0.25).first { pitch in
            let columns = RoomCleanUpStage.grid(size, pitch: pitch).columns
            let rows = dots.reduce(0) { $0 + ($1 - 1) / columns + 1 }
            return (CGFloat(rows) + gap * CGFloat(dots.count - 1)) * pitch <= size.height
        } ?? range.lowerBound
    }

    private static func color(_ receipt: RoomActivity) -> Color {
        (receipt.namesFiles ? RoomTokens.Kind.documents : .developer).mark
    }
}

/// The shape of a receipt before there is one: planned lines, no name, size or date.
private struct RoomReceiptSkeleton: View {
    private static let widths: [(name: CGFloat, size: CGFloat)] = [(150, 44), (96, 36), (124, 40)]

    var body: some View {
        VStack(alignment: .leading, spacing: RoomTokens.Space.row) {
            RoomGroupLabel(text: "A receipt keeps what moved, how big it was and the way back")
            ForEach(Self.widths.indices, id: \.self) { index in
                HStack(spacing: RoomTokens.Space.inner) {
                    RoomQuietTile(glyph: .box)
                    bar(Self.widths[index].name)
                    Spacer(minLength: RoomTokens.Space.group)
                    bar(Self.widths[index].size)
                    Text("Restore")
                        .font(RoomTokens.Typography.bodyStrong)
                        .foregroundStyle(RoomTokens.Ink.tertiary)
                        .frame(minWidth: 64, alignment: .trailing)
                }
                .frame(minHeight: RoomTokens.Screen2.listRow)
                .opacity(1 - Double(index) * 0.3)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("No receipts yet. A receipt keeps what moved, how big it was and the way back.")
    }

    private func bar(_ width: CGFloat) -> some View {
        Capsule().fill(RoomTokens.Surface.line2).frame(width: width, height: 8)
    }
}
