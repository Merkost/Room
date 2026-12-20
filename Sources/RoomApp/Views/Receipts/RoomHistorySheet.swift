import RoomCore
import SwiftUI

struct RoomHistorySheet: View {
    @Environment(\.roomHide) private var hide
    private var hidden: Bool { hide.masksNow }
    let model: RoomViewModel
    @Environment(\.dismiss) private var dismiss
    #if ROOM_APP_STORE
    @State private var review: RoomRestorePlan?
    #endif

    private var days: [(date: Date, receipts: [RoomActivity])] {
        Dictionary(grouping: model.activity) { Calendar.current.startOfDay(for: $0.date) }
            .map { (date: $0.key, receipts: $0.value) }.sorted { $0.date > $1.date }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: RoomTokens.Space.group) {
            Text("caches.history.title", tableName: "Caches", bundle: RoomCopy.bundle).font(RoomTokens.Typography.figure).accessibilityHeading(.h1)
            if let header = model.makeRoomStore?.summary.header(format: { RoomCachesVisibility.bytes($0, hidden: hidden) },
                month: { $0.formatted(.dateTime.month(.wide).year()) }) {
                Text(header).accessibilityLabel(hidden ? "History summary sizes hidden" : header).font(RoomTokens.Typography.lead).fixedSize(horizontal: false, vertical: true)
            } else if model.activity.isEmpty {
                Text("Nothing moved yet. Anything you move goes to Trash first, with a receipt.")
                    .foregroundStyle(RoomTokens.Ink.secondary)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: RoomTokens.Space.group) {
                    ForEach(days, id: \.date) { day in
                        Text(Calendar.current.isDateInToday(day.date) ? "Today" : day.date.formatted(.dateTime.weekday(.wide).day().month(.abbreviated)))
                            .font(RoomTokens.Typography.section).accessibilityHeading(.h2)
                        ForEach(day.receipts) { receipt in
                            let entry = model.makeRoomStore?.entry(for: receipt.id)
                            RoomReceiptView(receipt: model.makeRoomStore?.displayed(receipt) ?? receipt, entry: entry,
                                restore: model.isScanning || model.isWorking ? nil : { restore(receipt) }, store: model.makeRoomStore)
                            details(receipt)
                        }
                    }
                }
            }
            .frame(maxHeight: 430)
            HStack {
                Button("Open Trash", action: model.openTrash).roomSecondary()
                Spacer()
                Button("Done") { dismiss() }.roomSecondary().keyboardShortcut(.cancelAction)
            }
        }
        .padding(RoomTokens.Space.breath1)
        .frame(width: 560)
        .task { await model.refreshHistory() }
        #if ROOM_APP_STORE
        .sheet(item: $review) { plan in RoomStoreRestoreSheet(model: model, plan: plan) }
        #endif
    }

    private func details(_ receipt: RoomActivity) -> some View {
        DisclosureGroup("Item details") {
            ForEach(receipt.details) { item in
                VStack(alignment: .leading, spacing: RoomTokens.Space.tight) {
                    Text(hidden ? "Item name hidden" : item.name).font(RoomTokens.Typography.section)
                    if !hidden { Text(item.message) }
                    Text(hidden ? "Location hidden" : item.path).font(RoomTokens.Typography.caption.monospaced()).textSelection(.enabled)
                }
                .foregroundStyle(RoomTokens.Ink.secondary)
                .padding(.vertical, RoomTokens.Space.tight)
            }
        }
        .font(RoomTokens.Typography.caption)
    }

    private func restore(_ receipt: RoomActivity) {
        #if ROOM_APP_STORE
        review = receipt.restorePlan
        #else
        Task { await model.restore(record: receipt) }
        #endif
    }
}
