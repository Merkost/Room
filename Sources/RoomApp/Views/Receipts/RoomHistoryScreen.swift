import RoomCore
import SwiftUI

/// History's numbers, kept pure for tests: bytes moved to Trash this month, receipts by month, how many can still come
/// back. A move frees nothing until Trash is emptied, so the headline never claims room was made.
nonisolated struct RoomHistoryPresentation: Equatable, Sendable {
    struct Month: Equatable, Sendable {
        let start: Date
        let receiptIDs: [UUID]
    }

    let movedThisMonth: Int64
    let receipts: Int
    let restorable: Int
    let months: [Month]

    static func make(_ activity: [(id: UUID, date: Date, bytes: Int64, canRestore: Bool, restoredAll: Bool)],
                     now: Date, calendar: Calendar = .current) -> RoomHistoryPresentation {
        let thisMonth = calendar.dateInterval(of: .month, for: now)
        let moved = activity.filter { thisMonth?.contains($0.date) == true && !$0.restoredAll }.reduce(Int64(0)) { $0 + $1.bytes }
        let grouped = Dictionary(grouping: activity) { calendar.dateInterval(of: .month, for: $0.date)?.start ?? $0.date }
        let months = grouped.keys.sorted(by: >).map { start in
            Month(start: start, receiptIDs: grouped[start]!.sorted { $0.date > $1.date }.map(\.id))
        }
        return RoomHistoryPresentation(movedThisMonth: moved, receipts: activity.count,
                                       restorable: activity.filter(\.canRestore).count, months: months)
    }

    var headline: RoomHeadline {
        receipts == 0
            ? .words(String(localized: "history.empty.headline", defaultValue: "Nothing moved yet", bundle: RoomCopy.bundle))
            : RoomHeadline(figure: RoomFormat.gb(movedThisMonth),
                           words: String(localized: "history.headline.words", defaultValue: "moved to Trash this month",
                                         bundle: RoomCopy.bundle))
    }

    var supporting: String {
        if receipts == 0 { return "Anything Room moves goes to Trash first, with a receipt here." }
        let noun = receipts == 1 ? "1 receipt" : "\(receipts) receipts"
        if restorable == receipts { return receipts == 1 ? "\(noun), still in Trash" : "\(noun), all still in Trash" }
        if restorable == 0 { return "\(noun), none left to restore" }
        return "\(noun), \(restorable) still in Trash"
    }
}

/// History (nav-v3): "28 GB moved to Trash this month", receipts by month, Restore per receipt, Open Trash. No filled button.
struct RoomHistoryScreen: View {
    let model: RoomViewModel
    let restore: (RoomActivity) -> Void
    /// Folder receipts from the Disk Map (Direct), shown beside cache receipts.
    var extraActivity: [RoomActivity] = []

    private var activity: [RoomActivity] { (model.activity + extraActivity).sorted { $0.date > $1.date } }
    @Environment(\.roomAccent) private var accent
    @Environment(\.roomHide) private var hide

    private var presentation: RoomHistoryPresentation {
        RoomHistoryPresentation.make(activity.map {
            (id: $0.id, date: $0.date, bytes: $0.bytes, canRestore: $0.canRestore,
             restoredAll: $0.itemCount > 0 && $0.restoredCount >= $0.itemCount)
        }, now: Date())
    }

    var body: some View {
        let presentation = presentation
        RoomScreenFrame(headline: presentation.headline, supporting: presentation.supporting,
                        note: presentation.receipts == 0 ? nil : "Restore puts everything back until you empty Trash",
                        scrollsEvidence: true, entersEvidence: false) {
            VStack(alignment: .leading, spacing: 0) {
                if presentation.receipts == 0 { RoomReceiptSkeleton() }
                if presentation.restorable > 0 {
                    // Apple: items removed this way are deleted for good, which ends Restore.
                    Text("Nothing is freed until Trash is emptied. Finder can do it for items after 30 days "
                        + "(Finder > Settings > Advanced); after that they can’t be restored.")
                        .font(RoomTokens.Typography.caption).foregroundStyle(RoomTokens.Ink.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.bottom, RoomTokens.Space.inner)
                }
                ForEach(presentation.months, id: \.start) { month in
                    RoomGroupLabel(text: month.start.formatted(.dateTime.month(.wide)))
                    ForEach(month.receiptIDs, id: \.self) { id in
                        if let receipt = activity.first(where: { $0.id == id }) {
                            explained(receipt).roomEnter(2 + (activity.firstIndex { $0.id == id } ?? 0))
                        }
                    }
                }
            }
        } action: {
            EmptyView()
        }
        .roomDock(RoomDockAction(title: "Open Trash", symbol: "trash", filled: false, identifier: "RoomHistoryOpenTrash",
                                 perform: model.openTrash))
        .task { await model.refreshHistory() }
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
    }

    /// Restore sits at the end of the row; a receipt that cannot come back says why in the quiet ink.
    private func row(_ receipt: RoomActivity) -> some View {
            RoomEvidenceRow(name: receipt.title, meta: Self.when(receipt.date), bytes: receipt.bytes, masksName: false) {
                RoomQuietTile(glyph: receipt.details.first?.source == "diskMap" ? .diskMap : .box)
            } trailing: {
                Group {
                    if receipt.canRestore {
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

    /// "Restored" only when nothing it moved is left behind.
    static func settledWord(_ receipt: RoomActivity) -> String {
        receipt.restoredCount > 0 && receipt.stranded == nil ? "Restored" : "In Trash"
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
